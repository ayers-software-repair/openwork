#!/usr/bin/env python3
# Copyright Ayers Electronics Inc. All rights reserved.
"""Finishes the generated iPhone project: brand pictures, permissions and Howland's own link.

Runs the same on Linux, so everything but Apple's compiler is checked before a Mac is used.
"""
import json
import plistlib
import re
import shutil
from pathlib import Path

HERE = Path(__file__).resolve().parent
APP = HERE / "ios/App/App"
MINIMUM = "16.4"

settings = {
    "CFBundleDisplayName": "Howland",
    "CFBundleURLTypes": [{"CFBundleURLName": "repair.ayers.howland", "CFBundleURLSchemes": ["howland"]}],
    "NSCameraUsageDescription": "Howland uses the camera to read the setup code on your computer.",
    "NSPhotoLibraryUsageDescription": "Howland looks through the photos you choose, on this phone, to answer you. It never changes or sends them.",
    # The person changes the choice from Howland's own screen, so iOS need not ask again at each start.
    "PHPhotoLibraryPreventAutomaticLimitedAccessAlert": True,
    "NSLocalNetworkUsageDescription": "Howland connects to your own computer on your home network.",
    # Only the system's own TLS and hashing are used.
    "ITSAppUsesNonExemptEncryption": False,
}


def replace(path, pattern, text):
    new, count = re.subn(pattern, text, path.read_text())
    if not count:
        raise SystemExit(f"{path.name} no longer has {pattern}")
    path.write_text(new)


info = APP / "Info.plist"
values = plistlib.loads(info.read_bytes())
values.update(settings)
# The page opens no address itself, so the web view needs no exception to Apple's transport rules.
values.pop("NSAppTransportSecurity", None)
info.write_bytes(plistlib.dumps(values))

replace(HERE / "ios/App/Podfile", r"platform :ios, '[\d.]+'", f"platform :ios, '{MINIMUM}'")
replace(HERE / "ios/App/App.xcodeproj/project.pbxproj", r"IPHONEOS_DEPLOYMENT_TARGET = [\d.]+", f"IPHONEOS_DEPLOYMENT_TARGET = {MINIMUM}")

# Only the app is signed for the store. Given to xcodebuild, these settings would reach every pod too,
# and a pod accepts neither a profile nor the app's own identifier.
replace(HERE / "ios/App/App.xcodeproj/project.pbxproj", r"CODE_SIGN_STYLE = Automatic;",
        'CODE_SIGN_IDENTITY = "Apple Distribution";\n\t\t\t\tCODE_SIGN_STYLE = Manual;\n'
        '\t\t\t\tPROVISIONING_PROFILE_SPECIFIER = "$(HOWLAND_PROFILE)";')

icons = list((APP / "Assets.xcassets/AppIcon.appiconset").glob("*.png"))
splashes = list((APP / "Assets.xcassets/Splash.imageset").glob("*.png"))
if len(icons) != 1 or not splashes:
    raise SystemExit("The generated project has different pictures than expected.")
for target in icons:
    shutil.copy(HERE / "assets/ios/icon.png", target)
for target in splashes:
    shutil.copy(HERE / "assets/ios/splash.png", target)

config = json.loads((APP / "capacitor.config.json").read_text())
if sorted(config.get("packageClassList", [])) != ["HowlandLookPlugin", "HowlandPairPlugin"] or config["server"].get("url"):
    raise SystemExit("The app must hold exactly its two plugins and its own page.")
for name in ("index.html", "phone.js", "look.js", "desk/companion.js", "platform-chat/chat.js", "vendor/capacitor.js"):
    if not (APP / "public" / name).is_file():
        raise SystemExit(f"The app is missing {name}.")
for name in ("HowlandPair", "HowlandLook"):
    if f"pod '{name}'" not in (HERE / "ios/App/Podfile").read_text():
        raise SystemExit(f"{name} is not in the Podfile.")
print("The iPhone project is ready.")
