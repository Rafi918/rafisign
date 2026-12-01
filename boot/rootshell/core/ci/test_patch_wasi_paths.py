#!/usr/bin/env python3
# test_patch_wasi_paths.py — fixture tests for
# ci/patch_wasi_paths.py (stage 22).
#
# Run:  python3 ci/test_patch_wasi_paths.py
# Exit: 0 = all pass, 1 = a failure (named on stdout).
#
# The fixtures are miniature trees whose files carry the
# patcher's anchor shapes verbatim (the patcher is a text
# tool; the fixtures never compile). The real-tree gate —
# patcher output on the stage-21 gate trees (core-crate)
# and the built vendor trees (isideload) — is run
# separately in the stage-22 staging dir.

import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
PATCHER = os.path.join(HERE, "patch_wasi_paths.py")

WEB = '''/// Whether this is Open Minis, which has `minis-open` to show the page.
pub fn available() -> bool {
    std::env::var_os("PATH").is_some_and(|path| {
        std::env::split_paths(&path).any(|dir| {
            std::fs::metadata(dir.join("minis-open")).is_ok_and(|m| {
                m.is_file()
            })
        })
    })
}

/// Opens `url` in Open Minis's browser, in a sheet over its terminal:
pub fn show(url: &str) -> bool {
    true
}
'''

APP = '''impl Application {
    pub fn new(path: PathBuf) -> Result<Self, Report> {
        let mut bundle_path = path.clone();

        if path.is_file() {
            let temp_dir = std::env::temp_dir();
            let temp_path = temp_dir.join("x_extracted");
        }
    }
}
'''

LOADER = '''        let bundle = async {
            let mut app = tokio::task::spawn_blocking(move || Application::new(app_path))
                .await
                .map_err(|e| report!("Failed to open application archive: {e}"))??;
            let special = app.get_special_app();
        };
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


def write(root, rel, text):
    path = os.path.join(root, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(text)


def read(root, rel):
    with open(os.path.join(root, rel), encoding="utf-8") as fh:
        return fh.read()


def main():
    tmp = tempfile.mkdtemp(prefix="patch_wasi_paths_test_")
    try:
        # 1. a core-like tree (web.rs only) patches, carries
        #    every new piece, and a rerun is a clean no-op.
        tree = os.path.join(tmp, "core")
        write(tree, "src/web.rs", WEB)
        r = run_patcher(tree)
        check("core tree exits 0", r.returncode == 0,
              r.stderr.strip())
        w = read(tree, "src/web.rs")
        for needle in ("fn split_path_list(",
                       "split_path_list(&path).iter().any(|dir| {",
                       "#[cfg(unix)]",
                       '#[cfg(target_os = "wasi")]',
                       'std::os::wasi::ffi::OsStrExt',
                       "#[cfg(not(any(unix, target_os = \"wasi\")))]"):
            check("patched web carries %r" % needle[:40],
                  needle in w)
        check("patched web dropped the split_paths call",
              "std::env::split_paths(&path)" not in w)
        check("helper inserted before show()",
              w.index("fn split_path_list(")
              < w.index("pub fn show("))
        before = w
        r = run_patcher(tree)
        check("core rerun exits 0 (already patched)",
              r.returncode == 0 and "already patched" in r.stdout,
              r.stdout.strip() + r.stderr.strip())
        check("core rerun changes nothing",
              read(tree, "src/web.rs") == before)

        # 2. a vendor-like tree (application.rs +
        #    sideloader.rs) patches both, and a rerun is a
        #    clean no-op.
        tree = os.path.join(tmp, "vendor")
        write(tree, "src/sideload/application.rs", APP)
        write(tree, "src/sideload/sideloader.rs", LOADER)
        r = run_patcher(tree)
        check("vendor tree exits 0", r.returncode == 0,
              r.stderr.strip())
        a = read(tree, "src/sideload/application.rs")
        check("patched app uses /tmp on wasi",
              'PathBuf::from("/tmp")' in a
              and 'cfg!(target_os = "wasi")' in a)
        check("patched app dropped the bare temp_dir let",
              "let temp_dir = std::env::temp_dir();" not in a)
        l = read(tree, "src/sideload/sideloader.rs")
        check("patched loader runs the extraction inline",
              "let mut app = Application::new(app_path)?;" in l)
        check("patched loader dropped spawn_blocking",
              "tokio::task::spawn_blocking(move || Application::new(app_path))"
              not in l)
        before = (a, l)
        r = run_patcher(tree)
        check("vendor rerun exits 0 (already patched)",
              r.returncode == 0 and "already patched" in r.stdout,
              r.stdout.strip() + r.stderr.strip())
        check("vendor rerun changes nothing",
              (read(tree, "src/sideload/application.rs"),
               read(tree, "src/sideload/sideloader.rs")) == before)

        # 3. a file carrying the marker AND the panicking
        #    anchor (half-patched) is refused with exit 2.
        tree = os.path.join(tmp, "half")
        write(tree, "src/web.rs",
              WEB + "\nfn split_path_list() {}\n")
        r = run_patcher(tree)
        check("half-patched tree exits 2", r.returncode == 2,
              "rc=%d" % r.returncode)

        # 4. a broken anchor fails with exit 2 and writes
        #    nothing.
        tree = os.path.join(tmp, "broken")
        broken = APP.replace("let temp_dir = std::env::temp_dir();",
                             "let td = std::env::temp_dir();")
        write(tree, "src/sideload/application.rs", broken)
        r = run_patcher(tree)
        check("broken anchor exits 2", r.returncode == 2,
              "rc=%d" % r.returncode)
        check("broken tree left untouched",
              read(tree, "src/sideload/application.rs") == broken)

        # 5. an empty tree is a usage-class stop (exit 3).
        tree = os.path.join(tmp, "empty")
        os.makedirs(tree)
        r = run_patcher(tree)
        check("empty tree exits 3", r.returncode == 3,
              "rc=%d" % r.returncode)

        # 6. no argument is a usage stop (exit 3).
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
