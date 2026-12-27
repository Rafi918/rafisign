"""Replace only the v3 launcher after checking an immutable CI-tested archive.

The caller holds maintenance.lock. GitHub HTTPS and this repository's push
permissions are the trust boundary. A checksum is not a publisher signature.
"""
import hashlib
import io
import json
import os
from pathlib import Path
import re
import tempfile
import zipfile
import zlib

from . import VERSION, http

_RUNS = ("https://api.github.com/repos/Rafi918/rafisign/actions/workflows/"
         "rafiboot-preview.yml/runs?branch=rafiboot-v3&event=push&status=success&per_page=1")
_RAW = "https://raw.githubusercontent.com/Rafi918/rafisign/{}/ashell/"
_BASELINE = ("ca9c21d10739ff7c0e36f8f73d33995394d3077b",
             "5c2db6a9ba6945217d9cd05c7d990b2be71443a3147b18bdd97a90b8970ee4da")
_LIMIT = 8 << 20
_DIGEST = re.compile(r"^[0-9a-f]{64}\.zip$")


def prune_packages(store, active_digest):
    """Drop old `<digest>.zip` packages, keeping the active one and the pinned rollback."""
    keep = {str(active_digest) + ".zip", _BASELINE[1] + ".zip"}
    try:
        names = list(Path(store).iterdir())
    except OSError:
        return
    for path in names:
        if path.is_symlink() or not path.is_file() or not _DIGEST.fullmatch(path.name):
            continue
        if path.name in keep:
            continue
        try:
            path.unlink()
        except OSError:
            pass


_LAUNCHER = """#!/usr/bin/env python3
import hashlib, sys
from pathlib import Path
package = Path(__file__).resolve().parents[1] / '.siboot' / 'v3' / '%s.zip'
if hashlib.sha256(package.read_bytes()).hexdigest() != package.stem:
    sys.exit('RafiBoot 3 integrity check failed')
sys.path.insert(0, str(package))
from siboot.v3 import run
sys.exit(run(sys.argv[1:]))
"""


def _get(url, limit):
    client = http.Client(timeout=25, user_agent="RafiBoot/" + VERSION, fresh=True, same_origin=True)
    response = client.get(url, follow=False, headers={"Cache-Control": "no-cache", "Accept-Encoding": "identity"})
    try:
        if response.status != 200:
            raise ValueError("HTTP %d" % response.status)
        body = bytearray()
        while True:
            piece = response.chunk(65536)
            if not piece:
                return bytes(body)
            if len(body) + len(piece) > limit:
                raise ValueError("oversized download")
            body.extend(piece)
    finally:
        response.close()


def _latest():
    record = json.loads(_get(_RUNS, 1 << 20))["workflow_runs"][0]
    expected = {"head_branch": "rafiboot-v3", "event": "push", "status": "completed",
                "conclusion": "success", "path": ".github/workflows/rafiboot-preview.yml"}
    if (not isinstance(record, dict) or any(record.get(k) != v for k, v in expected.items())
            or record["repository"]["id"] != 1478233271 or record["head_repository"]["id"] != 1478233271):
        raise ValueError("unexpected workflow")
    commit = record["head_sha"]
    if not re.fullmatch("[0-9a-f]{40}", commit):
        raise ValueError("untrusted revision")
    # Read the stamp as data. Never run the downloaded shell script.
    script = _get(_RAW.format(commit) + "install3.sh", 65536)
    digest, = re.findall(rb"^SHA256=([0-9a-f]{64})$", script, re.MULTILINE)
    return commit, digest.decode("ascii")


def _verify(data, digest):
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError("digest")
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        names = archive.namelist()
        if (len(names) != len(set(names)) or sum(i.file_size for i in archive.infolist()) > 32 << 20
                or not {"siboot/__init__.py", "siboot/v3.py", "siboot/maintenance.py"}.issubset(names)
                or archive.testzip()):
            raise ValueError("archive")
        for name in names:
            if name.endswith(".py"):
                compile(archive.read(name), name, "exec", dont_inherit=True)
        version, = re.findall(rb'^VERSION = "([0-9]+\.[0-9]+\.[0-9]+)"$', archive.read("siboot/__init__.py"), re.MULTILINE)
        return version.decode("ascii")


def _write(path, data, mode):
    with path.open("xb") as stream:
        path.chmod(mode)
        stream.write(data)
        stream.flush()
        os.fsync(stream.fileno())


def run(command, say):
    if command not in ("update", "rollback"):
        return 2
    step = "فحص إصدار GitHub"
    try:
        commit, digest = _latest() if command == "update" else _BASELINE
        step = "فحص ملفات المعاينة"
        base = Path.home() / "Documents"
        store = base / ".siboot" / "v3"
        launcher = base / "bin" / "rafiboot3"
        if any(p.is_symlink() for p in (store.parent, store, launcher.parent, launcher)):
            raise ValueError("unexpected link")
        target = store / (digest + ".zip")
        local = b""
        if target.is_file() and not target.is_symlink() and target.stat().st_size <= _LIMIT:
            local = target.read_bytes()
        cached = hashlib.sha256(local).hexdigest() == digest
        step = "تحميل الحزمة"
        data = local if cached else _get(_RAW.format(commit) + "bin/siboot.zip", _LIMIT)
        step = "التحقق من الحزمة"
        version = _verify(data, digest)
        if command == "update" and tuple(map(int, version.split("."))) < tuple(map(int, VERSION.split("."))):
            raise ValueError("refusing downgrade")
        step = "تثبيت المعاينة"
        store.mkdir(mode=0o700, parents=True, exist_ok=True)
        launcher.parent.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=store) as folder:
            staged = Path(folder)
            if not cached:
                _write(staged / "engine.zip", data, 0o600)
                os.replace(staged / "engine.zip", target)
            _write(staged / "rafiboot3", (_LAUNCHER % digest).encode(), 0o755)
            os.replace(staged / "rafiboot3", launcher)
        prune_packages(store, digest)
    except (http.HttpError, OSError, ValueError, KeyError, IndexError, TypeError, SyntaxError,
            zipfile.BadZipFile, zlib.error, RuntimeError, EOFError) as error:
        say("تعذّر %s · %s" % (step, type(error).__name__))
        return 1
    say("✓ RafiBoot %s · %s · rafiboot3" % (version, commit[:10]))
    if command == "rollback":
        say("للعودة إلى النسخة الأحدث استخدم مثبّت المعاينة. النسخة 3.0.10 ما تدعم أمر التحديث.")
    return 0
