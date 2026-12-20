#!/usr/bin/env python3
"""Check an existing export, or make a local, read-only-from-device draft backup.

This utility contains no upload, install, reset or delete operation. It writes only
inside a new directory on the Mac. Treat that directory as private user data.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import subprocess
import uuid

APP = "com.example.catsdogs.fullpublic"
EDITOR = "Library/Application Support/post-editor"


def inventory(data):
    if "files" in data:
        rows = data["files"]
    else:
        rows = [dict(relativePath=row["relativePath"], **row["metadata"])
                for row in data["result"]["files"] if not row["resources"]["isDirectory"]]
    result = {}
    for row in rows:
        name = row["relativePath"]
        if Path(name).is_absolute() or ".." in Path(name).parts or name in result:
            raise ValueError("清单中存在无效或重复路径")
        result[name] = (row["size"], row.get("lastModDate"), row.get("sha256"))
    if not result:
        raise ValueError("没有文件可核对，不能确认备份")
    return result


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for part in iter(lambda: stream.read(65536), b""):
            h.update(part)
    return h.hexdigest()


def verify(root, expected):
    # Match either an editor directory or an export containing its parent folders.
    if not root.is_dir():
        raise ValueError("未找到副本目录")
    index = {Path(name).name for name in expected}
    candidates = {}
    for path in root.rglob("*"):
        if path.name in index and not path.is_symlink() and path.is_file():
            key = "/".join(path.parts[-2:])
            if key in expected:
                if key in candidates:
                    raise ValueError("发现多个版本，请逐个核对")
                candidates[key] = path
    usable = {key:path for key,path in candidates.items() if path.stat().st_size == expected[key][0]}
    if len(usable) != len(expected):
        raise ValueError(f"名称和大小匹配 {len(usable)}/{len(expected)}，不能确认完整副本")
    manifests = 0
    rows = []
    for key, path in sorted(usable.items()):
        size, stamp, prior = expected[key]
        sha = digest(path)
        if prior and prior != sha:
            raise ValueError("文件摘要不一致")
        if path.suffix == ".plist":
            value = plistlib.loads(path.read_bytes())
            if value.get("id") != path.stem or not isinstance(value.get("text"), str):
                raise ValueError("草稿清单结构不匹配")
            uuid.UUID(path.stem)
            for item in value["attachments"]:
                if item.get("remote") is not None:
                    continue
                uuid.UUID(item["id"])
                local = path.with_name(path.stem + "." + item["id"] + ".media")
                if usable.get("/".join(local.parts[-2:])) != local or local.stat().st_size != item["byteCount"]:
                    raise ValueError("有附件缺失或大小不匹配")
            manifests += 1
        rows.append(dict(relativePath=key, size=size, lastModDate=stamp, sha256=sha))
    if not manifests:
        raise ValueError("没有可读的草稿清单")
    return dict(files=rows, manifests=manifests, comparedExistingHashes=all(x[2] for x in expected.values()))


def backup(device, folder, app=APP):
    folder.mkdir(mode=0o700, parents=True, exist_ok=False)
    base = ["xcrun", "devicectl", "device"]
    domain = ["--device", device, "--domain-type", "appDataContainer", "--domain-identifier", app]
    def listing(label):
        dest = folder / (label + ".json")
        subprocess.run(base + ["info", "files"] + domain +
                       ["--subdirectory", EDITOR, "--json-output", str(dest)],
                       check=True, stdout=subprocess.DEVNULL)
        return inventory(json.loads(dest.read_text()))
    before = listing("before")
    dest = folder / "editor"
    dest.mkdir(mode=0o700)
    subprocess.run(base + ["copy", "from"] + domain +
                   ["--source", EDITOR, "--destination", str(dest)],
                   check=True, stdout=subprocess.DEVNULL)
    if listing("after") != before:
        raise ValueError("导出期间手机文件发生变化，未验证")
    result = verify(dest, before)
    with (folder / "verified.json").open("x") as f:
        json.dump(result, f, indent=2)
    return result


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--device", help="从设备导出到新的本机目录")
    mode.add_argument("--inventory", type=Path, help="使用清单核对已有副本，不连接设备")
    parser.add_argument("--bundle-id", default=APP, help="要备份的开发包标识符")
    parser.add_argument("directory", type=Path)
    args = parser.parse_args()
    try:
        if args.device:
            checked = backup(args.device, args.directory, args.bundle_id)
        else:
            checked = verify(args.directory, inventory(json.loads(args.inventory.read_text())))
        print("可读草稿", checked["manifests"], "文件", len(checked["files"]))
        if not checked["comparedExistingHashes"]:
            print("原记录无内容摘要，仅核对了路径、大小和草稿结构")
    except (ValueError, OSError, KeyError, TypeError, plistlib.InvalidFileException,
            subprocess.CalledProcessError) as error:
        raise SystemExit(f"核验未通过。{error}")
