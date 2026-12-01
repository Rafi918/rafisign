#!/usr/bin/env python3
# test_patch_core_wasi.py — fixture tests for
# ci/patch_core_wasi.py (stage 19 step 2).
#
# Run:  python3 ci/test_patch_core_wasi.py
# Exit: 0 = all pass, 1 = a failure (named on stdout).
#
# The fixtures are miniature core-crate trees whose src/
# files carry the patcher's anchor shapes verbatim (the
# patcher is a text tool; the fixtures never compile). The
# real-tree gate — patcher output byte-identical to the
# hand-built gate tree that passed `cargo check --target
# wasm32-wasip1` and `--all-targets` — is run separately
# in the stage-19 staging dir, like stage 18's.

import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
PATCHER = os.path.join(HERE, "patch_core_wasi.py")

MAIN = '''mod rafiboot_rt;
mod account;

fn main() -> ExitCode {
    if tokio::signal::ctrl_c().await.is_ok() {
        return ExitCode::SUCCESS;
    }
    tokio::select! {
        _ = tokio::signal::ctrl_c() => Err(Fail::by_user("Stopped with Ctrl-C.")),
    }
}
'''

TUNNEL = '''use tokio::net::TcpStream;
use tokio::time::timeout;

    RpPairingFile::read_from_file(path).await.map_err(|e| {
'''

MOBILE = '''use tokio::net::TcpStream;
use tokio::time::timeout;

#[cfg(test)]
mod tests {
    use std::sync::Arc;
    use tokio::net::TcpListener;
}
'''

PREFLIGHT = '''use tokio::net::TcpStream;
use tokio::task::JoinSet;

#[cfg(test)]
mod tests {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
}
'''

PAIRING = '''use tokio::net::TcpListener;
use tokio::sync::{mpsc, oneshot};

impl Identity {
    async fn load(path: &Path) {
        let file = match RpPairingFile::read_from_file(path).await {
            Ok(f) => f,
            Err(e) => return,
        };
    }
}

#[cfg(test)]
mod tests {
    async fn keeps() {
        let saved = RpPairingFile::read_from_file(home.join("rp_pairing_file.plist"))
            .await
            .unwrap();
    }
}
'''

BRIDGE = '''use tokio::process::Command;

impl Bridge {
    /// Run `tool args… --compact` and return the envelope's `data`.
    pub async fn call(&self, tool: &str, args: &[&str]) -> Result<Value, BridgeError> {
        parse_envelope(&out.stdout, &out.stderr)
    }

    /// The same, blocking and fire-and-forget: for a guard's `Drop`, where
    /// there is no runtime to await on.
    pub fn call_now(&self) {}
}
'''

WEB = '''fn available() -> bool {
    std::env::var_os("PATH").is_some_and(|path| {
        std::env::split_paths(&path).any(|dir| {
            use std::os::unix::fs::PermissionsExt;
            std::fs::metadata(dir.join("minis-open"))
                .is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
        })
    })
}
'''

UI = '''/// The terminal itself: its size, its modes, and keys one at a time.
mod term {
    pub struct Keys {
        before: u8,
    }

    impl Drop for Keys {
        fn drop(&mut self) {
            set(&self.before);
        }
    }
}

/// tracing's output on the live screen: each line printed above the live
/// region, then the region redrawn under it.
pub struct LogLines;
'''

DOWNLOAD = '''#[cfg(test)]
mod tests {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
}
'''

FAKE_IPHONE = '''use tokio::net::TcpStream;
'''

EXTRA_OK = '''#[cfg(unix)]
fn modes() {
    use std::os::unix::fs::PermissionsExt;
}

#[cfg(test)]
mod tests {
    fn x() {
        let _ = tokio::net::TcpStream::connect;
    }
}
'''

EXTRA_BAD = '''use tokio::net::TcpStream;
'''

FILES = {
    "main.rs": MAIN,
    "tunnel.rs": TUNNEL,
    "mobile.rs": MOBILE,
    "preflight.rs": PREFLIGHT,
    "pairing.rs": PAIRING,
    "bridge.rs": BRIDGE,
    "web.rs": WEB,
    "ui.rs": UI,
    "download.rs": DOWNLOAD,
    "fake_iphone.rs": FAKE_IPHONE,
    "extra.rs": EXTRA_OK,
}

FAILURES = []


def check(name, cond, detail=""):
    if cond:
        print("ok   %s" % name)
    else:
        print("FAIL %s %s" % (name, detail))
        FAILURES.append(name)


def make_tree(files):
    root = tempfile.mkdtemp(prefix="core-wasi-fixture-")
    src = os.path.join(root, "src")
    os.makedirs(src)
    for name, text in files.items():
        with open(os.path.join(src, name), "w",
                  encoding="utf-8") as fh:
            fh.write(text)
    return root


def run(root):
    return subprocess.run(
        [sys.executable, PATCHER, root],
        capture_output=True, text=True)


def read(root, name):
    with open(os.path.join(root, "src", name),
              encoding="utf-8") as fh:
        return fh.read()


def main():
    # 1. happy path: every transform lands, the audit
    # accepts the crate's own cfg(unix) / cfg(test) shapes.
    root = make_tree(FILES)
    r = run(root)
    check("happy exit 0", r.returncode == 0,
          r.stdout + r.stderr)
    check("happy summary", "patched for wasm32-wasip1"
          in r.stdout, r.stdout)
    check("seam written", os.path.isfile(
        os.path.join(root, "src", "rafiboot_net.rs")))
    seam = read(root, "rafiboot_net.rs")
    check("seam is the host stream module",
          "pub struct HostStream" in seam
          and "pub struct HostListener" in seam)
    m = read(root, "main.rs")
    check("main mod decl", "mod rafiboot_net;" in m)
    check("main ctrl_c sites",
          "if ctrl_c().await.is_ok() {" in m
          and "_ = ctrl_c() => Err(" in m
          and "tokio::signal::ctrl_c().await.is_ok()"
          not in m)
    check("main ctrl_c twins",
          m.count("async fn ctrl_c()") == 2)
    t = read(root, "tunnel.rs")
    check("tunnel split + pairing call",
          "use crate::rafiboot_net::HostStream as TcpStream;"
          in t and "crate::pairing::read_pairing_file(path)"
          in t)
    p = read(root, "pairing.rs")
    check("pairing helper + sites",
          "pub(crate) async fn read_pairing_file(" in p
          and "match read_pairing_file(path).await {" in p
          and "let saved = read_pairing_file(home.join(" in p
          and "RpPairingFile::from_bytes(&bytes)" in p)
    b = read(root, "bridge.rs")
    check("bridge split + twin",
          '#[cfg(not(target_os = "wasi"))]\n'
          "use tokio::process::Command;" in b
          and "rafiboot host seam: the Minis bridge tool"
          in b and b.count("pub async fn call(") == 2)
    w = read(root, "web.rs")
    check("web unix split",
          "#[cfg(unix)]" in w and "#[cfg(not(unix))]" in w
          and "is_ok_and(|m| m.is_file()" not in w
          and "m.is_file() && m.permissions().mode()"
          " & 0o111 != 0" in w)
    u = read(root, "ui.rs")
    check("ui term twins",
          '#[cfg(not(target_os = "wasi"))]\nmod term {' in u
          and '#[cfg(target_os = "wasi")]\nmod term {' in u
          and "pub fn start() -> bool" in u)
    d = read(root, "download.rs")
    check("download test split",
          "use crate::rafiboot_net::HostListener as"
          " TcpListener;" in d)
    f = read(root, "fake_iphone.rs")
    check("fake_iphone split",
          "use crate::rafiboot_net::HostStream as TcpStream;"
          in f)

    # 2. idempotence: a second run verifies + no-ops.
    r = run(root)
    check("idempotent exit 0", r.returncode == 0,
          r.stdout + r.stderr)
    check("idempotent message", "already patched"
          in r.stdout, r.stdout)
    shutil.rmtree(root)

    # 3. missing anchor: exit 2, NOTHING written.
    files = dict(FILES)
    files["tunnel.rs"] = TUNNEL.replace(
        "use tokio::net::TcpStream;", "use tokio::net::UdpSocket;")
    root = make_tree(files)
    before = read(root, "main.rs")
    r = run(root)
    check("missing anchor exit 2", r.returncode == 2,
          str(r.returncode))
    check("missing anchor writes nothing",
          read(root, "main.rs") == before
          and not os.path.exists(
              os.path.join(root, "src", "rafiboot_net.rs")))
    shutil.rmtree(root)

    # 4. partial state: seam present, nothing else -> exit 2.
    root = make_tree(FILES)
    r = run(root)
    assert r.returncode == 0
    for name in FILES:
        if name == "extra.rs":
            continue
        with open(os.path.join(root, "src", name), "w",
                  encoding="utf-8") as fh:
            fh.write(FILES[name])
    r = run(root)
    check("partial state exit 2", r.returncode == 2,
          str(r.returncode) + r.stdout + r.stderr)
    check("partial state named", "partial stage-19 state"
          in r.stderr, r.stderr)
    shutil.rmtree(root)

    # 5. audit refusal: an unguarded tokio::net in an
    # unrelated file fails the run; nothing is written.
    files = dict(FILES)
    files["extra.rs"] = EXTRA_BAD
    root = make_tree(files)
    r = run(root)
    check("audit refusal exit 2", r.returncode == 2,
          str(r.returncode))
    check("audit refusal names the site",
          "audit:" in r.stderr and "extra.rs" in r.stderr,
          r.stderr)
    check("audit refusal writes nothing",
          not os.path.exists(
              os.path.join(root, "src", "rafiboot_net.rs")))
    shutil.rmtree(root)

    # 6. a pre-existing seam with unknown content is never
    # overwritten.
    root = make_tree(FILES)
    with open(os.path.join(root, "src", "rafiboot_net.rs"),
              "w", encoding="utf-8") as fh:
        fh.write("// somebody else's seam\n")
    r = run(root)
    check("unknown seam exit 2", r.returncode == 2,
          str(r.returncode))
    check("unknown seam untouched",
          read(root, "rafiboot_net.rs")
          == "// somebody else's seam\n")
    shutil.rmtree(root)

    # 7. usage + missing input -> exit 3.
    r = subprocess.run([sys.executable, PATCHER],
                       capture_output=True, text=True)
    check("usage exit 3", r.returncode == 3,
          str(r.returncode))
    root = make_tree(FILES)
    os.remove(os.path.join(root, "src", "ui.rs"))
    r = run(root)
    check("missing file exit 3", r.returncode == 3,
          str(r.returncode))
    shutil.rmtree(root)

    print()
    if FAILURES:
        print("%d FAILURE(S): %s"
              % (len(FAILURES), ", ".join(FAILURES)))
        return 1
    print("all patch_core_wasi fixture tests passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
