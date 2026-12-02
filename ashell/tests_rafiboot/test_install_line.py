"""RafiBoot's install line end to end, as a-Shell runs it — the
rafiboot counterpart of the engine's tests/test_install.py (which is
bound to siboot's own build module and texts, and stays vendored for
the engine): install.sh piped into dash against a local server, a
bad copy passed over for the next host, the pin checked in Python,
the `rafiboot` command it leaves, `rafiboot update` onto a newer
build, and rafiboot itself started from the command (its checklist,
its page, a clean quit through the page).

    /tmp/rb-venv/bin/python -I tests_rafiboot/test_install_line.py
"""

import hashlib
import http.server
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.request
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import helpers  # noqa: E402

from rafiboot import VERSION as BUILD_VERSION  # noqa: E402

ASHELL = helpers.ROOT


def stamped_install_sh(sha):
    with open(os.path.join(ASHELL, "install.sh"), encoding="utf-8") as f:
        return re.sub(r"^SHA256=\w+$", "SHA256=" + sha, f.read(), flags=re.M).encode()


def newer_zip(version):
    """The built zip with another VERSION in rafiboot/__init__.py."""
    src = os.path.join(ASHELL, "bin", "rafiboot.zip")
    out = io.BytesIO()
    with zipfile.ZipFile(src) as zin, zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as zout:
        for item in zin.infolist():
            data = zin.read(item.filename)
            if item.filename == "rafiboot/__init__.py":
                data = re.sub(rb'^VERSION = "[^"]+"', ('VERSION = "%s"' % version).encode(),
                              data, flags=re.M)
            info = zipfile.ZipInfo(item.filename, (2026, 1, 1, 0, 0, 0))
            info.external_attr = 0o644 << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            zout.writestr(info, data, compresslevel=9)
    data = out.getvalue()
    return data, hashlib.sha256(data).hexdigest()


class Site:
    """Files under path prefixes, from a local server (as the
    engine's test's Site)."""

    def __init__(self):
        self.files = {}
        files = self.files

        class H(http.server.BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def do_GET(self):
                data = files.get(self.path)
                self.send_response(200 if data is not None else 404)
                self.send_header("Content-Length", str(len(data or b"")))
                self.end_headers()
                self.wfile.write(data or b"")

        self.httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
        self.url = "http://127.0.0.1:%d" % self.httpd.server_address[1]
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def publish(self, prefix, zip_bytes, sha):
        self.files[prefix + "/ashell/install.sh"] = stamped_install_sh(sha)
        self.files[prefix + "/ashell/bin/rafiboot.zip"] = zip_bytes

    def close(self):
        self.httpd.shutdown()
        self.httpd.server_close()


@unittest.skipUnless(os.path.isfile(os.path.join(ASHELL, "bin", "rafiboot.zip")),
                     "bin/rafiboot.zip not built yet")
@unittest.skipUnless(shutil.which("dash"), "dash not available")
class InstallLine(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with open(os.path.join(ASHELL, "bin", "rafiboot.zip"), "rb") as f:
            cls.zip = f.read()
        cls.sha = hashlib.sha256(cls.zip).hexdigest()
        cls.site = Site()
        cls.site.publish("", cls.zip, cls.sha)
        cls.site.publish("/bad", cls.zip[:-200] + b"\0" * 200, cls.sha)
        cls.bin = tempfile.mkdtemp(prefix="rafiboot-bin-")
        shim = os.path.join(cls.bin, "python3")
        with open(shim, "w") as f:
            f.write('#!/bin/sh\nexec "%s" "$@"\n' % sys.executable)
        os.chmod(shim, 0o755)

    @classmethod
    def tearDownClass(cls):
        cls.site.close()

    def env(self, home, base):
        e = {k: v for k, v in os.environ.items()
             if not k.startswith(("SIBOOT_", "RAFIBOOT_"))}
        e.update(HOME=home, RAFIBOOT_BASE=base,
                 PATH=self.bin + os.pathsep + os.environ["PATH"])
        return e

    def home(self):
        home = tempfile.mkdtemp(prefix="rafiboot-home-")
        os.makedirs(os.path.join(home, "Documents"))
        return home

    def install(self, home, base, no_start=True):
        env = dict(self.env(home, base))
        if no_start:
            env["RAFIBOOT_NO_START"] = "1"
        return subprocess.run(["/bin/dash"], input=stamped_install_sh(self.sha),
                              capture_output=True, env=env, timeout=120)

    def test_installs_checks_and_falls_over(self):
        home = self.home()
        r = self.install(home, self.site.url + "/bad " + self.site.url)
        out = r.stdout.decode()
        self.assertEqual(r.returncode, 0, r.stderr.decode())
        self.assertIn("is not the build this install line carries.", out)
        self.assertIn("rafiboot %s is installed." % BUILD_VERSION, out)
        self.assertIn("Next time, just type rafiboot.", out)
        docs = os.path.join(home, "Documents")
        self.assertFalse(os.path.exists(os.path.join(docs, ".rafiboot", "install")))
        app = os.path.join(docs, ".rafiboot", "app")
        with open(os.path.join(app, "current")) as f:
            self.assertEqual(f.read(), "rafiboot-%s.zip" % self.sha[:16])
        command = os.path.join(docs, "bin", "rafiboot")
        self.assertTrue(os.access(command, os.X_OK))
        r = subprocess.run([sys.executable, command, "--version"], capture_output=True,
                           text=True, env=self.env(home, self.site.url))
        self.assertEqual(r.stdout.strip(), "rafiboot %s" % BUILD_VERSION)

        # Nothing that matches: nothing installed, and said so.
        empty = self.home()
        r = self.install(empty, self.site.url + "/bad " + self.site.url + "/none")
        self.assertIn("Couldn't download rafiboot.", r.stdout.decode())
        self.assertFalse(os.path.exists(os.path.join(empty, "Documents", "bin", "rafiboot")))

    def test_update_to_a_newer_build(self):
        home = self.home()
        self.assertEqual(self.install(home, self.site.url).returncode, 0)
        command = os.path.join(home, "Documents", "bin", "rafiboot")
        r = subprocess.run([sys.executable, command, "update"], capture_output=True,
                           text=True, env=self.env(home, self.site.url))
        self.assertIn("هو الأحدث", r.stdout)
        data, sha = newer_zip("9.9.9")
        site = Site()
        try:
            site.publish("", data, sha)
            r = subprocess.run([sys.executable, command, "update"], capture_output=True,
                               text=True, env=self.env(home, site.url))
            self.assertIn("تم التحديث إلى 9.9.9", r.stdout, r.stderr)
        finally:
            site.close()
        app = os.path.join(home, "Documents", ".rafiboot", "app")
        self.assertEqual(sorted(os.listdir(app)), ["current", "rafiboot-%s.zip" % sha[:16]])
        r = subprocess.run([sys.executable, command, "--version"], capture_output=True,
                           text=True, env=self.env(home, self.site.url))
        self.assertEqual(r.stdout.strip(), "rafiboot 9.9.9")

    def test_update_from_the_previous_release(self):
        # A fake 1.0.0 install (the built zip saying 1.0.0), then
        # `rafiboot update` onto the real build: 1.0.0 → this one.
        old_data, old_sha = newer_zip("1.0.0")
        old_site = Site()
        home = self.home()
        try:
            old_site.publish("", old_data, old_sha)
            env = dict(self.env(home, old_site.url))
            env["RAFIBOOT_NO_START"] = "1"
            r = subprocess.run(["/bin/dash"], input=stamped_install_sh(old_sha),
                               capture_output=True, env=env, timeout=120)
            self.assertEqual(r.returncode, 0, r.stderr.decode())
            self.assertIn("rafiboot 1.0.0 is installed.", r.stdout.decode())
        finally:
            old_site.close()
        command = os.path.join(home, "Documents", "bin", "rafiboot")
        r = subprocess.run([sys.executable, command, "--version"], capture_output=True,
                           text=True, env=self.env(home, self.site.url))
        self.assertEqual(r.stdout.strip(), "rafiboot 1.0.0")
        r = subprocess.run([sys.executable, command, "update"], capture_output=True,
                           text=True, env=self.env(home, self.site.url))
        self.assertIn("تم التحديث إلى %s" % BUILD_VERSION, r.stdout, r.stderr)
        r = subprocess.run([sys.executable, command, "--version"], capture_output=True,
                           text=True, env=self.env(home, self.site.url))
        self.assertEqual(r.stdout.strip(), "rafiboot %s" % BUILD_VERSION)

    def test_the_command_starts_rafiboot(self):
        home = self.home()
        self.assertEqual(self.install(home, self.site.url).returncode, 0)
        command = os.path.join(home, "Documents", "bin", "rafiboot")
        p = subprocess.Popen([sys.executable, "-u", command], stdin=subprocess.PIPE,
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             env=self.env(home, self.site.url), text=True)
        lines = []

        def read():
            for line in p.stdout:
                lines.append(line.rstrip("\n"))

        threading.Thread(target=read, daemon=True).start()

        def wait_for(text, seconds=30):
            end = time.monotonic() + seconds
            while time.monotonic() < end:
                if any(text in l for l in lines):
                    return
                time.sleep(0.1)
            self.fail("no %r in %s" % (text, lines))

        try:
            wait_for("اضغط Return لفتح RafiBoot.")
            p.stdin.write("\n")
            p.stdin.flush()
            time.sleep(1)
            # The Local Network prompt may wait for a Return of its
            # own in a sandbox; an extra empty line is a no-op later.
            p.stdin.write("\n")
            p.stdin.flush()
            wait_for("RafiBoot يعمل في هذه النافذة.")
            url = next(l for l in lines if l.startswith("http://127.0.0.1:"))
            page = urllib.request.urlopen(url, timeout=10).read().decode("utf-8")
            self.assertIn("<title>RafiSign — RafiBoot</title>", page)
            state = json.loads(urllib.request.urlopen(url + "api/state", timeout=10).read())
            self.assertEqual(state["version"], BUILD_VERSION)
            self.assertEqual(state["payload"]["name"], "RafiSign")
            port = url.split(":")[2].split("/")[0]
            req = urllib.request.Request(url + "api/action", data=b'{"action":"quit"}',
                                         method="POST", headers={
                                             "Content-Type": "application/json",
                                             "Origin": "http://127.0.0.1:" + port})
            self.assertEqual(json.loads(urllib.request.urlopen(req, timeout=10).read()), {"ok": True})
            self.assertEqual(p.wait(20), 0)
        finally:
            if p.poll() is None:
                p.kill()


@unittest.skipUnless(os.path.isfile(os.path.join(ASHELL, "bin", "rafiboot.zip")),
                     "bin/rafiboot.zip not built yet")
@unittest.skipUnless(shutil.which("dash"), "dash not available")
class PairingImport(unittest.TestCase):
    """The 1.0.1 pairing import, through the installed command: a
    record upstream siboot left in ~/Documents/.siboot is copied into
    .rafiboot at the command's start (the iPhone already trusts those
    keys, and iOS never offers a fresh pairing for the same name) —
    never over a pairing of rafiboot's own, never when there is none,
    and a copy that doesn't parse is dropped and logged, the command
    none the worse."""

    @classmethod
    def setUpClass(cls):
        with open(os.path.join(ASHELL, "bin", "rafiboot.zip"), "rb") as f:
            cls.zip = f.read()
        cls.sha = hashlib.sha256(cls.zip).hexdigest()
        cls.site = Site()
        cls.site.publish("", cls.zip, cls.sha)
        cls.bin = tempfile.mkdtemp(prefix="rafiboot-bin-")
        shim = os.path.join(cls.bin, "python3")
        with open(shim, "w") as f:
            f.write('#!/bin/sh\nexec "%s" "$@"\n' % sys.executable)
        os.chmod(shim, 0o755)

    @classmethod
    def tearDownClass(cls):
        cls.site.close()

    def env(self, home):
        e = {k: v for k, v in os.environ.items()
             if not k.startswith(("SIBOOT_", "RAFIBOOT_"))}
        e.update(HOME=home, RAFIBOOT_BASE=self.site.url,
                 PATH=self.bin + os.pathsep + os.environ["PATH"])
        return e

    def installed_home(self):
        home = tempfile.mkdtemp(prefix="rafiboot-home-")
        docs = os.path.join(home, "Documents")
        os.makedirs(docs)
        env = dict(self.env(home))
        env["RAFIBOOT_NO_START"] = "1"
        r = subprocess.run(["/bin/dash"], input=stamped_install_sh(self.sha),
                           capture_output=True, env=env, timeout=120)
        self.assertEqual(r.returncode, 0, r.stderr.decode())
        return home, docs

    def version(self, home):
        command = os.path.join(home, "Documents", "bin", "rafiboot")
        r = subprocess.run([sys.executable, command, "--version"], capture_output=True,
                           text=True, env=self.env(home))
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip()

    @staticmethod
    def record(udid):
        from siboot.pairing import identity
        host = identity.HostIdentity.generate()
        peer = identity.Peer(udid=udid, identifier="peer-id", name="iPhone",
                             model="iPhone13,4", alt_irk=os.urandom(16),
                             public_key=os.urandom(32))
        return identity.PairingRecord(host, peer).to_xml()

    @staticmethod
    def plant(docs, folder, data):
        d = os.path.join(docs, folder)
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, "pairing.plist"), "wb") as f:
            f.write(data)

    @staticmethod
    def log_text(docs):
        with open(os.path.join(docs, ".rafiboot", "siboot.log"), encoding="utf-8") as f:
            return f.read()

    def test_imported_when_upstream_left_one(self):
        home, docs = self.installed_home()
        data = self.record("UDID-FROM-SIBOOT")
        self.plant(docs, ".siboot", data)
        self.assertEqual(self.version(home), "rafiboot %s" % BUILD_VERSION)
        with open(os.path.join(docs, ".rafiboot", "pairing.plist"), "rb") as f:
            self.assertEqual(f.read(), data)
        self.assertIn("imported", self.log_text(docs))

    def test_ours_is_never_overwritten(self):
        home, docs = self.installed_home()
        ours, theirs = self.record("UDID-OURS"), self.record("UDID-THEIRS")
        self.plant(docs, ".rafiboot", ours)
        self.plant(docs, ".siboot", theirs)
        self.version(home)
        with open(os.path.join(docs, ".rafiboot", "pairing.plist"), "rb") as f:
            self.assertEqual(f.read(), ours)

    def test_nothing_to_import(self):
        home, docs = self.installed_home()
        self.assertEqual(self.version(home), "rafiboot %s" % BUILD_VERSION)
        self.assertFalse(os.path.exists(os.path.join(docs, ".rafiboot", "pairing.plist")))

    def test_a_copy_that_does_not_parse_is_dropped(self):
        home, docs = self.installed_home()
        self.plant(docs, ".siboot", b"this is not a pairing record")
        self.assertEqual(self.version(home), "rafiboot %s" % BUILD_VERSION)
        self.assertFalse(os.path.exists(os.path.join(docs, ".rafiboot", "pairing.plist")))
        self.assertIn("doesn't parse", self.log_text(docs))

    @staticmethod
    def plant_file(docs, folder, name, data):
        d = os.path.join(docs, folder)
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, name), "wb") as f:
            f.write(data)

    def test_host_identity_files_imported(self):
        home, docs = self.installed_home()
        uuid_data = b"12345678-1234-5678-1234-567812345678\n"
        port_data = b"49153"
        self.plant_file(docs, ".siboot", "host-uuid", uuid_data)
        self.plant_file(docs, ".siboot", "device-port", port_data)
        self.assertEqual(self.version(home), "rafiboot %s" % BUILD_VERSION)
        for name, data in (("host-uuid", uuid_data), ("device-port", port_data)):
            with open(os.path.join(docs, ".rafiboot", name), "rb") as f:
                self.assertEqual(f.read(), data)
        self.assertIn("host-uuid, imported", self.log_text(docs))

    def test_a_host_uuid_that_does_not_parse_is_left(self):
        home, docs = self.installed_home()
        self.plant_file(docs, ".siboot", "host-uuid", b"not a uuid")
        self.assertEqual(self.version(home), "rafiboot %s" % BUILD_VERSION)
        self.assertFalse(os.path.exists(os.path.join(docs, ".rafiboot", "host-uuid")))
        self.assertIn("doesn't parse", self.log_text(docs))

    def test_our_host_uuid_is_never_overwritten(self):
        home, docs = self.installed_home()
        ours = b"87654321-4321-8765-4321-876543218765"
        self.plant_file(docs, ".rafiboot", "host-uuid", ours)
        self.plant_file(docs, ".siboot", "host-uuid",
                        b"12345678-1234-5678-1234-567812345678")
        self.version(home)
        with open(os.path.join(docs, ".rafiboot", "host-uuid"), "rb") as f:
            self.assertEqual(f.read(), ours)


if __name__ == "__main__":
    unittest.main(verbosity=2)
