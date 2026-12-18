"""Check the combined IPA before it can become a RafiBoot payload."""
import hashlib
import plistlib
import sys
import zipfile
from pathlib import Path


def verify(path, expected_version):
    root = "Payload/LiveContainer.app/"
    with zipfile.ZipFile(path) as ipa:
        bad = ipa.testzip()
        if bad or len(ipa.namelist()) != len(set(ipa.namelist())):
            raise ValueError("Corrupt or duplicate IPA member")
        info = plistlib.loads(ipa.read(root + "Info.plist"))
        if (info["CFBundleIdentifier"] != "me.dev-rafi.rafisign" or
                info["CFBundleShortVersionString"] != expected_version):
            raise ValueError("Unexpected RafiSign identifier or version")
        guest = "Frameworks/SideStoreApp.framework/"
        if plistlib.loads(ipa.read(root + guest + "Info.plist"))["CFBundleIdentifier"] != "com.SideStore.SideStore":
            raise ValueError("Unexpected SideStore bundle")
        for name in (info["CFBundleExecutable"], guest + "SideStore",
                     "Frameworks/SideStoreSupport.framework/SideStoreSupport",
                     "PlugIns/LiveWidgetExtension.appex/LiveWidgetExtension"):
            with ipa.open(root + name) as binary:
                if binary.read(4).hex() not in {"cffaedfe", "cafebabe", "cafebabf"}:
                    raise ValueError("Missing Mach-O executable: " + name)
    print("Verified RafiSign", expected_version, hashlib.sha256(path.read_bytes()).hexdigest())


if __name__ == "__main__":
    verify(Path(sys.argv[1]), sys.argv[2])
