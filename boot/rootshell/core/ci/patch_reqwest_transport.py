#!/usr/bin/env python3
# patch_reqwest_transport.py — stage 17: the transport seam +
# provider swap inside the surgery's patched reqwest copy.
#
# Why: CircleCI pipeline #5 (commit 6035ffc) passed every patcher
# step and STARTED COMPILING for the first time — ~180 crates for
# wasm32-wasip1, hyper-util v0.1.20 (patch-crates) COMPILED CLEAN
# through the stage-12 transport seam — and stopped in reqwest
# v0.13.4 (patch-crates copy) with exactly 6 errors (reproduced
# verbatim in a local consumer graph before this patcher was
# written; see "Part D, stage 17" in phase9-rafiboot.md):
#   error[E0432] src/connect.rs:1655: unresolved import
#     `tokio::net::TcpStream` (mod rustls_tls_conn) — tokio is
#     compiled WITHOUT its "net" feature on wasip1;
#   error[E0425] src/connect.rs:972 / 1019 / 1034 / 1049: cannot
#     find type `TcpStream` in `tokio::net` — the TlsInfoFactory
#     impls keyed on tokio's TcpStream;
#   error[E0433] src/async_impl/client.rs:2493: cannot find
#     `aws_lc_rs` in `crypto` — the surgery removed the aws-lc-rs
#     provider from the graph (reqwest's own __rustls-aws-lc-rs
#     feature survives as a cfg flag, but its forwards to
#     rustls/hyper-rustls/tokio-rustls were scrubbed), so the
#     fallback provider helper names a provider that no longer
#     exists in the graph.
#
# What reqwest's own source says about the fix shape (read from
# the real 0.13.4 / 0.13.5 sources, identical at every site):
#   * reqwest's default connector IS hyper-util's legacy
#     HttpConnector (connect.rs: `pub(crate) type HttpConnector =
#     hyper_util::client::legacy::connect::HttpConnector<...>`).
#     All connection CONSTRUCTION lives in hyper-util; on WASI the
#     patched hyper-util produces TokioIo<HostStream> (stage 12).
#   * reqwest's OWN `tokio::net::TcpStream` references in the
#     compiled feature set (defaults + json + gzip: __tls +
#     __rustls, no native-tls, no socks) are TYPE-LEVEL ONLY:
#     the TlsInfoFactory impls that let a finished connection
#     report its TLS session, and the `Connection` impls of the
#     RustlsTlsConn wrapper. Their bodies never touch the stream
#     value's type — the TlsStream bodies read the TLS SESSION
#     (get_ref().1), the MaybeHttpsStream bodies delegate to the
#     TlsStream impl, the Connection bodies call .connected() on
#     the wrapped stack. So the WASI-correct form of each impl is
#     the SAME body under a header generic over the stream type:
#     on WASI the generic parameter is instantiated with the
#     seam's HostStream by hyper-util's own output type, and the
#     types agree by construction — the seam is NOT forked, and
#     hyper-util's wasi_host module (pub(crate) there, so reqwest
#     cannot and need not name HostStream) is untouched.
#   * The one bare-stream TlsInfoFactory impl
#     (`impl TlsInfoFactory for tokio::net::TcpStream`, returns
#     None) gets NO generic twin: a blanket `impl<S> TlsInfoFactory
#     for S` would collide with every other impl, and on WASI no
#     code path needs it — every tls_info() chain reaches the
#     trait through the TlsStream / MaybeHttpsStream impls, and
#     the only bare-stream boxing path (Inner::Http) exists only
#     under not(__tls). It is cfg-gated to non-WASI; if a future
#     feature set ever instantiates the bare stream's
#     TlsInfoFactory on WASI, the compiler names it there.
#   * The same type-level treatment is applied to the
#     __native-tls sites (TlsInfoFactory impls + mod
#     native_tls_conn), which are the identical shape and would
#     break identically the day a graph enables native-tls.
#   * mod socks is DIFFERENT and is deliberately NOT touched: its
#     `tokio::net::TcpStream` is real construction
#     (TcpStream::connect for SOCKS tunnels). The socks feature
#     is off in both graphs; on WASI it stays a NAMED FRONTIER
#     (the audit prints its one import site as such) instead of
#     being silently dropped or half-bound.
#   * The provider: reqwest picks its fallback provider in ONE
#     helper, `default_rustls_crypto_provider()` — the patcher
#     swaps the helper's aws-lc branch body to
#     `rustls_rustcrypto::provider()`, the exact provider
#     expression idevice's wasm-crypto path uses (vendored
#     idevice: `CryptoProvider::install_default(
#     rustls_rustcrypto::provider())`), and adds the
#     rustls-rustcrypto dependency to the copy's manifest,
#     switched on by the same __rustls-aws-lc-rs feature that
#     gates the branch (optional dep + `dep:` forward — the
#     shape idevice itself uses). Call sites are NOT touched:
#     client.rs already prefers an installed default provider
#     (`CryptoProvider::get_default().unwrap_or_else(
#     default_rustls_crypto_provider)`), so the core-crate's B1
#     install and this fallback now name the same provider.
#
# Mechanics (the established patcher discipline): shapes are
# matched by exact patterns taken from the real reqwest 0.13.4
# AND 0.13.5 sources (identical at every touched site; bodies are
# copied VERBATIM into the generic twins, never retyped); finding
# is done on a code view (comments and string/char literals
# blanked), splicing on the original text; ANY deviation — a
# missing site, a duplicated site, a body that names TcpStream,
# an unknown tokio::net shape anywhere in the crate — is a loud
# failure with the site named, never a silent skip. Idempotent:
# a re-run verifies the patched state and changes nothing.
#
# Runs in io_surgery immediately AFTER patch_wasm_port.py has
# patched the copy's manifest (patch_io_crate) — the manifest
# anchors below are the POST-surgery shapes, and the patcher
# refuses a pristine manifest rather than guessing.
#
# Usage: patch_reqwest_transport.py <reqwest-copy-dir>
# Exit:  0 = patched (or already patched and verified)
#        2 = pattern / verification failure (site named on stderr)
#        3 = usage / IO error

import os
import re
import sys

BEGIN = "// rafiboot-stage17: reqwest transport seam -- begin"
END = "// rafiboot-stage17: reqwest transport seam -- end"
PBEGIN = "// rafiboot-stage17: provider swap -- begin"
PEND = "// rafiboot-stage17: provider swap -- end"

CONNECT_RS = os.path.join("src", "connect.rs")
CLIENT_RS = os.path.join("src", "async_impl", "client.rs")
MANIFEST = "Cargo.toml"

WASI_CFG = '#[cfg(target_os = "wasi")]'
NOT_WASI_CFG = '#[cfg(not(target_os = "wasi"))]'

# ------------------------------------------------------------ code view

def code_view_lines(lines):
    """Blank comments and string/char literal contents, line by
    line, preserving line count and columns (blanked chars become
    spaces). Handles // and /* */ (nested) comments, normal
    strings with escapes, raw strings r"..." / r#"..."#, and
    char literals (single char or escape between quotes, so
    lifetimes like 'a are left alone). Deliberately approximate
    at the edges — anything ambiguous stays visible and the
    audit fails loudly rather than slipping through."""
    out = []
    in_block = 0
    raw_hashes = None          # inside a raw string: its # count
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
                # char literal: '<c>' or '<escape...>' — a lifetime
                # is 'ident and never matches these shapes.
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


def brace_block_end(view, start):
    """Line index (inclusive) where the brace block that opens
    at or after `start` closes. Counts braces on the code view.
    Fails if the block never opens or never closes."""
    depth = 0
    opened = False
    for i in range(start, len(view)):
        for ch in view[i]:
            if ch == "{":
                depth += 1
                opened = True
            elif ch == "}":
                depth -= 1
                if opened and depth == 0:
                    return i
    fail("brace block starting at line %d never closes"
         % (start + 1))


# ------------------------------------------------------------ site table
#
# Each impl site: the feature cfg line above it (None for the
# module Connection impls), the exact header lines, whether a
# generic WASI twin is emitted, and the twin's where-bounds
# (the rustls bodies need none beyond the .connected()
# receiver; the native-tls bodies additionally need the
# AllowStd stream bound — see NATIVE_STREAM_BOUND).

def site(id_, cfg, header, twin, bounds=()):
    return {"id": id_, "cfg": cfg, "header": header,
            "twin": twin, "bounds": list(bounds)}


# The native-tls bodies call peer_certificate() /
# negotiated_alpn() on native_tls::TlsStream<AllowStd<...>> —
# methods that exist only when the wrapped stream satisfies
# std Read/Write, which AllowStd provides exactly when the
# tokio stream is AsyncRead + AsyncWrite + Unpin. The rustls
# bodies need no such bound (they read the rustls session and
# call .connected() on the wrapped stack). Bounds proven by
# the stage-17 cfg-flip compile test (see phase9).
NATIVE_STREAM_BOUND = \
    "S: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin"


TLSINFO_SITES = [
    site("tlsinfo-base", '#[cfg(feature = "__tls")]',
         ["impl TlsInfoFactory for tokio::net::TcpStream {"],
         twin=False),
    site("tlsinfo-native-stream", '#[cfg(feature = "__native-tls")]',
         ["impl TlsInfoFactory for tokio_native_tls::TlsStream<"
          "TokioIo<TokioIo<tokio::net::TcpStream>>> {"],
         twin=True, bounds=[NATIVE_STREAM_BOUND]),
    site("tlsinfo-native-maybe-stream",
         '#[cfg(feature = "__native-tls")]',
         ["impl TlsInfoFactory",
          "    for tokio_native_tls::TlsStream<",
          "        TokioIo<hyper_tls::MaybeHttpsStream<"
          "TokioIo<tokio::net::TcpStream>>>,",
          "    >",
          "{"],
         twin=True, bounds=[NATIVE_STREAM_BOUND]),
    site("tlsinfo-native-maybe", '#[cfg(feature = "__native-tls")]',
         ["impl TlsInfoFactory for hyper_tls::MaybeHttpsStream<"
          "TokioIo<tokio::net::TcpStream>> {"],
         twin=True, bounds=[NATIVE_STREAM_BOUND]),
    site("tlsinfo-rustls-stream", '#[cfg(feature = "__rustls")]',
         ["impl TlsInfoFactory for tokio_rustls::client::TlsStream<"
          "TokioIo<TokioIo<tokio::net::TcpStream>>> {"],
         twin=True),
    site("tlsinfo-rustls-maybe-stream", '#[cfg(feature = "__rustls")]',
         ["impl TlsInfoFactory",
          "    for tokio_rustls::client::TlsStream<",
          "        TokioIo<hyper_rustls::MaybeHttpsStream<"
          "TokioIo<tokio::net::TcpStream>>>,",
          "    >",
          "{"],
         twin=True),
    site("tlsinfo-rustls-maybe", '#[cfg(feature = "__rustls")]',
         ["impl TlsInfoFactory for hyper_rustls::MaybeHttpsStream<"
          "TokioIo<tokio::net::TcpStream>> {"],
         twin=True),
]

NATIVE_CONN_SITES = [
    site("native-conn-a", None,
         ["    impl Connection for NativeTlsConn<"
          "TokioIo<TokioIo<TcpStream>>> {"],
         twin=True, bounds=["S: Connection", NATIVE_STREAM_BOUND]),
    site("native-conn-b", None,
         ["    impl Connection for NativeTlsConn<"
          "TokioIo<MaybeHttpsStream<TokioIo<TcpStream>>>> {"],
         twin=True,
         bounds=["MaybeHttpsStream<TokioIo<S>>: Connection",
                 NATIVE_STREAM_BOUND]),
]

RUSTLS_CONN_SITES = [
    site("rustls-conn-a", None,
         ["    impl Connection for RustlsTlsConn<"
          "TokioIo<TokioIo<TcpStream>>> {"],
         twin=True, bounds=["TokioIo<S>: Connection"]),
    site("rustls-conn-b", None,
         ["    impl Connection for RustlsTlsConn<"
          "TokioIo<MaybeHttpsStream<TokioIo<TcpStream>>>> {"],
         twin=True,
         bounds=["MaybeHttpsStream<TokioIo<S>>: Connection"]),
]

MODULES = [
    # (module name, conn sites)
    ("native_tls_conn", NATIVE_CONN_SITES),
    ("rustls_tls_conn", RUSTLS_CONN_SITES),
]

IMPORT_LINE = "    use tokio::net::TcpStream;"

SITE_COMMENT = {
    "tlsinfo-base": [
        "The bare-stream TlsInfoFactory impl (returns None). On",
        "WASI the bare stream is the transport seam's HostStream,",
        "which this crate cannot name (hyper-util keeps wasi_host",
        "pub(crate)) and must not blanket-impl; no WASI code path",
        "needs it — every tls_info() chain goes through the",
        "TlsStream / MaybeHttpsStream impls below, and the only",
        "bare-stream boxing path exists under not(__tls). Gated",
        "to non-WASI; see ci/patch_reqwest_transport.py.",
    ],
}

GENERIC_COMMENT = [
    "WASI twin (stage 17): the same impl, generic over the",
    "stream type — hyper-util's patched HttpConnector produces",
    "the seam's HostStream there, and the body never touches",
    "the stream type (see ci/patch_reqwest_transport.py).",
]


def twin_header_lines(header, bounds, indent):
    """The generic WASI twin's header: `impl` -> `impl<S>`,
    TcpStream -> S, optional where-bounds before the opening
    brace (which sits at the end of the last header line, or on
    its own line for the multi-line headers)."""
    out = []
    for ln in header:
        ln = ln.replace("tokio::net::TcpStream", "S")
        ln = re.sub(r"\bTcpStream\b", "S", ln)
        out.append(ln)
    first = out[0]
    stripped = first.lstrip()
    ind = first[:len(first) - len(stripped)]
    assert stripped.startswith("impl ")
    out[0] = ind + "impl<S> " + stripped[len("impl "):]
    if not bounds:
        return out
    where = [ind + "where"] + [ind + "    " + b + ","
                               for b in bounds]
    if out[-1].strip() == "{":
        out = out[:-1] + where + [ind + "{"]
    elif out[-1].rstrip().endswith("{"):
        out[-1] = out[-1].rstrip()[:-1].rstrip()
        out += where + [ind + "{"]
    else:
        fail("twin header shape unrecognized (no opening brace):"
             " %r" % (header,))
    return out


def find_header(lines, view, header, ctx, lo=0, hi=None):
    """Locate the exact header line-block in the ORIGINAL lines.
    Each matched line must also be live code in the view: not
    blanked away (comment/string) and starting with the same
    token — cfg lines carry string literals whose CONTENTS the
    view blanks (`#[cfg(feature = "  ")]`), so view equality
    cannot be demanded, only view compatibility. Returns the
    start index. Fails unless exactly one occurrence in
    [lo, hi)."""
    if hi is None:
        hi = len(lines)
    n = len(header)
    hits = []
    for i in range(lo, hi - n + 1):
        if lines[i:i + n] != header:
            continue
        ok = True
        for k in range(n):
            v = view[i + k].strip()
            if not v:
                ok = False
                break
            first = header[k].strip().split(" ")[0]
            if not v.startswith(first.rstrip("(")):
                ok = False
                break
        if ok:
            hits.append(i)
    if len(hits) != 1:
        fail("%s: expected exactly one occurrence of header %r,"
             " found %d" % (ctx, header[0], len(hits)))
    return hits[0]


def module_range(lines, view, name, ctx):
    """(start, end) line span of `mod <name> { ... }` (the mod
    line through its closing brace)."""
    pat = re.compile(r"^mod %s \{$" % re.escape(name))
    hits = [i for i in range(len(lines))
            if pat.match(view[i].rstrip())]
    if len(hits) != 1:
        fail("%s: expected exactly one `mod %s {`, found %d"
             % (ctx, name, len(hits)))
    return hits[0], brace_block_end(view, hits[0])


# ------------------------------------------------------------ connect.rs

def locate_impl(lines, view, s, ctx, lo=0, hi=None):
    """Locate one impl site; returns dict with span (cfg line
    through closing brace), header span, body lines."""
    if hi is None:
        hi = len(lines)
    try:
        hstart = find_header(lines, view, s["header"], ctx, lo, hi)
    except PatchFail as exc:
        fail("%s: site %s: %s" % (ctx, s["id"], exc))
    start = hstart
    if s["cfg"] is not None:
        if hstart - 1 < lo or lines[hstart - 1] != s["cfg"]:
            fail("%s: site %s: line above the header is not the"
                 " expected cfg %r (found %r)"
                 % (ctx, s["id"], s["cfg"],
                    lines[hstart - 1] if hstart > 0 else None))
        start = hstart - 1
    end = brace_block_end(view, hstart)
    header_end = hstart + len(s["header"])
    body = lines[header_end:end + 1]
    # The body is copied verbatim into the twin, so it must not
    # name the stream type itself.
    bview = code_view_lines(body)
    for j, bl in enumerate(bview):
        if "TcpStream" in bl or "tokio::net" in bl:
            fail("%s: site %s: body line %d names the stream"
                 " type (%r) — the generic-twin transform cannot"
                 " copy it verbatim; refusing to guess"
                 % (ctx, s["id"], j + 1, body[j]))
    return {"site": s, "start": start, "end": end,
            "header_span": (hstart, header_end), "body": body}


def transform_impl(lines, loc, indent):
    s = loc["site"]
    hstart, hend = loc["header_span"]
    header = lines[hstart:hend]
    out = []
    out.append(indent + BEGIN)
    for c in SITE_COMMENT.get(s["id"], GENERIC_COMMENT
                              if s["twin"] else []):
        out.append(indent + "// " + c)
    if s["cfg"] is not None:
        out.append(s["cfg"])
    out.append(indent + NOT_WASI_CFG)
    out.extend(lines[loc["start"] + (1 if s["cfg"] is not None
                                     else 0):loc["end"] + 1])
    if s["twin"]:
        if s["cfg"] is not None:
            out.append(s["cfg"])
        out.append(indent + WASI_CFG)
        out.extend(twin_header_lines(header, s["bounds"], indent))
        out.extend(loc["body"])
    out.append(indent + END)
    return out


def patch_connect(text, path):
    lines = text.split("\n")
    view = code_view_lines(lines)

    mod_spans = {}
    for name, _ in MODULES:
        mod_spans[name] = module_range(lines, view, name, path)
    socks_span = module_range(lines, view, "socks", path)

    locs = []
    # TlsInfoFactory section sites live OUTSIDE the modules.
    for s in TLSINFO_SITES:
        loc = locate_impl(lines, view, s, path)
        for name, (ms, me) in mod_spans.items():
            if ms <= loc["start"] <= me:
                fail("%s: site %s found inside mod %s — section"
                     " layout changed; refusing to guess"
                     % (path, s["id"], name))
        locs.append(loc)
    # Module sites + imports.
    for name, sites in MODULES:
        ms, me = mod_spans[name]
        for s in sites:
            locs.append(locate_impl(lines, view, s, path, ms, me))
        imp = [i for i in range(ms, me + 1)
               if lines[i] == IMPORT_LINE and view[i] == IMPORT_LINE]
        if len(imp) != 1:
            fail("%s: mod %s: expected exactly one %r, found %d"
                 % (path, name, IMPORT_LINE, len(imp)))
        locs.append({"site": {"id": name + "-import", "cfg": None},
                     "start": imp[0], "end": imp[0],
                     "import_of": name})

    # The 7th-shape guard: every tokio::net occurrence in the
    # code view must already be accounted for BEFORE we splice —
    # a known site span, the socks frontier, or a wasi-excluding
    # cfg gate (unix / windows / not(wasi)).
    spans = [(l["start"], l["end"]) for l in locs]
    for idx, vl in enumerate(view):
        if "tokio::net" not in vl:
            continue
        if any(a <= idx <= b for a, b in spans):
            continue
        if socks_span[0] <= idx <= socks_span[1]:
            continue
        if wasi_excluded(lines, view, idx):
            continue
        fail("%s:%d: unknown tokio::net shape — not a known"
             " stage-17 site, not the socks frontier, not under"
             " a wasi-excluding cfg: %s"
             % (path, idx + 1, lines[idx].strip()))

    # Splice, last site first so indices stay valid.
    for loc in sorted(locs, key=lambda l: l["start"],
                      reverse=True):
        if "import_of" in loc:
            ind = "    "
            repl = [ind + BEGIN,
                    ind + "// On WASI the name is not imported at"
                    " all: the concrete TcpStream impls in this",
                    ind + "// module are gated to non-WASI and the"
                    " WASI twins are generic over the stream",
                    ind + "// type (stage 17; see"
                    " ci/patch_reqwest_transport.py).",
                    ind + NOT_WASI_CFG,
                    IMPORT_LINE,
                    ind + END]
        else:
            first = lines[loc["header_span"][0]]
            indent = first[:len(first) - len(first.lstrip())]
            repl = transform_impl(lines, loc, indent)
        lines[loc["start"]:loc["end"] + 1] = repl
    return "\n".join(lines)


def wasi_excluded(lines, view, idx):
    """True if a cfg attribute above idx, within the same item
    (walk up to the item boundary: a blank line or a line that
    is just a closing brace), excludes WASI:
    not(target_os = "wasi"), cfg(unix), cfg(windows), or a
    cfg(any(... target_os ...)) list without wasi (upstream's
    OS gates). Multi-line impl headers put the cfg up to ~6
    lines above the tokio::net occurrence, hence the walk."""
    j = idx - 1
    while j >= 0 and idx - j <= 10:
        ws = view[j].strip()
        if ws == "" or ws == "}":
            return False
        if 'not(target_os = "wasi")' in ws:
            return True
        if ws.startswith("#[cfg(unix)]"):
            return True
        if ws.startswith("#[cfg") and "wasi" not in ws \
                and "not(" not in ws and "target_os" in ws:
            # cfg(target_os = "windows"), cfg(any(unix,
            # target_os = "windows")), ... — a positive OS gate
            # that does not name wasi excludes it.
            return True
        j -= 1
    return False


def verify_connect(text, path):
    lines = text.split("\n")
    view = code_view_lines(lines)
    if text.count(BEGIN) != len(TLSINFO_SITES) + \
            sum(len(s) for _, s in MODULES) + len(MODULES):
        fail("%s: expected %d stage-17 regions in connect.rs,"
             " found %d" % (path,
                            len(TLSINFO_SITES)
                            + sum(len(s) for _, s in MODULES)
                            + len(MODULES),
                            text.count(BEGIN)))
    if text.count(BEGIN) != text.count(END):
        fail("%s: unbalanced stage-17 markers (%d begin, %d end)"
             % (path, text.count(BEGIN), text.count(END)))

    # Every site's gated original + twin header, exactly once.
    for s in TLSINFO_SITES + [x for _, ss in MODULES for x in ss]:
        hdr = s["header"]
        hits = [i for i in range(len(lines) - len(hdr) + 1)
                if lines[i:i + len(hdr)] == hdr]
        if len(hits) != 1:
            fail("%s: site %s: original header found %d times"
                 " after patching" % (path, s["id"], len(hits)))
        i = hits[0]
        window = [ln.strip() for ln in lines[max(0, i - 2):i]]
        if NOT_WASI_CFG not in window:
            fail("%s: site %s: original impl is not gated"
                 " not(wasi)" % (path, s["id"]))
        if s["twin"]:
            th = twin_header_lines(hdr, s["bounds"],
                                   hdr[0][:len(hdr[0])
                                            - len(hdr[0].lstrip())])
            thits = [j for j in range(len(lines) - len(th) + 1)
                     if lines[j:j + len(th)] == th]
            if len(thits) != 1:
                fail("%s: site %s: generic twin header found %d"
                     " times" % (path, s["id"], len(thits)))
            j = thits[0]
            if WASI_CFG not in [ln.strip() for ln
                                in lines[max(0, j - 2):j]]:
                fail("%s: site %s: twin is not gated wasi"
                     % (path, s["id"]))
    # Imports: exactly one bare (gated) occurrence per module,
    # and the socks import untouched.
    imp_hits = [i for i, ln in enumerate(lines) if ln == IMPORT_LINE]
    if len(imp_hits) != len(MODULES) + 1:
        fail("%s: expected %d %r lines (2 gated module imports +"
             " socks), found %d"
             % (path, len(MODULES) + 1, IMPORT_LINE, len(imp_hits)))
    audit_tokio_net(lines, view, path)


def audit_tokio_net(lines, view, path):
    """Crate audit for connect.rs: every tokio::net occurrence
    in the code view must be inside a stage-17 region, inside
    mod socks (the named frontier — exactly its known import),
    or under a wasi-excluding cfg. Returns frontier notes."""
    socks_span = module_range(lines, view, "socks", path)
    in_region = False
    frontier = []
    problems = []
    for idx, vl in enumerate(view):
        stripped = lines[idx].strip()
        if stripped == BEGIN:
            if in_region:
                problems.append("%s:%d: nested stage-17 BEGIN"
                                % (path, idx + 1))
            in_region = True
            continue
        if stripped == END:
            if not in_region:
                problems.append("%s:%d: stage-17 END without"
                                " BEGIN" % (path, idx + 1))
            in_region = False
            continue
        if "tokio::net" not in vl:
            continue
        if in_region:
            continue
        if socks_span[0] <= idx <= socks_span[1]:
            frontier.append(idx)
            continue
        if wasi_excluded(lines, view, idx):
            continue
        problems.append("%s:%d: tokio::net reference reachable"
                        " on WASI: %s"
                        % (path, idx + 1, lines[idx].strip()))
    if in_region:
        problems.append("%s: unterminated stage-17 region" % path)
    if len(frontier) != 1 or \
            (frontier and lines[frontier[0]] != IMPORT_LINE):
        problems.append("%s: socks frontier changed shape"
                        " (expected exactly its TcpStream import,"
                        " found %d tokio::net lines)"
                        % (path, len(frontier)))
    if problems:
        for p in problems:
            print("ERROR: " + p, file=sys.stderr)
        fail("connect.rs audit failed (sites listed above)")
    return frontier


# ------------------------------------------------------------ client.rs

HELPER_HEAD = [
    '#[cfg(feature = "__rustls")]',
    "fn default_rustls_crypto_provider()"
    " -> Arc<rustls::crypto::CryptoProvider> {",
]
PROVIDER_OLD = "    Arc::new(rustls::crypto::aws_lc_rs::default_provider())"
PROVIDER_NEW = [
    "    " + PBEGIN,
    "    // The surgery removed the aws-lc-rs provider from the",
    "    // graph; the provider this graph carries is",
    "    // rustls-rustcrypto — the same one idevice's wasm-crypto",
    "    // path installs (rustls_rustcrypto::provider()). The",
    "    // __rustls-aws-lc-rs feature now also switches on the",
    "    // rustls-rustcrypto dependency (see Cargo.toml).",
    "    Arc::new(rustls_rustcrypto::provider())",
    "    " + PEND,
]


def patch_client(text, path):
    lines = text.split("\n")
    view = code_view_lines(lines)
    h = find_header(lines, view, HELPER_HEAD, path)
    end = brace_block_end(view, h)
    hits = [i for i in range(h, end + 1)
            if lines[i] == PROVIDER_OLD and view[i] == PROVIDER_OLD]
    if len(hits) != 1:
        fail("%s: expected exactly one provider line %r inside"
             " default_rustls_crypto_provider, found %d"
             % (path, PROVIDER_OLD, len(hits)))
    i = hits[0]
    if lines[i - 1] != '    #[cfg(feature = "__rustls-aws-lc-rs")]':
        fail("%s: provider line is not under the expected"
             " __rustls-aws-lc-rs cfg (found %r)"
             % (path, lines[i - 1]))
    lines[i:i + 1] = PROVIDER_NEW
    return "\n".join(lines)


def verify_client(text, path):
    lines = text.split("\n")
    view = code_view_lines(lines)
    if find_block_count(lines, PROVIDER_NEW) != 1:
        fail("%s: stage-17 provider swap block missing or"
             " altered" % path)
    for idx, vl in enumerate(view):
        if "aws_lc_rs" in vl:
            fail("%s:%d: aws_lc_rs remains in code view: %s"
                 % (path, idx + 1, lines[idx].strip()))
        if "rustls_rustcrypto::provider()" in vl and \
                lines[idx].strip() != \
                "Arc::new(rustls_rustcrypto::provider())":
            fail("%s:%d: unexpected rustls_rustcrypto use: %s"
                 % (path, idx + 1, lines[idx].strip()))


def find_block_count(lines, block):
    n = len(block)
    return sum(1 for i in range(len(lines) - n + 1)
               if lines[i:i + n] == block)


# ------------------------------------------------------------ manifest

FEATURE_OLD = '__rustls-aws-lc-rs = ["quinn?/rustls-aws-lc-rs"]'
FEATURE_NEW = '__rustls-aws-lc-rs = ["dep:rustls-rustcrypto",' \
    ' "quinn?/rustls-aws-lc-rs"]'
DEP_TABLE = [
    "",
    "# rafiboot-stage17: the provider the swapped fallback in",
    "# src/async_impl/client.rs names (ci/patch_reqwest_transport.py).",
    "# Optional, switched on by the __rustls-aws-lc-rs feature —",
    "# the same shape idevice uses for its wasm-crypto provider.",
    "[dependencies.rustls-rustcrypto]",
    'version = "0.0.2-alpha"',
    "optional = true",
]


def patch_manifest(text, path):
    lines = text.split("\n")
    if FEATURE_NEW in lines:
        new = lines
    elif FEATURE_OLD in lines:
        if lines.count(FEATURE_OLD) != 1:
            fail("%s: %r occurs %d times"
                 % (path, FEATURE_OLD, lines.count(FEATURE_OLD)))
        new = [FEATURE_NEW if ln == FEATURE_OLD else ln
               for ln in lines]
    elif any(ln.startswith("__rustls-aws-lc-rs")
             for ln in lines):
        fail("%s: __rustls-aws-lc-rs feature has an unrecognized"
             " shape — if this copy is pristine, run"
             " ci/patch_wasm_port.py first (surgery order);"
             " refusing to guess" % path)
    else:
        fail("%s: __rustls-aws-lc-rs feature not found — wrong"
             " tree?" % path)
    text2 = "\n".join(new)
    if "[dependencies.rustls-rustcrypto]" not in text2:
        if not text2.endswith("\n"):
            text2 += "\n"
        text2 += "\n".join(DEP_TABLE) + "\n"
    return text2


def verify_manifest(text, path):
    lines = text.split("\n")
    if lines.count(FEATURE_NEW) != 1:
        fail("%s: expected exactly one transformed feature line"
             " %r" % (path, FEATURE_NEW))
    if FEATURE_OLD in lines:
        fail("%s: untransformed feature line survived" % path)
    if text.count("[dependencies.rustls-rustcrypto]") != 1:
        fail("%s: rustls-rustcrypto dep table missing or"
             " duplicated" % path)
    i = lines.index("[dependencies.rustls-rustcrypto]")
    body = lines[i + 1:i + 3]
    if 'version = "0.0.2-alpha"' not in body or \
            "optional = true" not in body:
        fail("%s: rustls-rustcrypto dep table has unexpected"
             " body: %r" % (path, body))


# ------------------------------------------------------------ crate audit

def audit_crate(root, overrides=None):
    """Whole-crate code-view audit: zero aws_lc_rs anywhere;
    zero tokio::net outside connect.rs (whose sites the
    connect audit classifies). `overrides` maps a relpath to
    would-be contents, so a patch run audits the state it is
    ABOUT to write and a refusal leaves the copy untouched."""
    overrides = overrides or {}
    problems = []
    for dirpath, _dirs, files in os.walk(os.path.join(root, "src")):
        for fn in sorted(files):
            if not fn.endswith(".rs"):
                continue
            p = os.path.join(dirpath, fn)
            rel = os.path.relpath(p, root)
            text = overrides.get(rel, read_file(p))
            view = code_view_lines(text.split("\n"))
            for idx, vl in enumerate(view):
                if "aws_lc_rs" in vl:
                    problems.append("%s:%d: aws_lc_rs in code"
                                    " view" % (rel, idx + 1))
                if "tokio::net" in vl and rel != CONNECT_RS:
                    problems.append("%s:%d: tokio::net outside"
                                    " connect.rs: %s"
                                    % (rel, idx + 1,
                                       text.split("\n")[idx].strip()))
    if problems:
        for p in problems:
            print("ERROR: " + p, file=sys.stderr)
        fail("crate audit failed (sites listed above)")


# ------------------------------------------------------------ main

def main(argv):
    if len(argv) != 2:
        print("usage: patch_reqwest_transport.py"
              " <reqwest-copy-dir>", file=sys.stderr)
        return 3
    root = argv[1]
    connect_path = os.path.join(root, CONNECT_RS)
    client_path = os.path.join(root, CLIENT_RS)
    manifest_path = os.path.join(root, MANIFEST)
    for p in (connect_path, client_path, manifest_path):
        if not os.path.isfile(p):
            print("ERROR: expected file missing: %s" % p,
                  file=sys.stderr)
            return 3
    try:
        connect = read_file(connect_path)
        client = read_file(client_path)
        manifest = read_file(manifest_path)

        done = BEGIN in connect
        if done:
            verify_connect(connect, connect_path)
            verify_client(client, client_path)
            verify_manifest(manifest, manifest_path)
            audit_crate(root)
            print("patch_reqwest_transport: already patched;"
                  " verification clean (%s)" % root)
            return 0
        if PBEGIN in client or \
                "[dependencies.rustls-rustcrypto]" in manifest:
            fail("partial stage-17 state in %s — refusing to"
                 " guess; restore a pristine reqwest copy,"
                 " re-run ci/patch_wasm_port.py, then this"
                 " patcher" % root)

        new_connect = patch_connect(connect, connect_path)
        new_client = patch_client(client, client_path)
        new_manifest = patch_manifest(manifest, manifest_path)
        verify_connect(new_connect, connect_path)
        verify_client(new_client, client_path)
        verify_manifest(new_manifest, manifest_path)
        audit_crate(root, {CONNECT_RS: new_connect,
                           CLIENT_RS: new_client})
        write_file(connect_path, new_connect)
        write_file(client_path, new_client)
        write_file(manifest_path, new_manifest)
        print("patch_reqwest_transport: transport seam +"
              " provider swap applied to %s (TlsInfoFactory +"
              " TLS-conn Connection impls cfg-split with generic"
              " WASI twins over the seam stream; aws-lc fallback"
              " provider swapped to rustls-rustcrypto;"
              " NOTE: mod socks keeps its tokio::net"
              " construction — socks is off in this graph and"
              " WASI socks is a named frontier, not silently"
              " dropped)" % root)
        return 0
    except PatchFail as exc:
        print("ERROR: patch_reqwest_transport: %s" % exc,
              file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
