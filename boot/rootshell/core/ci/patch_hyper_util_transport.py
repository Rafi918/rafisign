#!/usr/bin/env python3
# patch_hyper_util_transport.py — stage 12: the transport seam
# inside the surgery's patched hyper-util copy.
#
# Why: stage 11 cut socket2 out of the wasip1 build, and build #10
# (6b0eaa8ca22642e9eb59080d, commit e6cf931) proved the cut in CI —
# targeted socket2 trees empty in both graphs, tokio compiled —
# and stopped at the predicted next wall, with exactly two errors,
# both in this copy's src/client/legacy/connect/http.rs:
#   error[E0432]: unresolved imports `tokio::net::TcpSocket`,
#   `tokio::net::TcpStream` (http.rs:19) — tokio is compiled
#   WITHOUT its "net" feature on wasm32-wasip1 (the feature is
#   outside tokio's WASI set), so tokio::net does not exist there;
#   error[E0599]: set_nodelay on the never type (http.rs:566) —
#   a cascade of the first.
# Stage 11's WASI twin of open_tcp_socket builds the socket via
# Tokio's TcpSocket — a type that itself is absent on WASI.
#
# The route (deterministic, inside the copy, at surgery time,
# AFTER ci/patch_hyper_util_socket2.py):
#   1. A new module, src/client/legacy/connect/wasi_host.rs
#      (registered in connect/mod.rs, WASI-only), defines
#      HostSocket / HostStream: the exact TcpSocket / TcpStream
#      shapes hyper-util uses (method signatures mirrored from
#      tokio 1.5x), implementing tokio::io::AsyncRead + AsyncWrite
#      over a rootshell host-socket handle. rootshell's host
#      socket ABI (TCP/UDP/TLS/DNS, host fd table) is the only
#      networking a wasip1 program there has — vanilla WASI P1
#      cannot create sockets at all (deep-research report Q2).
#      The ABI's exact FFI signatures are NOT yet verified
#      (BariStore's src/rootshell/native.rs could not be read), so
#      the module is a SEAM: types and trait impls are complete,
#      real code, while every host operation sits behind a small
#      seam function whose body currently returns ONE named
#      io::Error — "rafiboot transport seam: host socket ABI not
#      yet bound" — the first time it is exercised. A connection
#      attempt fails LOUDLY at runtime; nothing silently succeeds.
#      Binding the ABI later replaces the seam bodies only.
#   2. http.rs: the `use tokio::net::{TcpSocket, TcpStream};`
#      import is cfg-split — not(wasi) keeps tokio's types; wasi
#      binds the same two NAMES to the seam's HostSocket /
#      HostStream, so every use site (Service Response type,
#      ConnectResult, ConnectingTcp, the Connection impl, the
#      stage-11 open_tcp_socket pair, the shared connect tail)
#      keeps its original shape and the non-WASI code path is
#      byte-identical in behavior.
#   3. DNS: call_async's inline resolve block moves VERBATIM into
#      a non-WASI helper `resolve_addrs` (moved, not changed);
#      the WASI variant of the helper resolves through the seam
#      (super::wasi_host::resolve_host — name resolution is a
#      host-ABI operation too) and applies the same port
#      treatment. The `resolve` import is cfg-gated with it.
#   4. The stage-11 WASI open_tcp_socket comment is updated to
#      name the seam (its code is unchanged: TcpSocket::new_v4 /
#      new_v6 + bind are exactly the HostSocket surface).
#
# The verifier (which also runs on re-runs) fails loudly on: any
# `tokio::net` reference in http.rs code that is reachable on WASI
# (outside the cfg(not(wasi)) import, the pre-existing cfg(unix) /
# cfg(windows) Connection impls, and comment lines); a missing or
# altered seam module / registration; a seam module that contains
# an actual FFI binding (extern / wasm_import_module — the binding
# is deferred BY DESIGN and must not sneak in unverified); the
# old inline resolve block surviving; partial state.
#
# Shapes are matched by exact patterns taken from the real
# hyper-util 0.1.20 / 0.1.21 sources (identical at every site this
# patcher touches); ANY deviation is a loud failure with the site
# named — never a silent skip.
#
# Usage: patch_hyper_util_transport.py <hyper-util-copy-dir>
# Exit:  0 = patched (or already patched and verified)
#        2 = pattern / verification failure (site named on stderr)
#        3 = usage / IO error

import os
import re
import sys

BEGIN = "// rafiboot-stage12: transport seam -- begin"
END = "// rafiboot-stage12: transport seam -- end"
STAGE11_BEGIN = "// rafiboot-stage11: socket2 gated to non-WASI targets -- begin"
HTTP_RS = os.path.join("src", "client", "legacy", "connect", "http.rs")
MOD_RS = os.path.join("src", "client", "legacy", "connect", "mod.rs")
WASI_HOST_RS = os.path.join("src", "client", "legacy", "connect",
                            "wasi_host.rs")

IMPORT_OLD = "use tokio::net::{TcpSocket, TcpStream};"
IMPORT_NEW = [
    BEGIN,
    "// wasm32-wasip1 has no tokio::net (the \"net\" feature is",
    "// outside tokio's WASI feature set — builds #2-#10). On WASI",
    "// the names TcpSocket / TcpStream are bound to the rafiboot",
    "// transport seam's host-socket types (super::wasi_host,",
    "// stage 12) instead, so every use site below keeps its",
    "// original shape; on every other target the binding is",
    "// tokio's, unchanged. See wasi_host.rs for the seam contract",
    "// and its one deferred piece (the rootshell host-ABI FFI",
    "// binding).",
    '#[cfg(not(target_os = "wasi"))]',
    "use tokio::net::{TcpSocket, TcpStream};",
    '#[cfg(target_os = "wasi")]',
    "use super::wasi_host::{HostSocket as TcpSocket,"
    " HostStream as TcpStream};",
    END,
]

DNS_USE_RE = re.compile(r"^use super::dns::\{[^}]*\};$")
DNS_USE_NEW = [
    "use super::dns::{self, GaiResolver, Resolve};",
    '#[cfg(not(target_os = "wasi"))]',
    "use super::dns::resolve;",
]

RESOLVE_OLD = [
    "            let addrs = resolve(&mut self.resolver,"
    " dns::Name::new(host.into()))",
    "                .await",
    "                .map_err(ConnectError::dns)?;",
    "            let addrs = addrs",
    "                .map(|mut addr| {",
    "                    set_port(&mut addr, port,"
    " dst.port().is_some());",
    "",
    "                    addr",
    "                })",
    "                .collect();",
    "            dns::SocketAddrs::new(addrs)",
]
RESOLVE_NEW = [
    "            resolve_addrs(&mut self.resolver, host, port,"
    " dst.port().is_some()).await?",
]

HELPERS = [
    BEGIN,
    "/// Resolve `host` to the socket addresses the connect path",
    "/// dials.",
    "///",
    "/// Non-WASI: hyper-util's resolver service, exactly the code",
    "/// that used to sit inline in `call_async` (moved, not",
    "/// changed).",
    "///",
    "/// WASI: name resolution belongs to the transport seam —",
    "/// rootshell's host ABI resolves names (it offers DNS",
    "/// alongside TCP/UDP/TLS), and there is no tokio::net /",
    "/// getaddrinfo path on wasm32-wasip1 to fall back to. The",
    "/// resolver service is therefore not consulted on WASI;",
    "/// `super::wasi_host::resolve_host` is.",
    '#[cfg(not(target_os = "wasi"))]',
    "async fn resolve_addrs<R>(",
    "    resolver: &mut R,",
    "    host: &str,",
    "    port: u16,",
    "    explicit_port: bool,",
    ") -> Result<dns::SocketAddrs, ConnectError>",
    "where",
    "    R: Resolve,",
    "{",
    "    let addrs = resolve(resolver, dns::Name::new(host.into()))",
    "        .await",
    "        .map_err(ConnectError::dns)?;",
    "    let addrs = addrs",
    "        .map(|mut addr| {",
    "            set_port(&mut addr, port, explicit_port);",
    "",
    "            addr",
    "        })",
    "        .collect();",
    "    Ok(dns::SocketAddrs::new(addrs))",
    "}",
    "",
    '#[cfg(target_os = "wasi")]',
    "async fn resolve_addrs<R>(",
    "    _resolver: &mut R,",
    "    host: &str,",
    "    port: u16,",
    "    explicit_port: bool,",
    ") -> Result<dns::SocketAddrs, ConnectError>",
    "where",
    "    R: Resolve,",
    "{",
    "    let mut addrs = super::wasi_host::resolve_host(host, port)",
    "        .await",
    "        .map_err(ConnectError::dns)?;",
    "    for addr in &mut addrs {",
    "        set_port(addr, port, explicit_port);",
    "    }",
    "    Ok(dns::SocketAddrs::new(addrs))",
    "}",
    END,
    "",
]

WASI_COMMENT_OLD = [
    "    // socket2 has no wasm32-wasip1 backend, so on WASI the",
    "    // socket is created through Tokio's own TcpSocket",
    "    // instead. The socket2-only options (TCP keepalive,",
    "    // interface bind, packet mark, TCP user timeout) are",
    "    // skipped on WASI; the local-address bind is kept",
    "    // through TcpSocket::bind.",
]
WASI_COMMENT_NEW = [
    "    // socket2 has no wasm32-wasip1 backend, so on WASI the",
    "    // socket is the rafiboot transport seam's HostSocket",
    "    // (bound to the TcpSocket name at the import above; see",
    "    // wasi_host.rs). The socket2-only options (TCP keepalive,",
    "    // interface bind, packet mark, TCP user timeout) are",
    "    // skipped on WASI; the local-address bind is kept",
    "    // through HostSocket::bind.",
]

MOD_OLD = ['#[cfg(feature = "tokio")]', "mod http;"]
MOD_NEW = MOD_OLD + [
    "",
    "// rafiboot-stage12: transport seam — the WASI host-socket",
    "// types http.rs binds to the TcpSocket / TcpStream names on",
    "// wasm32-wasip1 (see wasi_host.rs).",
    '#[cfg(all(feature = "tokio", target_os = "wasi"))]',
    "pub(crate) mod wasi_host;",
]

WASI_HOST_CONTENT = r"""//! rafiboot transport seam: host-socket types for wasm32-wasip1.
//!
//! hyper-util's legacy `HttpConnector` is written against
//! `tokio::net::{TcpSocket, TcpStream}`, and tokio's "net" feature
//! does not exist on wasm32-wasip1 (it is outside tokio's WASI
//! feature set; RafiBoot builds #2-#10). On WASI, http.rs binds
//! the names `TcpSocket` / `TcpStream` to this module's
//! `HostSocket` / `HostStream` instead, so the connector code
//! keeps its original shape on every target.
//!
//! The types are the seam between hyper-util and rootshell's HOST
//! socket ABI (TCP/UDP/TLS/DNS in a host fd table separate from
//! WASI filesystem fds — the only networking a wasip1 program in
//! rootshell has; vanilla WASI P1 cannot create sockets at all).
//! Everything structural is real code: the types, the
//! AsyncRead/AsyncWrite implementations, the socket-option and
//! lifecycle plumbing. The ONE deferred piece is the FFI binding
//! itself: the exact rootshell host-ABI signatures are not yet
//! verified (the deep-research round could not read BariStore's
//! src/rootshell/native.rs), so each seam function below currently
//! returns the named seam error. A connection attempt therefore
//! fails LOUDLY at runtime — an io::Error naming the unbound seam
//! and the operation — and never silently succeeds. Binding the
//! ABI later means replacing the bodies in the SEAM section only;
//! nothing above it changes.
//!
//! Operational note (from the same research): iOS suspends
//! rootshell behind Safari and suspension closes its sockets; the
//! install session needs rootshell's Location Diary Mode to keep
//! the process alive. That is a checklist item, not something
//! this module can fix.

use std::cell::Cell;
use std::io;
use std::net::SocketAddr;
use std::pin::Pin;
use std::task::{Context, Poll};

use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};

// ---------------------------------------------------------------------------
// SEAM — the deferred rootshell host-ABI binding.
//
// One function per host operation the connector needs. Every body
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

fn seam_bind(_fd: HostFd, _local: &SocketAddr) -> io::Result<()> {
    Err(seam_error("bind"))
}

fn seam_set_reuseaddr(_fd: HostFd, _on: bool) -> io::Result<()> {
    Err(seam_error("set_reuseaddr"))
}

fn seam_set_send_buffer_size(_fd: HostFd, _size: u32) -> io::Result<()> {
    Err(seam_error("set_send_buffer_size"))
}

fn seam_set_recv_buffer_size(_fd: HostFd, _size: u32) -> io::Result<()> {
    Err(seam_error("set_recv_buffer_size"))
}

fn seam_set_nodelay(_fd: HostFd, _on: bool) -> io::Result<()> {
    Err(seam_error("set_nodelay"))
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

/// Name resolution is a seam operation too: rootshell's host ABI
/// resolves names, and wasm32-wasip1 has no getaddrinfo path of
/// its own. http.rs calls this (through its WASI `resolve_addrs`)
/// with the URI's host and port; the returned addresses get the
/// same port treatment the resolver path applies.
pub async fn resolve_host(
    _host: &str,
    _port: u16,
) -> io::Result<Vec<SocketAddr>> {
    Err(seam_error("resolve_host"))
}

// ---------------------------------------------------------------------------
// HostSocket — the TcpSocket shape.
// ---------------------------------------------------------------------------

/// Pre-connect socket, bound to the `TcpSocket` name in http.rs on
/// WASI. Method signatures mirror tokio's TcpSocket exactly, so
/// the stage-11 WASI `open_tcp_socket` variant and the shared
/// `connect` tail compile unchanged. Option setters delegate to
/// the seam: until the ABI is bound they return the seam error,
/// which the connector logs as a warning before the connect
/// attempt itself fails loudly at the seam — the same
/// warn-and-continue shape upstream gives a failing setsockopt.
pub struct HostSocket {
    fd: HostFd,
    local: Cell<Option<SocketAddr>>,
}

impl HostSocket {
    pub fn new_v4() -> io::Result<HostSocket> {
        Ok(HostSocket {
            fd: seam_socket(Family::V4)?,
            local: Cell::new(None),
        })
    }

    pub fn new_v6() -> io::Result<HostSocket> {
        Ok(HostSocket {
            fd: seam_socket(Family::V6)?,
            local: Cell::new(None),
        })
    }

    pub fn bind(&self, addr: SocketAddr) -> io::Result<()> {
        seam_bind(self.fd, &addr)?;
        self.local.set(Some(addr));
        Ok(())
    }

    pub fn set_reuseaddr(&self, reuseaddr: bool) -> io::Result<()> {
        seam_set_reuseaddr(self.fd, reuseaddr)
    }

    pub fn set_send_buffer_size(&self, size: u32) -> io::Result<()> {
        seam_set_send_buffer_size(self.fd, size)
    }

    pub fn set_recv_buffer_size(&self, size: u32) -> io::Result<()> {
        seam_set_recv_buffer_size(self.fd, size)
    }

    /// Connect to `addr` and become a `HostStream`. Mirrors tokio
    /// TcpSocket::connect (async, consumes the socket).
    pub async fn connect(self, addr: SocketAddr) -> io::Result<HostStream> {
        seam_connect(self.fd, &addr)?;
        let stream = HostStream {
            fd: self.fd,
            remote: addr,
            local: self.local.get(),
        };
        // The fd's ownership moved to the stream; do not let this
        // socket's Drop close it.
        std::mem::forget(self);
        Ok(stream)
    }
}

impl Drop for HostSocket {
    fn drop(&mut self) {
        let _ = seam_close(self.fd);
    }
}

// ---------------------------------------------------------------------------
// HostStream — the TcpStream shape.
// ---------------------------------------------------------------------------

/// A connected host socket, bound to the `TcpStream` name in
/// http.rs on WASI. Unbuffered: every write goes straight to the
/// seam, so `poll_flush` has nothing to do by construction (the
/// same contract as tokio's TcpStream, whose flush is also a
/// no-op). Reads and writes delegate to the seam and surface its
/// error the moment the ABI is exercised before being bound.
pub struct HostStream {
    fd: HostFd,
    remote: SocketAddr,
    local: Option<SocketAddr>,
}

impl HostStream {
    pub fn set_nodelay(&self, nodelay: bool) -> io::Result<()> {
        seam_set_nodelay(self.fd, nodelay)
    }

    /// The address this stream connected to — known locally from
    /// the connect call, no host round-trip needed.
    pub fn peer_addr(&self) -> io::Result<SocketAddr> {
        Ok(self.remote)
    }

    /// The local address, as requested at bind time. When no bind
    /// was requested the host assigns the local address at connect
    /// time and, until the ABI is bound, there is no honest value
    /// to report — the seam error says so.
    pub fn local_addr(&self) -> io::Result<SocketAddr> {
        self.local.ok_or_else(|| seam_error("local_addr"))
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
"""


class PatchFail(Exception):
    pass


def fail(msg):
    raise PatchFail(msg)


# ---------------------------------------------------------------- helpers

def read_file(p):
    with open(p, encoding="utf-8") as fh:
        return fh.read()


def write_file(p, text):
    with open(p, "w", encoding="utf-8") as fh:
        fh.write(text)


def find_block(lines, block, ctx):
    """Index of the first line of the exact line-block `block`,
    or -1. Fails loudly if it occurs more than once."""
    hits = []
    n = len(block)
    for i in range(len(lines) - n + 1):
        if lines[i:i + n] == block:
            hits.append(i)
    if len(hits) > 1:
        fail("%s: pattern block occurs %d times (expected at most"
             " one): %r" % (ctx, len(hits), block[0]))
    return hits[0] if hits else -1


def find_exact(lines, needle, ctx):
    hits = [i for i, ln in enumerate(lines) if ln == needle]
    if len(hits) != 1:
        fail("%s: expected exactly one line %r, found %d"
             % (ctx, needle, len(hits)))
    return hits[0]


# ---------------------------------------------------------------- http.rs

def patch_http(text, path):
    lines = text.split("\n")
    if STAGE11_BEGIN not in text:
        fail("%s: stage-11 markers not found — this patcher runs"
             " AFTER ci/patch_hyper_util_socket2.py; refusing to"
             " patch an unprepared copy" % path)

    # --- (4) stage-11 WASI comment update (code unchanged) -------
    i = find_block(lines, WASI_COMMENT_OLD, path)
    if i < 0:
        fail("%s: stage-11 WASI open_tcp_socket comment not found"
             " — shape changed; refusing to guess" % path)
    lines[i:i + len(WASI_COMMENT_OLD)] = WASI_COMMENT_NEW

    # --- (3) DNS: inline resolve block -> resolve_addrs call -----
    i = find_block(lines, RESOLVE_OLD, path)
    if i < 0:
        fail("%s: inline resolve block in call_async not found"
             " — shape changed; refusing to guess" % path)
    lines[i:i + len(RESOLVE_OLD)] = RESOLVE_NEW

    # --- (3b) helpers, inserted before `impl Connection for
    #         TcpStream {` ----------------------------------------
    anchor = find_exact(lines, "impl Connection for TcpStream {",
                        path)
    lines[anchor:anchor] = HELPERS

    # --- (2) dns use line -----------------------------------------
    hits = [i for i, ln in enumerate(lines) if DNS_USE_RE.match(ln)]
    if len(hits) != 1:
        fail("%s: expected exactly one `use super::dns::{...};`"
             " line, found %d" % (path, len(hits)))
    tokens = set(re.findall(r"[A-Za-z_]+",
                            lines[hits[0]]))
    if not {"self", "resolve", "GaiResolver", "Resolve"} <= tokens:
        fail("%s: dns use line has unexpected contents: %r"
             % (path, lines[hits[0]]))
    lines[hits[0]:hits[0] + 1] = DNS_USE_NEW

    # --- (1) tokio::net import cfg-split --------------------------
    i = find_exact(lines, IMPORT_OLD, path)
    lines[i:i + 1] = IMPORT_NEW

    return "\n".join(lines)


def verify_http(text, path):
    lines = text.split("\n")

    # import block, exact and exactly once
    if find_block(lines, IMPORT_NEW, path) < 0:
        fail("%s: stage-12 import block missing or altered" % path)
    bare = [i for i, ln in enumerate(lines) if ln == IMPORT_OLD]
    if len(bare) != 1:
        fail("%s: expected the tokio::net import exactly once"
             " (inside the stage-12 block), found %d"
             % (path, len(bare)))

    # dns use lines
    if find_block(lines, DNS_USE_NEW, path) < 0:
        fail("%s: stage-12 dns use lines missing or altered" % path)
    for ln in lines:
        if DNS_USE_RE.match(ln):
            tokens = set(re.findall(r"[A-Za-z_]+", ln))
            if "resolve" in tokens:
                fail("%s: the combined dns use line survived: %r"
                     % (path, ln))

    # resolve helpers + call site; old inline block gone
    if find_block(lines, HELPERS, path) < 0:
        fail("%s: resolve_addrs helpers missing or altered" % path)
    if find_block(lines, RESOLVE_NEW, path) < 0:
        fail("%s: call_async does not call resolve_addrs" % path)
    if "resolve(&mut self.resolver" in text:
        fail("%s: the old inline resolve call survived" % path)
    if text.count("async fn resolve_addrs") != 2:
        fail("%s: expected exactly 2 resolve_addrs variants,"
             " found %d" % (path, text.count("async fn resolve_addrs")))

    # stage-11 WASI comment updated, old wording gone
    if find_block(lines, WASI_COMMENT_NEW, path) < 0:
        fail("%s: stage-11 WASI comment not updated" % path)
    if "created through Tokio's own TcpSocket" in text:
        fail("%s: stale stage-11 WASI comment survived" % path)

    verify_no_wasi_tokio_net(lines, path)


def verify_no_wasi_tokio_net(lines, path):
    """Every non-comment `tokio::net` reference in http.rs must be
    unreachable on WASI: inside a stage-12 marker region, or under
    a cfg attribute (within the 3 lines above) that excludes WASI —
    cfg(not(target_os = "wasi")), cfg(unix), cfg(windows), or a
    cfg(any(target_os = ...)) list without wasi (the pre-existing
    upstream gates)."""
    problems = []
    in_region = False
    for idx, ln in enumerate(lines):
        stripped = ln.strip()
        if stripped == BEGIN:
            if in_region:
                problems.append("%s:%d: nested stage-12 BEGIN"
                                % (path, idx + 1))
            in_region = True
            continue
        if stripped == END:
            if not in_region:
                problems.append("%s:%d: stage-12 END without BEGIN"
                                % (path, idx + 1))
            in_region = False
            continue
        if "tokio::net" not in ln:
            continue
        if stripped.startswith("//"):
            continue                    # comments / doc text
        if in_region:
            continue                    # the cfg-split import block
        window = lines[max(0, idx - 3):idx]
        ok = False
        for w in window:
            ws = w.strip()
            if 'not(target_os = "wasi")' in ws:
                ok = True
            elif ws.startswith("#[cfg(unix)]") or \
                    ws.startswith("#[cfg(windows)]"):
                ok = True
            elif "#[cfg(any(" in ws and "target_os" in ws \
                    and "wasi" not in ws:
                ok = True
        if not ok:
            problems.append(
                "%s:%d: tokio::net reference reachable on WASI:"
                " %s" % (path, idx + 1, stripped))
    if in_region:
        problems.append("%s: unterminated stage-12 marker region"
                        % path)
    if problems:
        for p in problems:
            print("ERROR: " + p, file=sys.stderr)
        fail("WASI-reachable tokio::net references remain"
             " (listed above)")


# ---------------------------------------------------------------- mod.rs

def patch_mod(text, path):
    lines = text.split("\n")
    i = find_block(lines, MOD_OLD, path)
    if i < 0:
        fail("%s: `mod http;` declaration block not found — shape"
             " changed; refusing to guess" % path)
    lines[i:i + len(MOD_OLD)] = MOD_NEW
    return "\n".join(lines)


def verify_mod(text, path):
    lines = text.split("\n")
    if find_block(lines, MOD_NEW, path) < 0:
        fail("%s: stage-12 wasi_host registration missing or"
             " altered" % path)
    if text.count("mod wasi_host;") != 1:
        fail("%s: expected exactly one `mod wasi_host;`, found %d"
             % (path, text.count("mod wasi_host;")))


# ---------------------------------------------------------------- seam file

def verify_wasi_host(text, path):
    required = [
        "pub struct HostSocket",
        "pub struct HostStream",
        "impl AsyncRead for HostStream",
        "impl AsyncWrite for HostStream",
        "pub async fn resolve_host",
        "rafiboot transport seam: host socket ABI not yet bound",
        'seam_error("socket")',
        'seam_error("connect")',
        'seam_error("resolve_host")',
    ]
    for needle in required:
        if needle not in text:
            fail("%s: seam module is missing %r" % (path, needle))
    # The FFI binding is deferred BY DESIGN: an actual binding
    # sneaking in unverified is exactly what must not happen.
    for banned in ("wasm_import_module", 'extern "C"'):
        if banned in text:
            fail("%s: seam module contains %r — the host-ABI FFI"
                 " binding is deferred by design and must land"
                 " as its own verified change" % (path, banned))


# ---------------------------------------------------------------- main

def main(argv):
    if len(argv) != 2:
        print("usage: patch_hyper_util_transport.py"
              " <hyper-util-copy-dir>", file=sys.stderr)
        return 3
    root = argv[1]
    http_path = os.path.join(root, HTTP_RS)
    mod_path = os.path.join(root, MOD_RS)
    seam_path = os.path.join(root, WASI_HOST_RS)
    for p in (http_path, mod_path):
        if not os.path.isfile(p):
            print("ERROR: expected file missing: %s" % p,
                  file=sys.stderr)
            return 3
    try:
        http = read_file(http_path)
        mod = read_file(mod_path)

        http_done = BEGIN in http
        mod_done = "mod wasi_host;" in mod
        seam_done = os.path.isfile(seam_path)

        if http_done and mod_done and seam_done:
            verify_http(http, http_path)
            verify_mod(mod, mod_path)
            verify_wasi_host(read_file(seam_path), seam_path)
            print("patch_hyper_util_transport: already patched;"
                  " verification clean (%s)" % root)
            return 0
        if http_done or mod_done or seam_done:
            fail("partial stage-12 state in %s (http patched: %s,"
                 " mod patched: %s, seam file present: %s) --"
                 " refusing to guess; restore a pristine"
                 " hyper-util copy and re-run stages 11+12"
                 % (root, http_done, mod_done, seam_done))

        new_http = patch_http(http, http_path)
        new_mod = patch_mod(mod, mod_path)
        verify_http(new_http, http_path)
        verify_mod(new_mod, mod_path)
        verify_wasi_host(WASI_HOST_CONTENT, seam_path)
        write_file(http_path, new_http)
        write_file(mod_path, new_mod)
        write_file(seam_path, WASI_HOST_CONTENT)
        print("patch_hyper_util_transport: transport seam applied"
              " to %s (tokio::net names bound to wasi_host"
              " HostSocket/HostStream on WASI; DNS via the seam;"
              " host-ABI FFI binding deferred behind named seam"
              " errors)" % root)
        return 0
    except PatchFail as exc:
        print("ERROR: patch_hyper_util_transport: %s" % exc,
              file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
