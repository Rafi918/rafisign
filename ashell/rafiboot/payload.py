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
IPA_VERSION = "2.6.11"
IPA_URL = "https://github.com/Rafi918/rafisign/releases/download/v2.6.11/RafiSign-2.6.11.ipa"
IPA_SHA256 = "4ee5f27e1a6fa1afc817c928df5461d3a418e7eec1d31dbce9360a263d7f2aac"
IPA_NAME = "RafiSign.ipa"
# The kept copy's name in the downloads folder (catalog.downloads_dir()).
KEPT_NAME = "RafiSign.ipa"

# The payload's own bundle identifier (the host app inside the IPA, as
# the fork ships it). The installed identifier is this with the team
# after it; step 7 verifies the installed one (install.Prepared's
# bundle_id) in the device's installed-apps lookup.
BUNDLE_ID = "me.dev-rafi.rafisign"

# The anisette identity the sign-in presents — the same one RafiSign
# pre-applies inside itself, so Apple sees one consistent client for
# the account: the "SideStore (New)" server, on-device anisette off,
# auto-rotation off, and this client info (X-Mme-Client-Info is akd,
# never Xcode — Apple answers Xcode with 503). The client info is the
# current Mac the engine itself reports (apple.anisette's
# CURRENT_MAC_*, handoff's SIDESTORE_* — the same strings, spelled
# "Mac OS X", never "macOS", which Apple answers with 503). Until
# 2.6.4 this pinned a MacBookPro13,3 on 10.12.6 (the 2026-11-20 fix
# for that month's 503s); Apple now answers a Mac older than 10.13
# with -23782/-22406 for some accounts and refuses the text-message
# code for others, so the guest's sign-in hung while the engine's —
# on the current Mac — worked. Step 7 re-asserts these values in the
# handed-over preferences (rafiboot.handover), so they hold whichever
# of the handover or RafiSign's first-launch seeding writes last. A
# guest whose adi.pb was provisioned under the old identity still
# needs it reset once inside RafiSign, or Apple answers -22410.
ANISETTE_SERVER = "https://new.ani.sidestore.io"
ANISETTE_CLIENT_INFO = "<MacBookPro18,3> <Mac OS X;26.6;25F84> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
ANISETTE_USER_AGENT = "AuthKit/1 (Macintosh; OS X 26.6) (com.apple.akd/1.0)"
ON_DEVICE_ANISETTE = False
ANISETTE_ROTATION = False
