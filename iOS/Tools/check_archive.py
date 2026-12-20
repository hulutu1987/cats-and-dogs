#!/usr/bin/env python3
"""Inspect build settings or the application actually present inside an iOS archive."""
import argparse
from datetime import datetime, timezone
import ipaddress
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path
from urllib.parse import urlsplit

TEST_BUNDLES = {
    "com.example.catsdogs." + kind for kind in ("dev", "staging", "fulltest", "fullpublic")
}

def website(value, api=False):
    try:
        if not isinstance(value, str) or re.search(r"[\s\\\x00-\x1f\x7f]", value):
            return False
        u = urlsplit(value)
        host = (u.hostname or "").rstrip(".").lower()
        if (u.scheme != "https" or not host or u.username is not None or u.password is not None
                or u.query or u.fragment or u.port == 0 or "$(" in value
                or host in {"localhost","example.com","example.org","example.net"}
                or host.endswith((".localhost",".local",".internal",".test",".invalid",".example",".example.com",".example.net",".example.org"))):
            return False
        try:
            address = ipaddress.ip_address(host)
            if not address.is_global or address.is_multicast or "%" in host: return False
        except ValueError:
            # Reject malformed DNS names and noncanonical numeric IP spellings.
            ascii_host = host.encode("idna").decode("ascii")
            if ("." not in ascii_host or len(ascii_host) > 253 or ascii_host.split(".")[-1].isdigit()
                    or not all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", part)
                               for part in ascii_host.split("."))):
                return False
        return not api or u.path.rstrip("/") == "/v1"
    except (TypeError,ValueError):
        return False

def configuration(bundle, api, privacy, support, team):
    issues = []
    if not isinstance(bundle,str) or not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+",bundle) or bundle.lower().startswith("com.example.") or bundle.lower() in TEST_BUNDLES:
        issues.append("需要使用已获准分发的正式 App ID。")
    if not re.fullmatch(r"[A-Z0-9]{10}", team or ""):
        issues.append("需要核实并配置 cats&dogs 获授权的发行团队 Team ID。")
    if not website(api,api=True): issues.append("正式服务需要可公开访问的 HTTPS /v1 地址。")
    for name,value in (("隐私政策",privacy),("用户支持",support)):
        if value and not website(value): issues.append(name+"地址需要使用公开 HTTPS。")
    return issues

def info(p):
    with p.open("rb") as input_file: return plistlib.load(input_file)

def profile_issues(profile, team, app_id):
    issues = []
    rights = profile.get("Entitlements", {})
    if profile.get("ProvisionedDevices") or profile.get("ProvisionsAllDevices") or rights.get("get-task-allow"):
        issues.append("描述文件用于设备测试或企业分发，不能作为 App Store 分发证明。")
    if (not team or team not in profile.get("TeamIdentifier", []) or not app_id
            or rights.get("application-identifier") != app_id):
        issues.append("描述文件与签名的团队或应用标识不匹配。")
    expiry = profile.get("ExpirationDate")
    if not isinstance(expiry, datetime) or expiry.replace(tzinfo=timezone.utc) <= datetime.now(timezone.utc):
        issues.append("描述文件已过期或缺少有效期限。")
    return issues

def privacy_issues(manifest):
    issues = []
    if not any(entry.get("NSPrivacyAccessedAPIType") == "NSPrivacyAccessedAPICategoryUserDefaults"
               and "CA92.1" in entry.get("NSPrivacyAccessedAPITypeReasons", [])
               for entry in manifest.get("NSPrivacyAccessedAPITypes", [])):
        issues.append("缺少应用内读写 UserDefaults 使用的 CA92.1 原因声明。")
    entries = manifest.get("NSPrivacyCollectedDataTypes", [])
    if (manifest.get("NSPrivacyTracking") is not False or manifest.get("NSPrivacyTrackingDomains")
            or any(item.get("NSPrivacyCollectedDataTypeTracking") is not False for item in entries)):
        issues.append("隐私清单与当前不追踪用户的声明不一致。")
    required = {"EmailAddress", "UserID", "DeviceID", "CoarseLocation", "PhotosorVideos", "AudioData",
                "OtherUserContent", "CustomerSupport", "ProductInteraction"}
    declared = {entry.get("NSPrivacyCollectedDataType", "").removeprefix("NSPrivacyCollectedDataType")
                for entry in entries if entry.get("NSPrivacyCollectedDataTypePurposes")}
    if required - declared:
        issues.append("隐私清单缺少当前功能涉及的数据类型或用途 " + ", ".join(sorted(required - declared)))
    return issues

def archive(path):
    root = info(path/"Info.plist")
    name = root.get("ApplicationProperties",{}).get("ApplicationPath","")
    app = (path/"Products"/name).resolve()
    if (not name or not app.is_relative_to((path/"Products").resolve()) or app.suffix!=".app"
            or not (app/"Info.plist").is_file()): raise ValueError("归档中没有 iOS 应用。")
    p = info(app/"Info.plist")
    env = subprocess.run(["codesign","-d","--entitlements",":-",str(app)],capture_output=True)
    entitlements = plistlib.loads(env.stdout) if env.stdout.strip().startswith((b"<?xml",b"bplist")) else {}
    team = entitlements.get("com.apple.developer.team-identifier","")
    checks = configuration(p.get("CFBundleIdentifier"),p.get("CATS_DOGS_API_URL",""),
                           p.get("CatsDogsPrivacyURL",""),p.get("CatsDogsSupportURL",""),team)
    # Older App IDs can have a distinct seed prefix even on the original team.
    prefix, _, signed_bundle = entitlements.get("application-identifier","").partition(".")
    if (not team or entitlements.get("get-task-allow") or not re.fullmatch(r"[A-Z0-9]{10}",prefix)
            or signed_bundle != p.get("CFBundleIdentifier","")):
        checks.append("当前产物尚无对应 App ID 的最终分发签名。")
    elif subprocess.run(["codesign","--verify","--strict",str(app)],capture_output=True).returncode:
        checks.append("归档的代码签名完整性检查失败。")
    profile = app / "embedded.mobileprovision"
    if profile.is_file():
        decoded = subprocess.run(["security","cms","-D","-i",str(profile)],capture_output=True)
        if decoded.returncode:
            checks.append("内嵌描述文件无法解析。")
        else:
            checks.extend(profile_issues(plistlib.loads(decoded.stdout), team, entitlements.get("application-identifier")))
    if team and entitlements.get("aps-environment")!="production": checks.append("请在最终分发签名中核对 production APNs 权限。")
    required = ("NSPhotoLibraryAddUsageDescription","NSCameraUsageDescription","NSMicrophoneUsageDescription","NSSpeechRecognitionUsageDescription","NSLocationWhenInUseUsageDescription")
    if any(not p.get(k) for k in required): checks.append("权限用途描述不完整。")
    if p.get("NSAppTransportSecurity",{}).get("NSAllowsArbitraryLoads") or p.get("NSAppTransportSecurity",{}).get("NSAllowsLocalNetworking"):
        checks.append("正式应用包含开发网络例外。")
    if p.get("SKIncludeConsumableInAppPurchaseHistory"):
        checks.append("请移除已停用的消耗型内购历史设置。")
    if any(item.suffix.lower() in {".storekit",".xctest"} or item.name.lower() == "sparkclient.json"
           for item in app.rglob("*")):
        checks.append("正式应用中包含 StoreKit、XCTest 或 Firebase 测试资源。")
    if not (app/"PrivacyInfo.xcprivacy").is_file(): checks.append("缺少随包隐私清单。")
    else: checks.extend(privacy_issues(info(app/"PrivacyInfo.xcprivacy")))
    if not (app/"Assets.car").is_file() or not p.get("CFBundleIcons",{}).get("CFBundlePrimaryIcon",{}).get("CFBundleIconName"): checks.append("缺少主屏幕图标。")
    if p.get("CFBundleSupportedPlatforms")!=["iPhoneOS"]: checks.append("归档目标必须是 iPhoneOS。")
    sdk = str(p.get("DTSDKName",""))
    if not re.match(r"iphoneos(?:2[6-9]|[3-9][0-9])\.",sdk): checks.append("SDK 未达到当前 iOS 26 最低要求。")
    print(f'{p.get("CFBundleDisplayName","")} {p.get("CFBundleShortVersionString","")} ({p.get("CFBundleVersion","")}) · {sdk} · iOS {p.get("MinimumOSVersion","")}+')
    return checks

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive",nargs="?",type=Path)
    args=parser.parse_args()
    try:
        if args.archive:
            issues = archive(args.archive)
        else:
            e=os.environ
            issues=configuration(e.get("PRODUCT_BUNDLE_IDENTIFIER"),e.get("CATS_DOGS_API_URL",""),
                                 e.get("CATS_DOGS_PRIVACY_URL",""),e.get("CATS_DOGS_SUPPORT_URL",""),e.get("DEVELOPMENT_TEAM",""))
        for issue in issues: print("error: "+issue,file=sys.stderr)
        return int(bool(issues))
    except (OSError,ValueError,plistlib.InvalidFileException) as err:
        print("error: 无法检查归档。",err,file=sys.stderr)
        return 2

if __name__=="__main__": raise SystemExit(main())
