#!/usr/bin/env python3
"""Build a signed cats&dogs full-featured IPA for a development iPhone, with either the local or the public test service."""
import argparse
import os
import json
from pathlib import Path
import plistlib
import re
import subprocess
from datetime import datetime, timezone
from tempfile import TemporaryDirectory


IOS = Path(__file__).resolve().parents[1]
BUNDLE = "com.example.catsdogs.fulltest"
NAME = "cats&dogs 完整测试"
VERSION = "1.1.0"
BUILD = "92"
PUBLIC_BUNDLE = "com.example.catsdogs.fullpublic"
PROJECT = "catsdogs-example"
DATABASE = "https://" + PROJECT + "-default-rtdb.firebaseio.com"


def project_team():
    """Use this project's XcodeGen team even if a shell still exports another team's ID."""
    source = (IOS / "project.yml").read_text(encoding="utf-8")
    teams = set(re.findall(r'(?m)^\s*DEVELOPMENT_TEAM:\s*"?([A-Z0-9]{10})"?\s*$', source))
    if len(teams) > 1:
        raise ValueError("Expected one DEVELOPMENT_TEAM in iOS/project.yml")
    return teams.pop() if teams else None


def public_settings(config_file):
    # Only include the public Firebase client identifier and the versioned app logic.
    config = Path(config_file).expanduser().resolve()
    metadata = json.loads(config.read_text(encoding="utf-8"))
    if metadata.get("projectId") != PROJECT or not re.fullmatch(r"AIza[\w-]{35}", metadata.get("apiKey", ""), re.ASCII):
        raise ValueError("Expected the public client configuration for the test project")
    source = (config.parent / "live.js").read_text(encoding="utf-8")
    if not all(name in source for name in ("liveReset", "liveRequest", "liveApply")):
        raise ValueError("Missing the live Firebase interface")
    return {"projectId": PROJECT, "apiKey": metadata["apiKey"], "logic": source.encode("utf-8")}



def verify_development_profile(profile, entitlements, team, bundle, udid):
    if (entitlements.get("com.apple.developer.team-identifier") != team
            or team not in profile.get("TeamIdentifier", [])
            or entitlements.get("application-identifier", "").partition(".")[2] != bundle
            or entitlements.get("get-task-allow") is not True or not profile.get("ProvisionedDevices")):
        raise SystemExit("the app requires a development signature and a registered-device profile")
    expiration = profile.get("ExpirationDate")
    if not isinstance(expiration, datetime) or expiration.replace(tzinfo=timezone.utc) <= datetime.now(timezone.utc):
        raise SystemExit("The development profile has expired or has no valid expiration date")
    if udid and udid.upper() not in {item.upper() for item in profile["ProvisionedDevices"]}:
        raise SystemExit("The provisioning profile does not include the requested iPhone")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--team", default=project_team(),
                        help="Explicit Apple team override (defaults to iOS/project.yml)")
    parser.add_argument("--bundle-id", help="Development bundle ID under your organization prefix")
    parser.add_argument("--allow-provisioning-updates", action="store_true",
                        help="Allow Xcode to update development signing resources for this app with Apple")
    parser.add_argument("--host", help="service Mac's Bonjour hostname (default: this Mac)")
    target = parser.add_mutually_exclusive_group()
    target.add_argument("--device", help="install on this paired development device after building")
    target.add_argument("--sign-for-device", metavar="UDID", help="sign for this development device without installing")
    parser.add_argument("--output-dir", type=Path, default=IOS / "build" / ("FullPublicDevice" if os.environ.get("PUBLIC_CONFIG") else "FullLocalDevice"),
                        help="IPA and incremental Xcode build directory")
    args = parser.parse_args()
    udid = args.sign_for_device or args.device
    if udid and not re.fullmatch(r"(?:[0-9a-fA-F]{8}-[0-9a-fA-F]{16}|[0-9a-fA-F]{40})", udid):
        parser.error("a physical iOS device UDID is required")
    if not re.fullmatch(r"[A-Z0-9]{10}", args.team or ""):
        parser.error("provide a 10-character Apple development team ID with --team")
    public = os.environ.get("PUBLIC_CONFIG")
    if public and args.host:
        parser.error("A public test build cannot use a local hostname")
    bundle = args.bundle_id or (PUBLIC_BUNDLE if public else BUNDLE)
    if bundle.startswith("com.example.") or not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", bundle):
        parser.error("provide your registered development bundle ID with --bundle-id")
    label = "cats&dogs 公网完整版" if public else NAME
    host = args.host
    if not public and host is None:
        host = subprocess.check_output(["scutil", "--get", "LocalHostName"], text=True).strip() + ".local"
    # Keep Bonjour's spelling in the URL: local drafts and preferences are scoped by it.
    if not public and not re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.local", host, flags=re.ASCII | re.IGNORECASE):
        parser.error("--host must be a Bonjour hostname such as studio-mac.local")

    env = os.environ.copy()
    selected = subprocess.check_output(["xcode-select", "-p"], text=True).strip()
    if "DEVELOPER_DIR" not in env and not (Path(selected) / "usr/bin/xcodebuild").exists():
        env["DEVELOPER_DIR"] = "/Applications/Xcode.app/Contents/Developer"
    output = args.output_dir.resolve()
    output.mkdir(parents=True, exist_ok=True)
    derived = output / "DerivedData"
    endpoint = DATABASE if public else f"http://{host}:19866/v1"
    ats = {} if public else {"NSExceptionDomains": {host.lower(): {"NSExceptionAllowsInsecureHTTPLoads": True}}}
    extra = ["SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) CATS_DOGS_PUBLIC"] if public else []
    if args.allow_provisioning_updates:
        extra.append("-allowProvisioningUpdates")
        if udid:
            extra.append("-allowProvisioningDeviceRegistration")
    # The source is valid XML; its commented preprocessing guards surround Debug keys.
    source = plistlib.loads((IOS / "CatsAndDogs/Info.plist").read_bytes())
    if public:
        source.pop("NSLocalNetworkUsageDescription", None)
        source["CatsDogsLive"] = public_settings(public)
    permissions = {k: v for k, v in source.items()
                   if k.endswith("UsageDescription") or k == "NSLocationDefaultAccuracyReduced"}
    source.update(CFBundleDisplayName=label, UIFileSharingEnabled=not public,
                  LSSupportsOpeningDocumentsInPlace=not public, NSAppTransportSecurity=ats)
    info_path = output / "FullDeviceInfo.plist"
    info_path.write_bytes(plistlib.dumps(source))

    subprocess.run([
        "xcodebuild", "-quiet", "-jobs", "2", "-project", str(IOS / "CatsAndDogs.xcodeproj"),
        "-scheme", "CatsAndDogs", "-configuration", "Debug", "-destination",
        f"platform=iOS,id={udid}" if udid else "generic/platform=iOS",
        "-derivedDataPath", str(derived), f"INFOPLIST_FILE={info_path}", "INFOPLIST_PREPROCESS=NO",
        f"PRODUCT_BUNDLE_IDENTIFIER={bundle}", f"DEVELOPMENT_TEAM={args.team}",
        "CODE_SIGN_STYLE=Automatic", "CODE_SIGN_IDENTITY=Apple Development",
        f"MARKETING_VERSION={VERSION}", f"CURRENT_PROJECT_VERSION={BUILD}", f"CATS_DOGS_API_URL={endpoint}",
        *extra, "build",
    ], env=env, check=True)
    app = derived / "Build/Products/Debug-iphoneos/CatsAndDogs.app"
    info = plistlib.loads((app / "Info.plist").read_bytes())
    expected = dict(permissions, CFBundleIdentifier=bundle, CFBundleDisplayName=label,
                    CFBundleShortVersionString=VERSION, CFBundleVersion=BUILD, CATS_DOGS_API_URL=endpoint,
                    UIFileSharingEnabled=not public, LSSupportsOpeningDocumentsInPlace=not public, NSAppTransportSecurity=ats)
    if public:
        expected["CatsDogsLive"] = source["CatsDogsLive"]
        if "NSLocalNetworkUsageDescription" in info:
            raise SystemExit("The public signed app must not access the local service")
        executable = app / (info["CFBundleExecutable"] + ".debug.dylib")
        if not executable.exists():
            executable = app / info["CFBundleExecutable"]
        if b"liveRequest" not in executable.read_bytes():
            raise SystemExit("The public transport was not compiled into the app")
    for key, value in expected.items():
        if info.get(key) != value:
            raise SystemExit(f"unexpected value of {key} in the signed app")
    if (app / "SparkClient.json").exists():
        raise SystemExit("the full-service build unexpectedly contains Firebase test configuration")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    entitlements = plistlib.loads(subprocess.check_output(
        ["codesign", "-d", "--entitlements", ":-", str(app)], stderr=subprocess.DEVNULL))
    profile = plistlib.loads(subprocess.check_output(
        ["security", "cms", "-D", "-i", str(app / "embedded.mobileprovision")]))
    verify_development_profile(profile, entitlements, args.team, bundle, udid)

    ipa = output / ("catsdogs-Full-Public-Development.ipa" if public else "catsdogs-Full-Development.ipa")
    with TemporaryDirectory(dir=output) as temporary:
        payload = Path(temporary) / "Payload"
        payload.mkdir()
        subprocess.run(["ditto", str(app), str(payload / app.name)], check=True)
        archive = Path(temporary) / ipa.name
        subprocess.run(["ditto", "-c", "-k", "--keepParent", str(payload), str(archive)], check=True)
        archive.replace(ipa)
    print(f"{ipa}\n{label} {VERSION} ({BUILD})\n{endpoint}", flush=True)
    if args.device:
        subprocess.run(["xcrun", "devicectl", "device", "install", "app", "--device", args.device,
                        "--timeout", "60", str(app)], env=env, check=True)


if __name__ == "__main__":
    main()
