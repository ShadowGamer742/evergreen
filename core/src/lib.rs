//! Shadow's engine. Every exported call blocks, so Swift runs them off the
//! main thread.

mod bundle;
mod device;
mod loopback;

use std::path::{Path, PathBuf};
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicBool, Ordering},
};
use std::time::Duration;

use idevice::{
    RsdService,
    misagent::MisagentClient,
    remote_pairing::{PairableHost, PairableHostInfo, RpPairingFile, RpPairingSocket},
};
use isideload::{
    anisette::remote_v3::RemoteV3AnisetteProvider,
    auth::apple_account::{
        AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse,
    },
    dev::{
        app_ids::AppIdsApi, developer_session::DeveloperSession, devices::DevicesApi,
        teams::DeveloperTeam,
    },
    sideload::{
        SideloaderBuilder, TeamSelection,
        builder::{ExtensionsBehavior, ExtensionsBehaviorSelection, MaxCertsBehavior},
        cert_identity::CertificateIdentity, install::install_app_rsd, sideloader::Sideloader,
    },
    util::{
        callbacks::{ExtensionsBehaviorCallbackBox, MaxCertsCallbackBox},
        storage::SideloadingStorage,
    },
};
use rootcause::Report;
use sha2::{Digest, Sha256};
use x509_cert::der::Encode;

uniffi::setup_scaffolding!();

/// The old name, kept so your existing certificate is found again.
const MACHINE: &str = "Evergreen";
const KEY_TUNNEL: &str = "tunnel_keys";
const KEY_PAIRING: &str = "pairing_file";

#[derive(Debug, thiserror::Error, uniffi::Error)]
#[uniffi(flat_error)]
pub enum CoreError {
    #[error("{0}")]
    Message(String),
}

impl CoreError {
    pub(crate) fn new(s: impl Into<String>) -> Self {
        Self::Message(s.into())
    }
}

impl From<Report> for CoreError {
    fn from(r: Report) -> Self {
        Self::Message(explain(&r.to_string()))
    }
}

const NO_APP_IDS: &str = "Not enough available app IDs";

/// `dates`: when each app ID expires, like 2026-12-31T09:00:00Z.
fn out_of_ids(mut dates: Vec<String>) -> String {
    dates.sort();
    let next = dates.first().and_then(|d| d.get(..10)).map_or(
        "Try again in a few days.".to_string(),
        |day| format!("The next one frees up on {day}."),
    );
    format!("You've used all 10 app IDs Apple gives free accounts each week. {next} Apps you've installed before can still be updated.")
}

/// Puts Apple's more common errors into words.
fn explain(raw: &str) -> String {
    let known = [
        ("-29004", "Apple turned down this sign-in before checking your password (error -29004). Tap Reset sign-in data in Settings and try once more. If it comes back, wait a day."),
        ("-20970", "Apple turned the sign-in down (error -20970). Check the email for typos."),
        ("-20101", "Wrong Apple ID or password."),
        ("-22406", "Wrong Apple ID or password, or Apple is limiting sign-ins. Wait a while before trying again."),
        (NO_APP_IDS, "You've used up the 10 app IDs Apple gives free accounts each week. Try again in a few days."),
    ];
    match known.iter().find(|(code, _)| raw.contains(code)) {
        Some((_, text)) => text.to_string(),
        None => raw.trim().to_string(),
    }
}

/// Backed by the iOS Keychain.
#[uniffi::export(with_foreign)]
pub trait SecureStore: Send + Sync {
    fn read(&self, key: String) -> Option<String>;
    fn write(&self, key: String, value: String) -> bool;
    fn remove(&self, key: String) -> bool;
}

#[derive(uniffi::Record)]
pub struct Phone {
    pub id: u32,
    pub number: String,
}

#[derive(uniffi::Enum)]
pub enum CodeAnswer {
    Code { code: String },
    TextMe { phone_id: u32 },
    AskDevices,
    Cancel,
}

#[derive(uniffi::Record)]
pub struct TxtRecord {
    pub key: String,
    pub value: String,
}

/// How the engine talks back to the screen.
#[uniffi::export(with_foreign)]
pub trait Host: Send + Sync {
    fn status(&self, text: String);
    fn progress(&self, fraction: f64);
    /// Blocks until the person answers.
    fn ask_code(&self, problem: Option<String>, phones: Vec<Phone>) -> CodeAnswer;
    /// Announce this on Bonjour as `_remotepairing-pairable-host._tcp`.
    fn announce(&self, identifier: String, port: u16, txt: Vec<TxtRecord>);
    fn show_pairing_code(&self, code: String);
}

#[derive(uniffi::Record, Clone)]
pub struct InstalledApp {
    pub name: String,
    pub version: String,
    pub bundle_id: String,
    pub extension_ids: Vec<String>,
    /// Certificates this app may be signed with (SHA-256).
    pub cert_hashes: Vec<String>,
    /// Unix seconds.
    pub expires: i64,
    pub icon: Option<Vec<u8>>,
}

/// Your signing certificate and key, locked with a one-time password.
#[derive(uniffi::Record)]
pub struct CertificateFile {
    pub p12: Vec<u8>,
    pub password: String,
}

#[derive(uniffi::Record)]
pub struct RefreshItem {
    pub bundle_id: String,
    pub extension_ids: Vec<String>,
    pub cert_hashes: Vec<String>,
}

#[derive(uniffi::Record)]
pub struct RefreshOutcome {
    pub bundle_id: String,
    pub expires: Option<i64>,
    pub cert_hashes: Vec<String>,
    pub error: Option<String>,
    /// A new profile isn't enough: install it again from its IPA.
    pub needs_reinstall: bool,
}

#[derive(Clone)]
struct Store(Arc<dyn SecureStore>);

impl SideloadingStorage for Store {
    fn store(&self, key: &str, value: &str) -> Result<(), Report> {
        if self.0.write(key.into(), value.into()) {
            Ok(())
        } else {
            Err(rootcause::report!("Couldn't save to the Keychain").into())
        }
    }
    fn retrieve(&self, key: &str) -> Result<Option<String>, Report> {
        Ok(self.0.read(key.into()))
    }
    fn delete(&self, key: &str) -> Result<bool, Report> {
        Ok(self.0.remove(key.into()))
    }
}

type Loader = Sideloader<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox>;

struct Session {
    loader: Loader,
    email: String,
    replace_cert: bool,
}

#[derive(uniffi::Object)]
pub struct Engine {
    runtime: tokio::runtime::Runtime,
    store: Store,
    session: tokio::sync::Mutex<Option<Session>>,
    loopback_stop: Mutex<Option<Arc<AtomicBool>>>,
    cancel_pairing: tokio::sync::Notify,
}

impl Engine {
    /// Runs on a thread with a roomy stack; Swift's worker threads only have 512 KB.
    fn run<T: Send, F: Future<Output = T>>(&self, make: impl FnOnce() -> F + Send) -> T {
        std::thread::scope(|scope| {
            std::thread::Builder::new()
                .stack_size(8 << 20)
                .spawn_scoped(scope, || self.runtime.block_on(make()))
                .expect("couldn't start a thread")
                .join()
                .unwrap_or_else(|p| std::panic::resume_unwind(p))
        })
    }

    fn keys(&self) -> Result<loopback::Keys, CoreError> {
        if let Some(k) = self.store.0.read(KEY_TUNNEL.into()).and_then(|s| loopback::Keys::decode(&s)) {
            return Ok(k);
        }
        let keys = loopback::Keys::generate();
        if !self.store.0.write(KEY_TUNNEL.into(), keys.encode()) {
            return Err(CoreError::new("Couldn't save the tunnel keys to the Keychain."));
        }
        Ok(keys)
    }

    fn pairing(&self) -> Result<RpPairingFile, CoreError> {
        self.store
            .retrieve_data(KEY_PAIRING)
            .ok()
            .flatten()
            .and_then(|b| RpPairingFile::from_bytes(&b).ok())
            .ok_or_else(|| CoreError::new("Pair your iPhone first, in Setup."))
    }
}

#[uniffi::export]
impl Engine {
    #[uniffi::constructor]
    pub fn new(store: Arc<dyn SecureStore>) -> Arc<Self> {
        #[allow(deprecated)]
        let _ = rustls::crypto::ring::default_provider().install_default();
        let _ = isideload::init();
        Arc::new(Self {
            runtime: tokio::runtime::Builder::new_multi_thread()
                .worker_threads(2)
                .thread_stack_size(4 << 20)
                .enable_all()
                .build()
                .expect("couldn't start the async runtime"),
            store: Store(store),
            session: Default::default(),
            loopback_stop: Default::default(),
            cancel_pairing: Default::default(),
        })
    }

    /// Contents of Shadow.conf for the WireGuard app.
    pub fn wireguard_config(&self) -> Result<String, CoreError> {
        Ok(self.keys()?.config())
    }

    /// Starts answering WireGuard. Safe to call again.
    pub fn start_loopback(&self) -> Result<(), CoreError> {
        let mut slot = self.loopback_stop.lock().unwrap_or_else(|p| p.into_inner());
        if slot.is_some() {
            return Ok(());
        }
        let keys = self.keys()?;
        let stop = Arc::new(AtomicBool::new(false));
        *slot = Some(stop.clone());
        self.runtime.spawn(async move {
            while !stop.load(Ordering::Relaxed) {
                if let Ok(socket) = loopback::bind().await {
                    loopback::serve(socket, keys.clone(), stop.clone()).await;
                }
                tokio::time::sleep(Duration::from_millis(300)).await;
            }
        });
        Ok(())
    }

    /// Drops the socket and makes a new one, after iOS suspended the app.
    pub fn restart_loopback(&self) -> Result<(), CoreError> {
        if let Some(stop) = self.loopback_stop.lock().unwrap_or_else(|p| p.into_inner()).take() {
            stop.store(true, Ordering::Relaxed);
        }
        self.start_loopback()
    }

    pub fn loopback_works(&self) -> bool {
        self.run(|| device::loopback_works())
    }

    pub fn is_paired(&self) -> bool {
        self.pairing().is_ok()
    }

    /// Waits for Settings > Privacy & Security > Developer Mode > Pair with Shadow.
    pub fn pair(&self, host: Arc<dyn Host>) -> Result<(), CoreError> {
        let work = || async {
            let listener = tokio::net::TcpListener::bind(("::", 0))
                .await
                .map_err(|e| CoreError::new(format!("Couldn't wait for pairing: {e}")))?;
            let port = listener.local_addr().map(|a| a.port()).unwrap_or(0);
            let mut file = RpPairingFile::generate(device::HOST_NAME);
            let info = PairableHostInfo::generate(device::SHOWN_NAME, "Mac17,7");
            let txt = info
                .mdns_txt_records(&file.identifier)
                .into_iter()
                .map(|(key, value)| TxtRecord { key, value })
                .collect();
            host.announce(file.identifier.clone(), port, txt);
            host.status("Waiting for Settings…".into());

            let mut last = String::new();
            for _ in 0..5 {
                let (stream, _) = listener
                    .accept()
                    .await
                    .map_err(|e| CoreError::new(format!("Pairing stopped: {e}")))?;
                let mut responder =
                    PairableHost::new(RpPairingSocket::new_device(stream), info.clone());
                let screen = host.clone();
                match responder
                    .accept(&mut file, move |pin| {
                        let screen = screen.clone();
                        async move { screen.show_pairing_code(pin.to_string()) }
                    })
                    .await
                {
                    Ok(_) => {
                        return self
                            .store
                            .store_data(KEY_PAIRING, &file.to_bytes())
                            .map_err(CoreError::from);
                    }
                    Err(e) => {
                        last = e.to_string();
                        host.status("That didn't work. Tap Pair in Settings again.".into());
                    }
                }
            }
            Err(CoreError::new(format!("Pairing failed: {last}")))
        };
        self.run(|| async {
            tokio::select! {
                r = work() => r,
                _ = self.cancel_pairing.notified() => Err(CoreError::new("Pairing cancelled.")),
                _ = tokio::time::sleep(Duration::from_secs(600)) => Err(CoreError::new("Pairing timed out.")),
            }
        })
    }

    pub fn stop_pairing(&self) {
        self.cancel_pairing.notify_waiters();
    }

    /// `replace_cert`: revoke an older certificate when Apple's limit is reached.
    /// Apps signed with the old one stop opening until they're installed again.
    pub fn sign_in(
        &self,
        email: String,
        password: String,
        anisette_url: String,
        replace_cert: bool,
        host: Arc<dyn Host>,
    ) -> Result<(), CoreError> {
        let email = email.trim().to_lowercase();
        self.run(|| async {
            let mut slot = self.session.lock().await;
            if slot.as_ref().is_some_and(|s| s.email == email && s.replace_cert == replace_cert) {
                return Ok(());
            }
            host.status("Signing in to Apple…".into());
            let anisette = RemoteV3AnisetteProvider::new(
                &anisette_url,
                Box::new(self.store.clone()),
                "0".into(),
            )?;
            let screen = host.clone();
            let ask = move |p: TwoFactorCallbackParams| {
                let screen = screen.clone();
                async move {
                    let phones = p
                        .numbers
                        .iter()
                        .map(|n| Phone { id: n.id, number: n.number_with_dial_code.clone() })
                        .collect();
                    let answer =
                        tokio::task::spawn_blocking(move || screen.ask_code(p.last_error, phones))
                            .await
                            .unwrap_or(CodeAnswer::Cancel);
                    Ok::<_, Report>(match answer {
                        CodeAnswer::Code { code } => TwoFactorCallbackResponse::SubmitCode(code),
                        CodeAnswer::TextMe { phone_id } => TwoFactorCallbackResponse::SendSms(phone_id),
                        CodeAnswer::AskDevices => TwoFactorCallbackResponse::SendToDevices,
                        CodeAnswer::Cancel => TwoFactorCallbackResponse::Abort,
                    })
                }
            };
            let mut account = AppleAccount::builder(&email)
                .anisette_provider(anisette)
                .login(&password, ask)
                .await?;
            let dev = DeveloperSession::from_account(&mut account).await?;
            let loader = SideloaderBuilder::<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox>::new(
                dev,
                email.clone(),
            )
            .team_selection(TeamSelection::First)
            .max_certs_behavior(if replace_cert {
                MaxCertsBehavior::Revoke
            } else {
                MaxCertsBehavior::Error
            })
            // Add-ons share the main app's ID: free accounts only get 10 a week.
            .extensions_behavior(ExtensionsBehaviorSelection::Fixed(ExtensionsBehavior::ReuseMain))
            .storage(Box::new(self.store.clone()))
            .machine_name(MACHINE.into())
            .build();
            *slot = Some(Session { loader, email, replace_cert });
            Ok(())
        })
    }

    pub fn sign_out(&self) {
        self.run(|| async { *self.session.lock().await = None });
    }

    /// Forgets the device identity used for sign-in. Apple asks for a code next time.
    pub fn reset_sign_in(&self) {
        self.sign_out();
        self.store.0.remove(isideload::anisette::remote_v3::ANISETTE_STATE_KEY.into());
    }

    /// Signs and installs an IPA.
    pub fn install(&self, ipa_path: String, host: Arc<dyn Host>) -> Result<InstalledApp, CoreError> {
        self.run(|| async {
            let mut slot = self.session.lock().await;
            let session = slot.as_mut().ok_or_else(|| CoreError::new("Sign in first."))?;
            let mut pairing = self.pairing()?;

            host.status("Connecting to your iPhone…".into());
            let phone = device::connect(&mut pairing).await?;
            let udid = phone.udid()?;
            // Signing can take minutes; a fresh tunnel is opened for the upload.
            drop(phone);

            host.status("Checking your Apple account…".into());
            let team = session.loader.get_team().await?;
            session
                .loader
                .get_dev_session()
                .ensure_device_registered(&team, "iPhone", &udid, None)
                .await?;

            host.status("Signing…".into());
            let screen = host.clone();
            let progress = move |f: f32| {
                screen.progress(f as f64 * 0.5);
                std::future::ready(())
            };
            let signed = session
                .loader
                .sign_app(PathBuf::from(&ipa_path), Some(team.clone()), false, Some(progress), None, Some(&udid))
                .await;
            let app = match signed {
                Ok((app, _)) => app,
                Err(e) if e.to_string().contains(NO_APP_IDS) => {
                    let dates = match session.loader.get_dev_session().list_app_ids(&team, None).await {
                        Ok(ids) => ids
                            .app_ids
                            .iter()
                            .filter_map(|a| a.expiration_date.as_ref())
                            .map(|d| d.to_xml_format())
                            .collect(),
                        Err(_) => vec![],
                    };
                    return Err(CoreError::new(out_of_ids(dates)));
                }
                Err(e) => return Err(e.into()),
            };
            let result = self.upload(&app, session, &team, &mut pairing, &host).await;
            let _ = std::fs::remove_dir_all(extraction_root(&app));
            result
        })
    }

    /// Reuses a signing key LiveContainer already has, so Apple's certificate
    /// limit isn't hit. Does nothing if this account already has a key here.
    pub fn import_certificate(&self, email: String, p12: Vec<u8>, password: String) -> Result<bool, CoreError> {
        let key = signing_key_name(&email);
        if matches!(self.store.retrieve_data(&key), Ok(Some(_))) {
            return Ok(false);
        }
        self.store.store_data(&key, &private_key(&p12, &password)?)?;
        Ok(true)
    }

    /// For LiveContainer, which signs the apps inside it itself.
    pub fn export_certificate(&self) -> Result<CertificateFile, CoreError> {
        self.run(|| async {
            let mut slot = self.session.lock().await;
            let session = slot.as_mut().ok_or_else(|| CoreError::new("Sign in first."))?;
            let team = session.loader.get_team().await?;
            let identity = CertificateIdentity::retrieve(
                MACHINE,
                &session.email,
                session.loader.get_dev_session(),
                &team,
                &self.store,
                &MaxCertsBehavior::<MaxCertsCallbackBox>::Error,
            )
            .await?;
            let password = hex::encode(rand::random::<[u8; 16]>());
            let p12 = identity.as_p12(&password).await?;
            Ok(CertificateFile { p12, password })
        })
    }

    /// Gives apps another 7 days by installing new profiles. No IPA needed.
    pub fn refresh(&self, items: Vec<RefreshItem>, host: Arc<dyn Host>) -> Result<Vec<RefreshOutcome>, CoreError> {
        self.run(|| async {
            let mut slot = self.session.lock().await;
            let session = slot.as_mut().ok_or_else(|| CoreError::new("Sign in first."))?;
            let mut pairing = self.pairing()?;
            host.status("Connecting to your iPhone…".into());
            let mut phone = device::connect(&mut pairing).await?;
            let team = session.loader.get_team().await?;
            let dev = session.loader.get_dev_session();
            let ids = dev.list_app_ids(&team, None).await?.app_ids;
            let mut agent = MisagentClient::connect_rsd(&mut phone.adapter, &mut phone.handshake)
                .await
                .map_err(|e| CoreError::new(format!("Couldn't reach the profile service: {e}")))?;

            let total = items.len().max(1) as f64;
            let mut outcomes = vec![];
            for (i, item) in items.into_iter().enumerate() {
                host.status(format!("Refreshing {} of {}…", i + 1, total as usize));
                let mut out = RefreshOutcome {
                    bundle_id: item.bundle_id.clone(),
                    expires: None,
                    cert_hashes: vec![],
                    error: None,
                    needs_reinstall: false,
                };
                // Fetch and check every profile before installing any.
                let mut profiles = vec![];
                for id in std::iter::once(&item.bundle_id).chain(&item.extension_ids) {
                    let Some(app_id) = ids.iter().find(|a| &a.identifier == id) else {
                        out.needs_reinstall = true;
                        out.error = Some("Its app ID expired or belongs to another Apple ID.".into());
                        break;
                    };
                    match dev.download_team_provisioning_profile(&team, app_id, None).await {
                        Ok(p) => profiles.push(p.encoded_profile.as_ref().to_vec()),
                        Err(e) => {
                            out.error = Some(explain(&e.to_string()));
                            break;
                        }
                    }
                }
                if out.error.is_none() {
                    match check_profile(&profiles[0], &item.cert_hashes) {
                        Ok((expires, certs)) => {
                            for data in profiles {
                                if let Err(e) = agent.install(data).await {
                                    out.error = Some(format!("Your iPhone refused the new profile: {e}"));
                                    break;
                                }
                            }
                            if out.error.is_none() {
                                out.expires = Some(expires);
                                out.cert_hashes = certs;
                            }
                        }
                        Err(why) => {
                            out.needs_reinstall = true;
                            out.error = Some(why);
                        }
                    }
                }
                host.progress((i + 1) as f64 / total);
                outcomes.push(out);
            }
            Ok(outcomes)
        })
    }
}

/// Where isideload keeps an account's private key.
fn signing_key_name(email: &str) -> String {
    format!("{}/key", hex::encode(Sha256::digest(email.trim().to_lowercase().as_bytes())))
}

/// The PKCS#8 private key inside a .p12.
fn private_key(p12: &[u8], password: &str) -> Result<Vec<u8>, CoreError> {
    let bad = |e: String| CoreError::new(format!("Couldn't read the saved certificate: {e}"));
    let store = p12_keystore::KeyStore::from_pkcs12(p12, password, Default::default())
        .map_err(|e| bad(format!("{e:?}")))?;
    let (_, chain) = store.private_key_chain().ok_or_else(|| bad("no key inside".into()))?;
    Ok(chain.key().as_der().to_vec())
}

/// New profile must still allow a certificate the app was signed with.
fn check_profile(data: &[u8], signed_with: &[String]) -> Result<(i64, Vec<String>), String> {
    let profile = bundle::profile_plist(data).ok_or("Apple sent a profile Shadow couldn't read.")?;
    let expires = bundle::profile_expiry(&profile).ok_or("Apple sent a profile with no end date.")?;
    let certs = bundle::profile_certs(&profile);
    let kept: Vec<String> = certs.into_iter().filter(|c| signed_with.contains(c)).collect();
    if kept.is_empty() {
        return Err("Its signing certificate was replaced.".into());
    }
    Ok((expires, kept))
}

/// `<temp>/<name>.ipa_extracted/Payload/X.app` -> `<temp>/<name>.ipa_extracted`
fn extraction_root(app: &Path) -> PathBuf {
    app.ancestors()
        .find(|p| p.file_name().is_some_and(|n| n.to_string_lossy().ends_with("_extracted")))
        .unwrap_or(app)
        .to_path_buf()
}

impl Engine {
    async fn upload(
        &self,
        app: &Path,
        session: &mut Session,
        team: &DeveloperTeam,
        pairing: &mut RpPairingFile,
        host: &Arc<dyn Host>,
    ) -> Result<InstalledApp, CoreError> {
        let info = bundle::info(app).ok_or_else(|| CoreError::new("Couldn't read the signed app."))?;
        let profile = std::fs::read(app.join("embedded.mobileprovision"))
            .ok()
            .and_then(|d| bundle::profile_plist(&d))
            .ok_or_else(|| CoreError::new("The signed app has no profile."))?;
        // Remember exactly which certificate signed it, so a refresh can tell if it's gone.
        let identity = CertificateIdentity::retrieve(
            MACHINE,
            &session.email,
            session.loader.get_dev_session(),
            team,
            &self.store,
            &MaxCertsBehavior::<MaxCertsCallbackBox>::Error,
        )
        .await?;
        let der = identity
            .certificate
            .to_der()
            .map_err(|e| CoreError::new(format!("Couldn't read the certificate: {e}")))?;

        host.status("Installing…".into());
        let mut phone = device::connect(pairing).await?;
        let screen = host.clone();
        install_app_rsd(&mut phone.adapter, &mut phone.handshake, app, move |p| {
            screen.progress(0.5 + p.min(100) as f64 / 200.0)
        })
        .await?;

        Ok(InstalledApp {
            name: bundle::text(&info, &["CFBundleDisplayName", "CFBundleName"]),
            version: bundle::text(&info, &["CFBundleShortVersionString", "CFBundleVersion"]),
            bundle_id: bundle::text(&info, &["CFBundleIdentifier"]),
            // They use the main app's profile, so there's nothing extra to refresh.
            extension_ids: vec![],
            cert_hashes: vec![bundle::cert_hash(&der)],
            expires: bundle::profile_expiry(&profile)
                .ok_or_else(|| CoreError::new("The signed app's profile has no end date."))?,
            icon: bundle::icon(app, &info),
        })
    }
}

/// Reads Shadow's own embedded.mobileprovision so it can refresh itself.
#[uniffi::export]
pub fn read_own_profile(path: String, bundle_id: String, name: String, version: String) -> Option<InstalledApp> {
    let profile = bundle::profile_plist(&std::fs::read(path).ok()?)?;
    Some(InstalledApp {
        name,
        version,
        bundle_id,
        extension_ids: vec![],
        cert_hashes: bundle::profile_certs(&profile),
        expires: bundle::profile_expiry(&profile)?,
        icon: None,
    })
}

#[cfg(test)]
mod tests {
    #[test]
    fn reads_a_key_back_out_of_a_p12() {
        // Same writer isideload uses for the certificate it hands over.
        let der = include_bytes!("../testdata/key.der");
        let cert = include_bytes!("../testdata/cert.der");
        let chain = p12_keystore::PrivateKeyChain::new(
            vec![1u8; 8],
            p12_keystore::PrivateKey::from_der(der).unwrap(),
            vec![p12_keystore::Certificate::from_der(cert).unwrap()],
        );
        let mut store = p12_keystore::KeyStore::new();
        store.add_entry("isideload", p12_keystore::KeyStoreEntry::PrivateKeyChain(chain));
        let p12 = store.writer("pw").write().unwrap();
        assert_eq!(super::private_key(&p12, "pw").unwrap(), der);
        assert!(super::private_key(&p12, "wrong").is_err());
    }

    #[test]
    fn explains_known_errors() {
        assert!(super::explain("Auth error -29004: x").contains("Reset sign-in data"));
        assert_eq!(super::explain(" other "), "other");
        let soonest = super::out_of_ids(vec!["2027-01-02T00:00:00Z".into(), "2026-12-31T09:00:00Z".into()]);
        assert!(soonest.contains("on 2026-12-31."));
        assert!(super::out_of_ids(vec![]).contains("few days"));
    }
}
