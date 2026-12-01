#!/usr/bin/env python3
# test_patch_chunked_io.py — fixture tests for
# ci/patch_chunked_io.py (stage 21).
#
# Run:  python3 ci/test_patch_chunked_io.py
# Exit: 0 = all pass, 1 = a failure (named on stdout).
#
# The fixtures are miniature trees whose files carry the
# patcher's anchor shapes verbatim (the patcher is a text
# tool; the fixtures never compile). The real-tree gate —
# patcher output on the stage-20 gate trees — is run
# separately in the stage-21 staging dir.

import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
PATCHER = os.path.join(HERE, "patch_chunked_io.py")

INSTALL = '''async fn upload() {
        let bytes = std::fs::read(app_dir.join(&entry.relative))
            .map_err(|e| Fail::new(format!("Couldn't read {}.", entry.relative), e.to_string()))?;
        let mut file = afc
            .open(remote.clone(), AfcFopenMode::WrOnly)
            .await
            .map_err(|e| {
                Fail::new(
                    format!("Couldn't create {remote} on this iPhone."),
                    chain(&e),
                )
            })?;
        file.write_entire(&bytes).await.map_err(|e| {
            Fail::new(
                format!("The upload of {} broke off.", entry.relative),
                chain(&e),
            )
        })?;
}
'''

BUNDLE = '''fn new() {
        let plist_data = fs::read(&info_plist_path).context(SideloadError::InvalidBundle(
            "Failed to read Info.plist".to_string(),
        ))?;
}
'''

FAILURES = []


def check(name, cond, detail=""):
    if cond:
        print("ok   %s" % name)
    else:
        print("FAIL %s %s" % (name, detail))
        FAILURES.append(name)


def run_patcher(*args):
    return subprocess.run(
        [sys.executable, PATCHER, *args],
        capture_output=True, text=True)


def make_tree(root, install=None, bundle=None):
    if install is not None:
        d = os.path.join(root, "src")
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, "install.rs"), "w",
                  encoding="utf-8") as fh:
            fh.write(install)
    if bundle is not None:
        d = os.path.join(root, "src", "sideload")
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, "bundle.rs"), "w",
                  encoding="utf-8") as fh:
            fh.write(bundle)


def read(root, rel):
    with open(os.path.join(root, rel), encoding="utf-8") as fh:
        return fh.read()


def main():
    tmp = tempfile.mkdtemp(prefix="patch_chunked_io_test_")
    try:
        # 1. core-crate shape: patches, streams, reruns clean.
        tree = os.path.join(tmp, "core")
        make_tree(tree, install=INSTALL)
        r = run_patcher(tree)
        check("core tree exits 0", r.returncode == 0,
              r.stderr.strip())
        m = read(tree, "src/install.rs")
        for needle in ("let mut local = std::fs::File::open(app_dir.join(&entry.relative))",
                       "let mut buf = [0u8; 32 * 1024];",
                       "local.read(&mut buf)",
                       "file.write_entire(&buf[..n])"):
            check("patched install carries %r" % needle[:40],
                  needle in m)
        check("patched install dropped the one-shot read",
              "std::fs::read(app_dir.join(&entry.relative))"
              not in m)
        r = run_patcher(tree)
        check("core rerun exits 0 (already patched)",
              r.returncode == 0 and "already patched" in r.stdout,
              r.stdout.strip() + r.stderr.strip())
        check("core rerun changes nothing",
              read(tree, "src/install.rs") == m)

        # 2. isideload shape: patches, streams, reruns clean.
        tree = os.path.join(tmp, "isideload")
        make_tree(tree, bundle=BUNDLE)
        r = run_patcher(tree)
        check("isideload tree exits 0", r.returncode == 0,
              r.stderr.strip())
        b = read(tree, "src/sideload/bundle.rs")
        for needle in ("Stage 21 (rafiboot): stream the read",
                       "f.read(&mut buf)",
                       "data.extend_from_slice(&buf[..n])"):
            check("patched bundle carries %r" % needle[:40],
                  needle in b)
        check("patched bundle dropped the one-shot read",
              "fs::read(&info_plist_path)" not in b)
        r = run_patcher(tree)
        check("isideload rerun exits 0 (already patched)",
              r.returncode == 0 and "already patched" in r.stdout,
              r.stdout.strip() + r.stderr.strip())

        # 3. a broken anchor fails with exit 2, writes nothing.
        tree = os.path.join(tmp, "broken")
        broken = INSTALL.replace("let bytes = std::fs::read",
                                 "let bytes = std::fs::read_whole")
        make_tree(tree, install=broken)
        r = run_patcher(tree)
        check("broken anchor exits 2", r.returncode == 2,
              "rc=%d" % r.returncode)
        check("broken tree left untouched",
              read(tree, "src/install.rs") == broken)

        # 4. a tree with neither file is a usage-class stop.
        tree = os.path.join(tmp, "empty")
        os.makedirs(tree)
        r = run_patcher(tree)
        check("empty tree exits 3", r.returncode == 3,
              "rc=%d" % r.returncode)

        # 5. no argument is a usage stop (exit 3).
        r = run_patcher()
        check("no argument exits 3", r.returncode == 3,
              "rc=%d" % r.returncode)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    if FAILURES:
        print("\n%d failure(s): %s"
              % (len(FAILURES), ", ".join(FAILURES)))
        return 1
    print("\nall fixture tests passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
