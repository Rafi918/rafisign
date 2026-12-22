"""Check the combined IPA before it can become a RafiBoot payload."""
import hashlib
import plistlib
import sys
import zipfile
from pathlib import Path


EXTENSIONS = {
    "LiveProcess": ("LiveProcess", "com.apple.ar.viewer"),
    "RafiSignWidget": ("RafiSignWidget", "com.apple.widgetkit-extension"),
    "LiveWidgetExtension": ("LiveWidget", "com.apple.widgetkit-extension"),
    "ShareExtension": ("ShareExtension", "com.apple.share-services"),
    "LaunchAppExtension": ("LaunchAppExtension", "com.apple.share-services"),
}


def check_extension(name, info):
    suffix, point = EXTENSIONS[name]
    if (info["CFBundleIdentifier"] != "me.dev-rafi.rafisign." + suffix or
            info["CFBundleExecutable"] != name or
            info["NSExtension"]["NSExtensionPointIdentifier"] != point):
        raise ValueError("Invalid extension: " + name)


def check_settings(settings):
    toggles = [row for row in settings["PreferenceSpecifiers"]
               if row.get("Key") == "LCOpenSideStore"]
    if len(toggles) != 1 or toggles[0].get("Type") != "PSToggleSwitchSpecifier":
        raise ValueError("Invalid Open SideStore toggle")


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
        schemes = {scheme for item in info["CFBundleURLTypes"]
                   for scheme in item.get("CFBundleURLSchemes", [])}
        if not {"sidestore", "rafisign", "livecontainer"} <= schemes:
            raise ValueError("Missing URL scheme")
        if "group.com.SideStore.SideStore" not in info["ALTAppGroups"]:
            raise ValueError("Missing SideStore group")
        if tuple(map(int, expected_version.split("."))) >= (2, 6, 12):
            check_settings(plistlib.loads(ipa.read(root + "Settings.bundle/Root.plist")))
        actions = ipa.read(root + "Metadata.appintents/extract.actionsdata")
        for intent in (b"16SideStoreSupport20RefreshAllAppsIntentV",
                       b"16SideStoreSupport26RefreshAllAppsWidgetIntentV"):
            if intent not in actions:
                raise ValueError("Missing host refresh intent")
        binaries = [info["CFBundleExecutable"], guest + "SideStore",
                    "Frameworks/SideStoreSupport.framework/SideStoreSupport"]
        for name in EXTENSIONS:
            prefix = "PlugIns/" + name + ".appex/"
            check_extension(name, plistlib.loads(ipa.read(root + prefix + "Info.plist")))
            binaries.append(prefix + name)
        for name in binaries:
            with ipa.open(root + name) as binary:
                if binary.read(4).hex() not in {"cffaedfe", "cafebabe", "cafebabf"}:
                    raise ValueError("Missing Mach-O executable: " + name)
    print("Verified RafiSign", expected_version, hashlib.sha256(path.read_bytes()).hexdigest())


if __name__ == "__main__":
    verify(Path(sys.argv[1]), sys.argv[2])
