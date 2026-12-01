#!/usr/bin/env python3
# patch_wasi_paths.py — stage 22: std paths-API calls that
# are panic stubs on wasm32-wasip1 in rustc 1.100.
#
# Why: rustc 1.100's std reorganised its OS path queries
# under library/std/src/sys/paths/, and on wasm32-wasip1
# two of them are stubs that PANIC instead of answering:
#
#   * std::env::split_paths — sys/paths/unsupported.rs:18
#     panics "unsupported" the moment it is called.
#   * std::env::temp_dir — sys/paths/wasi.rs:44 panics the
#     same way, unconditionally (TMPDIR is not consulted).
#
# Proven with a probe binary built by this very rustc
# (20ddd0171) and run under the rootshell-faithful harness
# (stage-22 DIAGNOSIS.md): split_paths panics whenever it
# is called; the sibling APIs degrade gracefully
# (current_exe -> Err(Unsupported), Command spawn ->
# Err(58), current_dir/home_dir fine). Upstream siboot's
# older toolchain had the plain byte-split implementation,
# and upstream's own wasi code spells the temp dir "/tmp"
# for exactly this reason (rootshell/src/state.rs: "WASI
# has no temp_dir and no process id").
#
# Transforms:
#
#   W1  core-crate src/web.rs — web::available() split
#       PATH with std::env::split_paths. PATH is set in
#       every real shell, so available() trapped the whole
#       run before its first step (device, 2026-12-01
#       23:50: download + verify pass, launch, panic).
#       available() is called from main() and again from
#       preflight::run — the one call site serves both.
#       Now: split_path_list(), a local splitter with
#       std's exact unix semantics (probe-verified against
#       native 1.100 and on wasip1 itself: "" -> [""],
#       ":" -> ["", ""], "a::b" -> ["a", "", "b"]),
#       byte-wise so non-UTF-8 entries survive. The cfg
#       arms matter: wasm32-wasip1 is target_family
#       "wasm", NOT unix — a cfg(unix)/cfg(not(unix))
#       split silently selects the std fallback on wasi
#       (proven the hard way by this stage's first local
#       build) — so the wasi arm is spelled out with
#       std::os::wasi::ffi::OsStrExt, and only the
#       remaining targets keep std's splitter.
#
#   W2  isideload src/sideload/application.rs —
#       Application::new calls std::env::temp_dir() when
#       the path is a file. The core's sign step passes
#       the downloaded IPA (a file) through sign_app ->
#       Application::new, so signing (step 5) would trap
#       the same way. Now: "/tmp" on wasi — upstream
#       siboot's own spelling — std::env::temp_dir()
#       everywhere else. The extraction directory is
#       made with create_dir_all right below.
#
#   W3  isideload src/sideload/sideloader.rs — sign_app
#       ran Application::new through
#       tokio::task::spawn_blocking. There is no blocking
#       pool on wasip1: std thread spawn is Err(58) there
#       (probe), and tokio's pool turns that into
#       SpawnError::NoThreads, so the call could only
#       fail and sign_app would stop with an error before
#       opening the archive. The core crate's own call
#       sites were rewritten to the inline
#       rafiboot_rt::spawn_blocking shim by
#       ci/patch_executor.py; this vendored call is the
#       same port spelled out — run it inline.
#       Application::new's own Report propagates
#       unchanged (the map_err only ever converted the
#       JoinError that can no longer occur).
#
# Placement in ci/build-rafiboot.sh: vendor run beside
# ci/patch_chunked_io.py's vendor runs (both isideload
# copies; anchors are the post-vendor-wasi shapes); core
# run right after ci/patch_chunked_io.py's core run
# (web.rs anchors are the final core-crate shapes).
# Under set -eu the patcher's exit 2 stops the build
# HERE with the named site.
#
# Idempotent like the other patchers: a tree carrying a
# transform's marker verifies clean and exits 0; a file
# carrying only the marker without the shape, or a
# surviving panicking anchor, fails.

import os
import sys

WEB = "src/web.rs"
APP = "src/sideload/application.rs"
LOADER = "src/sideload/sideloader.rs"

WEB_MARKER = "fn split_path_list("
APP_MARKER = "Stage 22 (rafiboot): std::env::temp_dir() panics on"
LOADER_MARKER = "Stage 22 (rafiboot): run the extraction inline"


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


# ------------------------------------------------------------ transforms

WEB_OLD = (
    "    std::env::var_os(\"PATH\").is_some_and(|path| {\n"
    "        std::env::split_paths(&path).any(|dir| {\n"
)

WEB_NEW = (
    "    std::env::var_os(\"PATH\").is_some_and(|path| {\n"
    "        split_path_list(&path).iter().any(|dir| {\n"
)

WEB_HELPER_ANCHOR = (
    "/// Opens `url` in Open Minis's browser, in a sheet over its terminal:\n"
)

WEB_HELPER = (
    "/// `PATH`, split into its entries — by hand. std::env::split_paths\n"
    "/// is a panic stub on wasm32-wasip1 in rustc 1.100 (std's\n"
    "/// sys/paths/unsupported.rs traps \"unsupported\" the moment it is\n"
    "/// called), and available() is called on every full run — from\n"
    "/// main, and again from preflight — in shells that always set\n"
    "/// PATH, so the run died before its first step everywhere but in\n"
    "/// a PATH-less test env. Stage 22 (see ci/patch_wasi_paths.py).\n"
    "/// Unix semantics, exactly std's own (probe-verified against the\n"
    "/// native build of the same rustc, and on wasip1 itself):\n"
    "/// entries split on ':', empty entries stay empty (the current\n"
    "/// directory, for lookup purposes), byte-wise so non-UTF-8\n"
    "/// entries survive. The cfg arms matter: wasm32-wasip1 is\n"
    "/// target_family \"wasm\", NOT unix — cfg(unix) is false there,\n"
    "/// so the wasi arm is spelled out with its own OsStrExt, and\n"
    "/// only the remaining targets (windows) keep std's splitter,\n"
    "/// which works there.\n"
    "#[cfg(unix)]\n"
    "fn split_path_list(path: &std::ffi::OsStr) -> Vec<std::path::PathBuf> {\n"
    "    use std::os::unix::ffi::OsStrExt;\n"
    "    path.as_bytes()\n"
    "        .split(|b| *b == b':')\n"
    "        .map(|entry| std::path::PathBuf::from(std::ffi::OsStr::from_bytes(entry)))\n"
    "        .collect()\n"
    "}\n"
    "\n"
    "#[cfg(target_os = \"wasi\")]\n"
    "fn split_path_list(path: &std::ffi::OsStr) -> Vec<std::path::PathBuf> {\n"
    "    use std::os::wasi::ffi::OsStrExt;\n"
    "    path.as_bytes()\n"
    "        .split(|b| *b == b':')\n"
    "        .map(|entry| std::path::PathBuf::from(std::ffi::OsStr::from_bytes(entry)))\n"
    "        .collect()\n"
    "}\n"
    "\n"
    "#[cfg(not(any(unix, target_os = \"wasi\")))]\n"
    "fn split_path_list(path: &std::ffi::OsStr) -> Vec<std::path::PathBuf> {\n"
    "    std::env::split_paths(path).collect()\n"
    "}\n"
    "\n"
)


def patch_web(text):
    text = replace_once(text, WEB_OLD, WEB_NEW,
                        WEB + " available() PATH split")
    text = replace_once(text, WEB_HELPER_ANCHOR,
                        WEB_HELPER + WEB_HELPER_ANCHOR,
                        WEB + " split_path_list insertion")
    return text


APP_OLD = (
    "        if path.is_file() {\n"
    "            let temp_dir = std::env::temp_dir();\n"
)

APP_NEW = (
    "        if path.is_file() {\n"
    "            // Stage 22 (rafiboot): std::env::temp_dir() panics on\n"
    "            // wasm32-wasip1 (std sys/paths/wasi.rs — WASI has no\n"
    "            // temp dir and TMPDIR is not consulted); upstream\n"
    "            // siboot's own wasi code spells it \"/tmp\" for the\n"
    "            // same reason (rootshell/src/state.rs). The\n"
    "            // extraction directory is created with\n"
    "            // create_dir_all below.\n"
    "            let temp_dir = if cfg!(target_os = \"wasi\") {\n"
    "                PathBuf::from(\"/tmp\")\n"
    "            } else {\n"
    "                std::env::temp_dir()\n"
    "            };\n"
)


def patch_app(text):
    text = replace_once(text, APP_OLD, APP_NEW,
                        APP + " temp_dir")
    return text


LOADER_OLD = (
    "            let mut app = tokio::task::spawn_blocking(move || Application::new(app_path))\n"
    "                .await\n"
    "                .map_err(|e| report!(\"Failed to open application archive: {e}\"))??;\n"
)

LOADER_NEW = (
    "            // Stage 22 (rafiboot): run the extraction inline. On\n"
    "            // wasm32-wasip1 there is no blocking pool to run it\n"
    "            // on — std thread spawn is Err(58) there, so tokio's\n"
    "            // spawn_blocking could only fail\n"
    "            // (SpawnError::NoThreads) and sign_app would stop\n"
    "            // before opening the archive at all. The core crate's\n"
    "            // own call sites were rewritten to the inline\n"
    "            // rafiboot_rt::spawn_blocking shim by\n"
    "            // ci/patch_executor.py; this vendored call is the\n"
    "            // same port spelled out. Application::new's own\n"
    "            // Report propagates unchanged.\n"
    "            let mut app = Application::new(app_path)?;\n"
)


def patch_loader(text):
    text = replace_once(text, LOADER_OLD, LOADER_NEW,
                        LOADER + " spawn_blocking extraction")
    return text


FILES = {
    WEB: (WEB_MARKER, patch_web,
          "std::env::split_paths(&path)"),
    APP: (APP_MARKER, patch_app,
          "let temp_dir = std::env::temp_dir();"),
    LOADER: (LOADER_MARKER, patch_loader,
             "tokio::task::spawn_blocking(move || Application::new(app_path))"),
}


# ------------------------------------------------------------ main


def main(argv):
    if len(argv) != 2:
        print("usage: patch_wasi_paths.py <tree-dir>",
              file=sys.stderr)
        return 3
    root = argv[1]
    present = [rel for rel in FILES
               if os.path.isfile(os.path.join(root, rel))]
    if not present:
        print("ERROR: none of %s found under %s"
              % (", ".join(sorted(FILES)), root),
              file=sys.stderr)
        return 3
    try:
        changed = []
        for rel in present:
            marker, transform, old_anchor = FILES[rel]
            path = os.path.join(root, rel)
            text = read_file(path)
            if marker in text:
                forbid(text, old_anchor, rel)
                continue
            new = transform(text)
            require(new, marker, rel)
            forbid(new, old_anchor, rel)
            write_file(path, new)
            changed.append(rel)
        if changed:
            print("patch_wasi_paths: replaced the wasip1"
                  " paths-API panics in %s (%s)"
                  % (root, ", ".join(sorted(changed))))
        else:
            print("patch_wasi_paths: already patched;"
                  " verification clean (%s)" % root)
        return 0
    except PatchFail as exc:
        print("ERROR: patch_wasi_paths: %s" % exc,
              file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
