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
  E1b #[tokio::test(flavor = "multi_thread", ...)]
        -> #[tokio::test(flavor = "current_thread", ...)]
        (stage 14: the same flavor swap as E1, for test
        attributes — worker_threads = N is dropped for the same
        reason. Build #12's executor step completed cleanly and
        then the post-patch audit died on exactly this shape,
        eleven-plus sites of it in siboot core-crate test code
        (src/fake_iphone.rs, src/pairing.rs): the tokens are
        test-only, but the audit's zero-remnant rule is absolute
        and is NOT weakened for them — the attributes are ported
        instead. The pass is whole-text over the code view (the
        E6 machinery), so single-line and multi-line argument
        lists are both handled when their span can be proven;
        argument order does not matter and unrelated arguments
        are preserved verbatim. A `flavor = "multi_thread"`
        anywhere else — another attribute, a macro call, plain
        code — is not this rule's shape: it is left in place
        and the post-patch audit refuses it, site named.)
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
  E6  tokio::task::block_in_place(|| { BODY })  ->  { BODY }
      tokio::task::block_in_place(|| EXPR)     ->  (EXPR)
        (hand-port, stage 13. block_in_place is defined by the
        multi-thread runtime: it hands the worker thread to the
        blocking pool so the closure may block without stalling
        the executor. On the current-thread runtime there is no
        pool and no other thread — running the closure body
        inline is the only faithful port, and it preserves the
        body's value and effects exactly. The transform is
        delimiter-aware over a comment/string-stripped code view
        of the whole file (nested braces, strings, char literals
        and comments inside the body are preserved byte-for-byte
        and never counted as delimiters), and it REFUSES —
        loudly, site named — every shape it cannot prove: a
        `move` closure, a closure with parameters or an explicit
        return type, the method form, a path other than
        tokio::task::, a bare block_in_place with no matching
        tokio::task import (a glob import is ambiguous and is
        refused), a non-closure argument, and any span whose
        closing delimiter cannot be proven. The bare form is
        accepted only when the file imports the name from
        tokio::task (single or braced import, not renamed).
        E6 needs no rafiboot_rt shim: the ported code is plain
        Rust. Build #11 named the two real sites this rule
        exists for, both in siboot core-crate src/account.rs:
        a multi-line block closure at :979 and an inline
        `|| 7` inside a runtime.block_on self-check at :1272.
        When the bare form was used, the file's own import of
        the name is removed once every call site is inlined —
        the import names a function this graph does not have,
        so leaving it would leave the file uncompilable; a
        `pub use` re-export of the name is refused instead,
        because the name would leave the crate.)

Module injection: when any E3/E4 replacement fires in a crate (or
the crate already references crate::rafiboot_rt), the master
rafiboot_rt.rs sitting next to this script (or --rt-source) is
copied to <crate>/src/rafiboot_rt.rs and a `mod rafiboot_rt;`
declaration is ensured in the crate root (src/main.rs, else
src/lib.rs). A pre-existing src/rafiboot_rt.rs whose content differs
from the master is a loud failure — never overwritten.

UNHANDLED sites fail the run (exit 2), each named with file + line:
  * block_in_place shapes rule E6 cannot prove (a `move` closure,
    a closure with parameters or an explicit return type, the
    method form, a path other than tokio::task::, a bare name
    with no tokio::task import, a non-closure argument, or a
    span whose closing delimiter cannot be proven);
  * the method form `.spawn_blocking(` (Handle::spawn_blocking) —
    a method call cannot be rewritten to the free-function shim
    without knowing the receiver's role, and on a current-thread
    runtime it panics anyway: it must be hand-ported;
  * a multi-line #[tokio::main(...)] attribute (the transform is
    line-based by design; a split attribute is a manual fix);
  * a #[tokio::test(...)] attribute whose argument span cannot
    be proven in the code view (unbalanced delimiters, no `]`
    after the argument list, more than one flavor argument);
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
# E6 support: a whole-text code view + delimiter matching
# ---------------------------------------------------------------------------
# The line-based transforms above cannot port a multi-line closure.
# E6 works on the whole file: it locates call sites and counts
# delimiters in a CODE VIEW — a same-length copy of the text with
# comment, string-literal and char-literal contents blanked to
# spaces (newlines preserved) — and splices the replacement out of
# the ORIGINAL text, so bodies are preserved byte-for-byte.

_WORD_CHARS = frozenset(
    "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_")


def code_view(text):
    """Same-length copy of `text` with comments and string/char
    literal contents blanked to spaces (newlines preserved).

    Handles // comments, NESTED /* */ comments, plain and byte
    strings, raw strings (r".." / r#".."# / br#".."#), byte chars,
    and char literals vs lifetimes (the rustc-lexer distinction:
    a ' followed by one char (or an escape) and a closing ' is a
    literal; anything else is a lifetime and stays visible). The
    bias matches strip_line_comment's: anything ambiguous stays
    visible and fails loudly downstream rather than slipping
    through.
    """
    out = list(text)
    n = len(text)

    def blank(a, b):
        for k in range(a, b):
            if out[k] != "\n":
                out[k] = " "

    def scan_string(i):
        # text[i] == '"'; index just past the closing quote.
        j = i + 1
        while j < n:
            if text[j] == "\\":
                j += 2
                continue
            if text[j] == '"':
                return j + 1
            j += 1
        return n

    def scan_raw_string(i, hashes):
        # i is just past the opening quote; the terminator is a
        # '"' followed by exactly `hashes` '#' characters.
        j = i
        while j < n:
            if text[j] == '"':
                k = j + 1
                h = 0
                while h < hashes and k < n and text[k] == "#":
                    k += 1
                    h += 1
                if h == hashes:
                    return k
            j += 1
        return n

    def scan_char(i):
        # text[i] == "'"; index just past a char literal, or None
        # if this ' starts a lifetime instead.
        j = i + 1
        if j >= n:
            return None
        if text[j] == "\\":
            j += 1
            if j < n and text[j] == "u" and j + 1 < n and text[j + 1] == "{":
                k = j + 2
                while k < n and text[k] != "}":
                    k += 1
                j = k + 1  # past '}' (or EOF)
            else:
                j += 1  # the escaped char itself
            if j < n and text[j] == "'":
                return j + 1
            return None
        if j + 1 < n and text[j + 1] == "'":
            return j + 2
        return None

    i = 0
    while i < n:
        c = text[i]
        if c == "/" and i + 1 < n and text[i + 1] == "/":
            j = text.find("\n", i)
            if j == -1:
                j = n
            blank(i, j)
            i = j
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "*":
            depth = 1
            j = i + 2
            while j < n and depth:
                if text[j] == "*" and j + 1 < n and text[j + 1] == "/":
                    depth -= 1
                    j += 2
                elif text[j] == "/" and j + 1 < n and text[j + 1] == "*":
                    depth += 1
                    j += 2
                else:
                    j += 1
            blank(i, j)
            i = j
            continue
        if c == '"':
            j = scan_string(i)
            blank(i, j)
            i = j
            continue
        if c in "rb" and (i == 0 or text[i - 1] not in _WORD_CHARS):
            # raw string / byte string / byte char prefixes. The
            # lookbehind keeps an identifier's trailing r/b (e.g.
            # `or`) from being mistaken for a prefix.
            m = re.match(r"(br|r)(#*)\"", text[i:])
            if m:
                # raw string: no escapes, terminator is '"' + the
                # same number of '#' (zero is allowed: r"..").
                j = scan_raw_string(i + len(m.group(0)), len(m.group(2)))
                blank(i, j)
                i = j
                continue
            if text.startswith('b"', i):
                j = scan_string(i + 1)
                blank(i, j)
                i = j
                continue
            if text.startswith("b'", i):
                j = scan_char(i + 1)
                if j is not None:
                    blank(i, j)
                    i = j
                    continue
            i += 1
            continue
        if c == "'":
            j = scan_char(i)
            if j is not None:
                blank(i, j)
                i = j
                continue
            i += 1
            continue
        i += 1
    return "".join(out)


_OPEN_TO_CLOSE = {"(": ")", "{": "}", "[": "]"}
_CLOSE_TO_OPEN = {v: k for k, v in _OPEN_TO_CLOSE.items()}


def find_matching(view, open_idx):
    """Index just past the delimiter matching view[open_idx] in
    the code view, or None if the delimiters never balance."""
    stack = [view[open_idx]]
    j = open_idx + 1
    n = len(view)
    while j < n and stack:
        ch = view[j]
        if ch in _OPEN_TO_CLOSE:
            stack.append(ch)
        elif ch in _CLOSE_TO_OPEN:
            if _CLOSE_TO_OPEN[ch] != stack[-1]:
                return None
            stack.pop()
        j += 1
    return j if not stack else None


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


RE_BLOCK_IN_PLACE = re.compile(r"(?<![\w])block_in_place(?![\w])")
RE_TASK_IMPORT_DIRECT = re.compile(r"use\s+tokio::task::block_in_place\s*;")
RE_TASK_IMPORT_GROUP = re.compile(r"use\s+tokio::task::\{([^}]*)\}")
TOKIO_TASK_PREFIX = "tokio::task::"


def _skip_ws(view, i):
    n = len(view)
    while i < n and view[i] in " \t\r\n":
        i += 1
    return i


def imports_block_in_place(view):
    """True iff the file imports the bare name from tokio::task:
    `use tokio::task::block_in_place;` or a braced group containing
    the unrenamed item. A glob import (`use tokio::task::*;`) is
    ambiguous — the name could be a local function — and a renamed
    import binds a different name; neither counts."""
    if RE_TASK_IMPORT_DIRECT.search(view):
        return True
    m = RE_TASK_IMPORT_GROUP.search(view)
    if m:
        for item in m.group(1).split(","):
            if item.strip() == "block_in_place":
                return True
    return False


def use_statement_spans(view):
    """(start, end) spans of `use ...;` statements in the code
    view. A block_in_place occurrence inside one is the import
    declaration itself, never a call site."""
    spans = []
    for m in re.finditer(r"(?<![\w])use\s", view):
        end = view.find(";", m.start())
        if end != -1:
            spans.append((m.start(), end + 1))
    return spans


def find_name_imports(view):
    """Use statements importing block_in_place from tokio::task.

    Returns a list of (kind, stmt_start, stmt_end, item_start,
    item_end, is_pub): kind is "direct" (`use tokio::task::
    block_in_place;`) or "grouped" (`use tokio::task::{...,
    block_in_place, ...};`); the item span covers just the name.
    Renamed imports (`as ...`) are not returned — they do not
    bind the bare name.
    """
    out = []
    for m in re.finditer(r"(?<![\w])(pub\s+)?use\s+tokio::task::",
                         view):
        is_pub = bool(m.group(1))
        p = m.end()
        end = view.find(";", p)
        if end == -1:
            continue
        if p < len(view) and view[p] == "{":
            close = find_matching(view, p)
            if close is None:
                continue
            for im in re.finditer(
                    r"(?<![\w])block_in_place(?![\w])",
                    view[p + 1:close - 1]):
                out.append(("grouped", m.start(), end + 1,
                            p + 1 + im.start(), p + 1 + im.end(),
                            is_pub))
        else:
            im = re.match(r"block_in_place(?![\w])", view[p:])
            if im:
                out.append(("direct", m.start(), end + 1,
                            p, p + im.end(), is_pub))
    return out


def remove_statement(text, a, b):
    """Remove the statement span [a, b) from the original text,
    swallowing the line's newline when nothing else shares the
    line."""
    while a > 0 and text[a - 1] in " \t":
        a -= 1
    k = b
    while k < len(text) and text[k] in " \t":
        k += 1
    if k < len(text) and text[k] == "\n":
        b = k + 1
    return text[:a] + text[b:]


def remove_group_item(text, view, stmt, item):
    """Remove one item from a grouped use statement, taking one
    adjacent comma with it; if the item was the group's only
    member, remove the whole statement instead."""
    _kind, s0, s1, i0, i1, _pub = item
    brace = view.index("{", s0, s1)
    close = find_matching(view, brace)
    inner = view[brace + 1:close - 1]
    others = [x.strip() for x in inner.split(",")
              if x.strip() and x.strip() != "block_in_place"]
    if not others:
        return remove_statement(text, s0, s1)
    # Prefer swallowing the comma AFTER the item.
    k = i1
    while k < len(view) and view[k] in " \t":
        k += 1
    if k < len(view) and view[k] == ",":
        k += 1
        while k < len(view) and view[k] in " \t":
            k += 1
        if k < len(view) and view[k] == "\n":
            k += 1
            while k < len(view) and view[k] in " \t":
                k += 1
        return text[:i0] + text[k:]
    # Otherwise the item is last: swallow back to just after the
    # preceding comma (which stays as the trailing comma).
    j = i0
    while j > 0 and view[j - 1] in " \t":
        j -= 1
    if j > 0 and view[j - 1] == "\n":
        j -= 1
        while j > 0 and view[j - 1] in " \t":
            j -= 1
    if j > 0 and view[j - 1] == ",":
        return text[:j] + text[i1:]
    return text  # unreachable for a well-formed group; stay safe


def xform_block_in_place(text, res):
    """E6: hand-port every provable block_in_place call in `text`.

    One site is transformed per pass and the file is rescanned, so
    nested sites port inside-out order-independently. The first
    unprovable site appends one res.unhandled entry and stops E6
    for this file (earlier transforms in the file stand — they are
    correct ports; the run still fails on the named site).
    """
    exhausted = True
    for _pass in range(10000):
        view = code_view(text)
        spans = use_statement_spans(view)
        m = None
        for cand in RE_BLOCK_IN_PLACE.finditer(view):
            if any(a <= cand.start() < b for a, b in spans):
                continue  # the import declaration, not a call
            m = cand
            break
        if not m:
            exhausted = False
            break
        ms = m.start()
        line_no = text.count("\n", 0, ms) + 1
        orig_line = text.split("\n")[line_no - 1].strip()

        def refuse(desc):
            res.unhandled.append(
                (line_no, "block_in_place (E6): " + desc, orig_line))
            return text

        # --- classify the callee
        plen = len(TOKIO_TASK_PREFIX)
        if ms >= plen and view[ms - plen:ms] == TOKIO_TASK_PREFIX \
                and (ms == plen or (view[ms - plen - 1] not in _WORD_CHARS
                                    and view[ms - plen - 1] != ":")):
            callee_start = ms - plen
        elif ms >= 1 and view[ms - 1] == ".":
            return refuse("method form — a method call cannot be "
                          "rewritten without knowing the receiver's "
                          "role; hand-port")
        elif ms >= 1 and view[ms - 1] == ":":
            return refuse("path is not tokio::task:: — the callee "
                          "cannot be proven to be tokio's "
                          "block_in_place; hand-port")
        elif imports_block_in_place(view):
            callee_start = ms
        else:
            return refuse("bare block_in_place with no "
                          "`use tokio::task::...` import of the "
                          "name — ambiguous; hand-port")

        # --- the call's opening paren
        p = _skip_ws(view, m.end())
        if p >= len(view) or view[p] != "(":
            return refuse("not a call (no '(' after the name) — "
                          "hand-port")
        call_open = p

        # --- closure header: only `||` (no move, no params)
        p = _skip_ws(view, call_open + 1)
        if view[p:p + 4] == "move" \
                and (p + 4 >= len(view) or view[p + 4] not in _WORD_CHARS):
            return refuse("`move` closure — capture semantics "
                          "cannot be proven for the inline port; "
                          "hand-port")
        if p >= len(view) or view[p] != "|":
            return refuse("argument is not a closure literal — "
                          "hand-port")
        q = _skip_ws(view, p + 1)
        if q >= len(view) or view[q] != "|":
            return refuse("closure has parameters — the inline "
                          "port drops the parameter list, so a "
                          "parameter cannot be proven unused; "
                          "hand-port")
        body = _skip_ws(view, q + 1)
        if view[body:body + 2] == "->":
            return refuse("closure has an explicit return type — "
                          "hand-port")

        if body < len(view) and view[body] == "{":
            # --- block form: { BODY } survives byte-for-byte
            block_end = find_matching(view, body)
            if block_end is None:
                return refuse("the closure body's closing '}' "
                              "cannot be proven")
            r = _skip_ws(view, block_end)
            if r >= len(view) or view[r] != ")":
                return refuse("unexpected tokens between the "
                              "closure body and the call's ')'")
            text = text[:callee_start] + text[body:block_end] + text[r + 1:]
            res.changes.append(
                ("E6", line_no,
                 "block_in_place(|| { ... }) -> { ... } "
                 "(hand-port: body runs inline on the current thread)"))
        else:
            # --- expression form: wrap the body in parens
            stack = ["("]
            j = call_open + 1
            call_close = None
            while j < len(view) and stack:
                ch = view[j]
                if ch in _OPEN_TO_CLOSE:
                    stack.append(ch)
                elif ch in _CLOSE_TO_OPEN:
                    if _CLOSE_TO_OPEN[ch] != stack[-1]:
                        break
                    stack.pop()
                    if not stack:
                        call_close = j
                        break
                elif ch == "," and len(stack) == 1:
                    return refuse("call has more than one argument "
                                  "— hand-port")
                j += 1
            if call_close is None:
                return refuse("the call's closing ')' cannot be "
                              "proven")
            expr = text[body:call_close].strip()
            if not expr:
                return refuse("empty closure body — hand-port")
            text = text[:callee_start] + "(" + expr + ")" \
                + text[call_close + 1:]
            res.changes.append(
                ("E6", line_no,
                 "block_in_place(|| EXPR) -> (EXPR) "
                 "(hand-port: body runs inline on the current thread)"))
    if exhausted:
        raise PatchError("E6: more than 10000 block_in_place "
                         "sites in one file — refusing to "
                         "continue")
    # The loop ran out of call sites without refusing: every
    # non-import occurrence was ported. Tidy the file's own
    # import of the name (see the module docstring) — never
    # while a live reference stands.
    for _imp in range(100):
        view = code_view(text)
        spans = use_statement_spans(view)
        live = [mm for mm in RE_BLOCK_IN_PLACE.finditer(view)
                if not any(a <= mm.start() < b
                           for a, b in spans)]
        if live:
            break
        imports = find_name_imports(view)
        if not imports:
            break
        item = imports[0]
        _kind, _s0, _s1, i0, _i1, is_pub = item
        line_no = text.count("\n", 0, i0) + 1
        orig_line = text.split("\n")[line_no - 1].strip()
        if is_pub:
            res.unhandled.append(
                (line_no,
                 "block_in_place (E6): `pub use` re-export of "
                 "the name — it would leave the crate bound "
                 "to a function this graph does not have; "
                 "hand-port",
                 orig_line))
            return text
        if item[0] == "direct":
            text = remove_statement(text, item[1], item[2])
        else:
            text = remove_group_item(text, view, None, item)
        res.changes.append(
            ("E6", line_no,
             "removed the now-dead `use tokio::task::"
             "block_in_place` import (E6 inlined every "
             "call site)"))
    return text


RE_TEST_ATTR_OPEN = re.compile(r"#\[\s*tokio::test\s*\(")


def _split_view_args(view, a, b):
    """Split view[a:b] on top-level commas; return (start, end)
    spans. Strings and comments are blank in the code view, so
    the delimiter depth counted here is exact for valid Rust —
    a comma inside a string or comment never splits."""
    parts = []
    depth = 0
    start = a
    for i in range(a, b):
        ch = view[i]
        if ch in _OPEN_TO_CLOSE:
            depth += 1
        elif ch in _CLOSE_TO_OPEN:
            depth -= 1
        elif ch == "," and depth == 0:
            parts.append((start, i))
            start = i + 1
    parts.append((start, b))
    return parts


def xform_test_attrs(text, res):
    """E1b: port every provable #[tokio::test(flavor =
    "multi_thread", ...)] attribute in `text`.

    Whole-text pass over the code view, one attribute per pass
    + rescan (the E6 discipline). Attributes whose flavor is
    not multi_thread are left byte-identical. An attribute
    whose span cannot be proven appends one res.unhandled
    entry and stops E1b for this file.
    """
    for _pass in range(10000):
        view = code_view(text)
        transformed = False
        for cand in RE_TEST_ATTR_OPEN.finditer(view):
            attr_start = cand.start()
            line_no = text.count("\n", 0, attr_start) + 1
            orig_line = text.split("\n")[line_no - 1].strip()

            def refuse(desc):
                res.unhandled.append(
                    (line_no,
                     "#[tokio::test(...)] attribute (E1b): " + desc,
                     orig_line))
                return text

            paren = cand.end() - 1  # the '(' ending the match
            close = find_matching(view, paren)
            if close is None:
                return refuse("the argument list's closing ')' "
                              "cannot be proven; hand-port")
            r = _skip_ws(view, close)
            if r >= len(view) or view[r] != "]":
                return refuse("no ']' after the argument list — "
                              "the shape cannot be proven; "
                              "hand-port")
            kept = []
            flavor_seen = 0
            worker_seen = 0
            for a, b in _split_view_args(view, paren + 1, close - 1):
                part = text[a:b].strip()
                if not part:
                    continue
                if RE_FLAVOR_MT.fullmatch(part):
                    flavor_seen += 1
                    kept.append('flavor = "current_thread"')
                elif RE_WORKER_THREADS.fullmatch(part):
                    worker_seen += 1
                else:
                    kept.append(part)
            if flavor_seen == 0:
                continue  # not a multi_thread site; untouched
            if flavor_seen > 1:
                return refuse("more than one flavor argument — "
                              "the shape cannot be proven; "
                              "hand-port")
            text = text[:attr_start] \
                + "#[tokio::test(%s)]" % ", ".join(kept) \
                + text[r + 1:]
            res.changes.append(
                ("E1b", line_no,
                 'test attribute flavor "multi_thread" -> "current_thread"'))
            if worker_seen:
                res.changes.append(
                    ("E1b", line_no,
                     "test attribute worker_threads dropped "
                     "(multi_thread only)"))
            transformed = True
            break
        if not transformed:
            return text
    raise PatchError("E1b: more than 10000 #[tokio::test] "
                     "sites in one file — refusing to continue")


def process_file(path):
    with open(path, "r", encoding="utf-8") as fh:
        text = fh.read()
    res = FileResult(path)

    # --- E6 first: the whole-text hand-port owns every
    # block_in_place site (transform or named refusal). Remnants
    # are still caught by the post-patch audit below. (The
    # changed-check at the end compares against orig_text, not
    # the post-E6 text, or an E6-only change would register as
    # "unchanged" and never be written.)
    orig_text = text
    text = xform_block_in_place(text, res)
    # --- E1b next: the whole-text #[tokio::test] flavor pass
    # (disjoint shapes from E6; runs before the line loop so the
    # loop and the audit only ever see ported attributes).
    text = xform_test_attrs(text, res)
    lines = text.split("\n")
    needs_shim = "crate::rafiboot_rt::" in text

    for idx, code in code_lines(lines):
        line_no = idx + 1
        line = lines[idx]

        # --- unhandled shapes, detected on the code view of the line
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
    res.changed = new_text != orig_text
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
