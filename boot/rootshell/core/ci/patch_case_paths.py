#!/usr/bin/env python3
# patch_case_paths.py — stage 19: case normalization for
# SOURCE-level relative paths in the copied siboot core-crate.
#
# Why: CircleCI pipeline #7 (commit 8e5ed30) passed every
# patcher step; idevice 0.1.63 + isideload 0.2.22 compiled
# clean; compilation entered the core crate and stopped at
# exactly ONE error (reproduced verbatim locally by running
# this repo's build script end to end before this patcher
# was written):
#
#   error: couldn't find file
#     `src/../../SideInstaller/rust-core/src/apple_session.rs`
#     --> src/main.rs:56:1
#    56 | mod apple_session;
#   error: could not compile `siboot` (bin "siboot") due to
#     1 previous error
#
# Root cause: stage 15 normalized the capital-case sibling
# prefix `../SideInstaller/` -> `../sideinstaller/` in the
# copied core-crate's MANIFESTS (the build clones
# FrizzleM/SideInstaller into the lowercase $WORK/sideinstaller;
# upstream minis spells the sibling with a capital S because
# FrizzleM's own checkout carries a capital-case directory).
# But the same spelling also lives in SOURCE path constructs
# stage 15 never touched — in src/main.rs:
#
#   #[path = "../../SideInstaller/rust-core/src/apple_session.rs"]
#   mod apple_session;
#   #[path = "../../SideInstaller/rust-core/src/error_text.rs"]
#   mod error_text;
#
# rustc resolves a #[path] relative to the containing file's
# directory, so in the build layout ($WORK/core-crate/src/)
# the target is $WORK/SideInstaller/... — a directory that
# exists only on a case-insensitive filesystem. macOS APFS
# resolved it for twelve builds; Linux ext4 returns ENOENT.
#
# What this patcher does (the copied core-crate ONLY; the
# upstream checkout is never touched):
#
#   C1  Rewrite the `SideInstaller` path SEGMENT to
#       `sideinstaller` inside every relative-path string
#       literal carried by a path-bearing construct:
#       #[path = "..."] attributes and include! /
#       include_str! / include_bytes! macro arguments.
#       Segment-exact matching: a segment must equal
#       "SideInstaller" whole, so "SideInstaller.ipa" (a
#       file's own name, a different segment) is never
#       touched, and neither are URLs or prose — those are
#       not path constructs (see the audit). A segment that
#       matches "sideinstaller" case-insensitively but is
#       spelled any other way ("Sideinstaller",
#       "SIDEINSTALLER") is an unknown shape: fail loudly.
#       A literal containing a backslash escape is refused
#       the same way (its semantics are not guessed).
#   C2  Target proof: every relative-path literal in the
#       construct set (rewritten or already lowercase) must
#       resolve, against the containing file's directory,
#       to a file that EXISTS. In the build layout the two
#       #[path] targets resolve into the sibling
#       sideinstaller clone, which the build's sources step
#       clones before the overlay runs. A missing target is
#       precisely the failure this stage fixes, so it is
#       caught here, named, instead of at rustc.
#   C3  Remnant audit: after rewriting, every remaining
#       `SideInstaller/` occurrence in the crate's sources
#       must sit in a context that is provably NOT a path:
#       a line whose first non-whitespace characters are
#       `//` (line/doc comment), or a string literal
#       containing `://` (a URL). The real tree's three
#       such occurrences are exactly those shapes
#       (devmode.rs + tunnel.rs doc comments naming the
#       upstream layout; download.rs's GitHub release URL).
#       Anything else — a plain string, a raw-string path
#       value (#[path = r"..."]), a block comment — fails
#       loudly and names the site: a human extends the
#       allowlist deliberately, never a silent skip.
#
# Scope: the build's reach — src/**/*.rs, bin/**/*.rs and
# build.rs under the given crate root (target/ and .git/
# excluded). Manifests are NOT this patcher's business:
# stage 15's build-script block owns them and is proven.
#
# Each literal is independent (unlike stage 18's interlocking
# transforms), so a half-normalized tree is not an error:
# it is simply finished. A re-run on a normalized tree is a
# verified no-op. On any failure NOTHING is written: all new
# texts are computed and audited before the first write.
#
# Exit codes (house convention): 0 ok / already normalized,
# 2 patch failure (tree untouched), 3 usage / missing input.

import os
import re
import sys

SEGMENT_BAD = "SideInstaller"
SEGMENT_GOOD = "sideinstaller"

PATH_ATTR_RE = re.compile(
    r'#\[\s*path\s*=\s*"((?:[^"\\]|\\.)*)"\s*\]')
INCLUDE_RE = re.compile(
    r'\binclude(?:_str|_bytes)?\s*!\s*\(\s*"((?:[^"\\]|\\.)*)"')
RAW_PATH_RE = re.compile(r'#\[\s*path\s*=\s*r#*"')
SEGMENT_SPLIT = re.compile(r"/")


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


def is_relative_path(value):
    """A literal is a relative path if it is not absolute and
    not a URL. Bare names (web.html) count: include_str!
    resolves them against the containing file."""
    if "://" in value:
        return False
    if value.startswith("/") or value.startswith("\\"):
        return False
    return True


def normalize_literal(value, ctx):
    """C1: rewrite whole `SideInstaller` segments of a
    relative path literal. Returns (new_value, rewrites)."""
    if "\\" in value:
        fail("%s: path literal contains a backslash escape —"
             " refusing to guess its semantics: %r"
             % (ctx, value))
    parts = SEGMENT_SPLIT.split(value)
    out = []
    rewrites = 0
    for seg in parts:
        if seg == SEGMENT_BAD:
            out.append(SEGMENT_GOOD)
            rewrites += 1
        elif seg.lower() == SEGMENT_GOOD and seg != SEGMENT_GOOD:
            fail("%s: path segment %r matches the sibling name"
                 " case-insensitively but is spelled neither"
                 " %r nor %r — unknown case shape, refusing to"
                 " guess" % (ctx, seg, SEGMENT_BAD, SEGMENT_GOOD))
        else:
            out.append(seg)
    return "/".join(out), rewrites


def constructs(text):
    """Yield (start, end, value) for the string literal of
    every path-bearing construct in `text` — span covers the
    literal's VALUE (inside the quotes)."""
    for m in PATH_ATTR_RE.finditer(text):
        yield m.start(1), m.end(1), m.group(1)
    for m in INCLUDE_RE.finditer(text):
        yield m.start(1), m.end(1), m.group(1)


def audit_file(rel, text):
    """C3: every remaining capital-case occurrence must be
    provably not a path. Runs on the POST-rewrite text."""
    for lineno, line in enumerate(text.splitlines(), 1):
        idx = line.find(SEGMENT_BAD + "/")
        while idx != -1:
            stripped = line.lstrip()
            if stripped.startswith("//"):
                pass  # line/doc comment: names upstream layout
            elif "://" in line:
                pass  # a URL string (GitHub repo name)
            else:
                fail("%s:%d: unaccounted %r occurrence outside"
                     " a path construct, a // comment and a"
                     " URL — refusing to guess its context:"
                     " %s" % (rel, lineno, SEGMENT_BAD + "/",
                              line.strip()[:90]))
            idx = line.find(SEGMENT_BAD + "/", idx + 1)
    if RAW_PATH_RE.search(text):
        fail("%s: a raw-string #[path] value (#[path = r#\"...)"
             " is present — this patcher does not rewrite raw"
             " strings; refusing to guess" % rel)


def process_file(root, path):
    """Compute the new text for one source file + the list of
    rewrite descriptions. Raises PatchFail on any problem."""
    rel = os.path.relpath(path, root)
    text = read_file(path)
    found = sorted(constructs(text))
    if not found:
        audit_file(rel, text)
        return text, []
    new_text = text
    notes = []
    # Apply rewrites back-to-front so spans stay valid.
    for start, end, value in reversed(found):
        ctx = "%s: literal at offset %d" % (rel, start)
        if not is_relative_path(value):
            continue
        new_value, n = normalize_literal(value, ctx)
        if n:
            new_text = new_text[:start] + new_value + \
                new_text[end:]
            notes.append("%s: %r -> %r" % (rel, value, new_value))
    # C2: every relative literal (post-rewrite) must resolve.
    for _s, _e, value in constructs(new_text):
        if not is_relative_path(value):
            continue
        target = os.path.normpath(
            os.path.join(os.path.dirname(path), value))
        if not os.path.isfile(target):
            fail("%s: path literal %r resolves to %s, which"
                 " does not exist — in the build layout the"
                 " sibling sideinstaller clone must sit beside"
                 " the copied core-crate (this is the exact"
                 " failure stage 19 fixes; caught here, not at"
                 " rustc)" % (rel, value, target))
    audit_file(rel, new_text)
    return new_text, notes


def collect_sources(root):
    out = []
    for sub in ("src", "bin"):
        base = os.path.join(root, sub)
        if os.path.isdir(base):
            for dirpath, dirnames, filenames in os.walk(base):
                dirnames[:] = [d for d in dirnames
                               if d not in ("target", ".git")]
                for name in filenames:
                    if name.endswith(".rs"):
                        out.append(os.path.join(dirpath, name))
    build_rs = os.path.join(root, "build.rs")
    if os.path.isfile(build_rs):
        out.append(build_rs)
    return sorted(out)


def main(argv):
    if len(argv) != 2:
        print("usage: patch_case_paths.py <core-crate-dir>",
              file=sys.stderr)
        return 3
    root = argv[1]
    if not os.path.isdir(os.path.join(root, "src")):
        print("ERROR: %s has no src/ — not a crate root" % root,
              file=sys.stderr)
        return 3
    try:
        sources = collect_sources(root)
        if not sources:
            fail("no .rs sources found under %s" % root)
        new_texts = {}
        all_notes = []
        for path in sources:
            new_text, notes = process_file(root, path)
            new_texts[path] = new_text
            all_notes.extend(notes)
        changed = 0
        for path in sources:
            if new_texts[path] != read_file(path):
                write_file(path, new_texts[path])
                changed += 1
        if all_notes:
            print("patch_case_paths: normalized %d source"
                  " path literal(s) in %s:"
                  % (len(all_notes), root))
            for note in all_notes:
                print("   " + note)
            print("   remnant audit clean; every path target"
                  " verified to exist")
        else:
            print("patch_case_paths: already normalized;"
                  " remnant audit clean; every path target"
                  " verified to exist (%s)" % root)
        return 0
    except PatchFail as exc:
        print("ERROR: patch_case_paths: %s" % exc,
              file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
