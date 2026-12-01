#!/usr/bin/env python3
# patch_hyper_util_socket2.py — stage 11: cut socket2 out of the
# wasm32-wasip1 build INSIDE the surgery's patched hyper-util copy.
#
# Why: socket2 v0.6.5 has no sys backend for wasm32-wasip1
# (error[E0583] + "Socket2 doesn't support the compile target",
# Codemagic builds #8/#9). Build #9's diagnosis named the parent
# exactly: socket2 is pulled by hyper-util ALONE (features "all" +
# "default"), via its client-legacy feature, in both graphs — and
# hyper-util is already a [patch.crates-io] copy made by
# == graph surgery ==, so the cut happens in the copy, at surgery
# time, after ci/patch_wasm_port.py has done the manifest layer.
#
# The route (primary, deterministic):
#   1. Manifest: hyper-util's [dependencies.socket2] table is moved
#      verbatim under
#      [target.'cfg(not(target_os = "wasi"))'.dependencies.socket2],
#      so cargo never resolves socket2 for the wasip1 target. The
#      "dep:socket2" forward in client-legacy stays — cargo accepts
#      feature forwards to target-gated optional deps; the feature
#      simply has nothing to enable on WASI. Non-WASI targets are
#      completely unaffected.
#   2. Source (src/client/legacy/connect/http.rs — the ONLY file
#      with socket2 references, verified against the real
#      hyper-util 0.1.20 and 0.1.21 sources):
#        - `use socket2::TcpKeepalive;` is cfg(not(wasi))-gated.
#        - The whole `impl TcpKeepaliveConfig` block (it only
#          builds socket2::TcpKeepalive values) is cfg(not(wasi))-
#          gated. The TcpKeepaliveConfig struct itself is plain
#          data and stays.
#        - `fn bind_local_address` (takes &socket2::Socket) is
#          cfg(not(wasi))-gated; its only caller is the non-WASI
#          socket constructor below.
#        - `fn connect` is split: everything that built and
#          configured the socket2 Socket and converted it into a
#          Tokio TcpSocket moves, VERBATIM, into
#          `#[cfg(not(target_os = "wasi"))] fn open_tcp_socket`;
#          a `#[cfg(target_os = "wasi")] fn open_tcp_socket` twin
#          creates the socket through Tokio's own TcpSocket
#          (new_v4/new_v6 + bind for the local address). The
#          socket2-only options (TCP keepalive, interface bind,
#          packet mark, TCP user timeout) are skipped on WASI;
#          everything Tokio itself sets (reuseaddr, buffer sizes,
#          the connect + timeout tail in fn connect) is shared and
#          unchanged. Behavior on non-WASI targets is byte-for-byte
#          the original logic.
#        - The one other socket2 site, the `interface()` test, is
#          already gated #[cfg(any(target_os = "android",
#          target_os = "fuchsia", target_os = "linux"))] upstream —
#          WASI is not in that list, so it never compiles for
#          wasip1. It is left untouched and the verifier accepts it
#          via that pre-existing gate.
#      Every gated region is wrapped in rafiboot-stage11 marker
#      comments, and the verifier (which also runs on re-runs)
#      fails loudly if any non-comment `socket2` reference in src/
#      sits outside a marker region or that pre-existing gate.
#
# Shapes are matched by exact patterns taken from the real
# 0.1.20 / 0.1.21 sources; ANY deviation (missing pattern, extra
# unhandled reference, partial state) is a loud failure with the
# site named — never a silent skip.
#
# Usage: patch_hyper_util_socket2.py <hyper-util-copy-dir>
# Exit:  0 = patched (or already patched and verified)
#        2 = pattern / verification failure (site named on stderr)
#        3 = usage / IO error

import os
import sys

BEGIN = "// rafiboot-stage11: socket2 gated to non-WASI targets -- begin"
END = "// rafiboot-stage11: socket2 gated -- end"
CFG = '#[cfg(not(target_os = "wasi"))]'
TARGET_HEADER = "[target.'cfg(not(target_os = \"wasi\"))'.dependencies.socket2]"
PLAIN_HEADER = "[dependencies.socket2]"
MANIFEST_MARK = "# rafiboot-stage11: socket2 gated to non-WASI targets"
HTTP_RS = os.path.join("src", "client", "legacy", "connect", "http.rs")


class PatchFail(Exception):
    pass


def fail(msg):
    raise PatchFail(msg)


# ---------------------------------------------------------------- manifest

def patch_manifest(text, path):
    lines = text.split("\n")
    if PLAIN_HEADER not in lines:
        fail("%s: %s table not found and target-gated table %s"
             " also absent -- unexpected manifest shape"
             % (path, PLAIN_HEADER, "state"))
    start = lines.index(PLAIN_HEADER)
    body = []
    i = start + 1
    while i < len(lines) and not lines[i].startswith("["):
        if lines[i].strip():
            body.append(lines[i])
        i += 1
    if not any(b.startswith("version") for b in body):
        fail("%s: %s table has no version line -- refusing to move"
             " an unrecognized table. Body: %r" % (path, PLAIN_HEADER, body))
    if "optional = true" not in body:
        fail("%s: %s table is not optional = true -- refusing to"
             " target-gate a non-optional dep. Body: %r"
             % (path, PLAIN_HEADER, body))
    if '"dep:socket2"' not in text:
        fail('%s: feature forward "dep:socket2" not found -- the'
             " client-legacy feature shape changed; refusing to guess"
             % path)
    replacement = [
        MANIFEST_MARK + " (ci/patch_hyper_util_socket2.py): socket2",
        "# has no wasm32-wasip1 backend; the dep below is gated to",
        "# non-WASI targets and every use site in",
        "# src/client/legacy/connect/http.rs is cfg-gated with it.",
        TARGET_HEADER,
    ] + body
    lines[start:i] = replacement
    # Drop blank lines the removal may have doubled up is unnecessary;
    # TOML does not care. Return joined text.
    return "\n".join(lines)


def verify_manifest(text, path):
    lines = text.split("\n")
    if PLAIN_HEADER in lines:
        fail("%s: %s still present -- socket2 is still resolvable"
             " for wasm32-wasip1" % (path, PLAIN_HEADER))
    if lines.count(TARGET_HEADER) != 1:
        fail("%s: expected exactly one %s table, found %d"
             % (path, TARGET_HEADER, lines.count(TARGET_HEADER)))
    start = lines.index(TARGET_HEADER)
    body = []
    i = start + 1
    while i < len(lines) and not lines[i].startswith("["):
        if lines[i].strip():
            body.append(lines[i])
        i += 1
    if not any(b.startswith("version") for b in body):
        fail("%s: target-gated socket2 table lost its version line: %r"
             % (path, body))
    if "optional = true" not in body:
        fail("%s: target-gated socket2 table lost optional = true: %r"
             % (path, body))
    if '"dep:socket2"' not in text:
        fail('%s: feature forward "dep:socket2" missing after patch'
             % path)


# ---------------------------------------------------------------- source

def block_end(lines, start, ctx):
    """Index of the line on which the brace depth opened at/after
    `start` returns to zero. Naive per-line brace counting; the
    three regions this is used on contain no braces inside string
    literals (verified against the real 0.1.20/0.1.21 sources), and
    callers cross-check the following line as an anchor."""
    depth = 0
    seen = False
    for i in range(start, len(lines)):
        depth += lines[i].count("{") - lines[i].count("}")
        if "{" in lines[i]:
            seen = True
        if seen and depth == 0:
            return i
    fail("%s: brace counting never closed the block starting at"
         " line %d" % (ctx, start + 1))


def next_nonblank(lines, i):
    while i < len(lines) and not lines[i].strip():
        i += 1
    return lines[i] if i < len(lines) else ""


def find_exact(lines, needle, ctx):
    hits = [i for i, ln in enumerate(lines) if ln == needle]
    if len(hits) != 1:
        fail("%s: expected exactly one line %r, found %d"
             % (ctx, needle, len(hits)))
    return hits[0]


def wrap_region(lines, start, end):
    """Insert BEGIN+CFG before `start` and END after `end`
    (indices into the current list). Returns the new list."""
    return (lines[:start] + [BEGIN, CFG] + lines[start:end + 1]
            + [END] + lines[end + 1:])


def patch_source(text, path):
    lines = text.split("\n")

    # --- (d) fn connect -> open_tcp_socket pair + slim connect ----
    cstart = find_exact(lines, "fn connect(", path)
    sig_end = None
    for i in range(cstart, min(cstart + 8, len(lines))):
        if lines[i].endswith(
                ") -> Result<impl Future<Output = Result<TcpStream,"
                " ConnectError>>, ConnectError> {"):
            sig_end = i
            break
    if sig_end is None:
        fail("%s: fn connect signature tail not found in the 8 lines"
             " after line %d -- shape changed" % (path, cstart + 1))
    conv = None
    for i in range(sig_end, len(lines)):
        if lines[i] == ("    let socket = TcpSocket::from_std_stream"
                        "(socket.into());"):
            conv = i
            break
    if conv is None:
        fail("%s: TcpSocket::from_std_stream conversion line not"
             " found inside fn connect" % path)
    cend = block_end(lines, cstart, path)
    anchor = next_nonblank(lines, cend + 1)
    if not anchor.startswith("impl ConnectingTcp"):
        fail("%s: fn connect does not end where expected (next item"
             " is %r, not impl ConnectingTcp) -- brace counting or"
             " shape is off" % (path, anchor))

    body = lines[sig_end + 1:conv]          # verbatim socket2 body
    tail = lines[conv + 1:cend + 1]         # verbatim tail incl. "}"
    sig = lines[cstart:sig_end + 1]         # verbatim connect signature

    wasi_variant = [
        "",
        '#[cfg(target_os = "wasi")]',
        "fn open_tcp_socket(",
        "    addr: &SocketAddr,",
        "    config: &Config,",
        ") -> Result<TcpSocket, ConnectError> {",
        "    // socket2 has no wasm32-wasip1 backend, so on WASI the",
        "    // socket is created through Tokio's own TcpSocket",
        "    // instead. The socket2-only options (TCP keepalive,",
        "    // interface bind, packet mark, TCP user timeout) are",
        "    // skipped on WASI; the local-address bind is kept",
        "    // through TcpSocket::bind.",
        "    let socket = match addr {",
        "        SocketAddr::V4(_) => TcpSocket::new_v4(),",
        "        SocketAddr::V6(_) => TcpSocket::new_v6(),",
        "    }",
        '    .map_err(ConnectError::m("tcp open error"))?;',
        "",
        "    match (addr, &config.local_address_ipv4,"
        " &config.local_address_ipv6) {",
        "        (SocketAddr::V4(_), Some(local), _) => socket",
        "            .bind(SocketAddr::new((*local).into(), 0))",
        '            .map_err(ConnectError::m("tcp bind local'
        ' error"))?,',
        "        (SocketAddr::V6(_), _, Some(local)) => socket",
        "            .bind(SocketAddr::new((*local).into(), 0))",
        '            .map_err(ConnectError::m("tcp bind local'
        ' error"))?,',
        "        _ => {}",
        "    }",
        "",
        "    Ok(socket)",
        "}",
    ]

    new_block = (
        [BEGIN,
         CFG,
         "fn open_tcp_socket(",
         "    addr: &SocketAddr,",
         "    config: &Config,",
         ") -> Result<TcpSocket, ConnectError> {"]
        + body
        + ["    Ok(TcpSocket::from_std_stream(socket.into()))",
           "}"]
        + wasi_variant
        + [END,
           ""]
        + sig
        + ["    let socket = open_tcp_socket(addr, config)?;"]
        + tail
    )
    lines = lines[:cstart] + new_block + lines[cend + 1:]

    # --- (c) fn bind_local_address --------------------------------
    bstart = None
    for i, ln in enumerate(lines):
        if ln.startswith("fn bind_local_address("):
            if bstart is not None:
                fail("%s: fn bind_local_address found twice" % path)
            bstart = i
    if bstart is None:
        fail("%s: fn bind_local_address not found" % path)
    bend = block_end(lines, bstart, path)
    anchor = next_nonblank(lines, bend + 1)
    if anchor != "fn connect(" and not anchor.startswith(
            "// rafiboot-stage11"):
        fail("%s: fn bind_local_address does not end where expected"
             " (next item is %r)" % (path, anchor))
    lines = wrap_region(lines, bstart, bend)

    # --- (b) impl TcpKeepaliveConfig -------------------------------
    istart = find_exact(lines, "impl TcpKeepaliveConfig {", path)
    iend = block_end(lines, istart, path)
    anchor = next_nonblank(lines, iend + 1)
    if not anchor.startswith("// ===== impl HttpConnector ====="):
        fail("%s: impl TcpKeepaliveConfig does not end where"
             " expected (next line is %r)" % (path, anchor))
    lines = wrap_region(lines, istart, iend)

    # --- (a) the TcpKeepalive import -------------------------------
    ustart = find_exact(lines, "use socket2::TcpKeepalive;", path)
    lines = wrap_region(lines, ustart, ustart)

    return "\n".join(lines)


def verify_source(text, path):
    lines = text.split("\n")
    joined = text
    if joined.count("fn open_tcp_socket(") != 2:
        fail("%s: expected exactly 2 fn open_tcp_socket definitions"
             " (non-WASI + WASI), found %d"
             % (path, joined.count("fn open_tcp_socket(")))
    if "TcpSocket::new_v4" not in joined:
        fail("%s: WASI open_tcp_socket variant missing"
             " (TcpSocket::new_v4 not found)" % path)
    if ("    let socket = open_tcp_socket(addr, config)?;"
            not in lines):
        fail("%s: fn connect does not call open_tcp_socket" % path)
    if ("    let socket = TcpSocket::from_std_stream(socket.into());"
            in lines):
        fail("%s: the original from_std_stream statement survived"
             " -- the connect restructure is incomplete" % path)
    n_uses = sum(1 for ln in lines
                 if ln.strip() == "use socket2::{Domain, Protocol,"
                                  " Socket, Type};")
    if n_uses != 2:
        fail("%s: expected exactly 2 'use socket2::{Domain, ...}'"
             " lines (gated helper + pre-gated interface test),"
             " found %d" % (path, n_uses))


def verify_no_ungated_socket2(root):
    """Every non-comment `socket2` reference under src/ must sit
    inside a rafiboot-stage11 marker region or under the one
    pre-existing upstream gate (the interface() test, whose cfg
    names target_os values that exclude wasi)."""
    problems = []
    for dirpath, _dirs, files in os.walk(os.path.join(root, "src")):
        for name in sorted(files):
            if not name.endswith(".rs"):
                continue
            fpath = os.path.join(dirpath, name)
            with open(fpath, encoding="utf-8") as fh:
                lines = fh.read().split("\n")
            in_region = False
            for idx, ln in enumerate(lines):
                if ln.strip() == BEGIN:
                    if in_region:
                        problems.append(
                            "%s:%d: nested stage-11 BEGIN marker"
                            % (fpath, idx + 1))
                    in_region = True
                    continue
                if ln.strip() == END:
                    if not in_region:
                        problems.append(
                            "%s:%d: stage-11 END marker without"
                            " BEGIN" % (fpath, idx + 1))
                    in_region = False
                    continue
                if "socket2" not in ln:
                    continue
                if ln.strip().startswith("//"):
                    continue            # comments / doc URLs / markers
                if in_region:
                    continue            # patcher-gated region
                # Pre-existing upstream gate: a cfg(any(target_os…))
                # without "wasi" within the 10 lines above (the
                # interface() test's attribute block).
                window = lines[max(0, idx - 10):idx]
                if any("#[cfg(any(" in w and "target_os" in w
                       and "wasi" not in w for w in window):
                    continue
                problems.append(
                    "%s:%d: ungated socket2 reference: %s"
                    % (fpath, idx + 1, ln.strip()))
            if in_region:
                problems.append(
                    "%s: unterminated stage-11 marker region" % fpath)
    if problems:
        for p in problems:
            print("ERROR: " + p, file=sys.stderr)
        fail("ungated socket2 references remain (listed above)")


# ---------------------------------------------------------------- main

def read_file(p):
    with open(p, encoding="utf-8") as fh:
        return fh.read()


def write_file(p, text):
    with open(p, "w", encoding="utf-8") as fh:
        fh.write(text)


def main(argv):
    if len(argv) != 2:
        print("usage: patch_hyper_util_socket2.py"
              " <hyper-util-copy-dir>", file=sys.stderr)
        return 3
    root = argv[1]
    manifest_path = os.path.join(root, "Cargo.toml")
    http_path = os.path.join(root, HTTP_RS)
    for p in (manifest_path, http_path):
        if not os.path.isfile(p):
            print("ERROR: expected file missing: %s" % p,
                  file=sys.stderr)
            return 3
    try:
        manifest = read_file(manifest_path)
        source = read_file(http_path)

        manifest_done = TARGET_HEADER in manifest \
            and PLAIN_HEADER not in manifest
        source_done = BEGIN in source

        if manifest_done and source_done:
            verify_manifest(manifest, manifest_path)
            verify_source(source, http_path)
            verify_no_ungated_socket2(root)
            print("patch_hyper_util_socket2: already patched;"
                  " verification clean (%s)" % root)
            return 0
        if manifest_done != source_done:
            fail("partial stage-11 state in %s (manifest patched:"
                 " %s, source patched: %s) -- refusing to guess;"
                 " restore a pristine hyper-util copy and re-run"
                 % (root, manifest_done, source_done))

        new_manifest = patch_manifest(manifest, manifest_path)
        new_source = patch_source(source, http_path)
        verify_manifest(new_manifest, manifest_path)
        verify_source(new_source, http_path)
        write_file(manifest_path, new_manifest)
        write_file(http_path, new_source)
        verify_no_ungated_socket2(root)
        print("patch_hyper_util_socket2: socket2 cut applied to %s"
              " (dep target-gated to non-WASI; use sites cfg-gated"
              " in src/client/legacy/connect/http.rs)" % root)
        return 0
    except PatchFail as exc:
        print("ERROR: patch_hyper_util_socket2: %s" % exc,
              file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
