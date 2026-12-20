#!/usr/bin/env python3
"""Embed the public Firebase client settings in the online test installation."""
import json
from pathlib import Path
import re
import sys

try:
    source, target = map(Path, sys.argv[1:])
    config = json.loads(source.read_text())
    project = config["projectId"]
    key = config["apiKey"]
    if project != "catsdogs-text-example" or not re.fullmatch(r"AIza[A-Za-z0-9_-]{35}", key):
        raise ValueError("Firebase 项目或公共客户端配置无效。")
    target.parent.mkdir(parents=True, exist_ok=True)
    contents = json.dumps({"projectId": project, "apiKey": key}, separators=(",", ":"))
    if not target.is_file() or target.read_text() != contents:
        target.write_text(contents)
except (KeyError, TypeError, ValueError, OSError) as exc:
    print("error: 无法准备 Firebase 线上测试客户端配置。", file=sys.stderr)
    sys.exit(1)
