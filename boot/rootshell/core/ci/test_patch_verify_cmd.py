#!/usr/bin/env python3
# test_patch_verify_cmd.py — fixture tests for
# ci/patch_verify_cmd.py (stage 20).
#
# Run:  python3 ci/test_patch_verify_cmd.py
# Exit: 0 = all pass, 1 = a failure (named on stdout).
#
# The fixtures are miniature core-crate trees whose src/
# files carry the patcher's anchor shapes verbatim (the
# patcher is a text tool; the fixtures never compile).
# The real-tree gate — patcher output byte-identical to
# the hand-built stage-20 gate tree that then builds
# natively and passes the functional checks — is run
# separately in the stage-20 staging dir, like stage
# 19's.

import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
PATCHER = os.path.join(HERE, "patch_verify_cmd.py")

MAIN = '''#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Command {
    /// Every step.
    All,
    /// Steps 1-3, then show Developer Mode in Settings (or turn it on).
    DeveloperMode,
}

fn parse_args() {
            "verify-placeholder-arm-is-absent" => {}
            "check" | "connect" | "developer-mode" if !command_seen => {
            }
}

fn main() -> ExitCode {
        Parsed::Run(args) => args,
    };

    // Served before anything is shown, so the page gets every event.
}

/// Kept narrow: Minis's terminal is an iPhone's, about 45 columns upright.
fn usage() {
      that only without a passcode; with one,
      siboot shows the switch instead.

{options}
        devmode = flag("developer-mode"),
}

async fn pipeline() {
    let devmode = args.command == Command::DeveloperMode;
    match args.command {
        Command::DeveloperMode => {
            let mut names = STEP_NAMES[..3].to_vec();
            names.push(DEVMODE_NAME);
            ui::plan(&names, DEVMODE_STAGES);
        }
    }
}
'''

REPORT = '''fn compose() {
    let command = match args.command {
        Command::All => "install",
        Command::Check => "check",
        Command::Connect => "connect",
        Command::DeveloperMode => "developer-mode",
    };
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


def make_tree(root, main=MAIN, report=REPORT):
    os.makedirs(os.path.join(root, "src"))
    if main is not None:
        with open(os.path.join(root, "src", "main.rs"), "w",
                  encoding="utf-8") as fh:
            fh.write(main)
    if report is not None:
        with open(os.path.join(root, "src", "report.rs"), "w",
                  encoding="utf-8") as fh:
            fh.write(report)


def read(root, rel):
    with open(os.path.join(root, rel), encoding="utf-8") as fh:
        return fh.read()


def main():
    tmp = tempfile.mkdtemp(prefix="patch_verify_cmd_test_")
    try:
        # 1. a clean tree patches, carries every new piece,
        #    and a rerun is a clean no-op.
        tree = os.path.join(tmp, "clean")
        make_tree(tree)
        r = run_patcher(tree)
        check("clean tree exits 0", r.returncode == 0,
              r.stderr.strip())
        m = read(tree, "src/main.rs")
        rp = read(tree, "src/report.rs")
        for needle in ("Verify { file: PathBuf, sha256: String }",
                       "fn run_verify(",
                       "sha256.to_ascii_lowercase()",
                       'verify = flag("verify FILE SHA256")',
                       "match &args.command {",
                       "Command::Verify { .. } => {"):
            check("patched main carries %r" % needle[:40],
                  needle in m)
        check("patched report carries the verify arm",
              'Command::Verify { .. } => "verify"' in rp)
        for needle in ("let mut buf = [0u8; 32 * 1024];",
                       "hasher.update(&buf[..n])",
                       "f.read(&mut buf)",
                       "hex::encode(hasher.finalize()) == sha256"):
            check("run_verify streams: %r" % needle[:40],
                  needle in m)
        check("run_verify has no one-shot fs::read",
              "match std::fs::read(file) {" not in m
              and "std::fs::read(file)" not in m)
        check("patched main dropped the Copy derive",
              "#[derive(Clone, Copy, Debug, PartialEq, Eq)]\n"
              "pub enum Command {" not in m)
        before = (m, rp)
        r = run_patcher(tree)
        check("rerun exits 0 (already patched)",
              r.returncode == 0 and "already patched" in r.stdout,
              r.stdout.strip() + r.stderr.strip())
        check("rerun changes nothing",
              (read(tree, "src/main.rs"),
               read(tree, "src/report.rs")) == before)

        # 2. a partial tree (report patched, main pristine)
        #    is refused with exit 2 and left untouched.
        tree = os.path.join(tmp, "partial")
        make_tree(tree)
        run_patcher(tree)  # patch both…
        with open(os.path.join(tree, "src", "main.rs"), "w",
                  encoding="utf-8") as fh:
            fh.write(MAIN)  # …then restore main to pristine
        r = run_patcher(tree)
        check("partial tree exits 2", r.returncode == 2,
              "rc=%d" % r.returncode)
        check("partial tree's main left untouched",
              read(tree, "src/main.rs") == MAIN)

        # 3. a broken anchor fails with exit 2 and writes
        #    nothing.
        tree = os.path.join(tmp, "broken")
        broken = MAIN.replace("Clone, Copy, Debug", "Clone, Debug")
        make_tree(tree, main=broken)
        r = run_patcher(tree)
        check("broken anchor exits 2", r.returncode == 2,
              "rc=%d" % r.returncode)
        check("broken tree left untouched",
              read(tree, "src/main.rs") == broken
              and read(tree, "src/report.rs") == REPORT)

        # 4. a missing file is a usage-class stop (exit 3).
        tree = os.path.join(tmp, "missing")
        make_tree(tree, report=None)
        r = run_patcher(tree)
        check("missing file exits 3", r.returncode == 3,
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
