#!/usr/bin/env python3
# test_patch_vendor_wasi.py — fixture suite for
# ci/patch_vendor_wasi.py (stage 18). Builds minimal replica
# vendor trees carrying the exact anchor shapes of the real
# idevice 0.1.63 / isideload 0.2.22 sources, then checks:
#   positive: patch applies, exit 0, spot contents correct;
#             re-run is a verified no-op (exit 0, tree equal).
#   negative 1: an altered anchor (provider connect shape)
#             fails loudly (exit 2) and writes NOTHING.
#   negative 2: a partial stage-18 state (signer present,
#             everything else pristine) is refused (exit 2),
#             tree untouched.
#   negative 3: a pre-existing rafiboot_net.rs with unknown
#             content is refused (exit 2), tree untouched.
#   negative 4: the usbmuxd feature gate removed from lib.rs
#             makes the frontier audit fail (exit 2).
# Run: python3 test_patch_vendor_wasi.py [path-to-patcher]

import os
import subprocess
import sys
import tempfile
from pathlib import Path

PATCHER = Path(sys.argv[1]) if len(sys.argv) > 1 else \
    Path(__file__).with_name("patch_vendor_wasi.py")

RESULTS = []


def check(name, cond, extra=""):
    RESULTS.append(cond)
    print(("PASS " if cond else "FAIL ") + name +
          (f" — {extra}" if extra and not cond else ""))


IDEVICE_MANIFEST = """[package]
name = "idevice"
version = "0.1.63"

[target.'cfg(target_arch = "wasm32")'.dependencies]
wasmtimer = { version = "0.4", optional = true }

[dev-dependencies]
tokio = "1"
"""

IDEVICE_LIB = """pub mod provider;
#[cfg(feature = "usbmuxd")]
pub mod usbmuxd;
"""

IDEVICE_PROVIDER = """#[cfg(feature = "tcp")]
use tokio::net::TcpStream;

pub async fn connect_example() {
    let _ = tokio::net::TcpStream::connect((*self, port)).await?;
}
"""

IDEVICE_USBMUXD = """pub async fn to_socket() {
    let _ = tokio::net::UnixStream::connect(addr).await?;
    let _ = tokio::net::TcpStream::connect(addr).await?;
}
"""

ISIDELOAD_MANIFEST = """[package]
name = "isideload"
version = "0.2.22"

[dependencies]
rsa = { version = "0.9.10" }
"""

CERT_IDENTITY = """use rcgen::{CertificateParams, DistinguishedName, DnType, KeyPair, PKCS_RSA_SHA256};
use rsa::{
    RsaPrivateKey,
    pkcs1::EncodeRsaPublicKey,
    pkcs8::{DecodePrivateKey, EncodePrivateKey, LineEnding},
};

pub struct CertificateIdentity {
    pub machine_id: String,
}

impl CertificateIdentity {
    fn build_csr(&self) -> Result<String> {
        let subject_key = KeyPair::from_pkcs8_pem_and_sign_algo(
            &private_key.to_pkcs8_pem(LineEnding::LF)?,
            &PKCS_RSA_SHA256,
        )?;

        Ok(params.serialize_request(&subject_key)?.pem()?)
    }
}
"""

APPLICATION = """use std::fs::File;
use tokio::io::AsyncWriteExt;

async fn example() {
                let mut file = tokio::fs::File::create(&alt_cert_path)
                    .await
                    .context(format!("Failed to create {}", cert_file_name))?;
                file.write_all(&p12_bytes)
                    .await
                    .context(format!("Failed to write {}", cert_file_name))?;
        tokio::fs::write(self.bundle.bundle_dir.join(ALT_PAIRING_FILE), sealed)
            .await
            .context(format!("Failed to write {}", ALT_PAIRING_FILE))?;
}
"""

SIDELOADER = """        if self.delete_app_after_install
            && let Err(e) = tokio::fs::remove_dir_all(signed_app_path).await
        {
        }
"""


def build_replica(dest: Path):
    files = {
        "idevice/Cargo.toml": IDEVICE_MANIFEST,
        "idevice/src/lib.rs": IDEVICE_LIB,
        "idevice/src/provider.rs": IDEVICE_PROVIDER,
        "idevice/src/usbmuxd/mod.rs": IDEVICE_USBMUXD,
        "isideload/Cargo.toml": ISIDELOAD_MANIFEST,
        "isideload/src/sideload/cert_identity.rs": CERT_IDENTITY,
        "isideload/src/sideload/application.rs": APPLICATION,
        "isideload/src/sideload/sideloader.rs": SIDELOADER,
    }
    for rel, body in files.items():
        p = dest / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(body, encoding="utf-8")


def run_patcher(root: Path):
    return subprocess.run(
        [sys.executable, str(PATCHER), str(root)],
        capture_output=True, text=True)


def snapshot(root: Path):
    return {str(p.relative_to(root)): p.read_bytes()
            for p in sorted(root.rglob("*")) if p.is_file()}


def main():
    tmp = Path(tempfile.mkdtemp(prefix="s18-fixtures-"))

    # ---- positive -------------------------------------------------
    pos = tmp / "positive"
    build_replica(pos)
    r = run_patcher(pos)
    check("positive: exit 0", r.returncode == 0, r.stderr.strip())
    if r.returncode == 0:
        cert = (pos / "isideload/src/sideload/cert_identity.rs") \
            .read_text()
        check("positive: signer present", "struct RsaCsrSigner" in cert)
        check("positive: KeyPair gone", "KeyPair::" not in cert)
        prov = (pos / "idevice/src/provider.rs").read_text()
        check("positive: seam import",
              "use crate::wasi_host::HostStream as TcpStream;" in prov)
        mani = (pos / "idevice/Cargo.toml").read_text()
        check("positive: wasip1 table",
              'target_os = "wasi"' in mani and "wasmtimer" in mani)
        check("positive: seam files written",
              (pos / "idevice/src/wasi_host.rs").is_file() and
              (pos / "isideload/src/anisette/remote_v3"
               / "rafiboot_net.rs").is_file())
        snap1 = snapshot(pos)
        r2 = run_patcher(pos)
        check("positive: re-run exit 0", r2.returncode == 0,
              r2.stderr.strip())
        check("positive: re-run is a no-op", snapshot(pos) == snap1)

    # ---- negative 1: altered anchor -------------------------------
    neg1 = tmp / "neg1"
    build_replica(neg1)
    p = neg1 / "idevice/src/provider.rs"
    p.write_text(p.read_text().replace("((*self, port))",
                                       "((addr, port))"))
    before = snapshot(neg1)
    r = run_patcher(neg1)
    check("negative 1: altered anchor exits 2", r.returncode == 2,
          f"rc={r.returncode}")
    check("negative 1: tree untouched", snapshot(neg1) == before)

    # ---- negative 2: partial state --------------------------------
    neg2 = tmp / "neg2"
    build_replica(neg2)
    p = neg2 / "isideload/src/sideload/cert_identity.rs"
    p.write_text(p.read_text().replace(
        "impl CertificateIdentity {",
        "struct RsaCsrSigner<'a> {}\n\nimpl CertificateIdentity {"))
    before = snapshot(neg2)
    r = run_patcher(neg2)
    check("negative 2: partial state exits 2", r.returncode == 2,
          f"rc={r.returncode}")
    check("negative 2: tree untouched", snapshot(neg2) == before)

    # ---- negative 3: unknown seam content --------------------------
    neg3 = tmp / "neg3"
    build_replica(neg3)
    seam = neg3 / "isideload/src/anisette/remote_v3/rafiboot_net.rs"
    seam.parent.mkdir(parents=True, exist_ok=True)
    seam.write_text("// somebody else's seam\n")
    before = snapshot(neg3)
    r = run_patcher(neg3)
    check("negative 3: unknown seam exits 2", r.returncode == 2,
          f"rc={r.returncode}")
    check("negative 3: tree untouched", snapshot(neg3) == before)

    # ---- negative 4: usbmuxd gate removed --------------------------
    neg4 = tmp / "neg4"
    build_replica(neg4)
    p = neg4 / "idevice/src/lib.rs"
    p.write_text(p.read_text().replace(
        '#[cfg(feature = "usbmuxd")]\npub mod usbmuxd;',
        "pub mod usbmuxd;"))
    before = snapshot(neg4)
    r = run_patcher(neg4)
    check("negative 4: ungated frontier exits 2", r.returncode == 2,
          f"rc={r.returncode}")
    check("negative 4: tree untouched", snapshot(neg4) == before)

    print("----")
    print("%d/%d checks passed" % (sum(RESULTS), len(RESULTS)))
    return 0 if all(RESULTS) else 1


if __name__ == "__main__":
    sys.exit(main())
