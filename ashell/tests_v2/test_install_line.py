"""RafiBoot 2.0's install line end to end — upstream's own distribution
test (tests/test_install.py) with ONLY the product's facts changed:
the command it leaves is `rafiboot`, the page's title is RAFI, the
terminal names rafiboot, and the engine's home stays upstream's own
~/Documents/.siboot (where this iPhone's pairing, host identity and
saved sign-in already live). Upstream's test itself is bound to
upstream's name and cannot pass against any build that carries the
product's command; it is run unchanged against the pristine upstream
tree instead (see the release notes).

    python3 -I tests_v2/test_install_line.py
"""

import http.server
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

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tests"))

import helpers  # noqa: E402

ASHELL = helpers.ROOT
sys.path.insert(0, ASHELL)
import build  # noqa: E402


def make_build(version=None):
    """A zip of the package (with another VERSION when given) and its SHA-256.
    Upstream's helper, verbatim: the temp copy has no rafiboot package
    beside it, so the zip is the engine alone — the line still installs."""
    d = tempfile.mkdtemp(prefix="rafiboot-build-")
    pkg = os.path.join(d, "siboot")
    shutil.copytree(build.PACKAGE, pkg, ignore=shutil.ignore_patterns("__pycache__"))
    if version:
        init = os.path.join(pkg, "__init__.py")
        with open(init, encoding="utf-8") as f:
            text = f.read()
        with open(init, "w", encoding="utf-8") as f:
            f.write(re.sub(r'^VERSION = "[^"]+"', 'VERSION = "%s"' % version, text, flags=re.M))
    saved = build.PACKAGE, build.OUT
    build.PACKAGE, build.OUT = pkg, os.path.join(d, "out", "siboot.zip")
    try:
        sha, _ = build.build()
        with open(build.OUT, "rb") as f:
            return f.read(), sha
    finally:
        build.PACKAGE, build.OUT = saved


def install_sh(sha):
    with open(build.INSTALL, encoding="utf-8") as f:
        return re.sub(r"^SHA256=\w+$", "SHA256=" + sha, f.read(), flags=re.M).encode()


class Site:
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
        self.files[prefix + "/ashell/install.sh"] = install_sh(sha)
        self.files[prefix + "/ashell/bin/siboot.zip"] = zip_bytes

    def close(self):
        self.httpd.shutdown()
        self.httpd.server_close()


class InstallLine(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.zip, cls.sha = make_build()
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
        e = {k: v for k, v in os.environ.items() if not k.startswith("SIBOOT_")}
        e.update(HOME=home, SIBOOT_BASE=base, PATH=self.bin + os.pathsep + os.environ["PATH"])
        return e

    def script(self):
        with open(build.INSTALL, "rb") as f:
            return re.sub(rb"^SHA256=\w+$", b"SHA256=" + self.sha.encode(), f.read(), flags=re.M)

    def install(self, home, base):
        env = dict(self.env(home, base), SIBOOT_NO_START="1")
        return subprocess.run(["/bin/dash"], input=self.script(), capture_output=True, env=env, timeout=120)

    def test_the_install_line_opens_rafiboot(self):
        home = tempfile.mkdtemp(prefix="rafiboot-home-")
        os.makedirs(os.path.join(home, "Documents"))
        env = dict(self.env(home, self.site.url), SIBOOT_DEVICE="127.0.0.1:9")
        p = subprocess.Popen(["/bin/dash"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             env=env, text=True)
        p.stdin.write(self.script().decode())
        p.stdin.close()
        lines = []
        threading.Thread(target=lambda: [lines.append(l.rstrip("\n")) for l in p.stdout], daemon=True).start()
        try:
            for _ in range(200):
                if any("rafiboot runs in this window." in l for l in lines):
                    break
                time.sleep(0.1)
            else:
                self.fail("rafiboot didn't start: %s" % lines)
            self.assertIn("Next time, just type rafiboot.", lines)
            self.assertTrue(any("RAFI " in re.sub(r"\x1b\[[0-9;]*m", "", l) for l in lines), lines)
            url = next(l for l in lines if l.startswith("http://127.0.0.1:"))
            self.assertIn(b"<title>RAFI</title>", urllib.request.urlopen(url, timeout=10).read())
            port = url.split(":")[2].split("/")[0]
            req = urllib.request.Request(url + "api/action", data=b'{"action":"quit"}', method="POST", headers={
                "Content-Type": "application/json", "Origin": "http://127.0.0.1:" + port})
            self.assertEqual(json.loads(urllib.request.urlopen(req, timeout=10).read()), {"ok": True})
            self.assertEqual(p.wait(20), 0)
        finally:
            if p.poll() is None:
                p.kill()

    def test_only_what_a_shell_runs(self):
        with open(build.INSTALL, encoding="utf-8") as f:
            code = [l for l in f.read().splitlines() if not l.lstrip().startswith("#")]
        for line in code:
            for bad in ("<<", "$(", "`"):
                self.assertNotIn(bad, line)
            self.assertNotRegex(line, r"^\s*(exit|cd)\b")

    def test_installs_into_dot_siboot_and_leaves_the_rafiboot_command(self):
        home = tempfile.mkdtemp(prefix="rafiboot-home-")
        os.makedirs(os.path.join(home, "Documents"))
        r = self.install(home, self.site.url + "/bad " + self.site.url)
        out = r.stdout.decode()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("The copy from %s is not the build this install line carries." % self.site.url[7:], out)
        self.assertIn("siboot %s is installed." % build.version(), out)   # the engine's installer chatter, verbatim
        self.assertIn("Next time, just type rafiboot.", out)
        docs = os.path.join(home, "Documents")
        self.assertFalse(os.path.exists(os.path.join(docs, ".rafiboot")))
        self.assertFalse(os.path.exists(os.path.join(docs, ".siboot", "install")))
        app = os.path.join(docs, ".siboot", "app")
        with open(os.path.join(app, "current")) as f:
            self.assertEqual(f.read(), "siboot-%s.zip" % self.sha[:16])
        command = os.path.join(docs, "bin", "rafiboot")
        self.assertTrue(os.access(command, os.X_OK))
        self.assertFalse(os.path.exists(os.path.join(docs, "bin", "siboot")))
        r = subprocess.run([sys.executable, command, "--version"], capture_output=True, text=True,
                           env=self.env(home, self.site.url))
        self.assertEqual(r.stdout.strip(), "rafiboot %s" % build.version())

        empty = tempfile.mkdtemp(prefix="rafiboot-home-")
        os.makedirs(os.path.join(empty, "Documents"))
        r = self.install(empty, self.site.url + "/bad " + self.site.url + "/none")
        self.assertIn("Couldn't download siboot.", r.stdout.decode())
        self.assertFalse(os.path.exists(os.path.join(empty, "Documents", "bin", "rafiboot")))

        # `rafiboot update`: the newest, then a newer build in its place.
        r = subprocess.run([sys.executable, command, "update"], capture_output=True, text=True,
                           env=self.env(home, self.site.url))
        self.assertIn("rafiboot %s is the newest." % build.version(), r.stdout)
        newer, newer_sha = make_build("9.9.9")
        site = Site()
        try:
            site.publish("", newer, newer_sha)
            r = subprocess.run([sys.executable, command, "update"], capture_output=True, text=True,
                               env=self.env(home, site.url))
            self.assertIn("Updated to 9.9.9.", r.stdout, r.stderr)
        finally:
            site.close()
        self.assertCountEqual(os.listdir(app), ["current", "current.sha256", "previous.sha256",
                              "siboot-%s.zip" % self.sha[:16], "siboot-%s.zip" % newer_sha[:16]])
        r = subprocess.run([sys.executable, command, "--version"], capture_output=True, text=True,
                           env=self.env(home, self.site.url))
        self.assertEqual(r.stdout.strip(), "rafiboot 9.9.9")
        for arg in ("rollback", "--version"):
            r = subprocess.run([sys.executable, command, arg], capture_output=True, text=True,
                               env=self.env(home, self.site.url))
            self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip(), "rafiboot " + build.version())

    def test_rafiboot_runs_from_the_command(self):
        home = tempfile.mkdtemp(prefix="rafiboot-home-")
        os.makedirs(os.path.join(home, "Documents"))
        self.assertEqual(self.install(home, self.site.url).returncode, 0)
        command = os.path.join(home, "Documents", "bin", "rafiboot")
        env = self.env(home, self.site.url)
        env["SIBOOT_DEVICE"] = "127.0.0.1:9"
        p = subprocess.Popen([sys.executable, "-u", command], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, env=env, text=True)
        lines = []

        def read():
            for line in p.stdout:
                lines.append(line.rstrip("\n"))

        threading.Thread(target=read, daemon=True).start()

        def wait_for(text, seconds=20):
            end = time.monotonic() + seconds
            while time.monotonic() < end:
                if any(text in l for l in lines):
                    return
                time.sleep(0.1)
            self.fail("no %r in %s" % (text, lines))

        try:
            wait_for("Press Return to open rafiboot.")
            # Two Returns: the first opens rafiboot, the second answers the
            # Local Network wait on a machine where the mDNS question can't
            # be sent (an empty line at the serve stage does nothing).
            p.stdin.write("\n\n")
            p.stdin.flush()
            wait_for("rafiboot runs in this window.")
            url = next(l for l in lines if l.startswith("http://127.0.0.1:"))
            page = urllib.request.urlopen(url, timeout=10).read()
            self.assertIn(b"<title>RAFI</title>", page)
            state_doc = json.loads(urllib.request.urlopen(url + "api/state", timeout=10).read())
            self.assertEqual(state_doc["version"], build.version())
            # The default install target on the page's state is RafiSign's build.
            self.assertEqual(state_doc["choice"]["build"], "livecontainer")
            r = subprocess.run([sys.executable, command], capture_output=True, text=True, env=env, timeout=30)
            self.assertIn("rafiboot is running already.", r.stdout)
            self.assertIn(url, r.stdout)
            p.stdin.write("quit\n")
            p.stdin.flush()
            self.assertEqual(p.wait(20), 0)
            wait_for("rafiboot closed. Type rafiboot to open it again.")
        finally:
            if p.poll() is None:
                p.kill()


if __name__ == "__main__":
    unittest.main()
