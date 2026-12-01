#!/usr/bin/env python3
# patch_verify_cmd.py — stage 20: the siboot CORE CRATE
# gains a `verify` subcommand, and the pipeline/report
# matches move to the enum by reference.
#
# Why: on the iPhone, RafiBoot's loader (boot/rootshell/
# install.sh) downloads rafiboot.wasm and must check it
# against the SHA-256 pin the loader carries BEFORE
# anything runs it with the user's Apple Account. But
# rootshell's local shell — the only shell the loader
# runs in — has no sha256sum, no shasum, no openssl and
# no `command` builtin (proven on Rafi's iPhone,
# 2026-12-01: all three answer "command not found", and
# the stage-19 loader died silently at exactly that
# step, the downloaded .wasm.new complete on disk).
# Upstream siboot solved this for its own rootshell
# binary (siboot/rootshell/src/main.rs): the binary
# verifies ITSELF — `verify FILE SHA256` reads the file
# and compares hex(SHA-256(file)) with the pin. This
# patcher gives our core the same subcommand, in our
# parser's own shapes:
#
#   V1  src/main.rs — Command gains
#       `Verify { file: PathBuf, sha256: String }`.
#       The enum carried #[derive(Clone, Copy, …)]; a
#       variant holding a PathBuf + String cannot be
#       Copy, so Copy is dropped (Clone stays). The two
#       exhaustive matches on the enum (the pipeline's
#       plan match in main.rs, the log header in
#       report.rs) move to `match &args.command`, and
#       each gains its Verify arm: report prints
#       "verify"; the pipeline's arm is a named error,
#       because main() answers `verify` before the
#       runtime exists and the pipeline is never built
#       for it. Every other use of args.command is an
#       == / != comparison and does not move.
#   V2  src/main.rs — the parser: `verify` as the first
#       positional command takes the next two argv words
#       (file, sha256) through the parser's own value()
#       shape, so a missing word is the parser's usual
#       "verify needs a value" error and main() exits 2,
#       like every parse error. The expected hash is
#       lowercased at parse time (upstream does the
#       same), so the pin may be pasted in either case.
#       A second positional afterwards is the usual
#       "unrecognised argument".
#   V3  src/main.rs — dispatch: immediately after
#       parse_args succeeds in main(), before the page
#       server, the UI, the runtime and any network,
#       `Command::Verify` returns run_verify(file, sha).
#       run_verify answers the same question upstream's
#       arm answers — is FILE the build whose SHA-256
#       follows it — but it must NOT read the file the
#       way stage 20 first wrote it. Stage 21: modern
#       std's std::fs::read issues ONE fd_read for the
#       whole file (it sizes the buffer from fstat);
#       rootshell's WASI host returns read replies as
#       base64 JSON through a 64 KiB SharedArrayBuffer
#       slot and answers EINVAL (os error 28) to any
#       single read over ~49,100 bytes — the stage-20
#       core died on device at exactly this call
#       (VERIFY_READ_DIAGNOSIS.md, reproduced locally
#       under a rootshell-faithful host). run_verify
#       therefore streams: File::open + a 32 KiB buffer
#       + Sha256::update per chunk (upstream's proven
#       chunk size; every host reply ~43.7 KB, inside
#       the slot). Match → print ✓, exit 0; mismatch →
#       print ✗, exit 1; open/read error → print ✗ with
#       the error, exit 1. sha2 0.11 + hex 0.4 are
#       already direct deps of the crate (download.rs
#       hashes with the same pair); nothing is added to
#       the manifest.
#   V4  src/main.rs — usage(): a `verify FILE SHA256`
#       entry in COMMANDS, after developer-mode.
#
# Placement in ci/build-rafiboot.sh: immediately AFTER
# ci/patch_core_wasi.py (stage 19), before == build ==,
# so the anchors are the stage-19 shapes and every
# earlier step's inputs stay byte-identical. Under
# set -eu the patcher's exit 2 stops the build HERE
# with the audit's named site.
#
# Local gates: ci/test_patch_verify_cmd.py fixtures;
# the real-tree gate — this patcher run on the pristine
# stage-19 gate tree produces src/main.rs + src/report.rs
# byte-identical to the hand-built stage-20 gate tree,
# whose native twin then builds and passes the five
# functional checks (verify ok / wrong hash / missing
# file / --help / bare run reaches the pipeline).
#
# Idempotent like the other patchers: a tree carrying
# BOTH markers verifies clean and exits 0; a tree
# carrying only one is a partial state and fails.

import os
import sys

MAIN = "src/main.rs"
REPORT = "src/report.rs"
ALL_FILES = (MAIN, REPORT)

MARKERS = {
    MAIN: "fn run_verify(",
    REPORT: 'Command::Verify { .. } => "verify"',
}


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


# ------------------------------------------------------------ transforms

def patch_main(text):
    # V1a: the enum can no longer be Copy.
    text = replace_once(
        text,
        "#[derive(Clone, Copy, Debug, PartialEq, Eq)]\n"
        "pub enum Command {",
        "#[derive(Clone, Debug, PartialEq, Eq)]\n"
        "pub enum Command {",
        MAIN + " Command derive")
    # V1b: the Verify variant.
    text = replace_once(
        text,
        "    /// Steps 1-3, then show Developer Mode in Settings"
        " (or turn it on).\n"
        "    DeveloperMode,\n"
        "}",
        "    /// Steps 1-3, then show Developer Mode in Settings"
        " (or turn it on).\n"
        "    DeveloperMode,\n"
        "    /// `siboot verify FILE SHA256`: answer only whether"
        " FILE is the\n"
        "    /// build whose SHA-256 the install script carries"
        " (rootshell's\n"
        "    /// shell has no sha256sum, so the core checks its"
        " own download).\n"
        "    /// Dispatched in main() before anything else runs.\n"
        "    Verify { file: PathBuf, sha256: String },\n"
        "}",
        MAIN + " Verify variant")
    # V2: the parser arm.
    text = replace_once(
        text,
        '            "check" | "connect" | "developer-mode"'
        " if !command_seen => {",
        '            "verify" if !command_seen => {\n'
        "                command_seen = true;\n"
        '                let file = value("verify")?;\n'
        '                let sha256 = value("verify")?;\n'
        "                args.command = Command::Verify {\n"
        "                    file: PathBuf::from(file),\n"
        "                    sha256: sha256.to_ascii_lowercase(),\n"
        "                };\n"
        "            }\n"
        '            "check" | "connect" | "developer-mode"'
        " if !command_seen => {",
        MAIN + " parser verify arm")
    # V3a: the early dispatch in main().
    text = replace_once(
        text,
        "        Parsed::Run(args) => args,\n"
        "    };\n"
        "\n"
        "    // Served before anything is shown, so the page"
        " gets every event.",
        "        Parsed::Run(args) => args,\n"
        "    };\n"
        "\n"
        "    // `verify` answers before anything else runs: no"
        " page, no\n"
        "    // runtime, no network — it reads one file and"
        " compares hashes.\n"
        "    if let Command::Verify { file, sha256 } ="
        " &args.command {\n"
        "        return run_verify(file, sha256);\n"
        "    }\n"
        "\n"
        "    // Served before anything is shown, so the page"
        " gets every event.",
        MAIN + " verify dispatch")
    # V3b: run_verify itself, just before usage().
    text = replace_once(
        text,
        "/// Kept narrow: Minis's terminal is an iPhone's,"
        " about 45 columns upright.\n"
        "fn usage() {",
        "/// `siboot verify FILE SHA256`: whether FILE is the"
        " build whose\n"
        "/// SHA-256 the install script carries. rootshell's"
        " shell has no\n"
        "/// sha256sum, so the downloaded core checks itself —"
        " the same\n"
        "/// pattern upstream's rootshell binary uses for its"
        " install line.\n"
        "/// Exit 0 on a match; 1 on a mismatch or an unreadable"
        " file, with\n"
        "/// the reason printed either way it fails.\n"
        "fn run_verify(file: &std::path::Path, sha256: &str)"
        " -> ExitCode {\n"
        "    use sha2::{Digest, Sha256};\n"
        "    use std::io::Read;\n"
        "    let mut f = match std::fs::File::open(file) {\n"
        "        Ok(f) => f,\n"
        "        Err(e) => {\n"
        '            eprintln!("✗ Couldn\'t read {}: {e}",'
        " file.display());\n"
        "            return ExitCode::FAILURE;\n"
        "        }\n"
        "    };\n"
        "    let mut hasher = Sha256::new();\n"
        "    let mut buf = [0u8; 32 * 1024];\n"
        "    loop {\n"
        "        match f.read(&mut buf) {\n"
        "            Ok(0) => break,\n"
        "            Ok(n) => hasher.update(&buf[..n]),\n"
        "            Err(e) => {\n"
        '                eprintln!("✗ Couldn\'t read {}: {e}",'
        " file.display());\n"
        "                return ExitCode::FAILURE;\n"
        "            }\n"
        "        }\n"
        "    }\n"
        "    if hex::encode(hasher.finalize()) == sha256 {\n"
        '        println!("✓ {} is the build this SHA-256'
        ' belongs to.", file.display());\n'
        "        ExitCode::SUCCESS\n"
        "    } else {\n"
        '        eprintln!("✗ {} is not the build this SHA-256'
        ' belongs to — nothing was run.", file.display());\n'
        "        ExitCode::FAILURE\n"
        "    }\n"
        "}\n"
        "\n"
        "/// Kept narrow: Minis's terminal is an iPhone's,"
        " about 45 columns upright.\n"
        "fn usage() {",
        MAIN + " run_verify")
    # V4a: usage() text for the new command.
    text = replace_once(
        text,
        "      that only without a passcode; with one,\n"
        "      siboot shows the switch instead.\n"
        "\n"
        "{options}",
        "      that only without a passcode; with one,\n"
        "      siboot shows the switch instead.\n"
        "  {verify}\n"
        "      Only answer whether FILE is the build\n"
        "      whose SHA-256 follows it — the check\n"
        "      the install line runs on its own\n"
        "      download, because rootshell's shell\n"
        "      has no sha256sum. Nothing else runs.\n"
        "\n"
        "{options}",
        MAIN + " usage verify entry")
    # V4b: usage()'s named argument for it.
    text = replace_once(
        text,
        '        devmode = flag("developer-mode"),',
        '        devmode = flag("developer-mode"),\n'
        '        verify = flag("verify FILE SHA256"),',
        MAIN + " usage verify flag")
    # V1c: the pipeline's plan match, by reference + arm.
    text = replace_once(
        text,
        "    let devmode = args.command =="
        " Command::DeveloperMode;\n"
        "    match args.command {",
        "    let devmode = args.command =="
        " Command::DeveloperMode;\n"
        "    match &args.command {",
        MAIN + " pipeline match")
    text = replace_once(
        text,
        "        Command::DeveloperMode => {\n"
        "            let mut names = STEP_NAMES[..3].to_vec();\n"
        "            names.push(DEVMODE_NAME);\n"
        "            ui::plan(&names, DEVMODE_STAGES);\n"
        "        }\n"
        "    }",
        "        Command::DeveloperMode => {\n"
        "            let mut names = STEP_NAMES[..3].to_vec();\n"
        "            names.push(DEVMODE_NAME);\n"
        "            ui::plan(&names, DEVMODE_STAGES);\n"
        "        }\n"
        "        Command::Verify { .. } => {\n"
        "            // Answered in main() before the runtime"
        " exists; the\n"
        "            // pipeline is never built for it.\n"
        '            return Err(Fail::by_user("`verify` runs'
        ' before the pipeline."));\n'
        "        }\n"
        "    }",
        MAIN + " pipeline Verify arm")
    return text


def patch_report(text):
    # V1d: the log header's match, by reference + arm.
    return replace_once(
        text,
        "    let command = match args.command {\n"
        '        Command::All => "install",\n'
        '        Command::Check => "check",\n'
        '        Command::Connect => "connect",\n'
        '        Command::DeveloperMode => "developer-mode",\n'
        "    };",
        "    let command = match &args.command {\n"
        '        Command::All => "install",\n'
        '        Command::Check => "check",\n'
        '        Command::Connect => "connect",\n'
        '        Command::DeveloperMode => "developer-mode",\n'
        '        Command::Verify { .. } => "verify",\n'
        "    };",
        REPORT + " compose match")


TRANSFORMS = {MAIN: patch_main, REPORT: patch_report}


def verify_all(texts):
    require(texts[MAIN], "Verify { file: PathBuf, sha256: String }",
            MAIN)
    require(texts[MAIN], "fn run_verify(", MAIN)
    require(texts[MAIN], "let mut buf = [0u8; 32 * 1024];", MAIN)
    require(texts[MAIN], "hasher.update(&buf[..n])", MAIN)
    forbid(texts[MAIN], "match std::fs::read(file) {", MAIN)
    require(texts[MAIN], "sha256.to_ascii_lowercase()", MAIN)
    require(texts[MAIN], 'verify = flag("verify FILE SHA256")', MAIN)
    require(texts[MAIN], "match &args.command {", MAIN)
    forbid(texts[MAIN],
           "#[derive(Clone, Copy, Debug, PartialEq, Eq)]\n"
           "pub enum Command {", MAIN)
    require(texts[REPORT], 'Command::Verify { .. } => "verify"',
            REPORT)
    require(texts[REPORT], "match &args.command {", REPORT)


# ------------------------------------------------------------ main


def main(argv):
    if len(argv) != 2:
        print("usage: patch_verify_cmd.py <core-crate-dir>",
              file=sys.stderr)
        return 3
    root = argv[1]
    paths = {rel: os.path.join(root, rel) for rel in ALL_FILES}
    for rel in ALL_FILES:
        if not os.path.isfile(paths[rel]):
            print("ERROR: expected file missing: %s"
                  % paths[rel], file=sys.stderr)
            return 3
    try:
        texts = {rel: read_file(paths[rel]) for rel in ALL_FILES}
        markers = {rel: MARKERS[rel] in texts[rel]
                   for rel in ALL_FILES}
        if all(markers.values()):
            verify_all(texts)
            print("patch_verify_cmd: already patched;"
                  " verification clean (%s)" % root)
            return 0
        if any(markers.values()):
            done = [rel for rel, ok in markers.items() if ok]
            fail("partial stage-20 state in %s (already"
                 " patched: %s) — refusing to guess; restore"
                 " the pristine copied core-crate (re-run"
                 " the overlay + earlier patchers), then"
                 " this patcher"
                 % (root, ", ".join(sorted(done))))

        new = {rel: TRANSFORMS[rel](texts[rel]) for rel in ALL_FILES}
        verify_all(new)
        for rel in ALL_FILES:
            write_file(paths[rel], new[rel])
        print("patch_verify_cmd: siboot core crate gained"
              " the `verify` subcommand in %s (Command::Verify"
              " variant + parser arm + early dispatch in main;"
              " run_verify hashes with sha2/hex; pipeline and"
              " report matches by reference with Verify arms;"
              " usage() documents it)" % root)
        return 0
    except PatchFail as exc:
        print("ERROR: patch_verify_cmd: %s" % exc,
              file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
