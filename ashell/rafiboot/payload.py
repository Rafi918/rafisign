"""The one payload RafiBoot installs: RafiSign itself.

Release v1.0.0 of Rafi918/rafisign, asset name exactly as the release
carries it (the loaders have always expected this name). The SHA-256
is the phase-8 verified build; step 1 checks every download against
it before anything signs.
"""

# The pin is a triple — (version, URL, SHA-256) — mirroring
# siboot.catalog's RAFISIGN_* pin; a repin moves all three together.
# IPA_VERSION is the pinned build's own CFBundleShortVersionString
# (until the 2.5.0 repin: the 1.0.0 build below).
IPA_VERSION = "2.6.2"
IPA_URL = "https://github.com/Rafi918/rafisign/releases/download/v2.6.2/RafiSign-2.6.2.ipa"
IPA_SHA256 = "f4eaa04221b68ce8da65bf370c248031c7c210dea5cb3bdfb2e41e306d40418f"
IPA_NAME = "RafiSign.ipa"
# The kept copy's name in the downloads folder (catalog.downloads_dir()).
KEPT_NAME = "RafiSign.ipa"

# The payload's own bundle identifier (the host app inside the IPA, as
# the fork ships it). The installed identifier is this with the team
# after it; step 7 verifies the installed one (install.Prepared's
# bundle_id) in the device's installed-apps lookup.
BUNDLE_ID = "me.dev-rafi.rafisign"

# The anisette identity the sign-in presents — the same one RafiSign
# pre-applies inside itself (phase 8), so Apple sees one consistent
# client for the account: the "SideStore (New)" server, on-device
# anisette off, auto-rotation off, and this client info (X-Mme-Client-
# Info is akd, never Xcode — Apple answers Xcode with 503). The boot's
# own sign-in is pointed at the server (apple.anisette.choose) when
# rafiboot starts; step 7 re-asserts these values in the handed-over
# preferences, so they hold whichever of the handover or RafiSign's
# first-launch seeding writes last.
ANISETTE_SERVER = "https://new.ani.sidestore.io"
ANISETTE_CLIENT_INFO = "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
ANISETTE_USER_AGENT = "AuthKit/1 (Macintosh; OS X 10.12.6) (com.apple.akd/1.0)"
ON_DEVICE_ANISETTE = False
ANISETTE_ROTATION = False
