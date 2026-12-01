#!/usr/bin/env python3
# patch_chunked_io.py — stage 21: every file read in the
# pipeline that can exceed rootshell's single-read reply
# cap is streamed in 32 KiB chunks.
#
# Why: rootshell's WASI host returns FS read replies as
# base64 JSON through a 64 KiB SharedArrayBuffer slot and
# answers EINVAL (os error 28) to any single fd_read whose
# reply would not fit — raw read cap ≈ 49,100 bytes
# (VERIFY_READ_DIAGNOSIS.md, proven on device + reproduced
# locally). Modern std's fs::read / read_to_end size their
# first fd_read from fstat, so ANY one-shot read of a file
# over the cap dies inside rootshell. Stage 20's verify
# was the first site; the stage-21 audit
# (LANDMINE_AUDIT.md) found the remaining reachable ones.
# This patcher converts them to explicit File::read loops
# over a fixed 32 KiB buffer — File::read with a fixed
# buffer issues fd_read of exactly the buffer size, so
# every host reply is ~43.7 KB, inside the slot:
#
#   C1  core-crate src/install.rs — the AFC upload loop
#       (pipeline step 6) read each signed-bundle file
#       whole with std::fs::read, then write_entire'd it.
#       Bundle files include the app executable —
#       megabytes. Now: File::open, then per chunk
#       read → write_entire, same Fail messages.
#   C2  isideload src/sideload/bundle.rs — Bundle::new
#       read Info.plist with fs::read. Info.plists are
#       small in practice, but the read sits on the
#       signing path for every IPA and its size is the
#       IPA author's choice, not ours. Now: the same
#       32 KiB streaming loop into a Vec, same
#       SideloadError shape.
#
# Sites the audit cleared WITHOUT conversion (proof in
# LANDMINE_AUDIT.md): pairing/session/settings files are
# structurally small; isideload's own AFC upload and
# idevice's installation helpers have no caller in this
# binary; test-module reads never compile into the wasm.
#
# Placement in ci/build-rafiboot.sh: core-crate run right
# after ci/patch_verify_cmd.py (its anchors are the final
# shapes; install.rs is untouched by earlier patchers);
# isideload runs beside ci/patch_vendor_wasi.py on both
# vendor copies (its anchors are the pristine vendor
# shapes). Under set -eu the patcher's exit 2 stops the
# build HERE with the named site.
#
# Idempotent like the other patchers: a tree carrying
# BOTH markers (per file) verifies clean and exits 0; a
# file carrying only the marker without the shape, or a
# surviving one-shot anchor, fails.

import os
import sys

INSTALL = "src/install.rs"
BUNDLE = "src/sideload/bundle.rs"

INSTALL_MARKER = "let mut local = std::fs::File::open(app_dir.join(&entry.relative))"
BUNDLE_MARKER = "Stage 21 (rafiboot): stream the read in 32 KiB chunks"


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

INSTALL_OLD = (
    "        let bytes = std::fs::read(app_dir.join(&entry.relative))\n"
    "            .map_err(|e| Fail::new(format!(\"Couldn't read {}.\", entry.relative), e.to_string()))?;\n"
    "        let mut file = afc\n"
    "            .open(remote.clone(), AfcFopenMode::WrOnly)\n"
    "            .await\n"
    "            .map_err(|e| {\n"
    "                Fail::new(\n"
    "                    format!(\"Couldn't create {remote} on this iPhone.\"),\n"
    "                    chain(&e),\n"
    "                )\n"
    "            })?;\n"
    "        file.write_entire(&bytes).await.map_err(|e| {\n"
    "            Fail::new(\n"
    "                format!(\"The upload of {} broke off.\", entry.relative),\n"
    "                chain(&e),\n"
    "            )\n"
    "        })?;\n"
)

INSTALL_NEW = (
    "        // Stage 21: stream the file in 32 KiB chunks. A one-shot\n"
    "        // std::fs::read of a bundle file (the app executable is\n"
    "        // megabytes) issues one giant fd_read, and rootshell's\n"
    "        // WASI host answers EINVAL to any single read over\n"
    "        // ~49,100 bytes (64 KiB reply slot — see\n"
    "        // ci/patch_verify_cmd.py). Each chunk is written as it\n"
    "        // is read; the Fail messages are the old ones.\n"
    "        let mut local = std::fs::File::open(app_dir.join(&entry.relative))\n"
    "            .map_err(|e| Fail::new(format!(\"Couldn't read {}.\", entry.relative), e.to_string()))?;\n"
    "        let mut file = afc\n"
    "            .open(remote.clone(), AfcFopenMode::WrOnly)\n"
    "            .await\n"
    "            .map_err(|e| {\n"
    "                Fail::new(\n"
    "                    format!(\"Couldn't create {remote} on this iPhone.\"),\n"
    "                    chain(&e),\n"
    "                )\n"
    "            })?;\n"
    "        {\n"
    "            use std::io::Read;\n"
    "            let mut buf = [0u8; 32 * 1024];\n"
    "            loop {\n"
    "                let n = local.read(&mut buf).map_err(|e| {\n"
    "                    Fail::new(format!(\"Couldn't read {}.\", entry.relative), e.to_string())\n"
    "                })?;\n"
    "                if n == 0 {\n"
    "                    break;\n"
    "                }\n"
    "                file.write_entire(&buf[..n]).await.map_err(|e| {\n"
    "                    Fail::new(\n"
    "                        format!(\"The upload of {} broke off.\", entry.relative),\n"
    "                        chain(&e),\n"
    "                    )\n"
    "                })?;\n"
    "            }\n"
    "        }\n"
)


def patch_install(text):
    text = replace_once(text, INSTALL_OLD, INSTALL_NEW,
                        INSTALL + " upload loop")
    return text


BUNDLE_OLD = (
    "        let plist_data = fs::read(&info_plist_path).context(SideloadError::InvalidBundle(\n"
    "            \"Failed to read Info.plist\".to_string(),\n"
    "        ))?;\n"
)

BUNDLE_NEW = (
    "        // Stage 21 (rafiboot): stream the read in 32 KiB chunks —\n"
    "        // a one-shot fs::read issues one fd_read sized from fstat,\n"
    "        // and rootshell's WASI host answers EINVAL to any single\n"
    "        // read over ~49,100 bytes (64 KiB reply slot).\n"
    "        let plist_data = {\n"
    "            use std::io::Read;\n"
    "            let mut f = std::fs::File::open(&info_plist_path).context(\n"
    "                SideloadError::InvalidBundle(\"Failed to read Info.plist\".to_string()),\n"
    "            )?;\n"
    "            let mut data = Vec::new();\n"
    "            let mut buf = [0u8; 32 * 1024];\n"
    "            loop {\n"
    "                let n = f.read(&mut buf).context(SideloadError::InvalidBundle(\n"
    "                    \"Failed to read Info.plist\".to_string(),\n"
    "                ))?;\n"
    "                if n == 0 {\n"
    "                    break;\n"
    "                }\n"
    "                data.extend_from_slice(&buf[..n]);\n"
    "            }\n"
    "            data\n"
    "        };\n"
)


def patch_bundle(text):
    text = replace_once(text, BUNDLE_OLD, BUNDLE_NEW,
                        BUNDLE + " Info.plist read")
    return text


FILES = {
    INSTALL: (INSTALL_MARKER, patch_install,
              "std::fs::read(app_dir.join(&entry.relative))"),
    BUNDLE: (BUNDLE_MARKER, patch_bundle,
             "fs::read(&info_plist_path)"),
}


# ------------------------------------------------------------ main


def main(argv):
    if len(argv) != 2:
        print("usage: patch_chunked_io.py <tree-dir>",
              file=sys.stderr)
        return 3
    root = argv[1]
    present = [rel for rel in FILES
               if os.path.isfile(os.path.join(root, rel))]
    if not present:
        print("ERROR: neither %s nor %s found under %s"
              % (INSTALL, BUNDLE, root), file=sys.stderr)
        return 3
    try:
        changed = []
        for rel in present:
            marker, transform, old_anchor = FILES[rel]
            path = os.path.join(root, rel)
            text = read_file(path)
            if marker in text:
                require(text, "32 * 1024", rel)
                forbid(text, old_anchor, rel)
                continue
            new = transform(text)
            require(new, marker, rel)
            forbid(new, old_anchor, rel)
            write_file(path, new)
            changed.append(rel)
        if changed:
            print("patch_chunked_io: streamed the >49 KB-cap"
                  " reads in %s (%s)"
                  % (root, ", ".join(sorted(changed))))
        else:
            print("patch_chunked_io: already patched;"
                  " verification clean (%s)" % root)
        return 0
    except PatchFail as exc:
        print("ERROR: patch_chunked_io: %s" % exc,
              file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
