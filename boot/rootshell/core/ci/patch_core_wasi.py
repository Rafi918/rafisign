#!/usr/bin/env python3
# patch_core_wasi.py — stage 19: the siboot CORE CRATE made
# to compile for wasm32-wasip1.
#
# Why: CircleCI pipeline #7 (commit 8e5ed30) proved stage 18
# end to end — idevice 0.1.63 + isideload 0.2.22 compiled
# clean — then compilation entered the core crate
# (siboot v0.22.1, the copied minis crate) and stopped at
# the stage-19 Step-1 error (a capital-case #[path], fixed
# by ci/patch_case_paths.py in == overlay ==). With that
# fixed, a local `cargo check --target wasm32-wasip1` in the
# CI-mirroring graph enumerated the whole next wave BEFORE
# this patcher was written (37 errors; the E0599s at
# tunnel.rs:62/96 are cascades of the read_from_file errors
# and are not separate sites):
#
#   tokio::net (feature scrubbed by patch_wasm_port.py):
#     E0432 tunnel.rs:25, mobile.rs:26, preflight.rs:27
#       `use tokio::net::TcpStream;`
#     E0432 pairing.rs:33 `use tokio::net::TcpListener;`
#     E0432 (test modules) download.rs / mobile.rs /
#       preflight.rs `use tokio::net::TcpListener;`,
#       fake_iphone.rs `use tokio::net::TcpStream;`
#   tokio::process (feature scrubbed):
#     E0432 bridge.rs:27 `use tokio::process::Command;`
#   tokio::signal (feature scrubbed):
#     E0433 main.rs:399/407 `tokio::signal::ctrl_c()`
#   std::os::unix (does not exist on wasip1):
#     E0433 web.rs:142 PermissionsExt import +
#     E0599 web.rs:144 Permissions::mode
#   libc termios (absent from libc's wasip1 surface):
#     E0425 x25, all inside ui.rs's `mod term`
#       (termios / winsize / TIOCGWINSZ / tcgetattr /
#        tcsetattr / TCSANOW / ECHO / ICANON / …)
#   idevice API gated #[cfg(not(target_arch = "wasm32"))]:
#     E0599 pairing.rs:242 + tunnel.rs:207
#       RpPairingFile::read_from_file (and pairing.rs's
#       test at :890)
#   seam surface the test wave then named:
#     E0277 pairing tests bind "127.0.0.1:0" (&str) through
#       the production import; E0599 preflight.rs:811 (test)
#       TcpStream::set_linger.
#
# Fix shapes, each read from the real sources (the same
# discipline as stages 12/17/18 — cfg-split under the
# original name, seam types with named errors, twins whose
# behaviour is the native code's own fallback):
#
#   W1  src/rafiboot_net.rs (NEW, written whole by this
#       patcher): the transport seam — HostStream /
#       HostListener mirroring stage 18's idevice
#       wasi_host.rs, extended with connect-by-hostname
#       (mobile.rs probes "gsa.apple.com") and a listener
#       (pairing.rs's responder). Every host-ABI operation
#       returns the named seam error until the ABI binding
#       stage; no extern "C" / wasm_import_module (audit).
#       main.rs gains `mod rafiboot_net;`.
#   W2  Import cfg-splits under the SAME name: tunnel /
#       mobile / preflight / fake_iphone (TcpStream ->
#       HostStream on WASI), pairing (TcpListener ->
#       HostListener), and the three test-module listener
#       imports (download / mobile / preflight). No call
#       site moves.
#   W3  main.rs Ctrl-C: a crate-level `ctrl_c()` helper —
#       tokio::signal::ctrl_c() on non-WASI; on WASI a
#       future that never resolves (the host owns the run's
#       lifetime; there is no terminal signal to receive,
#       so the select arm truthfully never fires). Both
#       call sites keep their shape.
#   W4  RpPairingFile reading: pairing.rs gains
#       `read_pairing_file` — read_from_file on
#       non-wasm32; on wasm32 std::fs::read +
#       RpPairingFile::from_bytes, which is upstream's own
#       body for the method with the std reader (the split
#       is on target_arch, mirroring idevice's gate on the
#       method itself). Call sites: pairing.rs's
#       Identity::load, tunnel.rs's read_pairing, and
#       pairing.rs's test — same Result type, same errors.
#   W5  bridge.rs: the tokio::process import and Bridge::
#       call are cfg-gated to non-WASI; the WASI twin of
#       call returns BridgeError::Failed with the named
#       host-seam error (the bridge's tools are Open Minis
#       shell commands; in rootshell the HOST app performs
#       that role — there are no child processes). call_now
#       (std::process, fire-and-forget by contract on every
#       platform) is untouched: it compiles on wasip1 and
#       its spawn attempt simply fails there, as the
#       original code already discards.
#   W6  web.rs available(): the execute-bit check splits
#       #[cfg(unix)] / #[cfg(not(unix))] — the same split
#       saved.rs already makes for file modes in this
#       crate. WASI has no permission modes; a plain file
#       is all that can be asked.
#   W7  ui.rs `mod term`: cfg-gated to non-WASI, plus a
#       WASI twin module with the same public API whose
#       every answer is the answer the real module gives
#       for a terminal with no settings — start() false,
#       Keys::open() None, restore() a no-op, size() the
#       same env-or-(40, 24) fallback the real size() uses
#       when its ioctl has no answer. Callers already
#       handle that case on every path.
#
# Named frontier (compiles clean, runtime-deferred by
# design — NOT this stage's errors, recorded so nobody
# mistakes them for done): std::thread spawns (main.rs's
# stdin watcher, ui.rs's ticker, web.rs's server) and
# std::process in web.rs (minis-open) are Minis-host
# machinery; they compile on wasip1 (std provides both)
# and belong to the rootshell host-UX binding stage, like
# the seam's FFI bodies. web.rs's page server itself is
# left compiled for the same reason: ui.rs's page mode is
# wired through it, and replacing the UX is that stage's
# design, not a compile fix.
#
# Audit (verify_all, run on the would-be texts before any
# write): a code-view scan (comments/strings blanked) of
# every src/*.rs for tokio::net:: / tokio::process:: /
# tokio::signal:: / tokio::fs:: / std::os::unix. A hit is
# allowed ONLY inside a cfg span that guards it out of the
# WASI build (#[cfg(not(target_os = "wasi"))] items — the
# arms this patcher writes), inside a #[cfg(test)] span
# (test code never ships; the --all-targets gate proves
# it compiles through the seam aliases), or — for
# std::os::unix only — inside a #[cfg(unix)] span (the
# crate's own pre-existing splits in saved.rs / pairing.rs
# / fake_iphone.rs). Anything else fails loudly with
# file:line. The seam file is audited for the stage-12
# invariant: no extern "C", no wasm_import_module.
#
# Placement: this patcher runs as its own step
# (== core wasi patches ==) immediately before == build ==,
# after every earlier patcher, so its anchors are the
# final shapes (post port / executor / surgery / vendor /
# tls-prep). Idempotence follows the house pattern: all
# markers present -> verify + no-op; some -> fail (partial
# state, refusing to guess); none -> apply, verify, write.
# On any failure NOTHING is written.
#
# Exit codes: 0 ok / already patched, 2 patch failure
# (tree untouched), 3 usage / missing input.

import os
import re
import sys

# ------------------------------------------------------------ files

MAIN = os.path.join("src", "main.rs")
TUNNEL = os.path.join("src", "tunnel.rs")
MOBILE = os.path.join("src", "mobile.rs")
PREFLIGHT = os.path.join("src", "preflight.rs")
PAIRING = os.path.join("src", "pairing.rs")
BRIDGE = os.path.join("src", "bridge.rs")
WEB = os.path.join("src", "web.rs")
UI = os.path.join("src", "ui.rs")
DOWNLOAD = os.path.join("src", "download.rs")
FAKE_IPHONE = os.path.join("src", "fake_iphone.rs")
SEAM = os.path.join("src", "rafiboot_net.rs")

ALL_FILES = (MAIN, TUNNEL, MOBILE, PREFLIGHT, PAIRING,
             BRIDGE, WEB, UI, DOWNLOAD, FAKE_IPHONE)
NEW_FILES = (SEAM,)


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
    """Replace the ONE occurrence of `old`; fail loudly on
    zero or several — a duplicated anchor means the shape
    is not the one this patcher was written against."""
    n = text.count(old)
    if n != 1:
        fail("%s: anchor occurs %d time(s), expected exactly"
             " 1: %r" % (ctx, n, old[:90]))
    return text.replace(old, new)


def require(text, needle, ctx):
    if needle not in text:
        fail("%s: expected content missing: %r"
             % (ctx, needle[:90]))


def forbid(text, needle, ctx):
    if needle in text:
        fail("%s: forbidden content present: %r"
             % (ctx, needle[:90]))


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

RAFIBOOT_NET_RS = r'''//! rafiboot transport seam: host-socket stream + listener
//! types for wasm32-wasip1 (stage 19).
//!
//! siboot's tunnel / mobile / preflight / pairing modules are
//! written against `tokio::net::{TcpStream, TcpListener}`, and
//! tokio's "net" feature does not exist on wasm32-wasip1 (it is
//! outside tokio's WASI feature set; the port patcher scrubs
//! the `tokio/net` forward out of every graph). On WASI those
//! modules bind the names `TcpStream` / `TcpListener` to this
//! module's `HostStream` / `HostListener` instead, so the
//! call sites keep their original shape on every target.
//!
//! The types are the seam between siboot and rootshell's HOST
//! socket ABI (TCP in a host fd table separate from WASI
//! filesystem fds — the only networking a wasip1 program in
//! rootshell has; vanilla WASI P1 cannot create sockets at
//! all). Everything structural is real code: the types, the
//! AsyncRead/AsyncWrite implementations, the connect / bind /
//! accept flows. The ONE deferred piece is the FFI binding
//! itself: the exact rootshell host-ABI signatures are not
//! yet verified, so each seam function below currently
//! returns the named seam error. A connection attempt
//! therefore fails LOUDLY at runtime — an io::Error naming
//! the unbound seam and the operation — and never silently
//! succeeds. Binding the ABI later means replacing the
//! bodies in the SEAM section only; nothing above it
//! changes. This module mirrors idevice/src/wasi_host.rs
//! (stage 18) — the same seam, one per crate that needs a
//! socket type, until the ABI binding stage unifies them —
//! extended with the two shapes the core crate needs and
//! idevice does not: connect-by-hostname (mobile.rs's
//! reachability probe dials "gsa.apple.com") and a listener
//! (pairing.rs's pairing responder binds loopback).

use std::io;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};
use std::pin::Pin;
use std::task::{Context, Poll};

use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};

// ---------------------------------------------------------------------------
// SEAM — the deferred rootshell host-ABI binding.
//
// One function per host operation the core crate needs.
// Every body is deliberately the same one-line refusal until
// the ABI signatures are verified and bound: `seam_error`
// names the seam and the operation, so the first real
// connection attempt in CI / on device reports exactly
// which operation was reached.
// ---------------------------------------------------------------------------

/// The one error every unbound seam operation returns. Tests
/// and log readers can match on this prefix.
pub const SEAM_ERROR_MESSAGE: &str =
    "rafiboot transport seam: host socket ABI not yet bound";

fn seam_error(op: &'static str) -> io::Error {
    io::Error::new(
        io::ErrorKind::Unsupported,
        format!("{SEAM_ERROR_MESSAGE} (seam op: {op})"),
    )
}

/// A handle in rootshell's host socket fd table. Host fds
/// are a SEPARATE table from WASI filesystem fds — never
/// pass one to the other side's close.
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

fn seam_connect_host(
    _fd: HostFd,
    _host: &str,
    _port: u16,
) -> io::Result<SocketAddr> {
    Err(seam_error("connect_host"))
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

fn seam_bind(_fd: HostFd, _addr: &SocketAddr) -> io::Result<()> {
    Err(seam_error("bind"))
}

fn seam_listen(_fd: HostFd) -> io::Result<()> {
    Err(seam_error("listen"))
}

fn seam_accept(_fd: HostFd) -> io::Result<(HostFd, SocketAddr)> {
    Err(seam_error("accept"))
}

// ---------------------------------------------------------------------------
// Connect targets — the shapes siboot's call sites pass to
// TcpStream::connect: a SocketAddr (tunnel, preflight,
// mobile), an (IpAddr, port) pair (tunnel's listener dial),
// and a (hostname, port) pair (mobile's probe of Apple's
// sign-in server). tokio takes all of them through
// ToSocketAddrs; the seam takes them through this trait so
// every call site keeps its exact argument.
// ---------------------------------------------------------------------------

pub enum ConnectRequest {
    Addr(SocketAddr),
    Host(String, u16),
}

pub trait ConnectTarget {
    fn into_request(self) -> ConnectRequest;
}

impl ConnectTarget for SocketAddr {
    fn into_request(self) -> ConnectRequest {
        ConnectRequest::Addr(self)
    }
}

impl ConnectTarget for (IpAddr, u16) {
    fn into_request(self) -> ConnectRequest {
        ConnectRequest::Addr(SocketAddr::new(self.0, self.1))
    }
}

impl ConnectTarget for (Ipv4Addr, u16) {
    fn into_request(self) -> ConnectRequest {
        ConnectRequest::Addr(SocketAddr::new(IpAddr::V4(self.0), self.1))
    }
}

impl ConnectTarget for (Ipv6Addr, u16) {
    fn into_request(self) -> ConnectRequest {
        ConnectRequest::Addr(SocketAddr::new(IpAddr::V6(self.0), self.1))
    }
}

impl ConnectTarget for (&str, u16) {
    fn into_request(self) -> ConnectRequest {
        ConnectRequest::Host(self.0.to_string(), self.1)
    }
}

impl ConnectTarget for (String, u16) {
    fn into_request(self) -> ConnectRequest {
        ConnectRequest::Host(self.0, self.1)
    }
}

/// Bind targets: the shapes pairing.rs passes to
/// TcpListener::bind — a (host, port) pair naming loopback
/// in production, and a literal "127.0.0.1:0" string in the
/// tests. Fallible because of the string shape: tokio would
/// resolve a hostname through DNS, but no call site binds
/// one, so the seam accepts only a literal IP address and
/// refuses anything else instead of guessing.
pub trait BindTarget {
    fn into_addr(self) -> io::Result<SocketAddr>;
}

impl BindTarget for SocketAddr {
    fn into_addr(self) -> io::Result<SocketAddr> {
        Ok(self)
    }
}

impl BindTarget for (IpAddr, u16) {
    fn into_addr(self) -> io::Result<SocketAddr> {
        Ok(SocketAddr::new(self.0, self.1))
    }
}

impl BindTarget for (Ipv4Addr, u16) {
    fn into_addr(self) -> io::Result<SocketAddr> {
        Ok(SocketAddr::new(IpAddr::V4(self.0), self.1))
    }
}

impl BindTarget for (Ipv6Addr, u16) {
    fn into_addr(self) -> io::Result<SocketAddr> {
        Ok(SocketAddr::new(IpAddr::V6(self.0), self.1))
    }
}

impl BindTarget for &str {
    fn into_addr(self) -> io::Result<SocketAddr> {
        self.parse().map_err(|e| {
            io::Error::new(
                io::ErrorKind::InvalidInput,
                format!(
                    "rafiboot transport seam: bind target {self:?} is not a \
                     literal IP address: {e}"
                ),
            )
        })
    }
}

// ---------------------------------------------------------------------------
// HostStream — the TcpStream shape.
// ---------------------------------------------------------------------------

/// A connected host socket, bound to the `TcpStream` name in
/// tunnel.rs / mobile.rs / preflight.rs on WASI. Unbuffered:
/// every write goes straight to the seam, so `poll_flush`
/// has nothing to do by construction (the same contract as
/// tokio's TcpStream, whose flush is also a no-op). Reads
/// and writes delegate to the seam and surface its error
/// the moment the ABI is exercised before being bound.
pub struct HostStream {
    fd: HostFd,
    remote: Option<SocketAddr>,
}

impl HostStream {
    /// Connect to `target`. Mirrors tokio TcpStream::connect
    /// (async, one-shot).
    pub async fn connect<A: ConnectTarget>(
        target: A,
    ) -> io::Result<HostStream> {
        match target.into_request() {
            ConnectRequest::Addr(addr) => {
                let family = if addr.is_ipv4() {
                    Family::V4
                } else {
                    Family::V6
                };
                let fd = seam_socket(family)?;
                seam_connect(fd, &addr)?;
                Ok(HostStream {
                    fd,
                    remote: Some(addr),
                })
            }
            ConnectRequest::Host(host, port) => {
                let fd = seam_socket(Family::V4)?;
                let addr = seam_connect_host(fd, &host, port)?;
                Ok(HostStream {
                    fd,
                    remote: Some(addr),
                })
            }
        }
    }

    /// The address this stream connected to — known locally
    /// from the connect call, no host round-trip needed. A
    /// stream the host resolved from a hostname reports the
    /// address the seam returned for it.
    pub fn peer_addr(&self) -> io::Result<SocketAddr> {
        self.remote.ok_or_else(|| seam_error("peer_addr"))
    }

    /// Mirrors tokio TcpStream::set_linger. The one call
    /// site (preflight's test fake) discards the result with
    /// `let _ =` — the setting is best-effort there by
    /// design, and the seam's refusal surfaces the same way.
    pub fn set_linger(
        &self,
        _dur: Option<std::time::Duration>,
    ) -> io::Result<()> {
        Err(seam_error("set_linger"))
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

// ---------------------------------------------------------------------------
// HostListener — the TcpListener shape.
// ---------------------------------------------------------------------------

/// A bound host listener, bound to the `TcpListener` name in
/// pairing.rs on WASI. The local address is the one `bind`
/// was given, known locally (pairing.rs binds port 0 — "a
/// port the system picks"; which port the host picked is
/// part of the ABI binding, and until then `accept` is
/// where the unbound seam reports itself).
pub struct HostListener {
    fd: HostFd,
    local: SocketAddr,
}

impl HostListener {
    /// Bind + listen. Mirrors tokio TcpListener::bind
    /// (async, one-shot).
    pub async fn bind<A: BindTarget>(
        target: A,
    ) -> io::Result<HostListener> {
        let addr = target.into_addr()?;
        let family = if addr.is_ipv4() {
            Family::V4
        } else {
            Family::V6
        };
        let fd = seam_socket(family)?;
        seam_bind(fd, &addr)?;
        seam_listen(fd)?;
        Ok(HostListener { fd, local: addr })
    }

    /// The address given to `bind`, known locally.
    pub fn local_addr(&self) -> io::Result<SocketAddr> {
        Ok(self.local)
    }

    /// Accept one connection. Mirrors tokio
    /// TcpListener::accept.
    pub async fn accept(&self) -> io::Result<(HostStream, SocketAddr)> {
        let (fd, peer) = seam_accept(self.fd)?;
        Ok((
            HostStream {
                fd,
                remote: Some(peer),
            },
            peer,
        ))
    }
}

impl std::fmt::Debug for HostListener {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("HostListener")
            .field("fd", &self.fd)
            .field("local", &self.local)
            .finish()
    }
}

impl Drop for HostListener {
    fn drop(&mut self) {
        let _ = seam_close(self.fd);
    }
}
'''

# ------------------------------------------------------------ twin texts

CTRL_C_HELPERS = '''/// Ctrl-C, awaited at the two places the run can be stopped
/// from the terminal. tokio's "signal" feature is outside
/// tokio's WASI feature set, so on WASI — where the host owns
/// the run's lifetime and there is no terminal signal to
/// receive — the same future simply never resolves: the
/// select arm never fires and the watcher task never stops
/// the run, which is the truthful behaviour for that host.
#[cfg(not(target_os = "wasi"))]
async fn ctrl_c() -> std::io::Result<()> {
    tokio::signal::ctrl_c().await
}

/// Ctrl-C, awaited at the two places the run can be stopped
/// from the terminal. tokio's "signal" feature is outside
/// tokio's WASI feature set, so on WASI — where the host owns
/// the run's lifetime and there is no terminal signal to
/// receive — the same future simply never resolves: the
/// select arm never fires and the watcher task never stops
/// the run, which is the truthful behaviour for that host.
#[cfg(target_os = "wasi")]
async fn ctrl_c() -> std::io::Result<()> {
    std::future::pending().await
}

'''

PAIRING_HELPERS = '''/// Read a saved pairing file. idevice's own
/// `RpPairingFile::read_from_file` is gated
/// `#[cfg(not(target_arch = "wasm32"))]` — it reads through
/// tokio::fs, which tokio's WASI feature set does not have —
/// so on wasm32 the same work is spelled out here: read the
/// bytes with std::fs, then `RpPairingFile::from_bytes`,
/// which is exactly upstream's own body with the std reader.
/// The split is on target_arch, mirroring idevice's gate on
/// the method itself.
#[cfg(not(target_arch = "wasm32"))]
pub(crate) async fn read_pairing_file(
    path: impl AsRef<Path>,
) -> std::result::Result<RpPairingFile, idevice::IdeviceError> {
    RpPairingFile::read_from_file(path).await
}

/// Read a saved pairing file. idevice's own
/// `RpPairingFile::read_from_file` is gated
/// `#[cfg(not(target_arch = "wasm32"))]` — it reads through
/// tokio::fs, which tokio's WASI feature set does not have —
/// so on wasm32 the same work is spelled out here: read the
/// bytes with std::fs, then `RpPairingFile::from_bytes`,
/// which is exactly upstream's own body with the std reader.
/// The split is on target_arch, mirroring idevice's gate on
/// the method itself.
#[cfg(target_arch = "wasm32")]
pub(crate) async fn read_pairing_file(
    path: impl AsRef<Path>,
) -> std::result::Result<RpPairingFile, idevice::IdeviceError> {
    let bytes = std::fs::read(path)?;
    RpPairingFile::from_bytes(&bytes)
}

'''

BRIDGE_TWIN = '''
    /// Run `tool args… --compact` and return the envelope's `data`.
    ///
    /// The WASI twin: tokio's "process" feature is outside
    /// tokio's WASI feature set, and the rootshell Wasm host
    /// has no child processes at all — the bridge's tools are
    /// Open Minis shell commands, and in rootshell the HOST
    /// app performs that role itself (it is the app that
    /// advertises the pairable host). Until the host binding
    /// for this exists, every call fails loudly with the
    /// named seam error instead of pretending a tool ran.
    #[cfg(target_os = "wasi")]
    pub async fn call(&self, tool: &str, _args: &[&str]) -> Result<Value, BridgeError> {
        Err(BridgeError::Failed(format!(
            "rafiboot host seam: the Minis bridge tool {tool} cannot run in the \\
             rootshell Wasm host (no child processes); the rootshell host \\
             performs this role itself"
        )))
    }
'''

TERM_TWIN = '''
/// The terminal itself: its size, its modes, and keys one at a time.
///
/// The WASI twin of the module above: libc's termios surface
/// does not exist on wasm32-wasip1, and the rootshell host
/// has no terminal whose modes could be set. Every answer
/// this twin gives is the answer the real module gives for a
/// terminal with no settings — the case its callers already
/// handle on every path: `start` is false, `Keys::open` is
/// None, `restore` has nothing to restore, and `size` is
/// the same env-or-(40, 24) fallback the real module uses
/// when its ioctl has no answer.
#[cfg(target_os = "wasi")]
mod term {
    use super::Key;

    /// Columns and rows. Without an answer, an iPhone's
    /// upright: the fallback half of the real module's size.
    pub fn size() -> (usize, usize) {
        let env = |key: &str| {
            std::env::var(key)
                .ok()
                .and_then(|v| v.parse::<usize>().ok())
                .filter(|n| *n > 0)
        };
        (env("COLUMNS").unwrap_or(40), env("LINES").unwrap_or(24))
    }

    pub fn write(text: &str) {
        use std::io::Write;
        let mut out = std::io::stdout().lock();
        let _ = out.write_all(text.as_bytes());
        let _ = out.flush();
    }

    /// False when the terminal has no settings to change —
    /// in this host, always.
    pub fn start() -> bool {
        false
    }

    /// The settings as they were: nothing was ever saved in
    /// this host, so nothing to restore.
    pub fn restore() {}

    /// Keys one at a time: never opens in this host, so the
    /// questions are answered through the callers' other
    /// paths, exactly as when a terminal has no settings.
    pub struct Keys;

    impl Keys {
        pub fn open() -> Option<Keys> {
            None
        }

        pub fn next(&mut self) -> Key {
            Key::End
        }
    }
}
'''

TCPSTREAM_SPLIT = '''#[cfg(not(target_os = "wasi"))]
use tokio::net::TcpStream;
#[cfg(target_os = "wasi")]
use crate::rafiboot_net::HostStream as TcpStream;'''

TCPLISTENER_SPLIT = '''#[cfg(not(target_os = "wasi"))]
use tokio::net::TcpListener;
#[cfg(target_os = "wasi")]
use crate::rafiboot_net::HostListener as TcpListener;'''

TEST_TCPLISTENER_SPLIT = '''    #[cfg(not(target_os = "wasi"))]
    use tokio::net::TcpListener;
    #[cfg(target_os = "wasi")]
    use crate::rafiboot_net::HostListener as TcpListener;'''

# ------------------------------------------------------------ transforms


def patch_main(text):
    text = replace_once(
        text,
        "mod rafiboot_rt;\nmod account;",
        "mod rafiboot_rt;\nmod rafiboot_net;\nmod account;",
        MAIN + " mod decl")
    text = replace_once(
        text,
        "fn main() -> ExitCode {",
        CTRL_C_HELPERS + "fn main() -> ExitCode {",
        MAIN + " ctrl_c helper")
    text = replace_once(
        text,
        "if tokio::signal::ctrl_c().await.is_ok() {",
        "if ctrl_c().await.is_ok() {",
        MAIN + " ctrl_c site 1")
    text = replace_once(
        text,
        '_ = tokio::signal::ctrl_c() => Err(Fail::by_user('
        '"Stopped with Ctrl-C.")),',
        '_ = ctrl_c() => Err(Fail::by_user('
        '"Stopped with Ctrl-C.")),',
        MAIN + " ctrl_c site 2")
    return text


def patch_tunnel(text):
    text = replace_once(
        text,
        "use tokio::net::TcpStream;\nuse tokio::time::timeout;",
        TCPSTREAM_SPLIT + "\nuse tokio::time::timeout;",
        TUNNEL + " import")
    text = replace_once(
        text,
        "    RpPairingFile::read_from_file(path).await"
        ".map_err(|e| {",
        "    crate::pairing::read_pairing_file(path).await"
        ".map_err(|e| {",
        TUNNEL + " read_pairing")
    return text


def patch_mobile(text):
    text = replace_once(
        text,
        "use tokio::net::TcpStream;\nuse tokio::time::timeout;",
        TCPSTREAM_SPLIT + "\nuse tokio::time::timeout;",
        MOBILE + " import")
    text = replace_once(
        text,
        "    use std::sync::Arc;\n    use tokio::net::TcpListener;",
        "    use std::sync::Arc;\n" + TEST_TCPLISTENER_SPLIT,
        MOBILE + " test import")
    return text


def patch_preflight(text):
    text = replace_once(
        text,
        "use tokio::net::TcpStream;\nuse tokio::task::JoinSet;",
        TCPSTREAM_SPLIT + "\nuse tokio::task::JoinSet;",
        PREFLIGHT + " import")
    text = replace_once(
        text,
        "    use tokio::io::{AsyncReadExt, AsyncWriteExt};\n"
        "    use tokio::net::TcpListener;",
        "    use tokio::io::{AsyncReadExt, AsyncWriteExt};\n"
        + TEST_TCPLISTENER_SPLIT,
        PREFLIGHT + " test import")
    return text


def patch_pairing(text):
    text = replace_once(
        text,
        "use tokio::net::TcpListener;\n"
        "use tokio::sync::{mpsc, oneshot};",
        TCPLISTENER_SPLIT + "\nuse tokio::sync::{mpsc, oneshot};",
        PAIRING + " import")
    text = replace_once(
        text,
        "impl Identity {",
        PAIRING_HELPERS + "impl Identity {",
        PAIRING + " helper")
    text = replace_once(
        text,
        "        let file = match RpPairingFile::"
        "read_from_file(path).await {",
        "        let file = match read_pairing_file(path)"
        ".await {",
        PAIRING + " Identity::load")
    text = replace_once(
        text,
        "        let saved = RpPairingFile::read_from_file("
        "home.join(\"rp_pairing_file.plist\"))",
        "        let saved = read_pairing_file("
        "home.join(\"rp_pairing_file.plist\"))",
        PAIRING + " test read")
    return text


def patch_bridge(text):
    text = replace_once(
        text,
        "use tokio::process::Command;",
        '#[cfg(not(target_os = "wasi"))]\n'
        "use tokio::process::Command;",
        BRIDGE + " import")
    text = replace_once(
        text,
        "    /// Run `tool args… --compact` and return the"
        " envelope's `data`.\n"
        "    pub async fn call(&self, tool: &str, args: &[&str])"
        " -> Result<Value, BridgeError> {",
        "    /// Run `tool args… --compact` and return the"
        " envelope's `data`.\n"
        '    #[cfg(not(target_os = "wasi"))]\n'
        "    pub async fn call(&self, tool: &str, args: &[&str])"
        " -> Result<Value, BridgeError> {",
        BRIDGE + " call cfg")
    text = replace_once(
        text,
        "        parse_envelope(&out.stdout, &out.stderr)\n"
        "    }\n"
        "\n"
        "    /// The same, blocking and fire-and-forget: for a"
        " guard's `Drop`, where",
        "        parse_envelope(&out.stdout, &out.stderr)\n"
        "    }\n"
        + BRIDGE_TWIN +
        "\n"
        "    /// The same, blocking and fire-and-forget: for a"
        " guard's `Drop`, where",
        BRIDGE + " call twin")
    return text


def patch_web(text):
    old = """        std::env::split_paths(&path).any(|dir| {
            use std::os::unix::fs::PermissionsExt;
            std::fs::metadata(dir.join("minis-open"))
                .is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
        })"""
    new = """        std::env::split_paths(&path).any(|dir| {
            std::fs::metadata(dir.join("minis-open")).is_ok_and(|m| {
                // The execute bit is a Unix notion; where there are
                // no permission modes (WASI), a plain file is all
                // that can be asked — the same split saved.rs
                // makes for file modes.
                #[cfg(unix)]
                {
                    use std::os::unix::fs::PermissionsExt;
                    m.is_file() && m.permissions().mode() & 0o111 != 0
                }
                #[cfg(not(unix))]
                {
                    m.is_file()
                }
            })
        })"""
    return replace_once(text, old, new, WEB + " available()")


def patch_ui(text):
    text = replace_once(
        text,
        "/// The terminal itself: its size, its modes, and"
        " keys one at a time.\nmod term {",
        "/// The terminal itself: its size, its modes, and"
        " keys one at a time.\n"
        '#[cfg(not(target_os = "wasi"))]\nmod term {',
        UI + " term cfg")
    text = replace_once(
        text,
        "    impl Drop for Keys {\n"
        "        fn drop(&mut self) {\n"
        "            set(&self.before);\n"
        "        }\n"
        "    }\n"
        "}\n"
        "\n"
        "/// tracing's output on the live screen: each line"
        " printed above the live",
        "    impl Drop for Keys {\n"
        "        fn drop(&mut self) {\n"
        "            set(&self.before);\n"
        "        }\n"
        "    }\n"
        "}\n"
        + TERM_TWIN +
        "\n"
        "/// tracing's output on the live screen: each line"
        " printed above the live",
        UI + " term twin")
    return text


def patch_download(text):
    return replace_once(
        text,
        "    use tokio::io::{AsyncReadExt, AsyncWriteExt};\n"
        "    use tokio::net::TcpListener;",
        "    use tokio::io::{AsyncReadExt, AsyncWriteExt};\n"
        + TEST_TCPLISTENER_SPLIT,
        DOWNLOAD + " test import")


def patch_fake_iphone(text):
    return replace_once(
        text,
        "use tokio::net::TcpStream;",
        TCPSTREAM_SPLIT,
        FAKE_IPHONE + " import")


TRANSFORMS = {
    MAIN: patch_main,
    TUNNEL: patch_tunnel,
    MOBILE: patch_mobile,
    PREFLIGHT: patch_preflight,
    PAIRING: patch_pairing,
    BRIDGE: patch_bridge,
    WEB: patch_web,
    UI: patch_ui,
    DOWNLOAD: patch_download,
    FAKE_IPHONE: patch_fake_iphone,
}

MARKERS = {
    MAIN: "mod rafiboot_net;",
    TUNNEL: "use crate::rafiboot_net::HostStream as TcpStream;",
    MOBILE: "use crate::rafiboot_net::HostStream as TcpStream;",
    PREFLIGHT:
        "use crate::rafiboot_net::HostStream as TcpStream;",
    PAIRING:
        "use crate::rafiboot_net::HostListener as TcpListener;",
    BRIDGE: "rafiboot host seam: the Minis bridge tool",
    WEB: "#[cfg(not(unix))]",
    UI: '#[cfg(target_os = "wasi")]\nmod term {',
    DOWNLOAD:
        "use crate::rafiboot_net::HostListener as TcpListener;",
    FAKE_IPHONE:
        "use crate::rafiboot_net::HostStream as TcpStream;",
}

# ------------------------------------------------------------ audit

FORBIDDEN_TOKIO = ("tokio::net::", "tokio::process::",
                   "tokio::signal::", "tokio::fs::")
CFG_START_RE = re.compile(r"#\[\s*cfg\s*\(")
TOKEN_TEST_RE = re.compile(r"(?<![A-Za-z0-9_])test"
                           r"(?![A-Za-z0-9_])")
TOKEN_UNIX_RE = re.compile(r"(?<![A-Za-z0-9_])unix"
                           r"(?![A-Za-z0-9_])")


def cfg_spans(view, raw):
    """(start, end, cfg-text) for every #[cfg(...)] item in a
    code-view text. The cfg group is read with balanced
    parens (not(target_os = "wasi") nests one level). The
    item span runs from the attribute to the matching close
    brace of its first block, or to the first `;` for a
    block-less item (a use, a type alias). Structure comes
    from the code view; the cfg TEXT comes from `raw` — the
    same text unblanked (the view preserves offsets 1:1) —
    because the view blanks the very string literals the
    classification must read ("wasi", "unix")."""
    spans = []
    for m in CFG_START_RE.finditer(view):
        depth = 1
        k = m.end()
        while k < len(view) and depth:
            if view[k] == "(":
                depth += 1
            elif view[k] == ")":
                depth -= 1
            k += 1
        cfg_text = raw[m.end():k - 1]
        brace = view.find("{", k)
        semi = view.find(";", k)
        if semi != -1 and (brace == -1 or semi < brace):
            spans.append((m.start(), semi + 1, cfg_text))
            continue
        if brace == -1:
            spans.append((m.start(), k, cfg_text))
            continue
        depth = 0
        j = brace
        while j < len(view):
            if view[j] == "{":
                depth += 1
            elif view[j] == "}":
                depth -= 1
                if depth == 0:
                    break
            j += 1
        spans.append((m.start(), j + 1, cfg_text))
    return spans


def span_allows(spans, pos, pattern):
    for start, end, cfg in spans:
        if not (start <= pos < end):
            continue
        flat = re.sub(r"\s+", "", cfg)
        if pattern == "std::os::unix":
            if "not(unix)" not in flat and \
                    TOKEN_UNIX_RE.search(cfg):
                return True
        else:
            if 'not(target_os="wasi")' in flat:
                return True
            if TOKEN_TEST_RE.search(cfg):
                return True
    return False


def audit_tree(root, texts):
    """The forbidden-API scan over the would-be texts of the
    WHOLE src/ tree (texts carries the transformed contents
    of the files this patcher owns; everything else is read
    from disk as-is)."""
    src_root = os.path.join(root, "src")
    all_rs = []
    for dirpath, dirnames, filenames in os.walk(src_root):
        dirnames[:] = [d for d in dirnames if d != "target"]
        for name in filenames:
            if name.endswith(".rs"):
                all_rs.append(os.path.join(dirpath, name))
    for path in sorted(all_rs):
        rel = os.path.relpath(path, root)
        if rel in texts:
            text = texts[rel]
        else:
            text = read_file(path)
        view = "\n".join(code_view_lines(text.splitlines()))
        spans = cfg_spans(view, "\n".join(text.splitlines()))
        for pattern in FORBIDDEN_TOKIO + ("std::os::unix",):
            idx = view.find(pattern)
            while idx != -1:
                if not span_allows(spans, idx, pattern):
                    line = view.count("\n", 0, idx) + 1
                    fail("audit: %s:%d: %s outside any cfg"
                         " span that guards it out of the"
                         " WASI build — an unhandled stage-19"
                         " site; refusing to ship a tree the"
                         " audit cannot account for"
                         % (rel, line, pattern))
                idx = view.find(pattern, idx + 1)


def verify_all(root, texts):
    require(texts[MAIN], "mod rafiboot_net;", MAIN)
    require(texts[MAIN], "async fn ctrl_c()", MAIN)
    forbid(texts[MAIN], "tokio::signal::ctrl_c().await.is_ok()",
           MAIN)
    forbid(texts[MAIN], "_ = tokio::signal::ctrl_c()",
           MAIN)
    require(texts[TUNNEL],
            "crate::pairing::read_pairing_file(path)",
            TUNNEL)
    require(texts[PAIRING], "pub(crate) async fn"
            " read_pairing_file(", PAIRING)
    forbid(texts[PAIRING],
           "match RpPairingFile::read_from_file(path)",
           PAIRING)
    require(texts[BRIDGE],
            "rafiboot host seam: the Minis bridge tool",
            BRIDGE)
    require(texts[UI], '#[cfg(target_os = "wasi")]\nmod term {',
            UI)
    if texts[SEAM] != RAFIBOOT_NET_RS:
        fail("%s: seam file content differs from this"
             " patcher's body — refusing to overwrite an"
             " unknown seam" % SEAM)
    seam_view = "\n".join(
        code_view_lines(RAFIBOOT_NET_RS.splitlines()))
    for bad in ('extern "C"', "wasm_import_module"):
        if bad in seam_view:
            fail("%s: seam audit: %r present — the FFI"
                 " binding is a later stage and must not"
                 " appear here" % (SEAM, bad))
    audit_tree(root, texts)


# ------------------------------------------------------------ main


def main(argv):
    if len(argv) != 2:
        print("usage: patch_core_wasi.py <core-crate-dir>",
              file=sys.stderr)
        return 3
    root = argv[1]
    paths = {rel: os.path.join(root, rel)
             for rel in ALL_FILES + NEW_FILES}
    for rel in ALL_FILES:
        if not os.path.isfile(paths[rel]):
            print("ERROR: expected file missing: %s"
                  % paths[rel], file=sys.stderr)
            return 3
    try:
        texts = {rel: read_file(paths[rel]) for rel in ALL_FILES}
        if os.path.isfile(paths[SEAM]):
            texts[SEAM] = read_file(paths[SEAM])
            if texts[SEAM] != RAFIBOOT_NET_RS:
                fail("%s: seam file already exists with"
                     " different content — refusing to"
                     " overwrite an unknown seam" % SEAM)
        else:
            texts[SEAM] = RAFIBOOT_NET_RS

        markers = {rel: MARKERS[rel] in texts[rel]
                   for rel in ALL_FILES}
        markers[SEAM] = os.path.isfile(paths[SEAM])
        if all(markers.values()):
            verify_all(root, texts)
            print("patch_core_wasi: already patched;"
                  " verification clean (%s)" % root)
            return 0
        if any(markers.values()):
            done = [rel for rel, ok in markers.items() if ok]
            fail("partial stage-19 state in %s (already"
                 " patched: %s) — refusing to guess; restore"
                 " the pristine copied core-crate (re-run"
                 " the overlay + earlier patchers), then"
                 " this patcher"
                 % (root, ", ".join(sorted(done))))

        new = dict(texts)
        for rel, fn in TRANSFORMS.items():
            new[rel] = fn(texts[rel])
        verify_all(root, new)
        for rel in ALL_FILES + NEW_FILES:
            write_file(paths[rel], new[rel])
        print("patch_core_wasi: siboot core crate patched"
              " for wasm32-wasip1 in %s (rafiboot_net seam"
              " module written; TcpStream/TcpListener import"
              " cfg-splits in tunnel/mobile/preflight/"
              " pairing + test modules + fake_iphone; ctrl_c"
              " helper twins; read_pairing_file twins;"
              " bridge call WASI twin; web available()"
              " unix split; ui term WASI twin module)" % root)
        return 0
    except PatchFail as exc:
        print("ERROR: patch_core_wasi: %s" % exc,
              file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
