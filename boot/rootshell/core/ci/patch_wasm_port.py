#!/usr/bin/env python3
"""patch_wasm_port.py — RafiBoot CI overlay patcher, port round 1.

Deterministically rewrites Cargo.toml files in the CI overlay trees so
the wasm32-wasip1 build can proceed past the two blockers Codemagic
build #2 (6b0dd230ae3def2365e7412e) hit:

  1. tokio — features beyond the wasm-supported set were requested by
     vendored manifests (rt-multi-thread, net, ...), and tokio answers
     with a compile_error: "Only features sync,macros,io-util,rt,time
     are supported on wasm." Feature unification is additive, so the
     specs themselves must be rewritten: every tokio dependency spec
     is constrained to the allowed set (rt-multi-thread maps to rt,
     "full" expands to the allowed set, everything else is dropped),
     and [features] entries forwarding to forbidden tokio features
     (tokio/net, tokio/rt-multi-thread, ...) are scrubbed the same
     way — otherwise enabling a vendored crate feature would silently
     re-enable the forbidden tokio features through the back door.

  2. aws-lc — aws-lc-sys's C sources cannot compile for WASI (no
     stdlib.h & friends). Per CORE.md, aws-lc is OUT and the pure-Rust
     set (RustCrypto + dalek + rsa) is IN. At the manifest layer that
     means: rustls specs lose the aws_lc_rs (and ring) provider
     features AND their implicit default features (rustls 0.23's
     defaults include aws_lc_rs, so an explicit features list alone
     does NOT remove it — default-features must be turned off, with
     the benign 0.23 defaults logging/std/tls12 re-added explicitly),
     and direct aws-lc-rs / aws-lc-sys dependency entries are removed
     outright, together with any [features] forwards referencing them.

Rules of the house (same as the rest of the overlay): every rewrite is
deterministic and idempotent, every change is reported, and anything
the patcher cannot parse or cannot prove clean FAILS the build —
nothing is ever silently skipped.

Usage: patch_wasm_port.py <dir> [<dir> ...]
  Each dir is scanned recursively for Cargo.toml (target/ and .git/
  are skipped). Files are rewritten in place.

Exit codes: 0 = all patched + verified; 2 = unparseable spec or a
forbidden remainder after rewriting; 3 = no tokio spec found anywhere
(the scan almost certainly pointed at the wrong trees).
"""

import re
import sys
from pathlib import Path

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------

TOKIO_ALLOWED = ["sync", "macros", "io-util", "rt", "time"]
TOKIO_MAP = {"rt-multi-thread": "rt"}  # multi-thread runtime -> single-thread rt
TOKIO_FORBIDDEN_AFTER = set()  # computed in verification from the allowed set

RUSTLS_STRIP = {"aws_lc_rs", "ring"}
# rustls 0.23: default = ["aws_lc_rs", "logging", "std", "tls12"].
# When we force default-features off, these benign defaults are
# re-added explicitly so behaviour is unchanged apart from the
# provider. The runtime CryptoProvider itself is installed from the
# pure-Rust provider in the porting stage's source work (round 2+);
# at the manifest layer the graph simply stops naming a C provider.
RUSTLS_023_COMPENSATION = ["logging", "std", "tls12"]

AWSLC_CRATES = {"aws-lc-rs", "aws-lc-sys"}
TARGET_CRATES = {"tokio", "rustls"} | AWSLC_CRATES
DEP_KINDS = {"dependencies", "dev-dependencies", "build-dependencies"}


class PatchError(Exception):
    pass


# ---------------------------------------------------------------------------
# Small TOML-ish helpers (dep specs only — deliberately narrow, loud on
# anything outside the shapes dependency specs actually take)
# ---------------------------------------------------------------------------

def strip_comment(line):
    """Remove a trailing # comment, respecting basic/literal strings."""
    out = []
    i = 0
    in_str = None
    while i < len(line):
        c = line[i]
        if in_str:
            out.append(c)
            if in_str == '"' and c == "\\" and i + 1 < len(line):
                out.append(line[i + 1])
                i += 2
                continue
            if c == in_str:
                in_str = None
            i += 1
            continue
        if c in "\"'":
            in_str = c
            out.append(c)
            i += 1
            continue
        if c == "#":
            break
        out.append(c)
        i += 1
    return "".join(out)


def value_span(lines, start):
    """Return (end_index_exclusive, value_text) for the value beginning
    on lines[start] after the '='. Handles strings, inline tables and
    arrays spanning multiple lines via string-aware bracket balance."""
    first = strip_comment(lines[start])
    eq = first.index("=")
    rest = first[eq + 1:].strip()
    if not rest:
        raise PatchError(f"line {start + 1}: empty dependency value")
    opener = rest[0]
    if opener in "\"'":
        if rest.startswith('"""') or rest.startswith("'''"):
            raise PatchError(f"line {start + 1}: multi-line string dep spec unsupported")
        return start + 1, rest
    if opener in "{[":
        pairs = {"{": "}", "[": "]"}
        stack = []
        text_parts = [rest]
        i = start
        cur = rest
        pos = 0
        in_str = None
        while True:
            while pos < len(cur):
                c = cur[pos]
                if in_str:
                    if in_str == '"' and c == "\\":
                        pos += 2
                        continue
                    if c == in_str:
                        in_str = None
                    pos += 1
                    continue
                if c in "\"'":
                    in_str = c
                elif c in "{[":
                    stack.append(pairs[c])
                elif c in "}]":
                    if not stack or stack[-1] != c:
                        raise PatchError(f"line {i + 1}: unbalanced brackets in dep spec")
                    stack.pop()
                    if not stack:
                        return i + 1, "\n".join(text_parts)
                pos += 1
            i += 1
            if i >= len(lines):
                raise PatchError(f"line {start + 1}: unterminated dep spec value")
            cur = strip_comment(lines[i])
            text_parts.append(cur)
            pos = 0
    # bare token (number / bool)
    return start + 1, rest


def split_top_level(text, sep=","):
    """Split on sep at bracket depth 0, respecting strings."""
    parts = []
    depth = 0
    in_str = None
    cur = []
    i = 0
    while i < len(text):
        c = text[i]
        if in_str:
            cur.append(c)
            if in_str == '"' and c == "\\" and i + 1 < len(text):
                cur.append(text[i + 1])
                i += 2
                continue
            if c == in_str:
                in_str = None
            i += 1
            continue
        if c in "\"'":
            in_str = c
            cur.append(c)
        elif c in "{[(":
            depth += 1
            cur.append(c)
        elif c in "}])":
            depth -= 1
            cur.append(c)
        elif c == sep and depth == 0:
            parts.append("".join(cur))
            cur = []
        else:
            cur.append(c)
        i += 1
    if cur:
        parts.append("".join(cur))
    return parts


def parse_string(raw):
    raw = raw.strip()
    if len(raw) >= 2 and raw[0] == '"' and raw[-1] == '"':
        return raw[1:-1]
    if len(raw) >= 2 and raw[0] == "'" and raw[-1] == "'":
        return raw[1:-1]
    raise PatchError(f"expected a quoted string, got: {raw!r}")


def parse_string_array(raw, ctx):
    raw = raw.strip()
    if not (raw.startswith("[") and raw.endswith("]")):
        raise PatchError(f"{ctx}: features value is not an array: {raw!r}")
    inner = raw[1:-1]
    items = []
    for tok in re.findall(r'"((?:[^"\\]|\\.)*)"|\'([^\']*)\'', inner):
        items.append(tok[0] if tok[0] else tok[1])
    # After removing all quoted strings, only commas/whitespace may remain.
    residue = re.sub(r'"(?:[^"\\]|\\.)*"|\'[^\']*\'', "", inner)
    if residue.replace(",", "").strip():
        raise PatchError(f"{ctx}: unparseable features array residue: {residue!r}")
    return items


def fmt_array(items):
    return "[" + ", ".join(f'"{x}"' for x in items) + "]"


def parse_inline_table(raw, ctx):
    """Parse an inline table into an ordered list of [key, raw_value]."""
    raw = raw.strip()
    if not (raw.startswith("{") and raw.endswith("}")):
        raise PatchError(f"{ctx}: expected inline table, got: {raw!r}")
    inner = raw[1:-1].strip()
    pairs = []
    if not inner:
        return pairs
    for part in split_top_level(inner):
        part = part.strip()
        if not part:
            continue
        m = re.match(r'^(?P<key>"[^"]+"|[A-Za-z0-9_-]+)\s*=\s*(?P<val>.+)$', part, re.S)
        if not m:
            raise PatchError(f"{ctx}: unparseable inline table entry: {part!r}")
        key = m.group("key").strip('"')
        pairs.append([key, m.group("val").strip()])
    return pairs


def fmt_inline_table(pairs):
    return "{ " + ", ".join(f"{k} = {v}" for k, v in pairs) + " }"


def pairs_get(pairs, key):
    for k, v in pairs:
        if k == key:
            return v
    return None


def pairs_set(pairs, key, value):
    for p in pairs:
        if p[0] == key:
            p[1] = value
            return
    pairs.append([key, value])


def pairs_insert_after(pairs, after_key, key, value):
    for idx, p in enumerate(pairs):
        if p[0] == after_key:
            pairs.insert(idx + 1, [key, value])
            return
    pairs.insert(0, [key, value])


# ---------------------------------------------------------------------------
# Feature transforms
# ---------------------------------------------------------------------------

def canon_tokio(features):
    out = set()
    for f in features:
        if f == "full":
            out.update(TOKIO_ALLOWED)
        elif f in TOKIO_MAP:
            out.add(TOKIO_MAP[f])
        elif f in TOKIO_ALLOWED:
            out.add(f)
        # anything else is dropped (reported by the caller via diff)
    return [f for f in TOKIO_ALLOWED if f in out]


def xform_rustls(features, defaults_off, version):
    """Return (new_features, stripped, compensated, warn_no_comp)."""
    feats = list(features or [])
    stripped = [f for f in feats if f in RUSTLS_STRIP]
    feats = [f for f in feats if f not in RUSTLS_STRIP]
    compensated = []
    warn_no_comp = False
    if not defaults_off:
        if version and "0.23" in version:
            for c in RUSTLS_023_COMPENSATION:
                if c not in feats:
                    feats.append(c)
                    compensated.append(c)
            feats = [c for c in RUSTLS_023_COMPENSATION if c in feats] + \
                    [f for f in feats if f not in RUSTLS_023_COMPENSATION]
        else:
            warn_no_comp = True
    return feats, stripped, compensated, warn_no_comp


def scrub_feature_forwards(items):
    """Scrub a [features] array's forwarded references (dep/feat items)."""
    out = []
    dropped = []
    for it in items:
        if it.startswith("dep:"):
            if it[4:] in AWSLC_CRATES:
                dropped.append(it)
                continue
            out.append(it)
            continue
        if "/" in it:
            dep, feat = it.split("/", 1)
            if dep == "tokio":
                if feat in TOKIO_MAP:
                    out.append("tokio/" + TOKIO_MAP[feat])
                elif feat in TOKIO_ALLOWED:
                    out.append(it)
                else:
                    dropped.append(it)
                continue
            if dep == "rustls":
                if feat in RUSTLS_STRIP:
                    dropped.append(it)
                    continue
                out.append(it)
                continue
            if dep in AWSLC_CRATES:
                dropped.append(it)
                continue
            out.append(it)
            continue
        out.append(it)
    return out, dropped


# ---------------------------------------------------------------------------
# Manifest processing
# ---------------------------------------------------------------------------

HEADER_RE = re.compile(r'^\s*\[{1,2}(?P<name>[^\]]+)\]{1,2}\s*(?:#.*)?$')
ENTRY_RE = re.compile(r'^(?P<indent>\s*)(?P<key>"[^"]+"|[A-Za-z0-9_.-]+)\s*=\s*(?P<rest>.*)$')


def section_kind(name):
    """Classify a section header name (dots, possibly quoted parts)."""
    parts = [p.strip().strip('"').strip("'") for p in name.split(".")]
    last = parts[-1]
    if last in DEP_KINDS:
        return ("deps", None)
    if len(parts) >= 2 and parts[-2] in DEP_KINDS and last in TARGET_CRATES:
        return ("dep_table", last)
    if name.strip() == "features":
        return ("features", None)
    if parts[0] == "patch":
        return ("deps", None)  # [patch.*] entries are dependency specs
    return ("other", None)


class FileResult:
    def __init__(self, path):
        self.path = path
        self.actions = []
        self.tokio_specs = 0
        self.rustls_specs = 0
        self.aws_touched = 0
        self.warnings = []


def spec_crate_for_entry(key, value_text, ctx):
    """Decide which target crate an entry spec belongs to (handles
    renamed deps via package = "..."). Returns crate name or None."""
    if key in TARGET_CRATES:
        return key
    if value_text.lstrip().startswith("{"):
        pairs = parse_inline_table(value_text, ctx)
        pkg = pairs_get(pairs, "package")
        if pkg is not None:
            pkgname = parse_string(pkg)
            if pkgname in TARGET_CRATES:
                return pkgname
    return None


def xform_tokio_spec(value_text, ctx):
    """Rewrite a tokio dep spec value. Returns (new_text, changed)."""
    v = value_text.strip()
    if v.startswith('"') or v.startswith("'"):
        return value_text, False  # bare version string: no features to give
    pairs = parse_inline_table(v, ctx)
    feats_raw = pairs_get(pairs, "features")
    if feats_raw is None:
        return value_text, False
    old = parse_string_array(feats_raw, ctx)
    new = canon_tokio(old)
    if new == old:
        return value_text, False
    pairs_set(pairs, "features", fmt_array(new))
    return fmt_inline_table(pairs), True


def xform_rustls_spec(value_text, ctx, res):
    """Rewrite a rustls dep spec value. Returns (new_text, changed)."""
    v = value_text.strip()
    if v.startswith('"') or v.startswith("'"):
        version = parse_string(v)
        feats, stripped, comp, warn = xform_rustls(None, False, version)
        if warn:
            res.warnings.append(
                f"{ctx}: rustls {version}: default-features disabled but no "
                "compensation set known for this version")
        pairs = [["version", f'"{version}"'],
                 ["default-features", "false"]]
        if feats:
            pairs.append(["features", fmt_array(feats)])
        res.aws_touched += 1
        return fmt_inline_table(pairs), True
    pairs = parse_inline_table(v, ctx)
    ver_raw = pairs_get(pairs, "version")
    version = parse_string(ver_raw) if ver_raw else None
    df_raw = pairs_get(pairs, "default-features")
    defaults_off = df_raw is not None and df_raw.strip() == "false"
    feats_raw = pairs_get(pairs, "features")
    old_feats = parse_string_array(feats_raw, ctx) if feats_raw else None
    new_feats, stripped, comp, warn = xform_rustls(old_feats, defaults_off, version)
    if warn:
        res.warnings.append(
            f"{ctx}: rustls {version}: default-features disabled but no "
            "compensation set known for this version")
    changed = False
    if not defaults_off:
        if df_raw is None:
            pairs_insert_after(pairs, "version", "default-features", "false")
        else:
            pairs_set(pairs, "default-features", "false")
        changed = True
        res.aws_touched += 1
    if stripped or comp or (old_feats is not None and new_feats != old_feats):
        pairs_set(pairs, "features", fmt_array(new_feats))
        changed = True
        if stripped:
            res.aws_touched += 1
    return (fmt_inline_table(pairs) if changed else value_text), changed


def xform_table_section(crate, kv_lines, ctx, res):
    """Rewrite a [dependencies.<crate>] table section's kv lines.
    Returns new list of lines, or None to delete the section."""
    # Parse kv entries (features may span lines).
    entries = []  # (key, value_text, raw_lines)
    i = 0
    while i < len(kv_lines):
        raw = kv_lines[i]
        code = strip_comment(raw).rstrip()
        if not code.strip():
            i += 1
            continue
        m = ENTRY_RE.match(code)
        if not m:
            raise PatchError(f"{ctx}: unparseable line in [{crate}] table: {raw!r}")
        key = m.group("key").strip('"')
        end, vtext = value_span(kv_lines, i)
        entries.append([key, vtext, kv_lines[i:end]])
        i = end

    state = {"changed": False}

    def get(key):
        for e in entries:
            if e[0] == key:
                return e[1]
        return None

    def set_entry(key, value):
        state["changed"] = True
        for e in entries:
            if e[0] == key:
                e[1] = value
                e[2] = [f"{key} = {value}"]
                return
        entries.append([key, value, [f"{key} = {value}"]])

    def insert_after(after, key, value):
        state["changed"] = True
        for idx, e in enumerate(entries):
            if e[0] == after:
                entries.insert(idx + 1, [key, value, [f"{key} = {value}"]])
                return
        entries.insert(0, [key, value, [f"{key} = {value}"]])

    if crate in AWSLC_CRATES:
        res.aws_touched += 1
        res.actions.append(f"{ctx}: removed [{crate}] dependency table section")
        return None

    if crate == "tokio":
        res.tokio_specs += 1
        feats_raw = get("features")
        if feats_raw is not None:
            old = parse_string_array(feats_raw, ctx)
            new = canon_tokio(old)
            if new != old:
                set_entry("features", fmt_array(new))
                res.actions.append(
                    f"{ctx}: tokio table features {old} -> {new}")
        if not state["changed"]:
            return kv_lines
        return [ln for e in entries for ln in e[2]]

    if crate == "rustls":
        res.rustls_specs += 1
        ver_raw = get("version")
        version = parse_string(ver_raw) if ver_raw else None
        df_raw = get("default-features")
        defaults_off = df_raw is not None and df_raw.strip() == "false"
        feats_raw = get("features")
        old_feats = parse_string_array(feats_raw, ctx) if feats_raw else None
        new_feats, stripped, comp, warn = xform_rustls(old_feats, defaults_off, version)
        if warn:
            res.warnings.append(
                f"{ctx}: rustls {version}: default-features disabled but no "
                "compensation set known for this version")
        if not defaults_off:
            if df_raw is None:
                insert_after("version", "default-features", "false")
            else:
                set_entry("default-features", "false")
            res.aws_touched += 1
            res.actions.append(f"{ctx}: rustls table default-features -> false")
        if stripped or comp or (old_feats is not None and new_feats != old_feats):
            set_entry("features", fmt_array(new_feats))
            if stripped:
                res.aws_touched += 1
            res.actions.append(
                f"{ctx}: rustls table features {old_feats} -> {new_feats}")
        if not state["changed"]:
            return kv_lines
        return [ln for e in entries for ln in e[2]]

    return kv_lines


def process_text(text, path):
    lines = text.split("\n")
    res = FileResult(path)
    out = []
    i = 0
    section = ("other", None)
    n = len(lines)

    while i < n:
        line = lines[i]
        code = strip_comment(line)
        hm = HEADER_RE.match(code) if code.strip().startswith("[") else None
        if hm:
            kind, crate = section_kind(hm.group("name"))
            if kind == "dep_table":
                # Buffer the whole section (until next header / EOF).
                j = i + 1
                buf = []
                while j < n:
                    nxt = strip_comment(lines[j])
                    if nxt.strip().startswith("[") and HEADER_RE.match(nxt):
                        break
                    buf.append(lines[j])
                    j += 1
                ctx = f"{path}:[{hm.group('name')}]"
                new_buf = xform_table_section(crate, buf, ctx, res)
                if new_buf is not None:
                    out.append(line)
                    out.extend(new_buf)
                i = j
                section = ("other", None)
                continue
            section = (kind, crate)
            out.append(line)
            i += 1
            continue

        kind = section[0]
        if kind in ("deps", "features") and code.strip() and not code.strip().startswith("#"):
            m = ENTRY_RE.match(code)
            if m:
                key = m.group("key").strip('"')
                indent = m.group("indent")
                end, vtext = value_span(lines, i)
                ctx = f"{path}:{i + 1}"
                if kind == "features":
                    if vtext.strip().startswith("["):
                        items = parse_string_array(vtext, ctx)
                        new_items, dropped = scrub_feature_forwards(items)
                        if dropped or new_items != items:
                            out.append(f"{indent}{key} = {fmt_array(new_items)}")
                            res.actions.append(
                                f"{ctx}: [features] {key}: dropped {dropped}")
                        else:
                            out.extend(lines[i:end])
                    else:
                        out.extend(lines[i:end])
                    i = end
                    continue
                # dependency entry
                if key.endswith(".workspace") and vtext.strip() == "true":
                    base = key[: -len(".workspace")]
                    if base == "tokio":
                        res.tokio_specs += 1
                    elif base == "rustls":
                        res.rustls_specs += 1
                    out.extend(lines[i:end])
                    i = end
                    continue
                crate = spec_crate_for_entry(key, vtext, ctx)
                if crate in AWSLC_CRATES:
                    res.aws_touched += 1
                    res.actions.append(f"{ctx}: removed direct dependency {key} ({crate})")
                    i = end
                    continue
                if crate == "tokio":
                    res.tokio_specs += 1
                    new_text, changed = xform_tokio_spec(vtext, ctx)
                    if changed:
                        out.append(f"{indent}{key} = {new_text}")
                        res.actions.append(f"{ctx}: tokio spec constrained to wasm features")
                    else:
                        out.extend(lines[i:end])
                    i = end
                    continue
                if crate == "rustls":
                    res.rustls_specs += 1
                    new_text, changed = xform_rustls_spec(vtext, ctx, res)
                    if changed:
                        out.append(f"{indent}{key} = {new_text}")
                        res.actions.append(f"{ctx}: rustls spec: aws-lc provider removed")
                    else:
                        out.extend(lines[i:end])
                    i = end
                    continue
                out.extend(lines[i:end])
                i = end
                continue
        out.append(line)
        i += 1

    new_text = "\n".join(out)
    violations = find_violations(new_text, path)
    if violations:
        raise PatchError("forbidden remainder after patching:\n  " +
                         "\n  ".join(violations))
    return new_text, res


# ---------------------------------------------------------------------------
# Verification — re-parse a (patched) manifest and list every violation.
# Deliberately independent of the transform path where practical, plus a
# dumb quoted-string sweep so a spec form the parser somehow missed
# still trips the alarm.
# ---------------------------------------------------------------------------

def find_violations(text, path):
    violations = []
    lines = text.split("\n")
    section = ("other", None)
    i = 0
    n = len(lines)

    def check_tokio_feats(feats, ctx):
        for f in feats:
            if f not in TOKIO_ALLOWED:
                violations.append(f"{ctx}: tokio feature {f!r} not wasm-supported")

    def check_rustls(feats, defaults_off, ctx):
        for f in feats or []:
            if f in RUSTLS_STRIP:
                violations.append(f"{ctx}: rustls provider feature {f!r} still present")
        if not defaults_off:
            violations.append(f"{ctx}: rustls spec still relies on default features "
                              "(aws_lc_rs rides along on rustls 0.23)")

    while i < n:
        line = lines[i]
        code = strip_comment(line)
        hm = HEADER_RE.match(code) if code.strip().startswith("[") else None
        if hm:
            kind, crate = section_kind(hm.group("name"))
            if kind == "dep_table":
                j = i + 1
                buf = []
                while j < n:
                    nxt = strip_comment(lines[j])
                    if nxt.strip().startswith("[") and HEADER_RE.match(nxt):
                        break
                    buf.append(lines[j])
                    j += 1
                ctx = f"{path}:[{hm.group('name')}]"
                if crate in AWSLC_CRATES:
                    violations.append(f"{ctx}: aws-lc dependency table still present")
                elif crate in ("tokio", "rustls"):
                    kv = {}
                    k = 0
                    while k < len(buf):
                        cm = ENTRY_RE.match(strip_comment(buf[k]))
                        if cm:
                            end, vtext = value_span(buf, k)
                            kv[cm.group("key").strip('"')] = vtext
                            k = end
                        else:
                            k += 1
                    if crate == "tokio" and "features" in kv:
                        check_tokio_feats(parse_string_array(kv["features"], ctx), ctx)
                    if crate == "rustls":
                        feats = parse_string_array(kv["features"], ctx) if "features" in kv else None
                        df = kv.get("default-features", "").strip() == "false"
                        check_rustls(feats, df, ctx)
                i = j
                section = ("other", None)
                continue
            section = (kind, crate)
            i += 1
            continue
        kind = section[0]
        if kind in ("deps", "features") and code.strip():
            m = ENTRY_RE.match(code)
            if m:
                key = m.group("key").strip('"')
                end, vtext = value_span(lines, i)
                ctx = f"{path}:{i + 1}"
                if kind == "features":
                    if vtext.strip().startswith("["):
                        items = parse_string_array(vtext, ctx)
                        for it in items:
                            if it.startswith("dep:") and it[4:] in AWSLC_CRATES:
                                violations.append(f"{ctx}: [features] still forwards {it}")
                            elif "/" in it:
                                dep, feat = it.split("/", 1)
                                if dep == "tokio" and feat not in TOKIO_ALLOWED:
                                    violations.append(f"{ctx}: [features] forwards tokio/{feat}")
                                elif dep == "rustls" and feat in RUSTLS_STRIP:
                                    violations.append(f"{ctx}: [features] forwards rustls/{feat}")
                                elif dep in AWSLC_CRATES:
                                    violations.append(f"{ctx}: [features] forwards {it}")
                else:
                    if key.endswith(".workspace"):
                        i = end
                        continue
                    try:
                        crate = spec_crate_for_entry(key, vtext, ctx)
                    except PatchError:
                        crate = None
                    if crate in AWSLC_CRATES:
                        violations.append(f"{ctx}: direct aws-lc dependency {key} still present")
                    elif crate == "tokio" and vtext.strip().startswith("{"):
                        pairs = parse_inline_table(vtext, ctx)
                        fr = pairs_get(pairs, "features")
                        if fr:
                            check_tokio_feats(parse_string_array(fr, ctx), ctx)
                    elif crate == "rustls":
                        if vtext.strip().startswith("{"):
                            pairs = parse_inline_table(vtext, ctx)
                            fr = pairs_get(pairs, "features")
                            feats = parse_string_array(fr, ctx) if fr else None
                            df = (pairs_get(pairs, "default-features") or "").strip() == "false"
                            check_rustls(feats, df, ctx)
                        else:
                            check_rustls(None, False, ctx)
                i = end
                continue
        i += 1

    # Dumb sweep: these literals must not survive anywhere (comments
    # stripped) — catches spec forms the structured pass might miss.
    flat = "\n".join(strip_comment(l) for l in lines)
    for lit in ('"rt-multi-thread"', '"aws_lc_rs"', '"aws-lc-rs"', '"aws-lc-sys"',
                "'rt-multi-thread'", "'aws_lc_rs'", "'aws-lc-rs'", "'aws-lc-sys'"):
        if lit in flat:
            violations.append(f"{path}: forbidden literal {lit} still present")
    for mm in re.finditer(r'"tokio/([A-Za-z0-9_-]+)"', flat):
        if mm.group(1) not in TOKIO_ALLOWED:
            violations.append(f"{path}: tokio/{mm.group(1)} forward still present")
    return violations


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

def iter_manifests(root):
    root = Path(root)
    if not root.is_dir():
        raise PatchError(f"scan root is not a directory: {root}")
    found = []
    for p in sorted(root.rglob("Cargo.toml")):
        parts = set(p.parts)
        if "target" in parts or ".git" in parts:
            continue
        found.append(p)
    return found


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 64
    total_tokio = 0
    total_aws = 0
    any_rustls_no_comp = []
    changed_files = 0
    for root in argv[1:]:
        for path in iter_manifests(root):
            text = path.read_text(encoding="utf-8")
            try:
                new_text, res = process_text(text, str(path))
            except PatchError as e:
                print(f"PATCH ERROR in {path}:\n  {e}", file=sys.stderr)
                return 2
            total_tokio += res.tokio_specs
            total_aws += res.aws_touched
            any_rustls_no_comp.extend(res.warnings)
            for a in res.actions:
                print(f"  patched: {a}")
            for w in res.warnings:
                print(f"  WARNING: {w}")
            if new_text != text:
                path.write_text(new_text, encoding="utf-8")
                changed_files += 1
                print(f"  rewrote: {path}")
    print(f"port patch summary: tokio specs seen={total_tokio}, "
          f"aws-lc touches={total_aws}, files changed={changed_files}")
    if total_tokio == 0:
        print("PATCH ERROR: no tokio dependency spec found in any scanned "
              "manifest — the scan pointed at the wrong trees.", file=sys.stderr)
        return 3
    if total_aws == 0:
        print("=" * 72)
        print("WARNING: no rustls/aws-lc spec was found in the scanned trees,")
        print("but Codemagic build #2 proved aws-lc-sys IS in the graph. If it")
        print("enters via a crates.io manifest, file patching cannot remove it")
        print("and the build will fail at aws-lc-sys again — that outcome then")
        print("needs a [patch]/provider strategy, decided by a human.")
        print("=" * 72)
    if any_rustls_no_comp:
        print(f"note: {len(any_rustls_no_comp)} rustls spec(s) had defaults "
              "disabled without a known compensation set (see WARNINGs).")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
