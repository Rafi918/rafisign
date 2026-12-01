#!/usr/bin/env python3
# patch_vendor_wasi.py — stage 18: the vendored idevice +
# isideload crates, made to compile for wasm32-wasip1.
#
# Why: CircleCI pipeline #6 (commit d9130f1) passed every
# patcher step; reqwest 0.13.4 COMPILED in the real graph
# (stage 17 validated end-to-end), then compilation stopped in
# the two vendored crates with exactly 4 errors each (the two
# isideload errors CI named explicitly are marked *; the full
# local enumeration is below — reproduced verbatim in a local
# consumer graph mirroring CI's feature selection BEFORE this
# patcher was written; see "Part D, stage 18" in
# phase9-rafiboot.md):
#
#   idevice 0.1.63 (vendor/idevice):
#     error[E0433] src/lib.rs:41: `pub use wasmtimer::std::Instant;`
#       — cannot find crate `wasmtimer` in scope;
#     error[E0433] src/lib.rs:43: `pub use wasmtimer::tokio::*;`
#       — same;
#     error[E0432] src/provider.rs:14: unresolved import
#       `tokio::net::TcpStream`;
#     error[E0433] src/provider.rs:178: cannot find `TcpStream`
#       in `tokio::net` (the fully-qualified connect call).
#   isideload 0.2.22 (vendor/isideload):
#   * error[E0432] src/sideload/cert_identity.rs:3: unresolved
#       import `rcgen::KeyPair`;
#   * error[E0433] src/sideload/application.rs:332: cannot find
#       `fs` in `tokio` (`tokio::fs::write`);
#     error[E0433] src/sideload/application.rs:293: cannot find
#       `fs` in `tokio` (`tokio::fs::File::create`);
#     error[E0433] src/sideload/sideloader.rs:350: cannot find
#       `fs` in `tokio` (`tokio::fs::remove_dir_all`);
#     error[E0425] src/anisette/remote_v3/mod.rs:667: cannot
#       find function `connect_async` in crate
#       `tokio_tungstenite` (the deferred B2 — its replacement
#       is ci/patch_tls_prep.py's job; this patcher supplies
#       the seam module that replacement requires, see S5).
#   (CI's isideload count was 4 against this local 5: the same
#   five sites, one fs site evidently deduplicated or cfg'd
#   differently in CI's exact feature selection. The named two
#   match verbatim.)
#
# Root causes and fix shapes, each read from the real sources:
#
#   I1 wasmtimer (idevice/Cargo.toml). lib.rs's `time` module
#   routes to wasmtimer on EVERY wasm32 target
#   (`#[cfg(target_arch = "wasm32")] pub use wasmtimer::...`),
#   but the dependency is declared `optional` under
#   [target.'cfg(target_arch = "wasm32")'.dependencies] and is
#   enabled ONLY by idevice's browser-oriented `wasm` feature
#   (getrandom js / wasm-bindgen — unusable in rootshell),
#   which this graph never enables. Fix: a second target table
#   for cfg(all(target_arch = "wasm32", target_os = "wasi"))
#   linking the same wasmtimer spec NON-optionally. Native
#   targets match neither table; wasm32-unknown-unknown keeps
#   the original optional, feature-gated entry.
#
#   I2/I3 provider.rs's TcpStream (idevice/src). The "tcp"
#   feature's provider constructs tokio::net::TcpStream, and
#   tokio is compiled WITHOUT its "net" feature on wasip1
#   (patch_wasm_port.py scrubs the tokio/net feature forward).
#   The stream idevice needs is a plain connected byte stream
#   with AsyncRead + AsyncWrite — the same shape as stage 12's
#   hyper-util seam — so provider.rs's import is cfg-split:
#   tokio's TcpStream on non-WASI, a new crate-internal seam
#   type `wasi_host::HostStream` on WASI, BOTH under the name
#   TcpStream so no call site moves except the one
#   fully-qualified connect, which is rewritten to name the
#   local alias with an explicit SocketAddr (tokio's connect
#   takes SocketAddr directly too, so the non-WASI arm's
#   behaviour is byte-identical). The seam module
#   (idevice/src/wasi_host.rs, written by this patcher)
#   mirrors ci/patch_hyper_util_transport.py's wasi_host.rs:
#   real type, real AsyncRead/AsyncWrite impls, real connect
#   flow; the ONE deferred piece is the rootshell host-ABI FFI
#   binding, so each seam operation returns the named seam
#   error ("rafiboot transport seam: host socket ABI not yet
#   bound (seam op: <name>)", ErrorKind::Unsupported) until
#   the ABI binding stage replaces the seam bodies. The seam
#   file contains NO wasm_import_module / extern "C" — the
#   audit below enforces that, exactly as stage 12's verifier
#   does. A manual Debug impl is included because idevice's
#   ReadWrite blanket impl requires AsyncRead + AsyncWrite +
#   Unpin + Send + Sync + Debug.
#
#   S1/S2 rcgen (isideload). The brief's first hypothesis —
#   enable the rcgen provider feature that can run on wasip1 —
#   is PROVEN IMPOSSIBLE from rcgen 0.14.8's own source:
#   `KeyPair` is gated behind feature "crypto" (lib.rs:54-55),
#   and src/ring_like.rs:50 carries
#     compile_error!("At least one of the 'ring' or 'aws_lc_rs'
#     features must be activated when the 'crypto' feature is
#     enabled")
#   — `crypto` alone does not compile, and both provider
#   features pull the C providers (ring / aws-lc-rs) that
#   patch_wasm_port.py scrubs from every graph. There is no
#   RustCrypto provider feature in rcgen 0.14.8. The
#   alternative the brief named is therefore the design:
#   cert_identity.rs keeps rcgen for what is NOT gated —
#   CertificateParams, the distinguished name, and
#   `CertificateParams::serialize_request(&impl SigningKey)`,
#   whose SigningKey / PublicKeyData / SignatureAlgorithm
#   traits are exported UNGATED — and signs through the pure-
#   Rust `rsa` crate (already a direct isideload dependency):
#   a small RsaCsrSigner struct implements PublicKeyData
#   (PKCS#1 DER of the same public key, algorithm
#   PKCS_RSA_SHA256) and SigningKey (RsaPrivateKey::sign with
#   Pkcs1v15Sign::new::<rsa::sha2::Sha256>() — rsa's OWN sha2
#   re-export, because isideload's separate sha2 0.11 dep is a
#   different digest major and does not satisfy the bound;
#   isideload's rsa spec therefore gains features = ["sha2"]).
#   Same key, same DN (including upstream's "ORGNIZATION"
#   spelling), same CSR shape; signing failures map to
#   rcgen::Error::RemoteKeyError, rcgen's designated variant
#   for a key operation performed outside rcgen. The rcgen
#   dependency stays (features ["pem"] post-scrub) for params
#   and serialization.
#
#   S3/S4 tokio::fs (isideload). tokio's "fs" feature does not
#   exist in this graph. All three sites are one-shot,
#   non-hot-path file operations whose std::fs equivalents
#   are semantically identical (blocking is irrelevant on the
#   single-threaded executor): File::create + write_all (via
#   fully-qualified std::io::Write to avoid trait ambiguity —
#   the file also imports tokio::io::AsyncWriteExt, whose now-
#   unused import is removed), fs::write, fs::remove_dir_all.
#
#   Frontier (named, not touched): idevice/src/usbmuxd/mod.rs
#   constructs tokio::net::UnixStream / TcpStream (lines
#   94-95), but the whole module sits behind
#   #[cfg(feature = "usbmuxd")] in lib.rs and NO consumer in
#   either graph enables that feature (post-scrub it forwards
#   only dep:futures) — it never compiles here, exactly like
#   reqwest's mod socks in stage 17. The crate audit below
#   allowlists precisely those two hits, asserts the feature
#   gate is still present in lib.rs, and fails on ANY other
#   tokio::net shape — so if the gate ever opens, this stage
#   must be revisited loudly, not silently. (idevice's own
#   tokio::fs sites — rp_pairing_file, cryptexd assets,
#   mobilebackup2 — are already #[cfg(not(target_arch =
#   "wasm32"))]-gated upstream and need nothing.)
#
#   S5 the B2 seam module (isideload). patch_tls_prep.py's B2
#   rule replaces the anisette v3 `connect_async` call with
#   its rafiboot_ws helper, and REFUSES to run while
#   src/anisette/remote_v3/rafiboot_net.rs is missing — the
#   lane's designed seam stage. This patcher writes that
#   module to the lane's exact contract (pub struct HostStream
#   : AsyncRead + AsyncWrite + Unpin; pub async fn
#   connect_stream; pub async fn connect_tls_stream, whose
#   host-TLS seam op returns ErrorKind::Unsupported so the
#   helper's in-wasm rustls fallback engages at runtime), with
#   the same named-error seam discipline as I2. Because this
#   module must exist BEFORE B2 runs, the build script runs
#   this patcher before the tls prep step, and the two vendor
#   tls-prep invocations drop --defer-source-rules so B2
#   applies in full (the $ROOT invocation keeps deferring:
#   B1-surface's dependency belongs to the generator heredoc,
#   a later stage).
#
# Mechanics (the established patcher discipline): shapes are
# matched by exact patterns taken from the real vendored
# idevice 0.1.63 / isideload 0.2.22 sources AS PATCHED BY
# ci/patch_wasm_port.py (this patcher runs after the port
# patches in build-rafiboot.sh; its manifest anchors are the
# post-port shapes); finding for audits is done on a code view
# (comments and string/char literals blanked); ANY deviation —
# a missing site, a duplicated site, an unknown tokio::net /
# tokio::fs shape anywhere in either crate — is a loud
# failure with the site named, never a silent skip.
# Idempotent: a re-run verifies the patched state and changes
# nothing; a PARTIAL stage-18 state is a loud refusal, never a
# guess. Nothing is written until every transform and audit
# has passed on the would-be state.
#
# Usage: patch_vendor_wasi.py <vendor-dir>
#   <vendor-dir> contains idevice/ and isideload/ subdirs.
# Exit:  0 = patched (or already patched and verified)
#        2 = pattern / verification failure (site named)
#        3 = usage / IO error

import os
import sys

# ------------------------------------------------------------ layout

IDEVICE_MANIFEST = os.path.join("idevice", "Cargo.toml")
IDEVICE_LIB = os.path.join("idevice", "src", "lib.rs")
IDEVICE_PROVIDER = os.path.join("idevice", "src", "provider.rs")
IDEVICE_WASI_HOST = os.path.join("idevice", "src", "wasi_host.rs")
ISIDELOAD_MANIFEST = os.path.join("isideload", "Cargo.toml")
ISIDELOAD_CERT = os.path.join(
    "isideload", "src", "sideload", "cert_identity.rs")
ISIDELOAD_APP = os.path.join(
    "isideload", "src", "sideload", "application.rs")
ISIDELOAD_SIDELOADER = os.path.join(
    "isideload", "src", "sideload", "sideloader.rs")
ISIDELOAD_NET = os.path.join(
    "isideload", "src", "anisette", "remote_v3", "rafiboot_net.rs")

ALL_FILES = (
    IDEVICE_MANIFEST, IDEVICE_LIB, IDEVICE_PROVIDER,
    ISIDELOAD_MANIFEST, ISIDELOAD_CERT, ISIDELOAD_APP,
    ISIDELOAD_SIDELOADER,
)
NEW_FILES = (IDEVICE_WASI_HOST, ISIDELOAD_NET)

# ------------------------------------------------------------ code view


def code_view_lines(lines):
    """Blank comments and string/char literal contents, line by
    line, preserving line count and columns. Copied verbatim in
    behaviour from ci/patch_reqwest_transport.py (stage 17)."""
    import re

    out = []
    in_block = 0
    raw_hashes = None
    in_str = False
    for line in lines:
        res = []
        i = 0
        n = len(line)
        while i < n:
            c = line[i]
            if raw_hashes is not None:
                if c == '"' and line[i + 1:i + 1 + raw_hashes] == \
                        "#" * raw_hashes:
                    res.append(" " * (1 + raw_hashes))
                    i += 1 + raw_hashes
                    raw_hashes = None
                else:
                    res.append(" ")
                    i += 1
                continue
            if in_block:
                if c == "/" and i + 1 < n and line[i + 1] == "*":
                    in_block += 1
                    res.append("  ")
                    i += 2
                elif c == "*" and i + 1 < n and line[i + 1] == "/":
                    in_block -= 1
                    res.append("  ")
                    i += 2
                else:
                    res.append(" ")
                    i += 1
                continue
            if in_str:
                if c == "\\" and i + 1 < n:
                    res.append("  ")
                    i += 2
                elif c == '"':
                    res.append('"')
                    in_str = False
                    i += 1
                else:
                    res.append(" ")
                    i += 1
                continue
            if c == "/" and i + 1 < n and line[i + 1] == "/":
                res.append(" " * (n - i))
                i = n
                continue
            if c == "/" and i + 1 < n and line[i + 1] == "*":
                in_block = 1
                res.append("  ")
                i += 2
                continue
            if c == "r" and i + 1 < n and (
                    line[i + 1] == '"' or line[i + 1] == "#"):
                j = i + 1
                hashes = 0
                while j < n and line[j] == "#":
                    hashes += 1
                    j += 1
                if j < n and line[j] == '"' and (
                        i == 0 or not (line[i - 1].isalnum()
                                       or line[i - 1] == "_")):
                    res.append(" " * (j - i + 1))
                    i = j + 1
                    raw_hashes = hashes
                    continue
                res.append(c)
                i += 1
                continue
            if c == '"':
                res.append('"')
                in_str = True
                i += 1
                continue
            if c == "'":
                m = re.match(r"'(\\.|[^\\'])'", line[i:])
                if m:
                    res.append(" " * len(m.group(0)))
                    i += len(m.group(0))
                    continue
                res.append(c)
                i += 1
                continue
            res.append(c)
            i += 1
        out.append("".join(res))
    return out


class PatchFail(Exception):
    pass


def fail(msg):
    raise PatchFail(msg)


def read_file(p):
    with open(p, encoding="utf-8") as fh:
        return fh.read()


def write_file(p, text):
    with open(p, "w", encoding="utf-8") as fh:
        fh.write(text)


def replace_once(text, old, new, ctx):
    """Replace the ONE occurrence of `old`; fail loudly on zero
    or several — a duplicated anchor means the shape is not the
    one this patcher was written against."""
    n = text.count(old)
    if n != 1:
        fail("%s: anchor occurs %d time(s), expected exactly 1:"
             " %r" % (ctx, n, old[:90]))
    return text.replace(old, new)


def require(text, needle, ctx):
    if needle not in text:
        fail("%s: expected content missing: %r" % (ctx, needle[:90]))


def forbid(text, needle, ctx):
    if needle in text:
        fail("%s: forbidden content present: %r" % (ctx, needle[:90]))


# ------------------------------------------------------------ seam files
# The two seam modules are written WHOLE by this patcher. Their
# bodies are the stage-18 gate-proven files: real types, real
# AsyncRead/AsyncWrite impls, real connect flows, with every
# host-ABI operation returning the named seam error until the
# ABI binding stage. Placeholders below are spliced with the
# exact file bodies at patcher build time in the stage-18
# staging dir; the committed patcher carries the literal text.

WASI_HOST_RS = r'''//! rafiboot transport seam: host-socket stream type for
//! wasm32-wasip1 (stage 18).
//!
//! idevice's `TcpProvider` and the `RsdProvider for IpAddr` impl
//! are written against `tokio::net::TcpStream`, and tokio's "net"
//! feature does not exist on wasm32-wasip1 (it is outside tokio's
//! WASI feature set; the port patcher scrubs the `tokio/net`
//! forward out of this crate's `tcp` feature, leaving the feature
//! itself enabled). On WASI, provider.rs binds the name
//! `TcpStream` to this module's `HostStream` instead, so the
//! provider code keeps its original shape on every target.
//!
//! The type is the seam between idevice and rootshell's HOST
//! socket ABI (TCP in a host fd table separate from WASI
//! filesystem fds — the only networking a wasip1 program in
//! rootshell has; vanilla WASI P1 cannot create sockets at all).
//! Everything structural is real code: the type, the
//! AsyncRead/AsyncWrite implementations, the lifecycle plumbing.
//! The ONE deferred piece is the FFI binding itself: the exact
//! rootshell host-ABI signatures are not yet verified, so each
//! seam function below currently returns the named seam error. A
//! connection attempt therefore fails LOUDLY at runtime — an
//! io::Error naming the unbound seam and the operation — and
//! never silently succeeds. Binding the ABI later means
//! replacing the bodies in the SEAM section only; nothing above
//! it changes. This module mirrors ci/patch_hyper_util_transport.py's
//! wasi_host.rs in the patched hyper-util copy — the same seam,
//! one per crate that needs a socket type, until the ABI binding
//! stage unifies them.

use std::io;
use std::net::SocketAddr;
use std::pin::Pin;
use std::task::{Context, Poll};

use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};

// ---------------------------------------------------------------------------
// SEAM — the deferred rootshell host-ABI binding.
//
// One function per host operation the provider needs. Every body
// is deliberately the same one-line refusal until the ABI
// signatures are verified and bound: `seam_error` names the seam
// and the operation, so the first real connection attempt in CI /
// on device reports exactly which operation was reached.
// ---------------------------------------------------------------------------

/// The one error every unbound seam operation returns. Tests and
/// log readers can match on this prefix.
pub const SEAM_ERROR_MESSAGE: &str =
    "rafiboot transport seam: host socket ABI not yet bound";

fn seam_error(op: &'static str) -> io::Error {
    io::Error::new(
        io::ErrorKind::Unsupported,
        format!("{SEAM_ERROR_MESSAGE} (seam op: {op})"),
    )
}

/// A handle in rootshell's host socket fd table. Host fds are a
/// SEPARATE table from WASI filesystem fds — never pass one to the
/// other side's close.
pub type HostFd = i32;

#[derive(Clone, Copy)]
enum Family {
    V4,
    V6,
}

fn seam_socket(_family: Family) -> io::Result<HostFd> {
    Err(seam_error("socket"))
}

fn seam_connect(_fd: HostFd, _addr: &SocketAddr) -> io::Result<()> {
    Err(seam_error("connect"))
}

fn seam_recv(_fd: HostFd, _buf: &mut [u8]) -> io::Result<usize> {
    Err(seam_error("recv"))
}

fn seam_send(_fd: HostFd, _buf: &[u8]) -> io::Result<usize> {
    Err(seam_error("send"))
}

fn seam_shutdown(_fd: HostFd) -> io::Result<()> {
    Err(seam_error("shutdown"))
}

fn seam_close(_fd: HostFd) -> io::Result<()> {
    Err(seam_error("close"))
}

// ---------------------------------------------------------------------------
// HostStream — the TcpStream shape.
// ---------------------------------------------------------------------------

/// A connected host socket, bound to the `TcpStream` name in
/// provider.rs on WASI. Unbuffered: every write goes straight to
/// the seam, so `poll_flush` has nothing to do by construction
/// (the same contract as tokio's TcpStream, whose flush is also a
/// no-op). Reads and writes delegate to the seam and surface its
/// error the moment the ABI is exercised before being bound.
pub struct HostStream {
    fd: HostFd,
    remote: SocketAddr,
}

impl HostStream {
    /// Connect to `addr`. Mirrors tokio TcpStream::connect
    /// (async, one-shot).
    pub async fn connect(addr: SocketAddr) -> io::Result<HostStream> {
        let family = if addr.is_ipv4() {
            Family::V4
        } else {
            Family::V6
        };
        let fd = seam_socket(family)?;
        seam_connect(fd, &addr)?;
        Ok(HostStream { fd, remote: addr })
    }

    /// The address this stream connected to — known locally from
    /// the connect call, no host round-trip needed.
    pub fn peer_addr(&self) -> io::Result<SocketAddr> {
        Ok(self.remote)
    }
}

impl std::fmt::Debug for HostStream {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("HostStream")
            .field("fd", &self.fd)
            .field("remote", &self.remote)
            .finish()
    }
}

impl AsyncRead for HostStream {
    fn poll_read(
        self: Pin<&mut Self>,
        _cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        match seam_recv(self.fd, buf.initialize_unfilled()) {
            Ok(n) => {
                buf.advance(n);
                Poll::Ready(Ok(()))
            }
            Err(e) => Poll::Ready(Err(e)),
        }
    }
}

impl AsyncWrite for HostStream {
    fn poll_write(
        self: Pin<&mut Self>,
        _cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        Poll::Ready(seam_send(self.fd, buf))
    }

    fn poll_flush(
        self: Pin<&mut Self>,
        _cx: &mut Context<'_>,
    ) -> Poll<io::Result<()>> {
        Poll::Ready(Ok(()))
    }

    fn poll_shutdown(
        self: Pin<&mut Self>,
        _cx: &mut Context<'_>,
    ) -> Poll<io::Result<()>> {
        Poll::Ready(seam_shutdown(self.fd))
    }
}

impl Drop for HostStream {
    fn drop(&mut self) {
        let _ = seam_close(self.fd);
    }
}
'''

RAFIBOOT_NET_RS = r'''//! rafiboot transport seam for the anisette provisioning
//! WebSocket (stage 18) — the module ci/patch_tls_prep.py's B2
//! helper (`rafiboot_ws`, appended to this directory's mod.rs)
//! is written against. Contract, from that patcher's header:
//!
//! ```text
//! pub struct HostStream;  // tokio AsyncRead + AsyncWrite + Unpin
//! pub async fn connect_stream(host: &str, port: u16)
//!     -> std::io::Result<HostStream>;            // plain bytes
//! pub async fn connect_tls_stream(host: &str, port: u16)
//!     -> std::io::Result<HostStream>;            // host TLS
//!     // (rootshell tls_connect_host); Err with
//!     // ErrorKind::Unsupported when host TLS is unavailable,
//!     // which selects the in-wasm rustls fallback in the helper.
//! ```
//!
//! The streams are rooted in rootshell's HOST socket ABI (TCP /
//! TLS / DNS in a host fd table separate from WASI filesystem
//! fds — the only networking a wasip1 program in rootshell has;
//! vanilla WASI P1 cannot create sockets at all). Everything
//! structural is real code: the type, the AsyncRead/AsyncWrite
//! implementations, the connect flows. The ONE deferred piece is
//! the FFI binding itself: the exact rootshell host-ABI
//! signatures are not yet verified, so each seam function below
//! currently returns the named seam error. A connection attempt
//! therefore fails LOUDLY at runtime — an io::Error naming the
//! unbound seam and the operation — and never silently succeeds.
//! Binding the ABI later means replacing the bodies in the SEAM
//! section only; nothing above it changes. This module mirrors
//! ci/patch_hyper_util_transport.py's wasi_host.rs in the patched
//! hyper-util copy and idevice's wasi_host.rs — the same seam,
//! one per crate that needs a socket type, until the ABI binding
//! stage unifies them.

use std::io;
use std::net::SocketAddr;
use std::pin::Pin;
use std::task::{Context, Poll};

use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};

// ---------------------------------------------------------------------------
// SEAM — the deferred rootshell host-ABI binding.
//
// One function per host operation the provisioning socket needs.
// Every body is deliberately the same one-line refusal until the
// ABI signatures are verified and bound: `seam_error` names the
// seam and the operation, so the first real connection attempt
// in CI / on device reports exactly which operation was reached.
// ---------------------------------------------------------------------------

/// The one error every unbound seam operation returns. Tests and
/// log readers can match on this prefix.
pub const SEAM_ERROR_MESSAGE: &str =
    "rafiboot transport seam: host socket ABI not yet bound";

fn seam_error(op: &'static str) -> io::Error {
    io::Error::new(
        io::ErrorKind::Unsupported,
        format!("{SEAM_ERROR_MESSAGE} (seam op: {op})"),
    )
}

/// A handle in rootshell's host socket fd table. Host fds are a
/// SEPARATE table from WASI filesystem fds — never pass one to
/// the other side's close.
pub type HostFd = i32;

#[derive(Clone, Copy)]
enum Family {
    V4,
    V6,
}

/// Name resolution is a seam operation: rootshell's host ABI
/// resolves names, and wasm32-wasip1 has no getaddrinfo path of
/// its own.
fn seam_resolve_host(
    _host: &str,
    _port: u16,
) -> io::Result<Vec<SocketAddr>> {
    Err(seam_error("resolve_host"))
}

fn seam_socket(_family: Family) -> io::Result<HostFd> {
    Err(seam_error("socket"))
}

fn seam_connect(_fd: HostFd, _addr: &SocketAddr) -> io::Result<()> {
    Err(seam_error("connect"))
}

/// Host TLS (rootshell `tls_connect_host`): the host performs
/// the TLS handshake and hands back a connected host fd. Until
/// the ABI is bound this returns the seam error with
/// ErrorKind::Unsupported, which is exactly the helper's signal
/// to fall back to its in-wasm rustls wrap.
fn seam_tls_connect_host(_host: &str, _port: u16) -> io::Result<HostFd> {
    Err(seam_error("tls_connect_host"))
}

fn seam_recv(_fd: HostFd, _buf: &mut [u8]) -> io::Result<usize> {
    Err(seam_error("recv"))
}

fn seam_send(_fd: HostFd, _buf: &[u8]) -> io::Result<usize> {
    Err(seam_error("send"))
}

fn seam_shutdown(_fd: HostFd) -> io::Result<()> {
    Err(seam_error("shutdown"))
}

fn seam_close(_fd: HostFd) -> io::Result<()> {
    Err(seam_error("close"))
}

// ---------------------------------------------------------------------------
// HostStream — a connected host socket.
// ---------------------------------------------------------------------------

/// A connected host socket. Unbuffered: every write goes
/// straight to the seam, so `poll_flush` has nothing to do by
/// construction. Reads and writes delegate to the seam and
/// surface its error the moment the ABI is exercised before
/// being bound.
pub struct HostStream {
    fd: HostFd,
    remote: SocketAddr,
}

impl HostStream {
    fn from_connected(fd: HostFd, remote: SocketAddr) -> HostStream {
        HostStream { fd, remote }
    }

    /// The address this stream connected to — known locally from
    /// the connect call, no host round-trip needed.
    pub fn peer_addr(&self) -> io::Result<SocketAddr> {
        Ok(self.remote)
    }
}

impl std::fmt::Debug for HostStream {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("HostStream")
            .field("fd", &self.fd)
            .field("remote", &self.remote)
            .finish()
    }
}

impl AsyncRead for HostStream {
    fn poll_read(
        self: Pin<&mut Self>,
        _cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        match seam_recv(self.fd, buf.initialize_unfilled()) {
            Ok(n) => {
                buf.advance(n);
                Poll::Ready(Ok(()))
            }
            Err(e) => Poll::Ready(Err(e)),
        }
    }
}

impl AsyncWrite for HostStream {
    fn poll_write(
        self: Pin<&mut Self>,
        _cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        Poll::Ready(seam_send(self.fd, buf))
    }

    fn poll_flush(
        self: Pin<&mut Self>,
        _cx: &mut Context<'_>,
    ) -> Poll<io::Result<()>> {
        Poll::Ready(Ok(()))
    }

    fn poll_shutdown(
        self: Pin<&mut Self>,
        _cx: &mut Context<'_>,
    ) -> Poll<io::Result<()>> {
        Poll::Ready(seam_shutdown(self.fd))
    }
}

impl Drop for HostStream {
    fn drop(&mut self) {
        let _ = seam_close(self.fd);
    }
}

/// Plain byte stream to `host`:`port` through the host socket
/// ABI: resolve, open, connect — in that order, each step a seam
/// operation.
pub async fn connect_stream(host: &str, port: u16) -> io::Result<HostStream> {
    let addr = seam_resolve_host(host, port)?
        .into_iter()
        .next()
        .ok_or_else(|| {
            io::Error::new(
                io::ErrorKind::NotFound,
                format!("rafiboot_net: host {host:?} resolved to no addresses"),
            )
        })?;
    let family = if addr.is_ipv4() {
        Family::V4
    } else {
        Family::V6
    };
    let fd = seam_socket(family)?;
    seam_connect(fd, &addr)?;
    Ok(HostStream::from_connected(fd, addr))
}

/// TLS stream to `host`:`port` with the handshake performed by
/// the HOST (rootshell `tls_connect_host`). The peer address is
/// not known locally on this path — the host owns resolution and
/// connection — so the stream records the unspecified address of
/// the requested port; `peer_addr` on a host-TLS stream is
/// informational only until the ABI binding can report the real
/// peer.
pub async fn connect_tls_stream(
    host: &str,
    port: u16,
) -> io::Result<HostStream> {
    let fd = seam_tls_connect_host(host, port)?;
    let remote = SocketAddr::from(([0, 0, 0, 0], port));
    Ok(HostStream::from_connected(fd, remote))
}
'''

SEAM_ERROR_TEXT = "rafiboot transport seam: host socket ABI not yet bound"

# ------------------------------------------------------------ idevice

WASIP1_TABLE_HEADER = \
    "[target.'cfg(all(target_arch = \"wasm32\", target_os = \"wasi\"))'" \
    ".dependencies]"

IDEVICE_MANIFEST_BLOCK = """# wasm32-wasip1 (rafiboot stage 18): lib.rs's `time` module routes
# to wasmtimer on EVERY wasm32 target, but the entry above only
# reaches the graph through the browser-oriented `wasm` feature
# (getrandom js / wasm-bindgen — not usable in rootshell). On
# wasip1 wasmtimer is therefore linked unconditionally: same
# version + feature selection as the entry above, no `wasm`
# feature involved. Other targets are untouched: wasm32-unknown-
# unknown keeps the optional, feature-gated entry, and native
# targets match neither table.
[target.'cfg(all(target_arch = "wasm32", target_os = "wasi"))'.dependencies]
wasmtimer = { version = "0.4", default-features = false, features = [
  "tokio",
] }

"""

PROVIDER_IMPORT_OLD = """#[cfg(feature = "tcp")]
use tokio::net::TcpStream;
"""
PROVIDER_IMPORT_NEW = """#[cfg(all(feature = "tcp", not(target_os = "wasi")))]
use tokio::net::TcpStream;
#[cfg(all(feature = "tcp", target_os = "wasi"))]
use crate::wasi_host::HostStream as TcpStream;
"""

PROVIDER_CONNECT_OLD = \
    "tokio::net::TcpStream::connect((*self, port)).await?"
PROVIDER_CONNECT_NEW = \
    "TcpStream::connect(std::net::SocketAddr::new(*self, port)).await?"


def patch_idevice_manifest(text, path):
    if WASIP1_TABLE_HEADER in text:
        fail("%s: wasip1 table already present but the tree is"
             " not in the verified patched state — partial"
             " stage-18 state; refusing to guess" % path)
    if "wasmtimer" not in text:
        fail("%s: no wasmtimer entry at all — this is not the"
             " idevice 0.1.63 manifest shape this patcher was"
             " written against" % path)
    return replace_once(text, "[dev-dependencies]",
                        IDEVICE_MANIFEST_BLOCK + "[dev-dependencies]",
                        path)


def verify_idevice_manifest(text, path):
    if text.count(WASIP1_TABLE_HEADER) != 1:
        fail("%s: wasip1 wasmtimer table missing or duplicated"
             % path)
    require(text, 'wasmtimer = { version = "0.4",'
            ' default-features = false, features = [\n  "tokio",\n] }',
            path)


def patch_idevice_lib(text, path):
    return replace_once(
        text, "pub mod provider;\n",
        "pub mod provider;\n"
        "#[cfg(target_os = \"wasi\")]\n"
        "pub(crate) mod wasi_host;\n", path)


def verify_idevice_lib(text, path):
    require(text, "#[cfg(target_os = \"wasi\")]\n"
            "pub(crate) mod wasi_host;", path)


def patch_idevice_provider(text, path):
    text = replace_once(text, PROVIDER_IMPORT_OLD,
                        PROVIDER_IMPORT_NEW, path)
    text = replace_once(text, PROVIDER_CONNECT_OLD,
                        PROVIDER_CONNECT_NEW, path)
    return text


def verify_idevice_provider(text, path):
    require(text, PROVIDER_IMPORT_NEW, path)
    require(text, PROVIDER_CONNECT_NEW, path)
    forbid(text, PROVIDER_CONNECT_OLD, path)


# ------------------------------------------------------------ isideload

RSA_SPEC_OLD = 'rsa = { version = "0.9.10" }'
RSA_SPEC_NEW = 'rsa = { version = "0.9.10", features = ["sha2"] }'

CERT_RCGEN_IMPORT_OLD = \
    "use rcgen::{CertificateParams, DistinguishedName, DnType," \
    " KeyPair, PKCS_RSA_SHA256};\n"
CERT_RCGEN_IMPORT_NEW = """use rcgen::{
    CertificateParams, DistinguishedName, DnType, PKCS_RSA_SHA256, PublicKeyData,
    SignatureAlgorithm, SigningKey,
};
"""

CERT_RSA_IMPORT_OLD = """use rsa::{
    RsaPrivateKey,
    pkcs1::EncodeRsaPublicKey,
    pkcs8::{DecodePrivateKey, EncodePrivateKey, LineEnding},
};
"""
CERT_RSA_IMPORT_NEW = """use rsa::{
    RsaPrivateKey,
    pkcs1::EncodeRsaPublicKey,
    pkcs1v15::Pkcs1v15Sign,
    pkcs8::{DecodePrivateKey, EncodePrivateKey},
};
"""

CERT_SIGNER_BLOCK = """/// rafiboot stage 18: an `rcgen::SigningKey` over the pure-Rust
/// `rsa` crate, for CSR serialization without rcgen's `KeyPair`.
///
/// rcgen's `KeyPair` is gated behind its `crypto` feature, and
/// `crypto` is a hard compile_error! without one of rcgen's two
/// provider features — `ring` or `aws_lc_rs` (rcgen 0.14.8,
/// src/ring_like.rs) — both C providers that this build's port
/// patcher scrubs from every graph. rcgen's CSR serializer,
/// however, takes any `impl SigningKey` — a public trait with no
/// provider behind it — so the CSR is signed here instead: same
/// RSA key, same PKCS#1 v1.5 + SHA-256 signature, same CSR
/// shape; only the hand that signs changes. Signing failures map
/// to rcgen's RemoteKeyError, its designated variant for a key
/// operation performed outside rcgen.
struct RsaCsrSigner<'a> {
    private_key: &'a RsaPrivateKey,
    public_key_der: Vec<u8>,
}

impl PublicKeyData for RsaCsrSigner<'_> {
    fn der_bytes(&self) -> &[u8] {
        &self.public_key_der
    }

    fn algorithm(&self) -> &'static SignatureAlgorithm {
        &PKCS_RSA_SHA256
    }
}

impl SigningKey for RsaCsrSigner<'_> {
    fn sign(&self, msg: &[u8]) -> Result<Vec<u8>, rcgen::Error> {
        self.private_key
            .sign(Pkcs1v15Sign::new::<rsa::sha2::Sha256>(), msg)
            .map_err(|_| rcgen::Error::RemoteKeyError)
    }
}

"""

CERT_KEYPAIR_OLD = """        let subject_key = KeyPair::from_pkcs8_pem_and_sign_algo(
            &private_key.to_pkcs8_pem(LineEnding::LF)?,
            &PKCS_RSA_SHA256,
        )?;
"""
CERT_KEYPAIR_NEW = """        let subject_key = RsaCsrSigner {
            private_key,
            public_key_der: private_key
                .to_public_key()
                .to_pkcs1_der()?
                .as_bytes()
                .to_vec(),
        };
"""

APP_IMPORT_OLD = "use tokio::io::AsyncWriteExt;\n"

APP_CREATE_OLD = """                let mut file = tokio::fs::File::create(&alt_cert_path)
                    .await
                    .context(format!("Failed to create {}", cert_file_name))?;
                file.write_all(&p12_bytes)
                    .await
                    .context(format!("Failed to write {}", cert_file_name))?;
"""
APP_CREATE_NEW = """                let mut file = File::create(&alt_cert_path)
                    .context(format!("Failed to create {}", cert_file_name))?;
                std::io::Write::write_all(&mut file, &p12_bytes)
                    .context(format!("Failed to write {}", cert_file_name))?;
"""

APP_WRITE_OLD = """        tokio::fs::write(self.bundle.bundle_dir.join(ALT_PAIRING_FILE), sealed)
            .await
            .context(format!("Failed to write {}", ALT_PAIRING_FILE))?;
"""
APP_WRITE_NEW = """        std::fs::write(self.bundle.bundle_dir.join(ALT_PAIRING_FILE), sealed)
            .context(format!("Failed to write {}", ALT_PAIRING_FILE))?;
"""

SIDELOADER_OLD = \
    "&& let Err(e) = tokio::fs::remove_dir_all(signed_app_path).await"
SIDELOADER_NEW = \
    "&& let Err(e) = std::fs::remove_dir_all(signed_app_path)"


def patch_isideload_manifest(text, path):
    return replace_once(text, RSA_SPEC_OLD, RSA_SPEC_NEW, path)


def verify_isideload_manifest(text, path):
    require(text, RSA_SPEC_NEW, path)


def patch_cert_identity(text, path):
    text = replace_once(text, CERT_RCGEN_IMPORT_OLD,
                        CERT_RCGEN_IMPORT_NEW, path)
    text = replace_once(text, CERT_RSA_IMPORT_OLD,
                        CERT_RSA_IMPORT_NEW, path)
    text = replace_once(text, "impl CertificateIdentity {",
                        CERT_SIGNER_BLOCK + "impl CertificateIdentity {",
                        path)
    text = replace_once(text, CERT_KEYPAIR_OLD, CERT_KEYPAIR_NEW, path)
    return text


def verify_cert_identity(text, path):
    require(text, CERT_RCGEN_IMPORT_NEW, path)
    require(text, CERT_RSA_IMPORT_NEW, path)
    require(text, "struct RsaCsrSigner<'a> {", path)
    require(text, CERT_KEYPAIR_NEW, path)
    require(text, "params.serialize_request(&subject_key)?.pem()?", path)
    view = "\n".join(code_view_lines(text.splitlines()))
    if "KeyPair" in view:
        fail("%s: rcgen::KeyPair still named in code view — the"
             " CSR path is not fully on the SigningKey signer"
             % path)


def patch_application(text, path):
    text = replace_once(text, APP_IMPORT_OLD, "", path)
    text = replace_once(text, APP_CREATE_OLD, APP_CREATE_NEW, path)
    text = replace_once(text, APP_WRITE_OLD, APP_WRITE_NEW, path)
    return text


def verify_application(text, path):
    forbid(text, APP_IMPORT_OLD, path)
    require(text, APP_CREATE_NEW, path)
    require(text, APP_WRITE_NEW, path)


def patch_sideloader(text, path):
    return replace_once(text, SIDELOADER_OLD, SIDELOADER_NEW, path)


def verify_sideloader(text, path):
    require(text, SIDELOADER_NEW, path)
    forbid(text, SIDELOADER_OLD, path)


# ------------------------------------------------------------ audits


def audit_seam_file(text, path, contract_items):
    require(text, SEAM_ERROR_TEXT, path)
    view = "\n".join(code_view_lines(text.splitlines()))
    for banned in ("wasm_import_module", 'extern "C"'):
        if banned in view:
            fail("%s: seam file names %r in code view — the ABI"
                 " binding is a later stage and must not appear"
                 " here" % (path, banned))
    for item in contract_items:
        require(text, item, path)


IDEVICE_USBMUXD = os.path.join("idevice", "src", "usbmuxd", "mod.rs")
# Named frontier: (file -> exact expected tokio::net hit count
# in code view). See the header's Frontier paragraph.
FRONTIER_TOKIO_NET = {IDEVICE_USBMUXD: 2}


def audit_crates(root, texts):
    """Crate-wide shape audits on the would-be state. `texts`
    maps repo-relative paths to would-be contents for every
    file this patcher writes; any other .rs file is read from
    disk as-is."""
    # The frontier allowlist is only valid while the usbmuxd
    # module stays behind its feature gate in lib.rs.
    require(texts[IDEVICE_LIB],
            '#[cfg(feature = "usbmuxd")]\npub mod usbmuxd;',
            IDEVICE_LIB)
    frontier_hits = dict.fromkeys(FRONTIER_TOKIO_NET, 0)

    def view_of(rel):
        if rel in texts:
            text = texts[rel]
        else:
            text = read_file(os.path.join(root, rel))
        return code_view_lines(text.splitlines())

    for crate in ("idevice", "isideload"):
        src_root = os.path.join(root, crate, "src")
        for dirpath, _dirs, files in os.walk(src_root):
            for name in sorted(files):
                if not name.endswith(".rs"):
                    continue
                full = os.path.join(dirpath, name)
                rel = os.path.relpath(full, root)
                view = view_of(rel)
                for lineno, line in enumerate(view, 1):
                    if crate == "isideload" and "tokio::fs" in line:
                        fail("%s:%d: tokio::fs survives in code"
                             " view — tokio has no fs feature in"
                             " this graph" % (rel, lineno))
                    if crate == "idevice" and "tokio::net" in line:
                        if rel == IDEVICE_PROVIDER and \
                                line.strip() == \
                                "use tokio::net::TcpStream;":
                            continue
                        if rel in FRONTIER_TOKIO_NET:
                            frontier_hits[rel] += 1
                            continue
                        fail("%s:%d: unaccounted tokio::net in"
                             " code view — the only sanctioned"
                             " site is provider.rs's cfg-gated"
                             " import" % (rel, lineno))
    for rel, expected in FRONTIER_TOKIO_NET.items():
        if frontier_hits[rel] != expected:
            fail("%s: frontier tokio::net hit count is %d,"
                 " expected exactly %d — the feature-gated"
                 " usbmuxd shape changed; revisit this stage"
                 % (rel, frontier_hits[rel], expected))


def verify_all(root, texts):
    verify_idevice_manifest(texts[IDEVICE_MANIFEST],
                            IDEVICE_MANIFEST)
    verify_idevice_lib(texts[IDEVICE_LIB], IDEVICE_LIB)
    verify_idevice_provider(texts[IDEVICE_PROVIDER],
                            IDEVICE_PROVIDER)
    verify_isideload_manifest(texts[ISIDELOAD_MANIFEST],
                              ISIDELOAD_MANIFEST)
    verify_cert_identity(texts[ISIDELOAD_CERT], ISIDELOAD_CERT)
    verify_application(texts[ISIDELOAD_APP], ISIDELOAD_APP)
    verify_sideloader(texts[ISIDELOAD_SIDELOADER],
                      ISIDELOAD_SIDELOADER)
    audit_seam_file(texts[IDEVICE_WASI_HOST], IDEVICE_WASI_HOST,
                    ("pub struct HostStream {",
                     "pub async fn connect(",
                     "impl AsyncRead for HostStream",
                     "impl AsyncWrite for HostStream"))
    audit_seam_file(texts[ISIDELOAD_NET], ISIDELOAD_NET,
                    ("pub struct HostStream {",
                     "pub async fn connect_stream(",
                     "pub async fn connect_tls_stream("))
    audit_crates(root, texts)


# ------------------------------------------------------------ main


def main(argv):
    if len(argv) != 2:
        print("usage: patch_vendor_wasi.py <vendor-dir>",
              file=sys.stderr)
        return 3
    root = argv[1]
    paths = {}
    for rel in ALL_FILES + NEW_FILES:
        paths[rel] = os.path.join(root, rel)
    for rel in ALL_FILES:
        if not os.path.isfile(paths[rel]):
            print("ERROR: expected file missing: %s" % paths[rel],
                  file=sys.stderr)
            return 3
    try:
        texts = {rel: read_file(paths[rel]) for rel in ALL_FILES}
        for rel, body in ((IDEVICE_WASI_HOST, WASI_HOST_RS),
                          (ISIDELOAD_NET, RAFIBOOT_NET_RS)):
            if os.path.isfile(paths[rel]):
                texts[rel] = read_file(paths[rel])
                if texts[rel] != body:
                    fail("%s: seam file already exists with"
                         " different content — refusing to"
                         " overwrite an unknown seam" % rel)
            else:
                texts[rel] = body

        markers = {
            IDEVICE_MANIFEST:
                WASIP1_TABLE_HEADER in texts[IDEVICE_MANIFEST],
            IDEVICE_LIB:
                "pub(crate) mod wasi_host;" in texts[IDEVICE_LIB],
            IDEVICE_PROVIDER:
                "use crate::wasi_host::HostStream as TcpStream;"
                in texts[IDEVICE_PROVIDER],
            IDEVICE_WASI_HOST:
                os.path.isfile(paths[IDEVICE_WASI_HOST]),
            ISIDELOAD_MANIFEST:
                RSA_SPEC_NEW in texts[ISIDELOAD_MANIFEST],
            ISIDELOAD_CERT:
                "struct RsaCsrSigner" in texts[ISIDELOAD_CERT],
            ISIDELOAD_APP:
                "std::io::Write::write_all(&mut file,"
                " &p12_bytes)" in texts[ISIDELOAD_APP],
            ISIDELOAD_SIDELOADER:
                SIDELOADER_NEW in texts[ISIDELOAD_SIDELOADER],
            ISIDELOAD_NET:
                os.path.isfile(paths[ISIDELOAD_NET]),
        }
        if all(markers.values()):
            verify_all(root, texts)
            print("patch_vendor_wasi: already patched;"
                  " verification clean (%s)" % root)
            return 0
        if any(markers.values()):
            done = [rel for rel, ok in markers.items() if ok]
            fail("partial stage-18 state in %s (already"
                 " patched: %s) — refusing to guess; restore"
                 " pristine vendor trees, re-run"
                 " ci/patch_wasm_port.py, then this patcher"
                 % (root, ", ".join(sorted(done))))

        new = dict(texts)
        new[IDEVICE_MANIFEST] = patch_idevice_manifest(
            texts[IDEVICE_MANIFEST], IDEVICE_MANIFEST)
        new[IDEVICE_LIB] = patch_idevice_lib(
            texts[IDEVICE_LIB], IDEVICE_LIB)
        new[IDEVICE_PROVIDER] = patch_idevice_provider(
            texts[IDEVICE_PROVIDER], IDEVICE_PROVIDER)
        new[ISIDELOAD_MANIFEST] = patch_isideload_manifest(
            texts[ISIDELOAD_MANIFEST], ISIDELOAD_MANIFEST)
        new[ISIDELOAD_CERT] = patch_cert_identity(
            texts[ISIDELOAD_CERT], ISIDELOAD_CERT)
        new[ISIDELOAD_APP] = patch_application(
            texts[ISIDELOAD_APP], ISIDELOAD_APP)
        new[ISIDELOAD_SIDELOADER] = patch_sideloader(
            texts[ISIDELOAD_SIDELOADER], ISIDELOAD_SIDELOADER)
        verify_all(root, new)
        for rel in NEW_FILES:
            os.makedirs(os.path.dirname(paths[rel]),
                        exist_ok=True)
        for rel in ALL_FILES + NEW_FILES:
            write_file(paths[rel], new[rel])
        print("patch_vendor_wasi: vendored idevice + isideload"
              " patched for wasm32-wasip1 in %s (wasmtimer"
              " wasip1 table; provider TcpStream cfg-split over"
              " the wasi_host seam; rcgen KeyPair replaced by"
              " the rsa-crate SigningKey CSR signer + rsa sha2"
              " feature; tokio::fs sites moved to std::fs;"
              " rafiboot_net seam module written for the tls"
              " prep B2 rule)" % root)
        return 0
    except PatchFail as exc:
        print("ERROR: patch_vendor_wasi: %s" % exc,
              file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
