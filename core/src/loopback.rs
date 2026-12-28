//! A tiny WireGuard "server" that lives inside the app.
//!
//! iOS only lets a device talk to its own pairing service when the connection
//! looks like it came from somewhere else. The regular WireGuard app sends
//! packets for 10.7.0.1 here; we swap source and destination and send them
//! straight back, so the phone ends up talking to itself. Nothing leaves it.

use std::net::SocketAddr;
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};
use std::time::{Duration, Instant};

use base64::{Engine, prelude::BASE64_STANDARD as B64};
use boringtun::noise::{Tunn, TunnResult};
use boringtun::x25519::{PublicKey, StaticSecret};
use tokio::net::UdpSocket;

pub const DEVICE_IP: &str = "10.7.0.1";
pub const PORT: u16 = 51877;

#[derive(Clone)]
pub struct Keys {
    pub server: [u8; 32],
    pub client: [u8; 32],
}

impl Keys {
    pub fn generate() -> Self {
        Self { server: rand::random(), client: rand::random() }
    }

    pub fn encode(&self) -> String {
        format!("{}:{}", B64.encode(self.server), B64.encode(self.client))
    }

    pub fn decode(s: &str) -> Option<Self> {
        let (a, b) = s.split_once(':')?;
        Some(Self {
            server: B64.decode(a).ok()?.try_into().ok()?,
            client: B64.decode(b).ok()?.try_into().ok()?,
        })
    }

    /// The file the WireGuard app imports.
    pub fn config(&self) -> String {
        let server_public = PublicKey::from(&StaticSecret::from(self.server));
        format!(
            "[Interface]\nPrivateKey = {}\nAddress = 10.7.0.10/24\n\n[Peer]\nPublicKey = {}\nAllowedIPs = {DEVICE_IP}/32\nEndpoint = 127.0.0.1:{PORT}\n",
            B64.encode(self.client),
            B64.encode(server_public.as_bytes()),
        )
    }
}

/// Swaps source and destination. Checksums are sums over both addresses, so
/// they stay valid. Returns false for anything that isn't for our address.
fn reflect(packet: &mut [u8]) -> bool {
    if packet.len() < 20 || packet[0] >> 4 != 4 || packet[16..20] != [10, 7, 0, 1] {
        return false;
    }
    let (src, dst) = packet[12..20].split_at_mut(4);
    src.swap_with_slice(dst);
    true
}

pub async fn bind() -> std::io::Result<UdpSocket> {
    UdpSocket::bind(("127.0.0.1", PORT)).await
}

/// Answers WireGuard until the socket dies (iOS takes sockets from suspended
/// apps), then returns so the caller can bind again.
pub async fn serve(socket: UdpSocket, keys: Keys, stop: Arc<AtomicBool>) {
    let client_public = PublicKey::from(&StaticSecret::from(keys.client));
    let mut tunn = Tunn::new(StaticSecret::from(keys.server), client_public, None, None, 1, None);
    let mut inbox = vec![0u8; 65536];
    let mut out = vec![0u8; 65536 + 256];
    let mut back = vec![0u8; 65536 + 256];
    let mut peer: Option<SocketAddr> = None;
    let mut last_hello: Option<Instant> = None;

    while !stop.load(Ordering::Relaxed) {
        let received =
            tokio::time::timeout(Duration::from_millis(250), socket.recv_from(&mut inbox)).await;
        let (len, from) = match received {
            Ok(Ok(r)) => r,
            Ok(Err(_)) => return,
            Err(_) => {
                if let (Some(peer), TunnResult::WriteToNetwork(data)) =
                    (peer, tunn.update_timers(&mut out))
                {
                    let _ = socket.send_to(data, peer).await;
                }
                continue;
            }
        };
        peer = Some(from);

        let mut result = tunn.decapsulate(Some(from.ip()), &inbox[..len], &mut out);
        loop {
            match result {
                TunnResult::WriteToNetwork(data) => {
                    let _ = socket.send_to(data, from).await;
                    // Flush whatever was waiting for the handshake.
                    result = tunn.decapsulate(None, &[], &mut out);
                }
                TunnResult::WriteToTunnelV4(packet, _) => {
                    if reflect(packet)
                        && let TunnResult::WriteToNetwork(data) = tunn.encapsulate(packet, &mut back)
                    {
                        let _ = socket.send_to(data, from).await;
                    }
                    break;
                }
                TunnResult::Err(_) => {
                    // WireGuard still uses keys from before this app restarted.
                    // Say hello so it doesn't wait 15 s to notice.
                    if last_hello.is_none_or(|t| t.elapsed() > Duration::from_secs(2)) {
                        last_hello = Some(Instant::now());
                        if let TunnResult::WriteToNetwork(data) =
                            tunn.format_handshake_initiation(&mut back, true)
                        {
                            let _ = socket.send_to(data, from).await;
                        }
                    }
                    break;
                }
                _ => break,
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    async fn echo(app: &UdpSocket, tunn: &mut Tunn, addr: SocketAddr) -> Option<Vec<u8>> {
        let mut packet = vec![0u8; 60];
        packet[0] = 0x45;
        packet[3] = 60;
        packet[12..16].copy_from_slice(&[10, 7, 0, 10]);
        packet[16..20].copy_from_slice(&[10, 7, 0, 1]);
        packet[40..].copy_from_slice(b"hello from the phone");
        let (mut out, mut inbox) = (vec![0u8; 2048], vec![0u8; 2048]);
        if let TunnResult::WriteToNetwork(d) = tunn.encapsulate(&packet, &mut out) {
            app.send_to(d, addr).await.unwrap();
        }
        tokio::time::timeout(Duration::from_secs(1), async {
            loop {
                let (n, _) = app.recv_from(&mut inbox).await.unwrap();
                let mut r = tunn.decapsulate(None, &inbox[..n], &mut out);
                loop {
                    match r {
                        TunnResult::WriteToNetwork(d) => {
                            app.send_to(d, addr).await.unwrap();
                            r = tunn.decapsulate(None, &[], &mut out);
                        }
                        TunnResult::WriteToTunnelV4(p, _) => return p.to_vec(),
                        _ => break,
                    }
                }
            }
        })
        .await
        .ok()
    }

    #[tokio::test]
    async fn packets_come_back_even_after_a_restart() {
        let keys = Keys::decode(&Keys::generate().encode()).unwrap();
        let server = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let addr = server.local_addr().unwrap();
        let stop = Arc::new(AtomicBool::new(false));
        let first = tokio::spawn(serve(server, keys.clone(), stop.clone()));

        // Stand in for the WireGuard app.
        let app = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let mut tunn = Tunn::new(
            StaticSecret::from(keys.client),
            PublicKey::from(&StaticSecret::from(keys.server)),
            None, None, 2, None,
        );
        let back = echo(&app, &mut tunn, addr).await.expect("no echo");
        assert_eq!(&back[12..16], &[10, 7, 0, 1]);
        assert_eq!(&back[16..20], &[10, 7, 0, 10]);
        assert_eq!(&back[40..60], b"hello from the phone");

        // iOS relaunches Evergreen; WireGuard still holds the old session.
        stop.store(true, Ordering::Relaxed);
        first.await.unwrap();
        let server = UdpSocket::bind(addr).await.unwrap();
        tokio::spawn(serve(server, keys, Arc::new(AtomicBool::new(false))));
        let started = Instant::now();
        while echo(&app, &mut tunn, addr).await.is_none() {
            assert!(started.elapsed() < Duration::from_secs(6), "never recovered");
        }
    }

    #[test]
    fn ignores_other_addresses() {
        let mut p = vec![0u8; 20];
        p[0] = 0x45;
        p[16..20].copy_from_slice(&[8, 8, 8, 8]);
        assert!(!reflect(&mut p));
    }
}
