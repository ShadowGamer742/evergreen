//! Talking to this iPhone: pairing with itself, then opening a tunnel.

use std::net::{IpAddr, Ipv4Addr};
use std::time::Duration;

use idevice::{
    IdeviceError,
    remote_pairing::{
        RemotePairingClient, RpPairingFile, RpPairingSocket, connect_tls_psk_tunnel_native,
    },
    rsd::RsdHandshake,
    tcp::{adapter::Adapter, handle::AdapterHandle},
};
use tokio::net::TcpStream;

use crate::{CoreError, loopback};

/// The old name, kept so existing pairings keep working.
pub const HOST_NAME: &str = "Evergreen";
/// What Settings shows: "Pair with Shadow".
pub const SHOWN_NAME: &str = "Shadow";
const PAIRING_PORT: u16 = 49152;

pub struct Device {
    pub adapter: AdapterHandle,
    pub handshake: RsdHandshake,
}

fn say(step: &str, e: IdeviceError) -> CoreError {
    CoreError::new(format!("{step}: {e}"))
}

/// True when 10.7.0.1 really leads back to this phone: we listen on a port of
/// our own and see whether we can reach it through the VPN.
pub async fn loopback_works() -> bool {
    let Ok(listener) = tokio::net::TcpListener::bind((Ipv4Addr::UNSPECIFIED, 0)).await else {
        return false;
    };
    let Ok(addr) = listener.local_addr() else { return false };
    let dial = TcpStream::connect((loopback::DEVICE_IP, addr.port()));
    tokio::time::timeout(Duration::from_secs(7), async {
        let (a, b) = tokio::join!(listener.accept(), dial);
        a.is_ok() && b.is_ok()
    })
    .await
    .unwrap_or(false)
}

pub async fn connect(pairing: &mut RpPairingFile) -> Result<Device, CoreError> {
    if !loopback_works().await {
        return Err(CoreError::new(
            "Your tunnel isn't on. Open WireGuard, switch it on, then try again.",
        ));
    }
    tokio::time::timeout(Duration::from_secs(25), open(pairing))
        .await
        .map_err(|_| CoreError::new("Your iPhone didn't answer. Make sure you're on Wi-Fi, then try again."))?
}

async fn open(pairing: &mut RpPairingFile) -> Result<Device, CoreError> {
    let ip: IpAddr = loopback::DEVICE_IP.parse().expect("constant address");
    let stream = TcpStream::connect((ip, PAIRING_PORT)).await.map_err(|e| {
        CoreError::new(format!(
            "Couldn't reach your iPhone's pairing service ({e}). Join Wi-Fi and check that Developer Mode is on."
        ))
    })?;

    let mut client = RemotePairingClient::new(RpPairingSocket::new(stream), HOST_NAME);
    client.attempt_pair_verify().await.map_err(|e| say("Pairing check failed", e))?;
    client.validate_pairing(pairing).await.map_err(|e| {
        CoreError::new(format!("Your iPhone no longer accepts this pairing ({e}). Pair again in Setup."))
    })?;

    let port = client.create_tcp_listener().await.map_err(|e| say("Couldn't start a tunnel", e))?;
    let stream = TcpStream::connect((ip, port))
        .await
        .map_err(|e| CoreError::new(format!("Couldn't open the tunnel: {e}")))?;
    let tunnel = connect_tls_psk_tunnel_native(stream, client.encryption_key())
        .await
        .map_err(|e| say("Couldn't secure the tunnel", e))?;

    let bad = |_| CoreError::new("Your iPhone sent a tunnel address Shadow couldn't read.");
    let ours: IpAddr = tunnel.info.client_address.parse().map_err(bad)?;
    let theirs: IpAddr = tunnel.info.server_address.parse().map_err(bad)?;
    let (rsd_port, mtu) = (tunnel.info.server_rsd_port, tunnel.info.mtu as usize);

    let mut adapter = Adapter::new(Box::new(tunnel.into_inner()), ours, theirs);
    adapter.set_mss(mtu.min(8192).saturating_sub(60));
    let mut adapter = adapter.to_async_handle();
    let rsd = adapter
        .connect(rsd_port)
        .await
        .map_err(|e| CoreError::new(format!("Couldn't list device services: {e}")))?;
    let handshake = RsdHandshake::new(rsd).await.map_err(|e| say("Couldn't list device services", e))?;
    Ok(Device { adapter, handshake })
}

impl Device {
    pub fn udid(&self) -> Result<String, CoreError> {
        self.handshake
            .properties
            .get("UniqueDeviceID")
            .and_then(|v| v.as_string())
            .map(str::to_string)
            .ok_or_else(|| CoreError::new("Couldn't read this iPhone's device ID."))
    }
}
