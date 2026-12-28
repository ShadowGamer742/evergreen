//! Reading signed apps and provisioning profiles.

use std::path::Path;
use std::time::UNIX_EPOCH;

use plist::{Dictionary, Value};
use sha2::{Digest, Sha256};

/// The plist inside a signed .mobileprovision.
pub fn profile_plist(data: &[u8]) -> Option<Dictionary> {
    let find = |needle: &[u8]| data.windows(needle.len()).position(|w| w == needle);
    let start = find(b"<?xml")?;
    let end = find(b"</plist>")? + b"</plist>".len();
    if end <= start {
        return None;
    }
    plist::from_bytes::<Value>(&data[start..end]).ok()?.into_dictionary()
}

pub fn profile_expiry(profile: &Dictionary) -> Option<i64> {
    let date = profile.get("ExpirationDate")?.as_date()?;
    let time: std::time::SystemTime = date.into();
    Some(time.duration_since(UNIX_EPOCH).ok()?.as_secs() as i64)
}

pub fn cert_hash(der: &[u8]) -> String {
    hex::encode(Sha256::digest(der))
}

/// Which signing certificates a profile allows.
pub fn profile_certs(profile: &Dictionary) -> Vec<String> {
    profile
        .get("DeveloperCertificates")
        .and_then(|v| v.as_array())
        .map(|a| a.iter().filter_map(|c| c.as_data()).map(cert_hash).collect())
        .unwrap_or_default()
}

pub fn info(app: &Path) -> Option<Dictionary> {
    Value::from_file(app.join("Info.plist")).ok()?.into_dictionary()
}

pub fn text(info: &Dictionary, keys: &[&str]) -> String {
    keys.iter()
        .find_map(|k| info.get(k).and_then(|v| v.as_string()).filter(|s| !s.is_empty()))
        .unwrap_or_default()
        .to_string()
}

pub fn extension_ids(app: &Path) -> Vec<String> {
    let Ok(dir) = std::fs::read_dir(app.join("PlugIns")) else { return vec![] };
    dir.flatten()
        .filter(|e| e.path().extension().is_some_and(|x| x == "appex"))
        .filter_map(|e| info(&e.path()))
        .map(|i| text(&i, &["CFBundleIdentifier"]))
        .filter(|s| !s.is_empty())
        .collect()
}

/// The app's largest loose icon file, if it ships one.
pub fn icon(app: &Path, info: &Dictionary) -> Option<Vec<u8>> {
    let names: Vec<&str> = info
        .get("CFBundleIcons")?
        .as_dictionary()?
        .get("CFBundlePrimaryIcon")?
        .as_dictionary()?
        .get("CFBundleIconFiles")?
        .as_array()?
        .iter()
        .filter_map(|v| v.as_string())
        .collect();
    std::fs::read_dir(app)
        .ok()?
        .flatten()
        .filter(|e| {
            let n = e.file_name().to_string_lossy().to_string();
            n.ends_with(".png") && names.iter().any(|x| n.starts_with(x.trim_end_matches(".png")))
        })
        .max_by_key(|e| e.metadata().map(|m| m.len()).unwrap_or(0))
        .and_then(|e| std::fs::read(e.path()).ok())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_a_profile() {
        let blob = [b"\x30\x82junk".as_slice(), br#"<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>ExpirationDate</key><date>2027-01-01T00:00:00Z</date>
<key>DeveloperCertificates</key><array><data>aGk=</data></array></dict></plist>"#, b"\x00\xffsig"].concat();
        let p = profile_plist(&blob).unwrap();
        assert_eq!(profile_expiry(&p), Some(1798761600));
        assert_eq!(profile_certs(&p), vec![cert_hash(b"hi")]);
        assert!(profile_plist(b"nope").is_none());
    }
}
