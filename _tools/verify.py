"""Static consistency checks for the LocalBuildBall IPA project."""
from __future__ import annotations

import plistlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "LocalBuildBallApp"
PBX = ROOT / "LocalBuildBall.xcodeproj" / "project.pbxproj"
errors: list[str] = []


def check(cond: bool, msg: str) -> None:
    if not cond:
        errors.append(msg)


def main() -> int:
    text = PBX.read_text(encoding="utf-8")

    # Every local .m / .h / .tbd file reference must exist on disk.
    refs = re.findall(r'path = ([A-Za-z0-9_.+-]+\.(?:m|h|tbd|plist|png)); sourceTree = "<group>"', text)
    for ref in refs:
        check((APP / ref).exists() or (APP / "FrontBoard" / ref).exists(),
              f"missing file referenced by pbxproj: {ref}")

    for source in sorted(APP.rglob("*.m")):
        code = source.read_text(encoding="utf-8")
        check(code.count("{") == code.count("}"), f"brace imbalance in {source.name}")
        check(code.count("(") == code.count(")"), f"paren imbalance in {source.name}")
        for inc in re.findall(r'#import "([^"]+)"', code):
            if "/" in inc:  # system header written with quotes (e.g. objc/runtime.h)
                continue
            check((APP / inc).exists() or (APP / "FrontBoard" / inc).exists(),
                  f"missing local import {inc} in {source.name}")

    for required in [
        "BuildBallController.m in Sources",
        "FrameGrabber.m in Sources",
        "TripleTapMonitor.m in Sources",
        "OverlayTouchWindow.m in Sources",
        "ServerClient.m in Sources",
        "Photos.framework in Frameworks",
        "IOKit.framework in Frameworks",
    ]:
        check(required in text, f"pbxproj missing build entry: {required}")

    for plist_name in ("Info.plist", "entitlements.plist"):
        with (APP / plist_name).open("rb") as f:
            data = plistlib.load(f)
        check(bool(data), f"empty plist: {plist_name}")

    info = plistlib.loads((APP / "Info.plist").read_bytes())
    ent = plistlib.loads((APP / "entitlements.plist").read_bytes())
    check(info["CFBundleIdentifier"] == "com.localbuildagent.ball", "bundle id mismatch")
    check("NSPhotoLibraryUsageDescription" in info, "missing photo library usage description")
    check(info["NSAppTransportSecurity"]["NSAllowsLocalNetworking"] is True, "LAN HTTP blocked by ATS")
    check(ent["platform-application"] is True, "missing platform-application entitlement")
    check(ent["com.apple.private.security.no-sandbox"] is True, "missing no-sandbox entitlement")
    check(ent["com.apple.private.hid.client.event-monitor"] is True, "missing HID event-monitor entitlement")

    workflow = ROOT / ".github" / "workflows" / "build.yml"
    check(workflow.exists(), "missing GitHub Actions workflow")
    check((ROOT / "build-ipa.sh").exists(), "missing build-ipa.sh")

    # Client/server endpoint contract
    client_code = (APP / "ServerClient.m").read_text(encoding="utf-8")
    check("/api/frames/full-analyze" in client_code, "client endpoint mismatch")

    if errors:
        print("FAILED:")
        for e in errors:
            print("  -", e)
        return 1
    print(f"ALL CHECKS PASSED ({len(refs)} pbxproj refs, {len(list(APP.rglob('*.m')))} ObjC sources)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
