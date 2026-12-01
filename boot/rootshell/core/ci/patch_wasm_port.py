#!/usr/bin/env python3
"""patch_wasm_port.py — RafiBoot CI overlay patcher, port rounds 1–5.

Deterministically rewrites Cargo.toml files in the CI overlay trees so
the wasm32-wasip1 build can proceed past the blockers Codemagic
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

Round 2 (after Codemagic build #3, 6b0dd6d9ae3def2365e7435d, failed
closed on vendor/isideload/Cargo.toml with the round-1 sweep reporting
only `forbidden literal "aws_lc_rs" still present`):

  * [features] is now processed as a whole table, as a graph. Round 1
    scrubbed entries one by one, so a provider-named LOCAL feature
    (e.g. `aws_lc_rs = ["rustls/aws_lc_rs"]`) lost its forward but the
    feature itself — and bare references to it, `default =
    ["aws_lc_rs"]` — survived with the quoted literal in code
    position. Now: forwards are scrubbed rename-aware (a dep renamed
    via package = "rustls" resolves before judging `tls/aws_lc_rs`),
    bare items naming removed aws-lc deps are dropped (they would
    dangle), and a feature whose list is emptied BY SCRUBBING is
    dropped from the table unless another surviving feature depends
    on it by bare name (or it is `default`) — then it is kept as an
    explicit empty list, which enables nothing.
  * Verification is STRUCTURE-aware. The patched manifest is re-parsed
    and a violation exists only where a dependency spec or a feature
    path can still ENABLE aws_lc_rs / ring / aws-lc-rs / aws-lc-sys
    (feature taint is computed as a fixpoint over the local feature
    graph, through bare references and dep:/dep-name forwards,
    renames resolved). Leftover literals that are structurally inert
    — inside comments, or a provider-named feature that now enables
    nothing and references to it — are logged as WARNINGS, never
    failures. Any literal in code position with no inert structural
    role still fails, and every failure prints file, line number and
    the full offending line.

Round 3 (after Codemagic build #4, 6b0ddb6bae3def2365e7459c, failed
closed on the ONE remaining enabler, line-precise this time):

    vendor/isideload/Cargo.toml:50:
      rcgen = { version = "0.14.7", default-features = false,
                features = ["aws_lc_rs", "pem"] }

  The verifier already flagged provider features on ANY crate (feature
  unification forwards them into the graph verbatim), but the
  TRANSFORM only stripped them from rustls specs — rcgen, which
  carries the same provider feature names, fell through untouched.
  Round 3 closes that asymmetry: provider features (aws_lc_rs / ring)
  are now stripped from EVERY dependency spec — entry and
  [dependencies.<crate>] table forms, all dep kinds, target tables,
  renamed deps included — with all other features and the rest of
  the spec preserved. default-features is NOT forced off for crates
  other than rustls: there is no evidence their defaults pull a
  provider (rcgen's spec already sets default-features = false), and
  the verifier does not flag bare default reliance outside rustls
  either — transform and verification stay exact mirror images.

Round 4 (stage 8, designed from Codemagic build #6's graph
diagnosis, build 6b0e4687ae3def2365e76e17, commit e9f18ff). The
diagnosis trees name the remaining aws-lc forwarders exactly, and
two of them expose blind spots the first three rounds shared:

  * idevice's local "aws-lc" feature — part of idevice's DEFAULT
    set — forwards to rustls/aws_lc_rs AND tokio-rustls/aws-lc-rs.
    The scrubber (and, symmetrically, the verifier's taint) only
    special-cased the dep names "rustls" / "tokio" / the aws-lc
    crates themselves, so a forward through any OTHER dep name —
    tokio-rustls, hyper-rustls — passed both sides untouched. The
    rule is now NAME-based: a forward or a spec feature named
    aws_lc_rs / aws-lc-rs / ring is a crypto-provider switch wherever
    it appears, on any dep, renamed or not. (With the forwards cut,
    the emptied local feature is dropped or kept-as-[] by the
    existing [features] graph rules, and our generated manifest now
    also requests idevice with default-features = false — belt and
    braces, both in the build script.)
  * reqwest's internal __rustls-aws-lc-rs feature forwards the same
    three provider switches, and hyper-util's client features
    forward tokio/net. Both are crates.io crates: this patcher
    still cannot reach the registry copies — the build script now
    copies the resolved sources into the build tree, runs THIS
    patcher over the copies, and wires them in via
    [patch.crates-io]. The generalized name-based scrubbing above
    is what makes those copies come out clean.
  * tokio-tungstenite's "connect" feature (enabled by isideload's
    default spec for it) forwards tokio/net. A forced spec rule now
    applies to that crate wherever it is requested: default-features
    forced off and "connect" dropped from its feature list (the
    rustls-tls-* features it may also carry are preserved). Source
    call sites that used the connect API are the next round's work;
    this round is graph level only.

Round 5 (stage 10, designed from Codemagic build #8,
6b0e4bcbae3def2365e76fa2, commit b388b4d). The surgery cleared the
core-crate graph completely — provider trees empty, tokio compiled
— but graph A (our generated manifest) still resolved aws-lc,
because the vendored isideload declares its OWN idevice dependency
as a crates.io version spec, so cargo resolved a SECOND idevice
(v0.1.68, registry, defaults ON — its "aws-lc" forwarder live)
alongside our vendored v0.1.63 path copy. A targeted spec
REPLACEMENT rule (REWRITE_SPEC_RULES) now applies inside
isideload's manifest only: its idevice spec — entry or table form,
renamed or not — is rewritten to the vendored sibling path copy
(path = "../idevice", the sibling layout of SideInstaller's
rust-core/vendor tree, identical in both trees the patcher scans)
with default-features = false and exactly the ten design features
our generated manifest requests. version / git keys are dropped: a
path spec carries no version requirement, so no version conflict
with the vendored copy can arise at resolution (API drift between
0.1.68 and 0.1.63, if any, is source work and will surface as named
compile errors, not a resolver fight). Any "<dep>/default" forward
to idevice in isideload's [features] is dropped with it — that
forward is the one cargo mechanism that would silently re-enable
the defaults the rewritten spec turns off. The verifier mirrors
the rule exactly, in isideload's manifest only; every other
manifest's idevice spec (core-crate's path spec above all) is
untouched by both sides.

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

RUSTLS_STRIP = {"aws_lc_rs", "ring"}
# Crypto-PROVIDER feature names, on every crate that exposes them.
# rustls and rcgen spell the AWS-LC switch "aws_lc_rs"; tokio-rustls
# and hyper-rustls spell it "aws-lc-rs"; "ring" is spelled the same
# everywhere. The verifier flags these names in any crate's dep spec
# and in any [features] forward, so the transform strips them from
# any crate's dep spec and any forward — one shared set keeps the
# two sides symmetric by construction. (Round 4: before this, the
# forward scrubber keyed on the DEP name — rustls/tokio only — and
# tokio-rustls/aws-lc-rs slipped through both sides; build #6's
# diagnosis caught it in the resolved graph.)
PROVIDER_FEATURES = {"aws_lc_rs", "aws-lc-rs", "ring"}

# Round 4: per-crate forced spec rules. A spec for one of these
# crates is rewritten to default-features = false with the listed
# features dropped (provider features are dropped too, by the shared
# rule above), wherever the spec appears — entry or table form, any
# dep kind, target tables included. The verifier mirrors the rule
# exactly: defaults left on, or a dropped feature still listed, is
# a violation.
#   tokio-tungstenite — its "connect" feature forwards tokio/net
#   (build #6's tokio feature tree, via isideload's default spec
#   for it). The rustls-tls-* features are NOT dropped: they are
#   the TLS path the crate may need, and they name no provider
#   until a provider feature is separately enabled.
FORCED_SPEC_RULES = {
    "tokio-tungstenite": {"drop_features": {"connect"}},
}
# Round 5 (stage 10): targeted spec REPLACEMENT rules. A spec for
# the named crate, appearing in the manifest of ONE specific package
# ("manifest_package"), is rewritten wholesale to a vendored path
# spec: path + default-features = false + exactly the listed
# features; version / git / branch / tag / rev keys are dropped (a
# path spec has no version requirement to conflict with the
# vendored copy); all other keys (optional, target, ...) are
# preserved in order. The verifier mirrors the rule exactly, in
# that one manifest only.
#   idevice in isideload's manifest — build #8's graph A resolved
#   a second, registry idevice (0.1.68, defaults on, aws-lc
#   forwarder live) through isideload's version spec, next to our
#   vendored 0.1.63. "../idevice" is the sibling path in
#   SideInstaller's rust-core/vendor layout, which is the layout
#   of every tree the patcher scans. The ten features are the
#   CORE.md design set the generated manifest requests (build
#   script heredoc) — keep the two in sync.
#   Stage 12 adds the tenth, "wasm-crypto": idevice's OWN
#   backend-selection feature (wasm-crypto = ["rustls",
#   "dep:rustls-rustcrypto"], verified in the vendored 0.1.63
#   manifest by the TLS prep lane). Without it, idevice's
#   start_session hits its compile_error! on wasm32 — rustls
#   enabled with NO backend selected — and no pure-Rust provider
#   is installed for the device-session TLS. It forwards only to
#   rustls + rustls-rustcrypto (pure Rust, wasip1-proven by the
#   prep lane's provider proof); it names no C provider.
IDEVICE_DESIGN_FEATURES = [
    "remote_pairing", "tunnel_tcp_stack", "rsd", "xpc", "tcp",
    "afc", "installation_proxy", "house_arrest", "amfi",
    "wasm-crypto",
]
REWRITE_SPEC_RULES = {
    "idevice": {
        "manifest_package": "isideload",
        "path": "../idevice",
        "features": IDEVICE_DESIGN_FEATURES,
        "drop_keys": {"version", "git", "branch", "tag", "rev"},
    },
}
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

# Literals the verification accounts for, occurrence by occurrence.
ACCOUNT_LITERALS = ["aws_lc_rs", "aws-lc-rs", "aws-lc-sys", "ring"]
COMMENT_LITERALS = ACCOUNT_LITERALS + ["rt-multi-thread"]


class PatchError(Exception):
    pass


# ---------------------------------------------------------------------------
# Small TOML-ish helpers (dep specs only — deliberately narrow, loud on
# anything outside the shapes dependency specs actually take)
# ---------------------------------------------------------------------------

def strip_comment(line):
    """Remove a trailing # comment, respecting basic/literal strings.
    Returns the code prefix (so line[len(result):] is the comment)."""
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
# Section classification + dependency map
# ---------------------------------------------------------------------------

HEADER_RE = re.compile(r'^\s*\[{1,2}(?P<name>[^\]]+)\]{1,2}\s*(?:#.*)?$')
ENTRY_RE = re.compile(r'^(?P<indent>\s*)(?P<key>"[^"]+"|[A-Za-z0-9_.-]+)\s*=\s*(?P<rest>.*)$')


def section_kind(name):
    """Classify a section header name (dots, possibly quoted parts)."""
    parts = [p.strip().strip('"').strip("'") for p in name.split(".")]
    last = parts[-1]
    if last in DEP_KINDS:
        return ("deps", None)
    if len(parts) >= 2 and parts[-2] in DEP_KINDS:
        # Any [*.dependencies.<name>] table — the effective crate is
        # resolved later through package = "..." (renamed dep tables).
        return ("dep_table", last)
    if name.strip() == "features":
        return ("features", None)
    if parts[0] == "patch":
        return ("deps", None)  # [patch.*] entries are dependency specs
    return ("other", None)


def is_target_gated(name):
    parts = [p.strip().strip('"').strip("'") for p in name.split(".")]
    return parts[0] == "target"


def iter_sections(lines):
    """Yield (header_index, name, body_start, body_end) for each section.
    The preamble before the first header is yielded with name None."""
    headers = []
    for idx, line in enumerate(lines):
        code = strip_comment(line)
        if code.strip().startswith("["):
            hm = HEADER_RE.match(code)
            if hm:
                headers.append((idx, hm.group("name")))
    if not headers:
        yield (None, None, 0, len(lines))
        return
    if headers[0][0] > 0:
        yield (None, None, 0, headers[0][0])
    for k, (idx, name) in enumerate(headers):
        end = headers[k + 1][0] if k + 1 < len(headers) else len(lines)
        yield (idx, name, idx + 1, end)


def collect_dep_map(lines):
    """Map every dependency name in the manifest to the crate it
    resolves to (itself, or its package = "..." rename target).
    Lenient: entries it cannot parse are skipped — the strict passes
    will judge them later."""
    dep_map = {}
    for _hidx, name, start, end in iter_sections(lines):
        if name is None:
            continue
        kind, crate = section_kind(name)
        buf = lines[start:end]
        if kind == "dep_table":
            pkg = crate
            k = 0
            while k < len(buf):
                cm = ENTRY_RE.match(strip_comment(buf[k]))
                if cm:
                    try:
                        _e, vtext = value_span(buf, k)
                    except PatchError:
                        break
                    if cm.group("key").strip('"') == "package":
                        try:
                            pkg = parse_string(vtext)
                        except PatchError:
                            pass
                    k = _e
                else:
                    k += 1
            parts = [p.strip().strip('"').strip("'") for p in name.split(".")]
            dep_map[parts[-1]] = pkg
        elif kind == "deps":
            k = 0
            while k < len(buf):
                cm = ENTRY_RE.match(strip_comment(buf[k]))
                if not cm:
                    k += 1
                    continue
                key = cm.group("key").strip('"')
                try:
                    e, vtext = value_span(buf, k)
                except PatchError:
                    break
                pkg = key
                if vtext.strip().startswith("{"):
                    try:
                        pairs = parse_inline_table(vtext, "dep-map")
                        praw = pairs_get(pairs, "package")
                        if praw is not None:
                            pkg = parse_string(praw)
                    except PatchError:
                        pass
                dep_map[key] = pkg
                k = e
    return dep_map


def resolve_dep(name, dep_map):
    return dep_map.get(name, name)


def manifest_package_name(lines):
    """The manifest's own [package] name, or None. Targeted rules
    (REWRITE_SPEC_RULES) key on it: they apply inside one specific
    crate's manifest and nowhere else. Lenient like collect_dep_map:
    an unparseable name yields None and the strict passes simply
    never see the rule fire."""
    in_pkg = False
    for line in lines:
        code = strip_comment(line)
        if code.strip().startswith("["):
            hm = HEADER_RE.match(code)
            in_pkg = bool(hm) and hm.group("name").strip() == "package"
            continue
        if in_pkg:
            m = ENTRY_RE.match(code)
            if m and m.group("key").strip('"') == "name":
                try:
                    _e, vtext = value_span([line], 0)
                    return parse_string(vtext)
                except PatchError:
                    return None
    return None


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
    stripped = [f for f in feats if f in PROVIDER_FEATURES]
    feats = [f for f in feats if f not in PROVIDER_FEATURES]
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


def scrub_feature_forwards(items, dep_map):
    """Scrub a [features] array's forwarded references (dep/feat items),
    resolving renamed deps through dep_map. Bare items naming a removed
    aws-lc dep are dropped too — the dep is gone, so the reference
    would dangle and break manifest loading itself."""
    out = []
    dropped = []
    for it in items:
        if it.startswith("dep:"):
            if resolve_dep(it[4:], dep_map) in AWSLC_CRATES:
                dropped.append(it)
                continue
            out.append(it)
            continue
        if "/" in it:
            dep, feat = it.split("/", 1)
            rdep = resolve_dep(dep, dep_map)
            # Round 4: a provider feature NAME is a provider switch
            # on ANY dep — rustls/aws_lc_rs, tokio-rustls/aws-lc-rs
            # and hyper-rustls/aws-lc-rs are the same switch spelled
            # per-crate. (Rounds 1–3 keyed this on the dep name and
            # missed every forwarder except rustls itself.)
            if feat in PROVIDER_FEATURES:
                dropped.append(it)
                continue
            # Round 4: forced-rule features are dropped as forwards
            # too (tokio-tungstenite/connect forwards tokio/net).
            if rdep in FORCED_SPEC_RULES and \
                    feat in FORCED_SPEC_RULES[rdep]["drop_features"]:
                dropped.append(it)
                continue
            if rdep == "tokio":
                if feat in TOKIO_MAP:
                    out.append(dep + "/" + TOKIO_MAP[feat])
                elif feat in TOKIO_ALLOWED:
                    out.append(it)
                else:
                    dropped.append(it)
                continue
            if rdep == "rustls":
                if feat in RUSTLS_STRIP:
                    dropped.append(it)
                    continue
                out.append(it)
                continue
            if rdep in AWSLC_CRATES:
                dropped.append(it)
                continue
            out.append(it)
            continue
        # bare item: a local feature name or an optional-dep name
        if it in AWSLC_CRATES or resolve_dep(it, dep_map) in AWSLC_CRATES:
            dropped.append(it)
            continue
        out.append(it)
    return out, dropped


# ---------------------------------------------------------------------------
# Manifest processing
# ---------------------------------------------------------------------------

class FileResult:
    def __init__(self, path):
        self.path = path
        self.actions = []
        self.tokio_specs = 0
        self.rustls_specs = 0
        self.aws_touched = 0
        self.features_scrubbed = 0
        self.features_dropped = 0
        self.forced_specs = 0
        self.rewritten_specs = 0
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


def xform_provider_strip_spec(value_text, ctx, res):
    """Strip crypto-provider features (aws_lc_rs / ring) from ANY
    crate's inline-table dep spec. Returns (new_text, changed).

    Round 3: the verifier flags a provider feature in any crate's
    spec — feature unification forwards it into the graph verbatim —
    so the transform strips it from any crate's spec, rcgen being the
    proven case (build #4). All other features are preserved, in
    order, and the rest of the spec is untouched. String-form specs
    carry no features: nothing to strip. default-features is left
    alone — outside rustls there is no evidence a crate's defaults
    pull a provider, and the verifier does not flag bare default
    reliance outside rustls either (exact symmetry)."""
    v = value_text.strip()
    if not v.startswith("{"):
        return value_text, False
    pairs = parse_inline_table(v, ctx)
    feats_raw = pairs_get(pairs, "features")
    if feats_raw is None:
        return value_text, False
    old = parse_string_array(feats_raw, ctx)
    new = [f for f in old if f not in PROVIDER_FEATURES]
    if new == old:
        return value_text, False
    pairs_set(pairs, "features", fmt_array(new))
    res.aws_touched += 1
    return fmt_inline_table(pairs), True


def xform_forced_spec(value_text, ctx, res, crate):
    """Apply FORCED_SPEC_RULES[crate] to an inline dep spec:
    default-features forced off, the rule's features dropped,
    provider features stripped. Returns (new_text, changed).

    A bare string spec carries defaults ON, so it is rewritten to
    table form (version preserved) — the only way to turn its
    defaults off. All other features and keys are preserved, in
    order."""
    drop = FORCED_SPEC_RULES[crate]["drop_features"] | PROVIDER_FEATURES
    v = value_text.strip()
    if v.startswith('"') or v.startswith("'"):
        version = parse_string(v)
        pairs = [["version", f'"{version}"'],
                 ["default-features", "false"]]
        res.forced_specs += 1
        return fmt_inline_table(pairs), True
    pairs = parse_inline_table(v, ctx)
    changed = False
    df_raw = pairs_get(pairs, "default-features")
    if df_raw is None:
        pairs_insert_after(pairs, "version", "default-features", "false")
        changed = True
    elif df_raw.strip() != "false":
        pairs_set(pairs, "default-features", "false")
        changed = True
    feats_raw = pairs_get(pairs, "features")
    if feats_raw is not None:
        old = parse_string_array(feats_raw, ctx)
        new = [f for f in old if f not in drop]
        if new != old:
            pairs_set(pairs, "features", fmt_array(new))
            changed = True
    if changed:
        res.forced_specs += 1
    return (fmt_inline_table(pairs) if changed else value_text), changed


def xform_rewrite_spec(value_text, ctx, res, crate):
    """Apply REWRITE_SPEC_RULES[crate] to an inline dep spec:
    replace it with the rule's vendored path spec (path,
    default-features = false, exactly the rule's features). The
    rule's drop_keys (version / git / ...) are removed — a path
    spec carries no version requirement — and every other key is
    preserved verbatim, in order, after the canonical three.
    Returns (new_text, changed); a spec already in canonical form
    renders byte-identical and reports no change."""
    rule = REWRITE_SPEC_RULES[crate]
    v = value_text.strip()
    old_pairs = []
    if v.startswith("{"):
        old_pairs = parse_inline_table(v, ctx)
    # A bare string spec is a pure version requirement: nothing in
    # it survives the replacement (its version is a drop_key).
    kept = [[k, val] for k, val in old_pairs
            if k not in rule["drop_keys"]
            and k not in ("path", "default-features", "features")]
    new_pairs = [["path", f'"{rule["path"]}"'],
                 ["default-features", "false"],
                 ["features", fmt_array(rule["features"])]] + kept
    new_text = fmt_inline_table(new_pairs)
    if new_text == v:
        return value_text, False
    res.rewritten_specs += 1
    return new_text, True


def xform_table_section(crate, kv_lines, ctx, res, mpkg=None):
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

    # Renamed dep table: [dependencies.tls] with package = "rustls"
    # is a rustls spec. Resolve the effective crate before dispatch.
    pkg_raw = get("package")
    if pkg_raw is not None:
        crate = parse_string(pkg_raw)
    if crate not in TARGET_CRATES:
        if crate in REWRITE_SPEC_RULES and \
                mpkg == REWRITE_SPEC_RULES[crate]["manifest_package"]:
            # Rewrite spec rule, table form (round 5): replace the
            # spec with the vendored path copy — drop version / git
            # keys, set path + default-features = false + exactly
            # the rule's features; every other key is preserved.
            # (The verifier mirrors this exactly.)
            rule = REWRITE_SPEC_RULES[crate]
            _before = len(entries)
            entries[:] = [e for e in entries
                          if e[0] not in rule["drop_keys"]]
            if len(entries) != _before:
                state["changed"] = True
            praw = get("path")
            if praw is None or parse_string(praw) != rule["path"]:
                set_entry("path", f'"{rule["path"]}"')
            if (get("default-features") or "").strip() != "false":
                set_entry("default-features", "false")
            fraw = get("features")
            if fraw is None or \
                    parse_string_array(fraw, ctx) != rule["features"]:
                set_entry("features", fmt_array(rule["features"]))
            if state["changed"]:
                res.rewritten_specs += 1
                res.actions.append(
                    f"{ctx}: [{crate}] table spec rewritten to the "
                    f"vendored path copy ({rule['path']}, "
                    "default-features off, design features) "
                    "(rewrite spec rule)")
                return [ln for e in entries for ln in e[2]]
            return kv_lines
        if crate in FORCED_SPEC_RULES:
            # Forced spec rule, table form: default-features off,
            # rule features + provider features dropped. (The
            # verifier mirrors this exactly.)
            drop = FORCED_SPEC_RULES[crate]["drop_features"] | \
                PROVIDER_FEATURES
            df_raw = get("default-features")
            if df_raw is None:
                insert_after("version", "default-features", "false")
                res.actions.append(
                    f"{ctx}: [{crate}] table default-features -> false "
                    "(forced spec rule)")
            elif df_raw.strip() != "false":
                set_entry("default-features", "false")
                res.actions.append(
                    f"{ctx}: [{crate}] table default-features -> false "
                    "(forced spec rule)")
            feats_raw = get("features")
            if feats_raw is not None:
                old = parse_string_array(feats_raw, ctx)
                new = [f for f in old if f not in drop]
                if new != old:
                    set_entry("features", fmt_array(new))
                    res.actions.append(
                        f"{ctx}: [{crate}] table features {old} -> {new} "
                        "(forced spec rule)")
            if state["changed"]:
                res.forced_specs += 1
                return [ln for e in entries for ln in e[2]]
            return kv_lines
        # Any other crate's table form: strip crypto-provider
        # features from its features entry — the same trap as the
        # inline form (the verifier flags them on ANY crate; rcgen's
        # table form enables exactly what its inline form does).
        # Nothing else in the section is touched, and default-features
        # is left alone (no evidence, no verifier flag — symmetry).
        feats_raw = get("features")
        if feats_raw is not None:
            old = parse_string_array(feats_raw, ctx)
            new = [f for f in old if f not in PROVIDER_FEATURES]
            if new != old:
                set_entry("features", fmt_array(new))
                res.aws_touched += 1
                res.actions.append(
                    f"{ctx}: [{crate}] table provider features "
                    f"{[f for f in old if f in PROVIDER_FEATURES]} stripped")
        if not state["changed"]:
            return kv_lines
        return [ln for e in entries for ln in e[2]]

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


def xform_features_section(buf, path, line_base, dep_map, res, mpkg=None):
    """Rewrite a whole [features] section as a graph.

    buf: the section's lines (after the header). line_base: 0-based
    index of buf[0] in the whole file, for diagnostics.
    Returns the new list of lines.

    Steps: scrub every entry's forwards (rename-aware); then drop any
    feature whose list was emptied BY SCRUBBING and that no surviving
    feature references by bare name — `default` is always kept (every
    consumer depends on it implicitly). A kept-but-emptied feature is
    written as an explicit empty list: it enables nothing, and the
    verifier treats references to it as inert."""
    ctx = f"{path}:[features]"
    chunks = []  # ["raw", lines] | ["entry", key, items, raw_lines, buf_idx]
    i = 0
    while i < len(buf):
        code = strip_comment(buf[i]).rstrip()
        if not code.strip():
            chunks.append(["raw", [buf[i]]])
            i += 1
            continue
        m = ENTRY_RE.match(code)
        if not m:
            raise PatchError(f"{ctx}: unparseable line: {buf[i]!r}")
        key = m.group("key").strip('"')
        end, vtext = value_span(buf, i)
        if vtext.strip().startswith("["):
            items = parse_string_array(vtext, ctx)
            chunks.append(["entry", key, items, buf[i:end], i])
        else:
            # Non-array feature value — not valid cargo, but not ours
            # to invent a rewrite for; pass through and let the
            # verifier judge what it can see.
            chunks.append(["raw", buf[i:end]])
        i = end

    # Scrub each entry.
    became_empty = {}
    for ch in chunks:
        if ch[0] != "entry":
            continue
        key, items = ch[1], ch[2]
        new_items, dropped = scrub_feature_forwards(items, dep_map)
        # Round 5: in the one manifest a rewrite rule targets, a
        # "<dep>/default" forward to the rewritten crate would
        # silently re-enable the defaults its new path spec turns
        # off — drop it like any other defeated switch.
        if mpkg is not None:
            kept = []
            for it in new_items:
                if "/" in it and not it.startswith("dep:"):
                    _dep, _feat = it.split("/", 1)
                    _rdep = resolve_dep(_dep, dep_map)
                    if _feat == "default" and \
                            _rdep in REWRITE_SPEC_RULES and \
                            mpkg == REWRITE_SPEC_RULES[_rdep][
                                "manifest_package"]:
                        dropped.append(it)
                        continue
                kept.append(it)
            new_items = kept
        if dropped:
            res.features_scrubbed += 1
            res.actions.append(
                f"{path}:{line_base + ch[4] + 1}: [features] {key}: "
                f"dropped {dropped}")
            if "aws_lc_rs" in str(dropped) or "aws-lc" in str(dropped) or \
               "ring" in dropped:
                res.aws_touched += 1
        became_empty[key] = (len(new_items) == 0 and len(dropped) > 0)
        ch[2] = new_items

    # Graph phase: drop scrub-emptied features nothing alive references.
    def bare_refs(items):
        return [it for it in items
                if "/" not in it and not it.startswith("dep:")]

    alive = {ch[1] for ch in chunks if ch[0] == "entry"}
    while True:
        referenced = set()
        for ch in chunks:
            if ch[0] == "entry" and ch[1] in alive:
                referenced.update(bare_refs(ch[2]))
        doomed = {k for k in alive
                  if k != "default" and became_empty.get(k)
                  and k not in referenced}
        if not doomed:
            break
        alive -= doomed

    out = []
    for ch in chunks:
        if ch[0] == "raw":
            out.extend(ch[1])
            continue
        key, items, raw_lines = ch[1], ch[2], ch[3]
        if key not in alive:
            res.features_dropped += 1
            res.actions.append(
                f"{path}:{line_base + ch[4] + 1}: [features] {key}: "
                "dropped feature (emptied by scrubbing, unreferenced)")
            continue
        # An entry is rewritten iff scrubbing changed its items.
        # (A kept became-empty feature is rewritten to `key = []`,
        # which is exactly its scrubbed form.)
        if _items_differ(raw_lines, items, ctx):
            out.append(f"{key} = {fmt_array(items)}")
        else:
            out.extend(raw_lines)
        if became_empty.get(key) and key in alive:
            res.actions.append(
                f"{path}:{line_base + ch[4] + 1}: [features] {key}: "
                "emptied by scrubbing; kept as [] (referenced by name)")
    return out


def _items_differ(raw_lines, items, ctx):
    """True iff the raw entry's array items differ from `items`."""
    code = "\n".join(strip_comment(l) for l in raw_lines)
    eq = code.index("=")
    raw_items = parse_string_array(code[eq + 1:].strip(), ctx)
    return raw_items != items


def process_text(text, path):
    lines = text.split("\n")
    res = FileResult(path)
    dep_map = collect_dep_map(lines)
    mpkg = manifest_package_name(lines)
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
            if kind in ("dep_table", "features"):
                # Buffer the whole section (until next header / EOF).
                j = i + 1
                buf = []
                while j < n:
                    nxt = strip_comment(lines[j])
                    if nxt.strip().startswith("[") and HEADER_RE.match(nxt):
                        break
                    buf.append(lines[j])
                    j += 1
                if kind == "dep_table":
                    ctx = f"{path}:[{hm.group('name')}]"
                    new_buf = xform_table_section(crate, buf, ctx, res, mpkg)
                    if new_buf is not None:
                        out.append(line)
                        out.extend(new_buf)
                else:
                    new_buf = xform_features_section(buf, path, i + 1,
                                                      dep_map, res, mpkg)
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
        if kind == "deps" and code.strip() and not code.strip().startswith("#"):
            m = ENTRY_RE.match(code)
            if m:
                key = m.group("key").strip('"')
                indent = m.group("indent")
                end, vtext = value_span(lines, i)
                ctx = f"{path}:{i + 1}"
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
                # Round 4: forced spec rules (tokio-tungstenite) —
                # resolved through the dep map, so renamed specs land
                # here too. The transform also strips provider
                # features, so a forced crate needs nothing else.
                resolved = resolve_dep(key, dep_map)
                if resolved in FORCED_SPEC_RULES:
                    new_text, changed = xform_forced_spec(
                        vtext, ctx, res, resolved)
                    if changed:
                        out.append(f"{indent}{key} = {new_text}")
                        res.actions.append(
                            f"{ctx}: dep {key} ({resolved}): forced spec "
                            "rule applied (default-features off, "
                            "rule features dropped)")
                    else:
                        out.extend(lines[i:end])
                    i = end
                    continue
                # Round 5: rewrite spec rules — in the ONE manifest
                # the rule targets, the crate's spec is replaced by
                # the vendored path spec (idevice in isideload's
                # manifest: build #8's graph-A second idevice). The
                # rewrite also strips provider features by
                # construction, so a rewritten crate needs nothing
                # else.
                if resolved in REWRITE_SPEC_RULES and \
                        mpkg == REWRITE_SPEC_RULES[resolved][
                            "manifest_package"]:
                    new_text, changed = xform_rewrite_spec(
                        vtext, ctx, res, resolved)
                    if changed:
                        out.append(f"{indent}{key} = {new_text}")
                        res.actions.append(
                            f"{ctx}: dep {key} ({resolved}): spec "
                            "rewritten to the vendored path copy "
                            "(rewrite spec rule)")
                    else:
                        out.extend(lines[i:end])
                    i = end
                    continue
                # Any other crate (round 3): strip crypto-provider
                # features from its spec — the verifier flags them on
                # ANY crate, so the transform strips them on any crate
                # (rcgen, build #4). Renamed deps land here too:
                # spec_crate_for_entry only claims TARGET_CRATES.
                new_text, changed = xform_provider_strip_spec(vtext, ctx, res)
                if changed:
                    out.append(f"{indent}{key} = {new_text}")
                    res.actions.append(
                        f"{ctx}: dep {key}: crypto-provider features stripped")
                else:
                    out.extend(lines[i:end])
                i = end
                continue
        out.append(line)
        i += 1

    new_text = "\n".join(out)
    violations, sweep_warnings = verify_text(new_text, path)
    res.warnings.extend(sweep_warnings)
    if violations:
        raise PatchError("forbidden remainder after patching:\n" +
                         "\n".join(violations))
    return new_text, res


# ---------------------------------------------------------------------------
# Verification — STRUCTURE-aware. The patched manifest is re-parsed and
# a violation exists only where a dependency spec or a feature path can
# still ENABLE a forbidden provider/feature:
#   * a direct aws-lc-rs / aws-lc-sys dependency (any table, renamed
#     or not), or a direct ring dependency outside target-gated tables;
#   * a rustls spec carrying a provider feature or still relying on
#     default features (rustls 0.23 defaults smuggle aws_lc_rs in);
#   * a provider feature named in ANY other crate's dep spec (feature
#     unification forwards it into the graph verbatim);
#   * a provider feature NAME forwarded through ANY dep in [features]
#     (round 4: tokio-rustls/aws-lc-rs taints like rustls/aws_lc_rs);
#   * a forced-rule spec (FORCED_SPEC_RULES) with defaults left on or
#     a dropped feature still listed, in a spec or a forward;
#   * a rewrite-rule spec (REWRITE_SPEC_RULES) in its one target
#     manifest that is not exactly the vendored path spec (wrong or
#     missing path, defaults on, feature set different from the
#     design set, a dropped version/git key still present), or a
#     "<dep>/default" forward to the rewritten crate in that
#     manifest's [features];
#   * a tokio spec or forward naming a non-wasm feature;
#   * a [features] item that is tainted — computed as a fixpoint over
#     the local feature graph (dep:/dep-name forwards with renames
#     resolved, bare references followed transitively).
# Leftover literals that are structurally inert — in comments, or a
# provider-named local feature that now enables nothing (and bare
# references to it) — become WARNINGS, never failures. A forbidden
# literal in code position with no inert structural role still fails.
# Every violation carries the line number and the full offending line.
# ---------------------------------------------------------------------------

def verify_text(text, path):
    lines = text.split("\n")
    dep_map = collect_dep_map(lines)
    mpkg = manifest_package_name(lines)
    raw_violations = []  # (line_idx, message)
    warnings = []

    def viol(line_idx, msg):
        raw_violations.append((line_idx, msg))

    dep_specs = []   # (key, crate_or_None, vtext, line_idx, gated)
    dep_tables = []  # (sect_name, crate_key, kv{key:(vtext,line_idx)}, hdr_idx, gated)
    features = {}    # name -> (items, line_idx)

    for hidx, name, start, end in iter_sections(lines):
        if name is None:
            continue
        kind, crate = section_kind(name)
        gated = is_target_gated(name)
        buf = lines[start:end]
        ctx = f"{path}:[{name}]"
        if kind == "dep_table":
            kv = {}
            k = 0
            while k < len(buf):
                cm = ENTRY_RE.match(strip_comment(buf[k]))
                if cm:
                    e, vtext = value_span(buf, k)
                    kv[cm.group("key").strip('"')] = (vtext, start + k)
                    k = e
                else:
                    k += 1
            dep_tables.append((name, crate, kv, hidx, gated))
        elif kind == "deps":
            k = 0
            while k < len(buf):
                cm = ENTRY_RE.match(strip_comment(buf[k]))
                if not cm:
                    k += 1
                    continue
                key = cm.group("key").strip('"')
                e, vtext = value_span(buf, k)
                if not key.endswith(".workspace"):
                    try:
                        c = spec_crate_for_entry(key, vtext, ctx)
                    except PatchError:
                        c = None
                    dep_specs.append((key, c, vtext, start + k, gated))
                k = e
        elif kind == "features":
            k = 0
            while k < len(buf):
                cm = ENTRY_RE.match(strip_comment(buf[k]))
                if not cm:
                    k += 1
                    continue
                key = cm.group("key").strip('"')
                e, vtext = value_span(buf, k)
                if vtext.strip().startswith("["):
                    features[key] = (parse_string_array(vtext, ctx), start + k)
                k = e

    def check_features_list(feats, line_idx, owner):
        for f in feats or []:
            if f in PROVIDER_FEATURES:
                viol(line_idx,
                     f"{owner}: feature {f!r} can enable a forbidden "
                    "crypto provider in the graph")

    def check_rustls(feats, defaults_off, line_idx, owner):
        for f in feats or []:
            if f in PROVIDER_FEATURES:
                viol(line_idx, f"{owner}: rustls provider feature {f!r} still present")
        if not defaults_off:
            viol(line_idx,
                 f"{owner}: rustls spec still relies on default features "
                 "(aws_lc_rs rides along on rustls 0.23)")

    def check_tokio(feats, line_idx, owner):
        for f in feats or []:
            if f not in TOKIO_ALLOWED:
                viol(line_idx, f"{owner}: tokio feature {f!r} not wasm-supported")

    def check_rewrite(resolved, pairs, line_idx, owner):
        """Mirror of REWRITE_SPEC_RULES for one parsed spec: pairs
        is the spec's [key, raw_value] list (entry inline tables and
        [dependencies.<crate>] sections normalized to the same
        shape), or None when the spec is not a table at all."""
        rule = REWRITE_SPEC_RULES[resolved]
        if pairs is None:
            viol(line_idx,
                 f"{owner} ({resolved}): rewrite spec rule requires "
                 f"the vendored path spec (path = {rule['path']!r}, "
                 "default-features = false, the design features) — "
                 "a non-table spec cannot carry it")
            return
        praw = pairs_get(pairs, "path")
        pval = None
        if praw is not None:
            try:
                pval = parse_string(praw)
            except PatchError:
                pval = None
        if pval != rule["path"]:
            viol(line_idx,
                 f"{owner} ({resolved}): rewrite spec rule requires "
                 f"path = {rule['path']!r} (the vendored copy), "
                 f"found {praw!r}")
        draw = pairs_get(pairs, "default-features")
        if draw is None or draw.strip() != "false":
            viol(line_idx,
                 f"{owner} ({resolved}): rewrite spec rule requires "
                 "default-features = false")
        fraw = pairs_get(pairs, "features")
        feats = None
        if fraw is not None:
            try:
                feats = parse_string_array(fraw, owner)
            except PatchError:
                feats = None
        if feats is None or set(feats) != set(rule["features"]):
            viol(line_idx,
                 f"{owner} ({resolved}): rewrite spec rule requires "
                 f"exactly the design features {rule['features']}, "
                 f"found {fraw!r}")
        for dk in sorted(rule["drop_keys"]):
            if pairs_get(pairs, dk) is not None:
                viol(line_idx,
                     f"{owner} ({resolved}): rewrite spec rule drops "
                     f"the {dk!r} key — a path spec carries no "
                     "version requirement")

    # --- dependency entries -------------------------------------------------
    for key, crate, vtext, line_idx, gated in dep_specs:
        ctx = f"{path}:{line_idx + 1}"
        resolved = crate if crate else resolve_dep(key, dep_map)
        if resolved in AWSLC_CRATES:
            viol(line_idx, f"direct aws-lc dependency {key} ({resolved}) still present")
            continue
        if resolved == "ring":
            if gated:
                warnings.append(
                    f"{ctx}: direct ring dependency in a target-gated "
                    "table — cannot enable this build (warning only)\n"
                    f"    | {lines[line_idx]}")
            else:
                viol(line_idx, "direct ring dependency still present")
            continue
        feats = None
        defaults_off = False
        spec_pairs = None
        if vtext.strip().startswith("{"):
            spec_pairs = parse_inline_table(vtext, ctx)
            fr = pairs_get(spec_pairs, "features")
            feats = parse_string_array(fr, ctx) if fr else None
            defaults_off = (pairs_get(spec_pairs, "default-features") or "").strip() == "false"
        if resolved == "rustls":
            if vtext.strip().startswith("{"):
                check_rustls(feats, defaults_off, line_idx, f"dep {key}")
            else:
                check_rustls(None, False, line_idx, f"dep {key}")
        elif resolved == "tokio":
            check_tokio(feats, line_idx, f"dep {key}")
        else:
            check_features_list(feats, line_idx, f"dep {key}")
        if resolved in FORCED_SPEC_RULES:
            if not defaults_off:
                viol(line_idx,
                     f"dep {key} ({resolved}): forced spec rule requires "
                     "default-features = false (its defaults drag "
                     "forbidden features into the graph)")
            for f in feats or []:
                if f in FORCED_SPEC_RULES[resolved]["drop_features"]:
                    viol(line_idx,
                         f"dep {key} ({resolved}): feature {f!r} is "
                         "dropped by the forced spec rule but still "
                         "present")
        if resolved in REWRITE_SPEC_RULES and \
                mpkg == REWRITE_SPEC_RULES[resolved]["manifest_package"]:
            check_rewrite(resolved, spec_pairs, line_idx, f"dep {key}")

    # --- dependency table sections ------------------------------------------
    for sect_name, crate_key, kv, hidx, gated in dep_tables:
        ctx = f"{path}:[{sect_name}]"
        pkg = crate_key
        if "package" in kv:
            try:
                pkg = parse_string(kv["package"][0])
            except PatchError:
                pass
        feats = None
        feats_line = hidx
        if "features" in kv:
            feats = parse_string_array(kv["features"][0], ctx)
            feats_line = kv["features"][1]
        defaults_off = ("default-features" in kv and
                        kv["default-features"][0].strip() == "false")
        if pkg in AWSLC_CRATES:
            viol(hidx, f"aws-lc dependency table [{sect_name}] still present")
        elif pkg == "ring":
            if gated:
                warnings.append(
                    f"{ctx}: direct ring dependency table in a target-gated "
                    "section — cannot enable this build (warning only)\n"
                    f"    | {lines[hidx]}")
            else:
                viol(hidx, "direct ring dependency table still present")
        elif pkg == "rustls":
            check_rustls(feats, defaults_off, feats_line, f"[{sect_name}]")
        elif pkg == "tokio":
            check_tokio(feats, feats_line, f"[{sect_name}]")
        else:
            check_features_list(feats, feats_line, f"[{sect_name}]")
        if pkg in FORCED_SPEC_RULES:
            if not defaults_off:
                viol(hidx,
                     f"[{sect_name}] ({pkg}): forced spec rule requires "
                     "default-features = false (its defaults drag "
                     "forbidden features into the graph)")
            for f in feats or []:
                if f in FORCED_SPEC_RULES[pkg]["drop_features"]:
                    viol(feats_line,
                         f"[{sect_name}] ({pkg}): feature {f!r} is "
                         "dropped by the forced spec rule but still "
                         "present")
        if pkg in REWRITE_SPEC_RULES and \
                mpkg == REWRITE_SPEC_RULES[pkg]["manifest_package"]:
            kv_pairs = [[k, v[0]] for k, v in kv.items()]
            check_rewrite(pkg, kv_pairs, hidx, f"[{sect_name}]")

    # --- [features] taint fixpoint -------------------------------------------
    def item_taint(it, taint):
        if it.startswith("dep:"):
            return resolve_dep(it[4:], dep_map) in AWSLC_CRATES
        if "/" in it:
            dep, feat = it.split("/", 1)
            rdep = resolve_dep(dep, dep_map)
            if rdep in AWSLC_CRATES:
                return True
            # Round 4: provider feature NAMES taint on any dep
            # (tokio-rustls/aws-lc-rs taints exactly like
            # rustls/aws_lc_rs), and forced-rule features taint
            # (tokio-tungstenite/connect forwards tokio/net).
            if feat in PROVIDER_FEATURES:
                return True
            if rdep in FORCED_SPEC_RULES and \
                    feat in FORCED_SPEC_RULES[rdep]["drop_features"]:
                return True
            if rdep == "tokio" and feat not in TOKIO_ALLOWED:
                return True
            return False
        if it in taint:
            return taint[it]
        if resolve_dep(it, dep_map) in AWSLC_CRATES:
            return True
        if it in RUSTLS_STRIP or it in AWSLC_CRATES:
            return True  # unresolved forbidden name — fail closed
        return False

    taint = {name: False for name in features}
    while True:
        changed = False
        for name, (items, _li) in features.items():
            t = any(item_taint(it, taint) for it in items)
            if t != taint[name]:
                taint[name] = t
                changed = True
        if not changed:
            break
    for name, (items, line_idx) in features.items():
        for it in items:
            if item_taint(it, taint):
                viol(line_idx,
                     f"[features] {name} forwards {it!r}: enables a "
                     "forbidden provider/feature")
            # Round 5 mirror: a "<dep>/default" forward to the
            # rewritten crate, in the one manifest the rewrite rule
            # targets, re-enables the defaults the rule turns off.
            if mpkg is not None and "/" in it and \
                    not it.startswith("dep:"):
                _dep, _feat = it.split("/", 1)
                _rdep = resolve_dep(_dep, dep_map)
                if _feat == "default" and _rdep in REWRITE_SPEC_RULES and \
                        mpkg == REWRITE_SPEC_RULES[_rdep][
                            "manifest_package"]:
                    viol(line_idx,
                         f"[features] {name} forwards {it!r}: "
                         "re-enables the defaults the rewrite spec "
                         "rule turns off")

    # --- literal accounting ---------------------------------------------------
    violated_lines = {li for li, _m in raw_violations}
    benign = {}
    for name, (items, line_idx) in features.items():
        if name in ACCOUNT_LITERALS:
            benign[(line_idx, name)] = benign.get((line_idx, name), 0) + 1
        for it in items:
            if it in ACCOUNT_LITERALS and it in features and not taint[it]:
                benign[(line_idx, it)] = benign.get((line_idx, it), 0) + 1
    for idx, line in enumerate(lines):
        code = strip_comment(line)
        for lit in ACCOUNT_LITERALS:
            count = len(re.findall(r'(["\'])' + re.escape(lit) + r"\1", code))
            excess = count - benign.get((idx, lit), 0)
            if excess > 0 and idx not in violated_lines:
                viol(idx,
                     f'forbidden literal "{lit}" in code position with '
                     "no inert structural role")
        comment = line[len(code):]
        if comment:
            for lit in COMMENT_LITERALS:
                if re.search(r"(?<![A-Za-z0-9_-])" + re.escape(lit) +
                             r"(?![A-Za-z0-9_-])", comment):
                    warnings.append(
                        f"{path}:{idx + 1}: literal {lit!r} remains in a "
                        "comment (inert — warning only)\n"
                        f"    | {line}")

    violations = [f"{path}:{li + 1}: {msg}\n    | {lines[li]}"
                  for li, msg in raw_violations]
    return violations, warnings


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
    total_forced = 0
    total_rewritten = 0
    any_rustls_no_comp = []
    changed_files = 0
    for root in argv[1:]:
        for path in iter_manifests(root):
            text = path.read_text(encoding="utf-8")
            try:
                new_text, res = process_text(text, str(path))
            except PatchError as e:
                print(f"PATCH ERROR in {path}:\n{e}", file=sys.stderr)
                return 2
            total_tokio += res.tokio_specs
            total_aws += res.aws_touched
            total_forced += res.forced_specs
            total_rewritten += res.rewritten_specs
            any_rustls_no_comp.extend(
                w for w in res.warnings if "no compensation" in w or
                "compensation set" in w)
            for a in res.actions:
                print(f"  patched: {a}")
            for w in res.warnings:
                print(f"  WARNING: {w}")
            if new_text != text:
                path.write_text(new_text, encoding="utf-8")
                changed_files += 1
                print(f"  rewrote: {path}")
            print(f"  summary: {path}: tokio specs={res.tokio_specs}, "
                  f"rustls specs={res.rustls_specs}, "
                  f"aws-lc touches={res.aws_touched}, "
                  f"features scrubbed={res.features_scrubbed}, "
                  f"features dropped={res.features_dropped}, "
                  f"forced specs={res.forced_specs}, "
                  f"rewritten specs={res.rewritten_specs}, "
                  f"warnings={len(res.warnings)}, "
                  f"changed={'yes' if new_text != text else 'no'}")
    print(f"port patch summary: tokio specs seen={total_tokio}, "
          f"aws-lc touches={total_aws}, forced specs={total_forced}, "
          f"rewritten specs={total_rewritten}, "
          f"files changed={changed_files}")
    if total_tokio == 0:
        print("PATCH ERROR: no tokio dependency spec found in any scanned "
              "manifest — the scan pointed at the wrong trees.", file=sys.stderr)
        return 3
    if total_aws == 0:
        print("=" * 72)
        print("NOTE: no rustls/aws-lc spec was found in the scanned trees.")
        print("When this patcher runs over a whole build tree that is")
        print("expected — the vendored graphs name rustls specs, so zero")
        print("touches there means the scan pointed at the wrong trees.")
        print("When it runs over a single crates.io copy (the stage-8")
        print("surgery), zero touches can be legitimate: hyper-util, for")
        print("example, carries no rustls spec — its poison was tokio/net")
        print("forwards, counted under features scrubbed, not here.")
        print("=" * 72)
    if any_rustls_no_comp:
        print(f"note: {len(any_rustls_no_comp)} rustls spec(s) had defaults "
              "disabled without a known compensation set (see WARNINGs).")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
