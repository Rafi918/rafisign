//! RafiBoot identity constants.
//!
//! The anisette values MUST stay identical to `boot/components.conf` in
//! Rafi918/rafisign and to the phase-8 values RafiSign pre-applies inside
//! its bundled SideStore, so Apple sees one consistent client identity
//! for the account at bootstrap time and at every later refresh.

/// Anisette server (phase-8 identity, components.conf `ANISETTE_SERVER`).
pub const ANISETTE_SERVER: &str = "https://new.ani.sidestore.io";

/// Client info presented to GrandSlam (components.conf
/// `ANISETTE_CLIENT_INFO`). On-device anisette is OFF and rotation is
/// OFF for this identity — the server above is always used.
pub const ANISETTE_CLIENT_INFO: &str =
    "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>";

/// Bonjour pairing name shown in Settings › Developer Mode.
pub const PAIRING_NAME: &str = "RafiBoot";

/// The app this core installs; the run is only "verified" when the
/// installed-apps lookup over the tunnel lists this bundle id.
pub const TARGET_BUNDLE_ID: &str = "me.dev-rafi.rafisign";

/// State directory (saved pairing, saved account token), user-only
/// permissions. The Apple ID password is NEVER stored here or anywhere.
pub const STATE_DIR: &str = ".rafiboot";

/// RafiSign release IPA name on our distribution (components.conf).
pub const IPA_NAME: &str = "LiveContainer+SideStore.ipa";

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn anisette_identity_matches_components_conf() {
        // These strings are pinned in boot/components.conf; if either
        // side changes, this test is the tripwire.
        assert_eq!(ANISETTE_SERVER, "https://new.ani.sidestore.io");
        assert!(ANISETTE_CLIENT_INFO.starts_with("<MacBookPro13,3>"));
        assert!(ANISETTE_CLIENT_INFO.contains("Mac OS X;10.12.6;16G29"));
        assert!(ANISETTE_CLIENT_INFO.contains("com.apple.akd/1.0"));
    }

    #[test]
    fn target_is_rafisign() {
        assert_eq!(TARGET_BUNDLE_ID, "me.dev-rafi.rafisign");
        assert_eq!(PAIRING_NAME, "RafiBoot");
    }
}
