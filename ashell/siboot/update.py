"""`siboot update`, and About's Check for updates: the build the install line
carries (its SHA-256 in ashell/install.sh on the branch siboot is published
on), downloaded from where install.sh takes it, checked, and put beside this
one; `current` then names it. The `siboot` command runs the build `current`
names (command.py), and a running siboot starts again into it (main.py).

Each build is a zip of the package (Python imports from it as it is), kept
as ~/Documents/.siboot/app/siboot-<SHA-256>.zip: a new build is a new file,
never one Python has open."""

import hashlib
import os
import re
import zipfile

from . import BRANCH, REPOSITORY, VERSION, catalog, http, state
from .log import line as log


def bases():
    """Where install.sh and the build are published: raw.githubusercontent.com
    first, and jsDelivr where it's blocked, as install.sh tries them
    ($SIBOOT_BASE, as install.sh's, for a test server)."""
    if os.environ.get("SIBOOT_BASE"):
        return os.environ["SIBOOT_BASE"].split()
    return ["https://raw.githubusercontent.com/%s/%s" % (REPOSITORY, BRANCH)] + [
        "https://%s.jsdelivr.net/gh/%s@%s" % (host, REPOSITORY, BRANCH) for host in ("cdn", "fastly", "gcore")]


def app_dir():
    return state.path("app")


def current():
    """The build the `siboot` command runs, or None."""
    name = state.read_text(os.path.join("app", "current")).strip()
    return os.path.join(app_dir(), name) if name.startswith("siboot-") and name.endswith(".zip") else None


def published_sha256(install_sh):
    """The SHA-256 install.sh carries."""
    m = re.search(r"^SHA256=([0-9a-fA-F]{64})\s*$", install_sh, re.M)
    return m.group(1).lower() if m else None


def version_in(zip_path):
    """The version a build says it is, read from its __init__.py."""
    try:
        with zipfile.ZipFile(zip_path) as z:
            text = z.read("siboot/__init__.py").decode("utf-8")
    except (OSError, KeyError, zipfile.BadZipFile, UnicodeDecodeError):
        return None
    m = re.search(r'^VERSION = "([^"]+)"', text, re.M)
    return m.group(1) if m else None


def sha256_of(path):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            piece = f.read(1 << 20)
            if not piece:
                return digest.hexdigest()
            digest.update(piece)


def command_path():
    """The `siboot` command, where install.sh puts it (a-Shell looks for
    commands in ~/Documents/bin)."""
    return os.path.join(os.path.dirname(state.home()), "bin", "rafiboot")


def place(zip_path, sha256):
    """A checked build put in place: kept as app/siboot-<SHA-256>.zip, the
    command written from it, `current` naming it, one verified predecessor retained. Its
    version."""
    if sha256_of(zip_path) != sha256:
        raise RuntimeError("build checksum mismatch")
    previous = current()
    version = version_in(zip_path)
    if not version:
        raise RuntimeError("the download holds no siboot")
    os.makedirs(app_dir(), exist_ok=True)
    name = "siboot-%s.zip" % sha256[:16]
    target = os.path.join(app_dir(), name)
    if os.path.realpath(zip_path) != os.path.realpath(target):
        with open(zip_path, "rb") as src:
            state.write_private(target, src.read())
    with zipfile.ZipFile(target) as z:
        command = z.read("siboot/command.py")
    os.makedirs(os.path.dirname(command_path()), exist_ok=True)
    tmp = command_path() + ".new"
    with open(tmp, "wb") as f:
        f.write(command)
    os.chmod(tmp, 0o755)
    os.replace(tmp, command_path())
    state.write_private(os.path.join(app_dir(), "current"), name)
    if previous and previous != target and os.path.isfile(previous):
        digest = state.read_text("app/current.sha256").strip() or sha256_of(previous)
        if os.path.basename(previous) == "siboot-%s.zip" % digest[:16] and sha256_of(previous) == digest:
            state.write_private(os.path.join(app_dir(), "previous.sha256"), digest)
    state.write_private(os.path.join(app_dir(), "current.sha256"), sha256)
    keep = "siboot-%s.zip" % state.read_text("app/previous.sha256").strip()[:16]
    for other in os.listdir(app_dir()):
        if re.fullmatch(r"siboot-[a-f0-9]{16}\.zip", other) and other not in (name, keep):
            try:
                os.remove(os.path.join(app_dir(), other))
            except OSError:
                pass
    return version


def rollback():
    digest = state.read_text("app/previous.sha256").strip()
    if not re.fullmatch("[a-f0-9]{64}", digest):
        raise RuntimeError("ماكو نسخة سابقة محفوظة")
    path = os.path.join(app_dir(), "siboot-%s.zip" % digest[:16])
    if not os.path.isfile(path) or sha256_of(path) != digest:
        raise RuntimeError("النسخة السابقة ناقصة أو تالفة")
    return place(path, digest)


def run(progress):
    """The published build in place of this one: its version, or None when
    this one is it."""
    here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    if current() is None or os.path.realpath(here) != os.path.realpath(current()):
        raise RuntimeError("siboot runs from %s, not from its install: run the install line instead." % here)
    c = catalog.client(600)
    # RafiBoot 2.5: which install.sh to believe is decided BEFORE any
    # download. A stale CDN copy carries an old build's SHA-256, and
    # the old loop took the first answering copy's word — so a stale
    # copy could call this build "the newest" when it wasn't. Now:
    # raw.githubusercontent.com (bases()[0]) is authoritative when it
    # answers; where it doesn't, two CDN copies must agree on the
    # SHA-256 before either is believed, and copies that disagree are
    # never downloaded from. With $SIBOOT_BASE set (a test or local
    # server) the first base that answers decides, as before.
    listed = bases()
    override = bool(os.environ.get("SIBOOT_BASE"))
    wants = {}
    last = "nothing answered"
    for base in listed:
        progress("Checking %s" % catalog.host_of(base))
        try:
            r = c.get(base + "/ashell/install.sh")
            script = r.text()
            if not r.ok:
                last = "%s answered HTTP %d" % (catalog.host_of(base), r.status)
                continue
        except http.HttpError as e:
            last = str(e)
            continue
        want = published_sha256(script)
        if not want:
            last = "install.sh carries no SHA-256"
            continue
        wants[base] = want
        if override:
            break
    if not wants:
        raise RuntimeError("Couldn't update siboot (%s). Try again in a few minutes." % last)
    if override:
        chosen = wants[next(iter(wants))]
    elif listed[0] in wants:
        chosen = wants[listed[0]]
    else:
        agreed = {w for w in wants.values() if sum(1 for x in wants.values() if x == w) >= 2}
        if len(agreed) != 1:
            raise RuntimeError("Couldn't update siboot (%s). Try again in a few minutes." %
                               "the copies don't agree on the newest build")
        chosen = agreed.pop()
    if sha256_of(current()) == chosen:
        return None
    progress("Downloading siboot")
    part = os.path.join(app_dir(), "download.part")
    for base in [b for b in listed if wants.get(b) == chosen]:
        try:
            size, got = catalog.fetch(base + "/ashell/bin/siboot.zip", part, lambda done, total: None)
        except catalog.CatalogError as e:
            last = str(e)
            continue
        try:
            if got != chosen:
                last = "the download doesn't match install.sh's SHA-256 (a copy that's not updated yet)"
                continue
            candidate = version_in(part)
            installed = version_in(current())
            if not candidate or not installed or not all(
                    re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", v) for v in (candidate, installed)):
                raise RuntimeError("Invalid engine version")
            if tuple(map(int, candidate.split("."))) < tuple(map(int, installed.split("."))):
                raise RuntimeError("نسخة الخادم أقدم، استخدم rollback للرجوع المقصود")
            version = place(part, got)
        finally:
            try:
                os.remove(part)
            except OSError:
                pass
        log("update: %s (%d KB) in place of %s" % (version, size // 1000, VERSION))
        return version
    raise RuntimeError("Couldn't update siboot (%s). Try again in a few minutes." % last)
