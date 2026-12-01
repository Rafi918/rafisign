#!/usr/bin/env python3
"""patch_executor.py — RafiBoot port patch: single-thread WASI executor swap.

Deterministic source patcher in the same discipline as
ci/patch_wasm_port.py (fail loudly, name every site, verify after
rewriting, idempotent). It transforms the tokio runtime-construction
and blocking-call sites that cannot compile — or cannot run — on
wasm32-wasip1 with tokio constrained to the wasm feature set
(sync, macros, io-util, rt, time; NO rt-multi-thread):

  E1  #[tokio::main(flavor = "multi_thread", ...)]
        -> #[tokio::main(flavor = "current_thread", ...)]
        (worker_threads = N is dropped: it is only meaningful — and
        only accepted by the attribute macro — with multi_thread.
        A bare #[tokio::main] needs no edit: with rt-multi-thread
        absent from the graph it already expands to current_thread;
        it is audited and counted, not touched.)
  E2  tokio::runtime::Builder::new_multi_thread()
      Builder::new_multi_thread()            (unqualified form)
        -> the same path with new_current_thread()
  E3  tokio::runtime::Runtime::new()
      Runtime::new()                          (unqualified form)
        -> crate::rafiboot_rt::new_runtime()
        (Runtime::new() builds a MULTI-thread runtime and does not
        exist without rt-multi-thread; the shim returns a real
        tokio::runtime::Runtime, so .block_on()/.handle() call sites
        keep their shape.)
  E4  tokio::task::spawn_blocking( / tokio::spawn_blocking(
        -> crate::rafiboot_rt::spawn_blocking(
        (the shim runs the closure inline on the executor thread;
        see rafiboot_rt.rs for the semantic difference)
  E5  tokio::time::sleep( / tokio::time::sleep_until(
        -> crate::rafiboot_rt::sleep( / ::sleep_until(
        (BariStore src/rt lesson, verified from barismd/BariStore
        1.2.3: in rootshell the executor waits in the HOST socket's
        recv-with-timeout — never a bare WASI sleep, which gets the
        web view killed — with a host check-in every 50 ms during
        signing/hashing. Sleeps therefore route through the rt
        module, the one place that wait strategy lives. BariStore
        itself keeps tokio with NO rt/time features at all and
        hand-rolls time in src/rt/time.rs; our graph keeps rt+time
        because builds #8/#9 proved tokio compiles with them, and
        E5 keeps the door open to dropping "time" later without
        touching call sites again.)

Module injection: when any E3/E4 replacement fires in a crate (or
the crate already references crate::rafiboot_rt), the master
rafiboot_rt.rs sitting next to this script (or --rt-source) is
copied to <crate>/src/rafiboot_rt.rs and a `mod rafiboot_rt;`
declaration is ensured in the crate root (src/main.rs, else
src/lib.rs). A pre-existing src/rafiboot_rt.rs whose content differs
from the master is a loud failure — never overwritten.

UNHANDLED sites fail the run (exit 2), each named with file + line:
  * block_in_place anywhere (it is defined by the multi-thread
    runtime; no single-thread shim exists);
  * the method form `.spawn_blocking(` (Handle::spawn_blocking) —
    a method call cannot be rewritten to the free-function shim
    without knowing the receiver's role, and on a current-thread
    runtime it panics anyway: it must be hand-ported;
  * a multi-line #[tokio::main(...)] attribute (the transform is
    line-based by design; a split attribute is a manual fix);
  * any `multi_thread` / `new_multi_thread` token left in code
    position after the transforms (post-patch audit).

MANUAL-PORT worklist (printed, counted, does NOT fail this patch —
these are separate rounds' inputs, exactly like the manifest
patcher's report-only port scan): tokio::net:: / tokio::fs:: /
tokio::process:: / tokio::signal:: uses (features removed from the
graph; each is a compile error until ported), std::thread::spawn
(compiles, panics at runtime on wasip1), tokio::spawn and
tokio::time::sleep counts (both legal on the current-thread
runtime; spawn keeps its Send bound — non-Send futures are the
compiler's to name).

Exit codes: 0 = clean (patched or already clean),
2 = unhandled site / audit failure / injection conflict,
3 = wrong tree (a target dir has no src/ or no crate root).
Like the manifest patcher, comment text is stripped before audits
so a comment mentioning a pattern never fails a build — and a real
site hidden behind comment markers on the same line is still seen
from the code side of the line.

Usage: patch_executor.py [--rt-source PATH] <crate-dir> [<crate-dir> ...]
"""

import os
import re
import sys


class PatchError(Exception):
    """Fatal, loud: message already names the site."""


# ---------------------------------------------------------------------------
# small helpers (same spirit as patch_wasm_port.py's strip_comment)
# ---------------------------------------------------------------------------

def strip_line_comment(line, in_block):
    """Return (code_part, in_block_comment_after) for one line.

    Removes // line comments and /* */ block comments (tracked across
    lines by the caller), honouring simple string literals so a `//`
    inside a string is not treated as a comment opener. Raw strings
    and lifetimes are approximated — the bias is deliberate: anything
    ambiguous stays visible to the audit and fails loudly rather than
    slipping through.
    """
    out = []
    i = 0
    in_str = False
    while i < len(line):
        c = line[i]
        if in_block:
            if c == "*" and i + 1 < len(line) and line[i + 1] == "/":
                in_block = False
                i += 2
            else:
                i += 1
            continue
        if in_str:
            out.append(c)
            if c == "\\":
                if i + 1 < len(line):
                    out.append(line[i + 1])
                    i += 2
                    continue
            elif c == '"':
                in_str = False
            i += 1
            continue
        if c == '"':
            in_str = True
            out.append(c)
            i += 1
            continue
        if c == "/" and i + 1 < len(line) and line[i + 1] == "/":
            break
        if c == "/" and i + 1 < len(line) and line[i + 1] == "*":
            in_block = True
            i += 2
            continue
        out.append(c)
        i += 1
    return "".join(out), in_block


def code_lines(lines):
    """Yield (idx, code_text) with comments stripped, per line."""
    in_block = False
    for idx, line in enumerate(lines):
        code, in_block = strip_line_comment(line, in_block)
        yield idx, code


# ---------------------------------------------------------------------------
# transform rules
# ---------------------------------------------------------------------------

RE_MAIN_ATTR = re.compile(
    r"^(?P<indent>\s*)#\[tokio::main\((?P<args>.*)\)\](?P<trail>\s*(?://.*)?)$")
RE_MAIN_ATTR_BARE = re.compile(r"^\s*#\[tokio::main\]\s*$")
RE_MAIN_ATTR_OPEN = re.compile(r"#\[tokio::main\(")
RE_FLAVOR_MT = re.compile(r"""flavor\s*=\s*"(multi_thread)"|flavor\s*=\s*'(multi_thread)'""")
RE_WORKER_THREADS = re.compile(r"worker_threads\s*=\s*\d+")
RE_NEW_MT_BARE = re.compile(r"(?<![\w:])Builder::new_multi_thread\(\)")
RE_RUNTIME_NEW_BARE = re.compile(r"(?<![\w:])Runtime::new\(\)")
RE_SB_METHOD = re.compile(r"\.spawn_blocking\s*\(")
RE_MOD_RT = re.compile(
    r"^\s*(#\[[^\]]*\]\s*)?(pub\s+)?mod\s+rafiboot_rt\s*;")

PATH_NEW_MT = "tokio::runtime::Builder::new_multi_thread()"
PATH_RUNTIME_NEW = "tokio::runtime::Runtime::new()"
PATHS_SB = ("tokio::task::spawn_blocking(", "tokio::spawn_blocking(")
PATHS_SLEEP = (("tokio::time::sleep_until(", "crate::rafiboot_rt::sleep_until("),
               ("tokio::time::sleep(", "crate::rafiboot_rt::sleep("))
SHIM_SB = "crate::rafiboot_rt::spawn_blocking("
SHIM_RT = "crate::rafiboot_rt::new_runtime()"

WORKLIST_PATTERNS = [
    ("tokio::net::", "tokio::net use — feature removed AND wasip1 cannot create sockets; port to an AsyncRead/AsyncWrite wrapper over rootshell's HOST socket ABI (host fd table; *_socket_socket/connect_host/send/recv/tls_connect_host), driven by the executor — NOT std::net, NOT wasi-sockets"),
    ("tokio::fs::", "tokio::fs use — feature removed; port to std::fs"),
    ("tokio::process::", "tokio::process use — feature removed; no process spawning on wasip1"),
    ("tokio::signal::", "tokio::signal use — feature removed; no signals on wasip1"),
    ("thread::spawn(", "std::thread spawn — compiles but panics at runtime on wasip1 (no threads)"),
    ("tokio::spawn(", "tokio::spawn — legal on current_thread; future must be Send (compiler names violations)"),
    ("tokio::time::interval", "tokio::time::interval — not routed by E5 (different shape); if it matters, hand-route via rafiboot_rt::sleep in a loop"),
    ("tokio::time::timeout", "tokio::time::timeout — left on tokio's timer deliberately (a deadline, not an idle wait); revisit if the host wait strategy changes"),
]


class FileResult:
    def __init__(self, path):
        self.path = path
        self.changes = []    # (rule, line_no, description)
        self.unhandled = []  # (line_no, description, line_text)
        self.worklist = []   # (kind, line_no, line_text)
        self.changed = False


def split_attr_args(args):
    """Split a #[tokio::main(...)] argument list on top-level commas."""
    parts, depth, cur = [], 0, []
    for ch in args:
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
        if ch == "," and depth == 0:
            parts.append("".join(cur))
            cur = []
        else:
            cur.append(ch)
    if cur:
        parts.append("".join(cur))
    return [p.strip() for p in parts if p.strip()]


def xform_main_attr(line, res, line_no):
    """E1: rewrite a single-line #[tokio::main(...)] attribute."""
    m = RE_MAIN_ATTR.match(line)
    if not m:
        return line
    args = m.group("args")
    if not RE_FLAVOR_MT.search(args):
        return line  # current_thread or default: nothing to do
    kept = []
    for part in split_attr_args(args):
        if RE_FLAVOR_MT.fullmatch(part):
            kept.append('flavor = "current_thread"')
            res.changes.append(("E1", line_no,
                                'attribute flavor "multi_thread" -> "current_thread"'))
        elif RE_WORKER_THREADS.fullmatch(part):
            res.changes.append(("E1", line_no,
                                "attribute worker_threads dropped (multi_thread only)"))
        else:
            kept.append(part)
    if not any(p.startswith("flavor") for p in kept):
        kept.insert(0, 'flavor = "current_thread"')
    return '%s#[tokio::main(%s)]%s' % (
        m.group("indent"), ", ".join(kept), m.group("trail") or "")


def process_file(path):
    with open(path, "r", encoding="utf-8") as fh:
        text = fh.read()
    lines = text.split("\n")
    res = FileResult(path)
    needs_shim = "crate::rafiboot_rt::" in text

    for idx, code in code_lines(lines):
        line_no = idx + 1
        line = lines[idx]

        # --- unhandled shapes, detected on the code view of the line
        if "block_in_place" in code:
            res.unhandled.append((line_no,
                                  "block_in_place — no single-thread shim exists; hand-port",
                                  line.strip()))
        if RE_MAIN_ATTR_OPEN.search(code) and not RE_MAIN_ATTR.match(line) \
                and not RE_MAIN_ATTR_BARE.match(line):
            res.unhandled.append((line_no,
                                  "multi-line #[tokio::main(...)] attribute — line-based patch cannot rewrite; hand-port",
                                  line.strip()))
        if RE_SB_METHOD.search(code):
            res.unhandled.append((line_no,
                                  ".spawn_blocking( method form (Handle::spawn_blocking) — cannot rewrite to the free-function shim; hand-port",
                                  line.strip()))

        # --- E1: tokio::main attribute
        if RE_MAIN_ATTR_BARE.match(line):
            res.worklist.append(("tokio-main-bare", line_no,
                                 "bare #[tokio::main] — already current_thread without rt-multi-thread; untouched"))
        elif RE_MAIN_ATTR.match(line):
            line = xform_main_attr(line, res, line_no)

        # --- E2: Builder::new_multi_thread() -> new_current_thread()
        # (transforms are gated on the comment-stripped code view: a
        # pattern mentioned in a comment is never rewritten)
        if PATH_NEW_MT in code:
            n = line.count(PATH_NEW_MT)
            line = line.replace(PATH_NEW_MT,
                                "tokio::runtime::Builder::new_current_thread()")
            for _ in range(n):
                res.changes.append(("E2", line_no,
                                    "Builder::new_multi_thread() -> new_current_thread() (path form)"))
        elif RE_NEW_MT_BARE.search(code):
            line, n = RE_NEW_MT_BARE.subn("Builder::new_current_thread()", line)
            for _ in range(n):
                res.changes.append(("E2", line_no,
                                    "Builder::new_multi_thread() -> new_current_thread() (unqualified form)"))

        # --- E3: Runtime::new() -> crate::rafiboot_rt::new_runtime()
        if PATH_RUNTIME_NEW in code:
            n = line.count(PATH_RUNTIME_NEW)
            line = line.replace(PATH_RUNTIME_NEW, SHIM_RT)
            needs_shim = True
            for _ in range(n):
                res.changes.append(("E3", line_no,
                                    "Runtime::new() -> rafiboot_rt::new_runtime() (path form)"))
        elif RE_RUNTIME_NEW_BARE.search(code):
            line, n = RE_RUNTIME_NEW_BARE.subn(SHIM_RT, line)
            if n:
                needs_shim = True
            for _ in range(n):
                res.changes.append(("E3", line_no,
                                    "Runtime::new() -> rafiboot_rt::new_runtime() (unqualified form)"))

        # --- E4: spawn_blocking free functions -> shim
        for pat in PATHS_SB:
            if pat in code:
                n = line.count(pat)
                line = line.replace(pat, SHIM_SB)
                needs_shim = True
                for _ in range(n):
                    res.changes.append(("E4", line_no,
                                        "%s -> rafiboot_rt::spawn_blocking(" % pat))

        # --- E5: tokio::time sleeps -> rafiboot_rt wait seam
        for pat, shim in PATHS_SLEEP:
            if pat in code:
                n = line.count(pat)
                line = line.replace(pat, shim)
                needs_shim = True
                for _ in range(n):
                    res.changes.append(("E5", line_no,
                                        "%s -> %s (rt wait seam)" % (pat, shim)))

        lines[idx] = line

        # --- manual-port worklist (on the transformed code view)
        code_after, _ = strip_line_comment(line, False)
        for pat, desc in WORKLIST_PATTERNS:
            if pat in code_after:
                res.worklist.append((pat, line_no, desc))

    new_text = "\n".join(lines)
    res.changed = new_text != text
    return res, new_text, needs_shim


AUDIT_FORBIDDEN = [
    ("multi_thread", "multi-thread runtime remnant"),
    ("block_in_place", "block_in_place remnant"),
    (".spawn_blocking(", ".spawn_blocking( method remnant"),
    ("tokio::task::spawn_blocking", "unpatched tokio::task::spawn_blocking"),
    ("tokio::spawn_blocking", "unpatched tokio::spawn_blocking"),
    ("tokio::time::sleep(", "unrouted tokio::time::sleep — sleeps go through rafiboot_rt::sleep"),
    ("tokio::time::sleep_until(", "unrouted tokio::time::sleep_until — sleeps go through rafiboot_rt::sleep_until"),
]


def audit_file(path):
    """Post-patch audit: no forbidden token in code position."""
    with open(path, "r", encoding="utf-8") as fh:
        lines = fh.read().split("\n")
    bad = []
    for idx, code in code_lines(lines):
        for token, desc in AUDIT_FORBIDDEN:
            if token in code:
                bad.append((idx + 1, "%s: %r still present" % (desc, token),
                            lines[idx].strip()))
    return bad


# ---------------------------------------------------------------------------
# rafiboot_rt module injection
# ---------------------------------------------------------------------------

def crate_root(crate_dir):
    for name in ("main.rs", "lib.rs"):
        p = os.path.join(crate_dir, "src", name)
        if os.path.isfile(p):
            return p
    return None


def inject_rt_module(crate_dir, rt_source):
    """Copy rafiboot_rt.rs into src/ and ensure the mod declaration.
    Returns a change description, or None if already in place."""
    src_dir = os.path.join(crate_dir, "src")
    dest = os.path.join(src_dir, "rafiboot_rt.rs")
    with open(rt_source, "r", encoding="utf-8") as fh:
        master = fh.read()
    notes = []
    if os.path.isfile(dest):
        with open(dest, "r", encoding="utf-8") as fh:
            if fh.read() != master:
                raise PatchError(
                    "%s already exists and differs from the master "
                    "rafiboot_rt.rs — refusing to overwrite unknown content" % dest)
    else:
        with open(dest, "w", encoding="utf-8") as fh:
            fh.write(master)
        notes.append("injected src/rafiboot_rt.rs")
    root = crate_root(crate_dir)
    with open(root, "r", encoding="utf-8") as fh:
        root_lines = fh.read().split("\n")
    if not any(RE_MOD_RT.match(l) for l in root_lines):
        # insert after the leading run of blank lines, // comments
        # (incl. //! doc comments) and #![...] inner attributes
        pos = 0
        while pos < len(root_lines):
            s = root_lines[pos].strip()
            if s == "" or s.startswith("//") or s.startswith("#!["):
                pos += 1
            else:
                break
        # the module offers the full shim surface; a given crate may
        # use only part of it — keep dead-code warnings out of the
        # build log so real warnings stay visible
        root_lines.insert(pos, "#[allow(dead_code)]\nmod rafiboot_rt;")
        with open(root, "w", encoding="utf-8") as fh:
            fh.write("\n".join(root_lines))
        notes.append("declared `mod rafiboot_rt;` in %s" % os.path.basename(root))
    return "; ".join(notes) if notes else None


# ---------------------------------------------------------------------------
# driver
# ---------------------------------------------------------------------------

def iter_rs_files(crate_dir):
    src = os.path.join(crate_dir, "src")
    for base, _dirs, files in os.walk(src):
        for name in sorted(files):
            if name.endswith(".rs"):
                yield os.path.join(base, name)


def process_crate(crate_dir, rt_source):
    if not os.path.isdir(os.path.join(crate_dir, "src")):
        print("ERROR: %s has no src/ — not a crate tree" % crate_dir, file=sys.stderr)
        return 3
    if crate_root(crate_dir) is None:
        print("ERROR: %s/src has neither main.rs nor lib.rs" % crate_dir,
              file=sys.stderr)
        return 3

    results = []
    needs_shim = False
    for path in iter_rs_files(crate_dir):
        if os.path.basename(path) == "rafiboot_rt.rs":
            continue  # the injected module is never its own input
        res, new_text, shim = process_file(path)
        needs_shim = needs_shim or shim
        if res.changed:
            with open(path, "w", encoding="utf-8") as fh:
                fh.write(new_text)
        results.append(res)

    unhandled = [(r.path, ln, desc, txt)
                 for r in results for (ln, desc, txt) in r.unhandled]

    injection_note = None
    if needs_shim:
        try:
            injection_note = inject_rt_module(crate_dir, rt_source)
        except PatchError as exc:
            unhandled.append((crate_dir, 0, str(exc), ""))

    changed_files = sum(1 for r in results if r.changed)
    total_changes = sum(len(r.changes) for r in results)

    print("== executor patches: %s ==" % crate_dir)
    for r in results:
        rel = os.path.relpath(r.path, crate_dir)
        for rule, ln, desc in r.changes:
            print("  %s:%d: [%s] %s" % (rel, ln, rule, desc))
        for pat, ln, desc in r.worklist:
            print("  WORKLIST %s:%d: %s" % (rel, ln, desc))
    if injection_note:
        print("  module: %s" % injection_note)
    print("  summary: %d files changed, %d replacements, %d worklist items"
          % (changed_files + (1 if injection_note else 0), total_changes,
             sum(len(r.worklist) for r in results)))

    if unhandled:
        print("UNHANDLED executor sites in %s:" % crate_dir, file=sys.stderr)
        for path, ln, desc, txt in unhandled:
            print("  %s:%d: %s" % (path, ln, desc), file=sys.stderr)
            if txt:
                print("      %s" % txt, file=sys.stderr)
        return 2

    # post-patch audit over every source file (incl. untouched ones)
    audit_bad = []
    for path in iter_rs_files(crate_dir):
        if os.path.basename(path) == "rafiboot_rt.rs":
            continue
        for ln, desc, txt in audit_file(path):
            audit_bad.append((path, ln, desc, txt))
    if audit_bad:
        print("EXECUTOR AUDIT FAILED in %s:" % crate_dir, file=sys.stderr)
        for path, ln, desc, txt in audit_bad:
            print("  %s:%d: %s" % (path, ln, desc), file=sys.stderr)
            print("      %s" % txt, file=sys.stderr)
        return 2
    print("  executor audit: CLEAN (no multi-thread remnants)")
    return 0


def main(argv):
    rt_source = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                             "rafiboot_rt.rs")
    dirs = []
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg == "--rt-source":
            if i + 1 >= len(argv):
                print("ERROR: --rt-source needs a path", file=sys.stderr)
                return 3
            rt_source = argv[i + 1]
            i += 2
        else:
            dirs.append(arg)
            i += 1
    if not dirs:
        print("usage: patch_executor.py [--rt-source PATH] <crate-dir> ...",
              file=sys.stderr)
        return 3
    if not os.path.isfile(rt_source):
        print("ERROR: rafiboot_rt.rs master not found at %s" % rt_source,
              file=sys.stderr)
        return 3
    worst = 0
    for d in dirs:
        rc = process_crate(d, rt_source)
        if rc != 0 and worst == 0:
            worst = rc
    return worst


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
