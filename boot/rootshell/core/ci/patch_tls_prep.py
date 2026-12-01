#!/usr/bin/env python3
"""patch_tls_prep.py — RafiBoot TLS/WebSocket prep patches (prep lane C).

PREP ARTIFACT — not yet wired into ci/build-rafiboot.sh. See
INTEGRATION.md next to this file for hook points, ordering, and the
proof obligations of the first build that carries it.

Why this exists. Port rounds 1–4 (ci/patch_wasm_port.py) removed
every C crypto provider from the wasm32-wasip1 graphs: rustls 0.23
compiles PROVIDER-LESS, and anything that calls
rustls::ClientConfig::builder() — reqwest's client construction,
tokio-tungstenite's connect_async, hyper-rustls — panics at first
use with "no process-level CryptoProvider available". Two pieces of
source work close that hole, plus the manifest changes they need:

  1. CryptoProvider (FALLBACK path — see the priority note below).
     rustls-rustcrypto (pure Rust: RustCrypto + dalek + rsa) is
     installed as the process-default provider at program start,
     and idevice's OWN backend selection is pointed at it: the
     vendored idevice already ships the whole mechanism — a
     `wasm-crypto = ["rustls", "dep:rustls-rustcrypto"]` feature
     and, inside IdeviceSocket::start_session, a lazy
     install_default(rustls_rustcrypto::provider()) on wasm32 when
     neither ring nor aws-lc is selected (with a compile_error! if
     NO backend is selected on wasm32). What is missing is only:
     the feature is not enabled anywhere, and siboot's core-crate
     spec still enables idevice's "aws-lc" feature — whose cfg arm
     in start_session would name rustls::crypto::aws_lc_rs, a module
     that does not exist in the provider-less rustls. This script
     fixes the specs and installs the provider eagerly in main, so
     reqwest/tungstenite paths that run BEFORE any device session
     (anisette preflight is pipeline step 1; the device TLS session
     is step 3+) are covered too.

     PRIORITY (deep-research delta, 2026-12-01): rootshell's host
     socket ABI includes tls_connect_host — BariStore does TLS
     through the HOST, no rustls at all. Host TLS is therefore the
     PRIMARY route wherever the transport lane can use it; the
     rustcrypto provider installed here is the FALLBACK for the
     in-wasm rustls contexts that remain (the device session TLS in
     idevice, the CoreDeviceProxy TLS-PSK, and the WebSocket
     fallback branch below). rustls-rustcrypto itself is
     0.0.2-alpha, self-described by its authors as NOT for
     production (~70% coverage, 9 cipher suites); there is no
     verified GrandSlam precedent for it. That is exactly why it is
     the fallback, not the plan.

  2. tokio-tungstenite "connect". The port patcher's
     FORCED_SPEC_RULES rewrote every tokio-tungstenite spec to
     default-features = false with "connect" dropped (connect
     forwards tokio/net; there is no tokio::net on wasip1). The
     "connect" feature gates ONLY connect_async (the
     dial-a-URL-yourself helper); client_async(request, stream) —
     feature "handshake", kept — performs the same handshake over
     ANY AsyncRead + AsyncWrite + Unpin stream. The one call site
     is isideload's remote anisette v3 provisioning
     (src/anisette/remote_v3/mod.rs, provision_state): a WebSocket
     to wss://<anisette-server>/v3/provisioning_session that drives
     the ADI provisioning exchange (identifier / spim / cpim /
     ptm / tk relayed against GrandSlam). Without it, a fresh
     identity can never provision -> no adi.pb -> no sign-in.
     This script replaces the connect_async call with a small
     helper (inserted into the same file) that opens the byte
     stream through the transport lane's seam module
     (rafiboot_net — contract below), preferring HOST TLS for
     wss:// and falling back to an in-wasm tokio-rustls wrap built
     on the rustcrypto provider, then calls client_async over it.
     Every downstream use of the stream (next/send/close,
     Message::Text, is_close, into_text) is generic over the
     stream type and stays byte-identical.

Seam contract (rafiboot_net — provided by the transport/executor
lane, NOT by this script; the script refuses to patch the
WebSocket site while the seam file is missing, unless
--allow-missing-seam is passed for prep-time testing):

    // src/anisette/remote_v3/rafiboot_net.rs, inside isideload
    pub struct HostStream;  // tokio AsyncRead + AsyncWrite + Unpin
    pub async fn connect_stream(host: &str, port: u16)
        -> std::io::Result<HostStream>;            // plain bytes
    pub async fn connect_tls_stream(host: &str, port: u16)
        -> std::io::Result<HostStream>;            // host TLS
        // (rootshell tls_connect_host); Err with
        // ErrorKind::Unsupported when host TLS is unavailable,
        // which selects the in-wasm rustls fallback in the helper.

Rules of the house (same as ci/patch_wasm_port.py): every rewrite
is deterministic and idempotent, every change is reported, and
anything the script cannot parse or cannot prove clean FAILS —
nothing is ever silently skipped.

Usage: patch_tls_prep.py [--allow-missing-seam]
                         [--defer-source-rules] <dir> [<dir> ...]
  Each dir is scanned recursively for the target manifests and
  sources (target/, .git/ and .build/ directories BELOW each
  scanned dir are skipped). Files are rewritten in place.

  --defer-source-rules (stage 13): the A-series manifest rules
  run in full, but the B-series source rules are NOT applied:
  each target source file must be in its expected pre-state
  (provider/helper absent) and is reported DEFERRED instead.
  Used where a source rule's target is not yet compilable as a
  whole: B1 on the generated surface crate (its manifest gets
  the rustls-rustcrypto dep from the build script's generator
  fix site, not from a patcher rule) and B2 anywhere until the
  rafiboot_net.rs seam exists (applying B2 without the seam
  would leave isideload with a dangling module reference and
  uncompilable). The seam stage drops the flag and the same
  rules then apply in full.

Exit codes: 0 = all patched + verified; 2 = unparseable shape or
a failed post-patch audit; 3 = no target files found anywhere
(the scan almost certainly pointed at the wrong trees).
"""

import re
import sys
from pathlib import Path

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------

MARKER = "rafiboot-tls-prep"

# The rustls spec every manifest we touch gets (and the shape the
# audit requires): 0.23, defaults off (defaults carry aws_lc_rs),
# "custom-provider" (the documented wiring for an externally
# supplied provider) plus the benign compensation set the port
# patcher re-adds everywhere else (logging / std / tls12).
RUSTLS_DEP_LINE = (
    'rustls = { version = "0.23", default-features = false, '
    'features = ["custom-provider", "logging", "std", "tls12"] }'
)
RUSTCRYPTO_DEP_LINE = 'rustls-rustcrypto = "0.0.2-alpha"'
TOKIO_RUSTLS_DEP_LINE = 'tokio-rustls = { version = "0.26", default-features = false }'
WEBPKI_ROOTS_DEP_LINE = 'webpki-roots = "0.26"'

# idevice backend features: exactly one backend may be selected on
# wasm32, and it must be wasm-crypto. aws-lc / ring in a spec are
# not just graph poison — idevice's start_session has cfg arms
# naming rustls::crypto::{aws_lc_rs,ring} for them, which do not
# exist in the provider-less rustls (a compile error, not a no-op).
IDEVICE_BACKEND_FORBIDDEN = {"aws-lc", "ring"}
IDEVICE_BACKEND_REQUIRED = "wasm-crypto"

# The function inserted into both mains (siboot core-crate and the
# RafiBoot surface crate), and the call inserted as main's first
# statement. install_default is first-wins: idevice's lazy install
# inside start_session and this eager install name the SAME
# provider, so whichever runs second is a logged no-op by design.
PROVIDER_FN = f"""
/// {MARKER}: install rustls-rustcrypto as the process-default
/// rustls CryptoProvider (fallback path — host TLS stays primary
/// wherever the transport lane uses it). Covers every in-wasm
/// rustls consumer that builds a config from the process default
/// (reqwest, hyper-rustls, tokio-rustls): without it,
/// ClientConfig::builder() panics on first use in the
/// provider-less graph. Idempotent by design: if a default
/// already exists, the error is ignored — first installer wins,
/// and idevice installs this same provider lazily anyway.
fn rafiboot_install_crypto_provider() {{
    match rustls_rustcrypto::provider().install_default() {{
        Ok(()) => println!(
            "rafiboot: rustls CryptoProvider = rustls-rustcrypto (pure Rust, fallback path)"
        ),
        Err(_) => println!(
            "rafiboot: rustls CryptoProvider already installed — keeping existing"
        ),
    }}
}}
"""

PROVIDER_CALL = f"""    // {MARKER}: provider first — before arg parsing, before the
    // runtime, before any TLS consumer can run.
    rafiboot_install_crypto_provider();
"""

# The WebSocket helper, appended to isideload's remote_v3/mod.rs.
# Placeholders __SEAM_MOD__ are substituted with the seam module
# path (a sibling file module of mod.rs).
HELPER_TEMPLATE = '''
// ---------------------------------------------------------------------------
// __MARKER__: WebSocket connect for the anisette provisioning session
// WITHOUT tokio-tungstenite's "connect" feature (dropped by the port
// patcher — it forwards tokio/net, which does not exist on
// wasm32-wasip1). client_async (feature "handshake", kept) performs
// the identical handshake over any AsyncRead + AsyncWrite + Unpin
// stream. Transport policy: for wss:// the HOST TLS socket is tried
// first (rootshell tls_connect_host — TLS done by the host, no
// rustls involved); if the host cannot do TLS, the fallback wraps
// the plain stream in tokio-rustls with a ClientConfig built
// explicitly on the rustcrypto provider. For ws:// the plain
// stream is used directly. Downstream stream usage is unchanged.
// ---------------------------------------------------------------------------
mod rafiboot_ws {
    use std::sync::Arc;

    use tokio_tungstenite::tungstenite::handshake::client::Response;
    use tokio_tungstenite::{MaybeTlsStream, WebSocketStream};

    use super::__SEAM_MOD__::HostStream;

    type WsStream = WebSocketStream<MaybeTlsStream<HostStream>>;
    type WsError = tokio_tungstenite::tungstenite::Error;

    fn io_err(msg: String) -> WsError {
        WsError::Io(std::io::Error::new(std::io::ErrorKind::InvalidData, msg))
    }

    /// (is_tls, host, port) out of a ws:// or wss:// URL. The full
    /// URL still goes to client_async for the handshake itself;
    /// this parse only steers the byte-stream connection.
    fn parse_authority(url: &str) -> Result<(bool, String, u16), WsError> {
        let (is_tls, rest) = if let Some(r) = url.strip_prefix("wss://") {
            (true, r)
        } else if let Some(r) = url.strip_prefix("ws://") {
            (false, r)
        } else {
            return Err(io_err(format!(
                "rafiboot_ws: unsupported WebSocket URL scheme in {url:?}"
            )));
        };
        let authority = rest.split('/').next().unwrap_or("");
        let authority = authority.rsplit('@').next().unwrap_or("");
        let (host, port) = if let Some(bracketed) = authority.strip_prefix('[') {
            let end = bracketed.find(']').ok_or_else(|| {
                io_err(format!("rafiboot_ws: bad IPv6 authority in {url:?}"))
            })?;
            let port = bracketed[end + 1..]
                .strip_prefix(':')
                .and_then(|p| p.parse::<u16>().ok());
            (bracketed[..end].to_string(), port)
        } else {
            match authority.rsplit_once(':') {
                Some((h, p)) => (h.to_string(), p.parse::<u16>().ok()),
                None => (authority.to_string(), None),
            }
        };
        if host.is_empty() {
            return Err(io_err(format!(
                "rafiboot_ws: empty host in WebSocket URL {url:?}"
            )));
        }
        Ok((is_tls, host, port.unwrap_or(if is_tls { 443 } else { 80 })))
    }

    async fn tls_wrap(
        host: &str,
        stream: HostStream,
    ) -> Result<tokio_rustls::client::TlsStream<HostStream>, WsError> {
        let mut roots = rustls::RootCertStore::empty();
        roots.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
        let config = rustls::ClientConfig::builder_with_provider(Arc::new(
            rustls_rustcrypto::provider(),
        ))
        .with_safe_default_protocol_versions()
        .map_err(|e| io_err(format!("rafiboot_ws: rustls protocol versions: {e}")))?
        .with_root_certificates(roots)
        .with_no_client_auth();
        let name = rustls::pki_types::ServerName::try_from(host.to_string())
            .map_err(|e| io_err(format!("rafiboot_ws: invalid server name {host:?}: {e}")))?;
        tokio_rustls::TlsConnector::from(Arc::new(config))
            .connect(name, stream)
            .await
            .map_err(WsError::Io)
    }

    pub async fn connect(url: &str) -> Result<(WsStream, Response), WsError> {
        let (is_tls, host, port) = parse_authority(url)?;
        let stream = if is_tls {
            match super::__SEAM_MOD__::connect_tls_stream(&host, port).await {
                Ok(s) => MaybeTlsStream::Plain(s),
                Err(e) => {
                    tracing::warn!(
                        "rafiboot_ws: host TLS unavailable ({e}); \
                         falling back to in-wasm rustls (rustcrypto provider)"
                    );
                    let plain = super::__SEAM_MOD__::connect_stream(&host, port)
                        .await
                        .map_err(WsError::Io)?;
                    MaybeTlsStream::Rustls(tls_wrap(&host, plain).await?)
                }
            }
        } else {
            MaybeTlsStream::Plain(
                super::__SEAM_MOD__::connect_stream(&host, port)
                    .await
                    .map_err(WsError::Io)?,
            )
        };
        tokio_tungstenite::client_async(url, stream).await
    }
}
'''

SEAM_MODULE_NAME = "rafiboot_net"
SEAM_FILE_REL = Path("src/anisette/remote_v3/rafiboot_net.rs")


class PatchError(Exception):
    pass


class Result:
    def __init__(self):
        self.changed = []
        self.notes = []

    def note(self, msg):
        self.notes.append(msg)
        print(f"  {msg}")

    def changed_file(self, path, what):
        self.changed.append((str(path), what))
        print(f"  CHANGED {path}: {what}")


# ---------------------------------------------------------------------------
# Narrow TOML helpers (dependency sections only — loud on other shapes)
# ---------------------------------------------------------------------------

def package_name(text):
    m = re.search(r'(?m)^\[package\]\s*\n(?:[^\[]*?)name\s*=\s*"([^"]+)"', text)
    return m.group(1) if m else None


def find_dep_entry(lines, crate, start=0):
    """Locate a `crate = ...` entry (inline form, possibly spanning
    lines) at or after index `start`. Returns (first, last) line
    indices inclusive, or None. Only entry form is supported — the
    manifests in evidence all use it for the crates we touch."""
    pat = re.compile(r'^\s*' + re.escape(crate) + r'\s*=')
    for i in range(start, len(lines)):
        if pat.match(lines[i]):
            depth = lines[i].count('{') - lines[i].count('}')
            j = i
            while depth > 0 and j + 1 < len(lines):
                j += 1
                depth += lines[j].count('{') - lines[j].count('}')
            return (i, j)
    return None


def features_of_entry(entry_text):
    m = re.search(r'features\s*=\s*\[(.*?)\]', entry_text, re.S)
    if not m:
        return None
    return re.findall(r'"([^"]+)"', m.group(1))


def set_features_in_entry(entry_text, features):
    """Rewrite the features array of an inline dep spec in place,
    preserving the array's line structure when it is multi-line
    (one feature per line) and single-line form otherwise."""
    m = re.search(r'(features\s*=\s*\[)(.*?)(\])', entry_text, re.S)
    if not m:
        raise PatchError("dep spec has no features array to rewrite")
    body = m.group(2)
    if '\n' in body:
        indent_m = re.search(r'\n(\s*)"', body)
        indent = indent_m.group(1) if indent_m else '    '
        close_indent = re.search(r'\n(\s*)\]', entry_text, re.S)
        ci = close_indent.group(1) if close_indent else ''
        new_body = '\n' + ''.join(f'{indent}"{f}",\n' for f in features) + ci
        return entry_text[:m.start(2)] + new_body + entry_text[m.end(2):]
    inner = ', '.join(f'"{f}"' for f in features)
    return entry_text[:m.start(2)] + ' ' + inner + ' ' + entry_text[m.end(2):]


def insert_dep_line(text, dep_line, ctx):
    """Insert a dependency line directly under the first
    [dependencies] header. Returns new text, or None if the dep
    key is already present anywhere as a dep entry."""
    key = dep_line.split('=')[0].strip()
    if re.search(r'(?m)^\s*' + re.escape(key) + r'\s*=', text):
        return None
    m = re.search(r'(?m)^\[dependencies\]\s*$', text)
    if not m:
        raise PatchError(f"{ctx}: no [dependencies] header to insert {key} under")
    at = m.end()
    return text[:at] + '\n' + dep_line + text[at:]


# ---------------------------------------------------------------------------
# Manifest rules
# ---------------------------------------------------------------------------

def rule_idevice_own_manifest(path, text, res):
    """A1 — audit only: idevice's own wasm-crypto feature must be
    exactly the upstream shape; the whole design hangs on it."""
    feats = re.search(r'(?m)^wasm-crypto\s*=\s*\[(.*?)\]', text, re.S)
    if not feats:
        raise PatchError(
            f"{path}: idevice manifest has no `wasm-crypto` feature — "
            "the vendored idevice is older than the backend-selection "
            "mechanism this port relies on; refusing to guess.")
    got = set(re.findall(r'"([^"]+)"', feats.group(1)))
    want = {"rustls", "dep:rustls-rustcrypto"}
    if got != want:
        raise PatchError(
            f"{path}: wasm-crypto feature is {sorted(got)}, expected "
            f"{sorted(want)} — upstream shape changed; refusing to guess.")
    res.note(f"{path.name}: A1 audit ok (wasm-crypto = [rustls, dep:rustls-rustcrypto])")
    return text, False


def rule_idevice_consumer_spec(path, text, res, owner):
    """A2/A4 — in a consumer manifest (siboot core-crate, the
    generated rafiboot-core manifest), the idevice spec must select
    wasm-crypto and must not select aws-lc / ring."""
    lines = text.split('\n')
    span = find_dep_entry(lines, 'idevice')
    if span is None:
        raise PatchError(f"{path}: no idevice dep entry in {owner} manifest")
    entry = '\n'.join(lines[span[0]:span[1] + 1])
    feats = features_of_entry(entry)
    if feats is None:
        raise PatchError(f"{path}: idevice spec in {owner} has no features array")
    bad = [f for f in feats if f in IDEVICE_BACKEND_FORBIDDEN]
    if owner == 'rafiboot-core':
        # Generated by build-rafiboot.sh's heredoc: that heredoc is
        # the fix site, not this script. Audit only.
        if bad or IDEVICE_BACKEND_REQUIRED not in feats:
            raise PatchError(
                f"{path}: generated manifest's idevice features are {feats}; "
                f"they must include \"{IDEVICE_BACKEND_REQUIRED}\" and none of "
                f"{sorted(IDEVICE_BACKEND_FORBIDDEN)}. Fix site: the heredoc in "
                "ci/build-rafiboot.sh AND IDEVICE_DESIGN_FEATURES in "
                "ci/patch_wasm_port.py (the two are kept in sync).")
        res.note(f"{path.name}: A4 audit ok (idevice spec selects wasm-crypto)")
        return text, False
    new_feats = [f for f in feats if f not in IDEVICE_BACKEND_FORBIDDEN]
    if IDEVICE_BACKEND_REQUIRED not in new_feats:
        new_feats = [IDEVICE_BACKEND_REQUIRED] + new_feats
    if new_feats == feats:
        res.note(f"{path.name}: A2 ok (idevice spec already selects wasm-crypto)")
        return text, False
    new_entry = set_features_in_entry(entry, new_feats)
    lines[span[0]:span[1] + 1] = new_entry.split('\n')
    res.changed_file(path, f"idevice features {feats} -> {new_feats}")
    return '\n'.join(lines), True


def rule_corecrate_deps(path, text, res):
    """A2b — siboot core-crate needs direct rustls + rustls-rustcrypto
    deps for the provider install in its main."""
    changed = False
    for line in (RUSTLS_DEP_LINE, RUSTCRYPTO_DEP_LINE):
        out = insert_dep_line(text, line, str(path))
        if out is not None:
            text = out
            changed = True
            res.changed_file(path, f"added dep: {line.split('=')[0].strip()}")
    return text, changed


def rule_isideload_manifest(path, text, res):
    """A3 — isideload: audit the round-5-rewritten idevice spec,
    audit the tungstenite spec shape, add the WS helper's deps."""
    lines = text.split('\n')
    span = find_dep_entry(lines, 'idevice')
    if span is None:
        raise PatchError(f"{path}: no idevice dep entry in isideload manifest")
    entry = '\n'.join(lines[span[0]:span[1] + 1])
    if 'path = "../idevice"' not in entry:
        raise PatchError(
            f"{path}: isideload's idevice spec is not in the round-5 "
            f"canonical form (path = \"../idevice\"): {entry.strip()!r}. "
            "ci/patch_wasm_port.py (REWRITE_SPEC_RULES) must run first.")
    feats = features_of_entry(entry) or []
    bad = [f for f in feats if f in IDEVICE_BACKEND_FORBIDDEN]
    if bad or IDEVICE_BACKEND_REQUIRED not in feats:
        raise PatchError(
            f"{path}: isideload's rewritten idevice features are {feats}; "
            f"they must include \"{IDEVICE_BACKEND_REQUIRED}\" and none of "
            f"{sorted(IDEVICE_BACKEND_FORBIDDEN)}. Fix site: "
            "IDEVICE_DESIGN_FEATURES in ci/patch_wasm_port.py.")
    tspan = find_dep_entry(lines, 'tokio-tungstenite')
    if tspan is None:
        raise PatchError(f"{path}: no tokio-tungstenite dep entry in isideload manifest")
    tentry = '\n'.join(lines[tspan[0]:tspan[1] + 1])
    if 'rustls-tls-webpki-roots' not in tentry:
        raise PatchError(
            f"{path}: tokio-tungstenite spec lost rustls-tls-webpki-roots: "
            f"{tentry.strip()!r}")
    changed = False
    for line in (RUSTLS_DEP_LINE, TOKIO_RUSTLS_DEP_LINE, WEBPKI_ROOTS_DEP_LINE,
                 RUSTCRYPTO_DEP_LINE):
        out = insert_dep_line(text, line, str(path))
        if out is not None:
            text = out
            changed = True
            res.changed_file(path, f"added dep: {line.split('=')[0].strip()}")
    res.note(f"{path.name}: A3 audits ok (idevice spec canonical + wasm-crypto; tungstenite shape ok)")
    return text, changed


# ---------------------------------------------------------------------------
# Source rules
# ---------------------------------------------------------------------------

def rule_main_provider(path, text, res, owner):
    """B1 — insert the provider install into a main.rs: the helper
    fn before `fn main`, the call as main's first statement."""
    if 'rafiboot_install_crypto_provider' in text:
        # Idempotency + audit: fn and call must both be present.
        if text.count('fn rafiboot_install_crypto_provider') != 1:
            raise PatchError(f"{path}: provider fn marker in unexpected state")
        res.note(f"{path}: B1 already applied ({owner}) — no-op")
        return text, False
    m = re.search(r'(?m)^fn main\(\) -> ExitCode \{$', text)
    if not m:
        raise PatchError(
            f"{path}: no `fn main() -> ExitCode {{` line in {owner} main.rs — "
            "the entry point changed shape; refusing to guess the insert point.")
    text = text[:m.start()] + PROVIDER_FN.strip('\n') + '\n\n' + text[m.start():]
    m = re.search(r'(?m)^fn main\(\) -> ExitCode \{$', text)
    text = text[:m.end()] + '\n' + PROVIDER_CALL.rstrip('\n') + text[m.end():]
    res.changed_file(path, f"provider install inserted into main ({owner})")
    return text, True


def rule_ws_connect(path, text, res, allow_missing_seam):
    """B2 — replace the connect_async call in isideload's remote_v3
    mod.rs with the rafiboot_ws helper; declare the seam module."""
    if 'mod rafiboot_ws' in text:
        if 'tokio_tungstenite::connect_async' in text:
            raise PatchError(
                f"{path}: helper present but a connect_async call remains")
        res.note(f"{path.name}: B2 already applied — no-op")
        return text, False
    if re.search(r'pub struct AppWebSocket', text):
        raise PatchError(
            f"{path}: this is the 0.5.x AppWebSocket shape (websocket.rs), "
            "not the vendored 0.2.22 inline shape this rule was built "
            "against — refusing to guess; re-point the rule deliberately.")
    pat = re.compile(
        r'tokio_tungstenite::connect_async\(&websocket_url\)')
    hits = pat.findall(text)
    if len(hits) != 1:
        raise PatchError(
            f"{path}: expected exactly 1 connect_async(&websocket_url) "
            f"call site, found {len(hits)} — refusing to guess.")
    seam_file = path.parent / SEAM_FILE_REL.name
    if not seam_file.exists() and not allow_missing_seam:
        raise PatchError(
            f"{path}: seam module {SEAM_FILE_REL} is missing. The "
            "transport lane must provide rafiboot_net.rs implementing "
            "the contract in this script's header (HostStream + "
            "connect_stream + connect_tls_stream) before the "
            "WebSocket patch can land. (Prep testing: "
            "--allow-missing-seam.)")
    text = pat.sub('rafiboot_ws::connect(&websocket_url)', text)
    # Declare the seam module next to `pub mod state;`.
    m = re.search(r'(?m)^pub mod state;\s*$', text)
    if not m:
        raise PatchError(
            f"{path}: no `pub mod state;` line to anchor the seam "
            "module declaration — refusing to guess.")
    text = text[:m.end()] + f'\nmod {SEAM_MODULE_NAME};' + text[m.end():]
    helper = HELPER_TEMPLATE.replace('__MARKER__', MARKER).replace(
        '__SEAM_MOD__', SEAM_MODULE_NAME)
    if not text.endswith('\n'):
        text += '\n'
    text += helper
    res.changed_file(path, "connect_async -> rafiboot_ws::connect + helper inserted")
    return text, True


def deferrable_b1_pre_state(path, text, res, owner):
    """--defer-source-rules: B1 is NOT applied. The main.rs must
    be in its expected pre-state (provider absent, the insert
    point still provable) — or already fully applied, which is
    accepted. Anything in between fails loudly."""
    if 'rafiboot_install_crypto_provider' not in text:
        if not re.search(r'(?m)^fn main\(\) -> ExitCode \{$',
                         text):
            raise PatchError(
                f"{path}: DEFERRED B1 check: no `fn main() -> "
                f"ExitCode {{` line in {owner} main.rs — the "
                "deferred rule's insert point cannot be proven; "
                "refusing.")
        res.note(f"{path}: B1 DEFERRED ({owner}) — provider "
                 "absent, insert point proven")
        return text, False
    if (text.count('fn rafiboot_install_crypto_provider') != 1
            or text.count('rafiboot_install_crypto_provider')
            < 2):
        raise PatchError(
            f"{path}: provider install in a partial state — "
            "neither cleanly deferred nor fully applied; "
            "refusing.")
    res.note(f"{path}: B1 already applied ({owner}) — accepted "
             "under --defer-source-rules")
    return text, False


def deferrable_b2_pre_state(path, text, res):
    """--defer-source-rules: B2 is NOT applied. remote_v3/mod.rs
    must be in its expected pre-state (the connect_async call
    present exactly once in comment-stripped code, no helper or
    seam-module remnants) — or already fully applied, which is
    accepted. Anything in between fails loudly."""
    code = re.sub(r'//[^\n]*', '', text)
    if 'mod rafiboot_ws' in text or 'mod rafiboot_net' in text:
        if ('mod rafiboot_ws' in text
                and 'client_async(url, stream)' in text
                and 'tokio_tungstenite::connect_async' not in
                code):
            res.note(f"{path.name}: B2 already applied — "
                     "accepted under --defer-source-rules")
            return text, False
        raise PatchError(
            f"{path}: WS helper/module in a partial state — "
            "neither cleanly deferred nor fully applied; "
            "refusing.")
    if re.search(r'pub struct AppWebSocket', text):
        raise PatchError(
            f"{path}: this is the 0.5.x AppWebSocket shape, "
            "not the vendored 0.2.22 inline shape the deferred "
            "rule was built against — refusing to guess.")
    hits = len(re.findall(
        r'tokio_tungstenite::connect_async\(&websocket_url\)',
        code))
    if hits != 1:
        raise PatchError(
            f"{path}: DEFERRED B2 check: expected exactly 1 "
            f"connect_async(&websocket_url) call site in code, "
            f"found {hits} — the deferred rule's target cannot "
            "be proven; refusing.")
    res.note(f"{path.name}: B2 DEFERRED — connect_async call "
             "site present exactly once, no helper remnants")
    return text, False


# ---------------------------------------------------------------------------
# Post-patch audit (whole tree, after all edits)
# ---------------------------------------------------------------------------

def audit_manifest(path, text, pkg):
    if pkg == 'idevice':
        rule_idevice_own_manifest(path, text, Result())
    if pkg in ('siboot', 'rafiboot-core', 'isideload'):
        lines = text.split('\n')
        span = find_dep_entry(lines, 'idevice')
        if span is not None:
            feats = features_of_entry('\n'.join(lines[span[0]:span[1] + 1])) or []
            bad = [f for f in feats if f in IDEVICE_BACKEND_FORBIDDEN]
            if bad or IDEVICE_BACKEND_REQUIRED not in feats:
                raise PatchError(
                    f"AUDIT {path}: idevice features {feats} still wrong "
                    f"(forbidden: {bad}, required: {IDEVICE_BACKEND_REQUIRED})")


def audit_source(path, text, kind):
    if kind == 'main':
        if text.count('rafiboot_install_crypto_provider') < 2:
            raise PatchError(f"AUDIT {path}: provider install incomplete")
    if kind == 'remote_v3':
        code = re.sub(r'//[^\n]*', '', text)
        if 'tokio_tungstenite::connect_async' in code:
            raise PatchError(f"AUDIT {path}: connect_async still present in code")
        if 'mod rafiboot_ws' not in text or 'client_async(url, stream)' not in text:
            raise PatchError(f"AUDIT {path}: WS helper missing or altered")


# ---------------------------------------------------------------------------
# Driver
# ---------------------------------------------------------------------------

def process_tree(root, allow_missing_seam, res,
                 defer_source=False):
    found = 0
    seen = []  # (pkg, toml) for the audit pass — a package may
    # appear in several trees (vendored copy + submodule original);
    # every copy is processed, like ci/patch_wasm_port.py does.
    files = []
    root_parts = root.parts
    for toml in sorted(root.rglob('Cargo.toml')):
        # Skip target/, .git/ and .build/ directories BELOW the
        # scanned root — judged on the root-RELATIVE parts
        # (stage 16). The '.build' skip (stage 13) protects the
        # surface scan: $WORK lives under the surface crate as
        # .build/ and holds fresh clones of the upstream repos
        # — including an unrelated crate also named "siboot"
        # (the rootshell-side crate in FrizzleM/siboot, which
        # this patcher must never touch). But the vendor and
        # core-crate invocations pass roots that live INSIDE
        # $WORK themselves, so testing the absolute path parts
        # skipped every manifest they were pointed at and the
        # step died with "no target manifests found" (CircleCI
        # pipeline #4). Relative parts keep both behaviours:
        # a root inside .build/ scans its own tree, while a
        # .build/ BELOW a scanned root is still pruned whole.
        rel_parts = toml.parts[len(root_parts):] \
            if toml.parts[:len(root_parts)] == root_parts \
            else toml.parts
        if ('target' in rel_parts or '.git' in rel_parts
                or '.build' in rel_parts):
            continue
        text = toml.read_text(encoding='utf-8')
        pkg = package_name(text)
        if pkg:
            files.append((pkg, toml, text))
            seen.append((pkg, toml))
    for pkg, toml, text in files:
        if pkg == 'idevice':
            found += 1
            new, _ = rule_idevice_own_manifest(toml, text, res)
        elif pkg == 'siboot':
            found += 1
            new, ch = rule_idevice_consumer_spec(toml, text, res, 'siboot')
            new, ch2 = rule_corecrate_deps(toml, new, res)
            if ch or ch2:
                toml.write_text(new, encoding='utf-8')
            main_rs = toml.parent / 'src/main.rs'
            if not main_rs.exists():
                raise PatchError(f"{toml}: siboot manifest but no src/main.rs beside it")
            mtext = main_rs.read_text(encoding='utf-8')
            if defer_source:
                mnew, _ = deferrable_b1_pre_state(
                    main_rs, mtext, res, 'siboot core-crate')
            else:
                mnew, _ = rule_main_provider(
                    main_rs, mtext, res, 'siboot core-crate')
            if mnew != mtext:
                main_rs.write_text(mnew, encoding='utf-8')
        elif pkg == 'isideload':
            found += 1
            new, ch = rule_isideload_manifest(toml, text, res)
            if ch:
                toml.write_text(new, encoding='utf-8')
            mod_rs = toml.parent / 'src/anisette/remote_v3/mod.rs'
            if not mod_rs.exists():
                raise PatchError(f"{toml}: isideload manifest but no remote_v3/mod.rs")
            xtext = mod_rs.read_text(encoding='utf-8')
            if defer_source:
                xnew, _ = deferrable_b2_pre_state(mod_rs, xtext,
                                                  res)
            else:
                xnew, _ = rule_ws_connect(mod_rs, xtext, res,
                                          allow_missing_seam)
            if xnew != xtext:
                mod_rs.write_text(xnew, encoding='utf-8')
        elif pkg == 'rafiboot-core':
            found += 1
            rule_idevice_consumer_spec(toml, text, res, 'rafiboot-core')
            main_rs = toml.parent / 'src/main.rs'
            if main_rs.exists():
                mtext = main_rs.read_text(encoding='utf-8')
                if defer_source:
                    mnew, _ = deferrable_b1_pre_state(
                        main_rs, mtext, res, 'rafiboot surface')
                else:
                    mnew, _ = rule_main_provider(
                        main_rs, mtext, res, 'rafiboot surface')
                if mnew != mtext:
                    main_rs.write_text(mnew, encoding='utf-8')
    # Post-patch audit over everything we may have touched. In
    # defer mode the source audits become the same pre-state
    # checks: the files must still be exactly as the deferred
    # rules expect to find them in the seam stage.
    for pkg, toml in seen:
        audit_manifest(toml, toml.read_text(encoding='utf-8'), pkg)
        if pkg in ('siboot', 'rafiboot-core'):
            main_rs = toml.parent / 'src/main.rs'
            if main_rs.exists():
                mtext = main_rs.read_text(encoding='utf-8')
                if defer_source:
                    deferrable_b1_pre_state(
                        main_rs, mtext, Result(),
                        'siboot core-crate' if pkg == 'siboot'
                        else 'rafiboot surface')
                else:
                    audit_source(main_rs, mtext, 'main')
        if pkg == 'isideload':
            mod_rs = toml.parent / 'src/anisette/remote_v3/mod.rs'
            if defer_source:
                deferrable_b2_pre_state(
                    mod_rs,
                    mod_rs.read_text(encoding='utf-8'),
                    Result())
            else:
                audit_source(mod_rs,
                             mod_rs.read_text(encoding='utf-8'),
                             'remote_v3')
    return found


def main(argv):
    allow_missing_seam = '--allow-missing-seam' in argv
    defer_source = '--defer-source-rules' in argv
    dirs = [a for a in argv[1:] if not a.startswith('--')]
    if not dirs:
        print(__doc__.split('Usage:')[1].split('\n\n')[0])
        return 64
    res = Result()
    total = 0
    if defer_source:
        print("== tls prep mode: A-series manifest rules in "
              "full; B-series source rules DEFERRED "
              "(--defer-source-rules)")
    try:
        for d in dirs:
            root = Path(d)
            if not root.is_dir():
                raise PatchError(f"not a directory: {d}")
            print(f"== tls prep patches: {d}")
            total += process_tree(root, allow_missing_seam, res,
                                  defer_source)
    except PatchError as e:
        print(f"ERROR: {e}", file=sys.stderr)
        return 2
    if total == 0:
        print("ERROR: no target manifests found in the scanned trees "
              "(idevice / siboot / isideload / rafiboot-core) — wrong trees?",
              file=sys.stderr)
        return 3
    print(f"tls prep: {len(res.changed)} change(s), audits clean")
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
