#!/usr/bin/env python3
# test_patch_case_paths.py — fixture suite for
# ci/patch_case_paths.py (stage 19). Builds a minimal replica
# of the build layout — a copied core-crate beside a lowercase
# sideinstaller sibling — carrying the exact anchor shapes of
# the real siboot minis sources, then checks:
#   positive: both #[path] literals normalized, exit 0; the
#             doc-comment and URL occurrences byte-identical;
#             include_str! target verified; re-run is a
#             verified no-op (exit 0, tree equal).
#   negative 1: an unknown case shape in a path segment
#             ("Sideinstaller") fails loudly (exit 2) and
#             writes NOTHING.
#   negative 2: a missing #[path] target (sibling file
#             absent) fails loudly (exit 2), tree untouched.
#   negative 3: an unaccounted `SideInstaller/` occurrence
#             (plain string, not a comment / URL / path
#             construct) fails the audit (exit 2), untouched.
#   negative 4: a raw-string #[path] value is refused
#             (exit 2), tree untouched.
# Run: python3 test_patch_case_paths.py [path-to-patcher]

import subprocess
import sys
import tempfile
from pathlib import Path

PATCHER = Path(sys.argv[1]) if len(sys.argv) > 1 else \
    Path(__file__).with_name("patch_case_paths.py")

RESULTS = []


def check(name, cond, extra=""):
    RESULTS.append(cond)
    print(("PASS " if cond else "FAIL ") + name +
          (f" — {extra}" if extra and not cond else ""))


MAIN_RS = """//! siboot fixture main.
//! (`tunnel_create_rppairing_multihost` in ../SideInstaller/rust-core/vendor/idevice-ffi):

#[allow(dead_code)]
#[path = "../../SideInstaller/rust-core/src/apple_session.rs"]
mod apple_session;
#[allow(dead_code)]
#[path = "../../SideInstaller/rust-core/src/error_text.rs"]
mod error_text;

const PAGE: &str = include_str!("web.html");
fn main() {}
"""

DOWNLOAD_RS = """const LATEST: &str =
    "https://github.com/FrizzleM/SideInstaller/releases/latest/download/SideInstaller.ipa";
"""

TARGET_RS = "pub fn target() {}\n"


def build_tree(base, main_rs=MAIN_RS, with_targets=True):
    """<base>/core-crate + <base>/sideinstaller siblings."""
    crate = base / "core-crate"
    (crate / "src").mkdir(parents=True)
    (crate / "src" / "main.rs").write_text(main_rs)
    (crate / "src" / "download.rs").write_text(DOWNLOAD_RS)
    (crate / "src" / "web.html").write_text("<html></html>\n")
    sib = base / "sideinstaller" / "rust-core" / "src"
    sib.mkdir(parents=True)
    if with_targets:
        (sib / "apple_session.rs").write_text(TARGET_RS)
        (sib / "error_text.rs").write_text(TARGET_RS)
    return crate


def snapshot(root):
    return {str(p.relative_to(root)): p.read_bytes()
            for p in sorted(root.rglob("*")) if p.is_file()}


def run(crate):
    return subprocess.run(
        [sys.executable, str(PATCHER), str(crate)],
        capture_output=True, text=True)


def main():
    with tempfile.TemporaryDirectory() as td:
        base = Path(td)

        # ---- positive -------------------------------------
        crate = build_tree(base / "pos")
        before = snapshot(base / "pos")
        r = run(crate)
        check("positive: exit 0", r.returncode == 0, r.stderr)
        main_after = (crate / "src" / "main.rs").read_text()
        check("positive: apple_session normalized",
              '#[path = "../../sideinstaller/rust-core/src/'
              'apple_session.rs"]' in main_after)
        check("positive: error_text normalized",
              '#[path = "../../sideinstaller/rust-core/src/'
              'error_text.rs"]' in main_after)
        check("positive: doc comment untouched",
              "in ../SideInstaller/rust-core/vendor/idevice-ffi"
              in main_after)
        check("positive: URL untouched",
              snapshot(base / "pos")["core-crate/src/download.rs"]
              == before["core-crate/src/download.rs"])
        check("positive: summary names both sites",
              "apple_session.rs" in r.stdout
              and "error_text.rs" in r.stdout)
        mid = snapshot(base / "pos")
        r2 = run(crate)
        check("positive: re-run exit 0 (no-op)",
              r2.returncode == 0, r2.stderr)
        check("positive: re-run tree equal",
              snapshot(base / "pos") == mid)

        # ---- negative 1: unknown case shape ----------------
        crate = build_tree(
            base / "neg1",
            main_rs=MAIN_RS.replace("SideInstaller",
                                     "Sideinstaller"))
        before = snapshot(base / "neg1")
        r = run(crate)
        check("negative 1: exit 2", r.returncode == 2)
        check("negative 1: tree untouched",
              snapshot(base / "neg1") == before)

        # ---- negative 2: missing target --------------------
        crate = build_tree(base / "neg2", with_targets=False)
        before = snapshot(base / "neg2")
        r = run(crate)
        check("negative 2: exit 2", r.returncode == 2)
        check("negative 2: error names the missing target",
              "apple_session.rs" in r.stderr)
        check("negative 2: tree untouched",
              snapshot(base / "neg2") == before)

        # ---- negative 3: unaccounted occurrence ------------
        crate = build_tree(base / "neg3")
        (crate / "src" / "note.rs").write_text(
            'pub const DOC: &str = "see ../SideInstaller/docs";\n')
        before = snapshot(base / "neg3")
        r = run(crate)
        check("negative 3: exit 2", r.returncode == 2)
        check("negative 3: tree untouched",
              snapshot(base / "neg3") == before)

        # ---- negative 4: raw-string path value -------------
        crate = build_tree(
            base / "neg4",
            main_rs=MAIN_RS.replace(
                '#[path = "../../SideInstaller/rust-core/src/'
                'apple_session.rs"]',
                '#[path = r"../../SideInstaller/rust-core/src/'
                'apple_session.rs"]'))
        before = snapshot(base / "neg4")
        r = run(crate)
        check("negative 4: exit 2", r.returncode == 2)
        check("negative 4: tree untouched",
              snapshot(base / "neg4") == before)

    print()
    if all(RESULTS):
        print("test_patch_case_paths: %d/%d PASS"
              % (len(RESULTS), len(RESULTS)))
        return 0
    print("test_patch_case_paths: %d/%d PASS — FAILURES above"
          % (sum(RESULTS), len(RESULTS)))
    return 1


if __name__ == "__main__":
    sys.exit(main())
