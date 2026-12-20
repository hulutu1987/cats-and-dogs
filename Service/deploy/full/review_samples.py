#!/usr/bin/env python3
"""Build an offline, partial approval proposal for the invitation-only room.

Never connects to Firebase. Require human review before adding the exact approved
bytes to an unoccupied child of /approved. Keep the output out of source control.
"""
import argparse
import base64
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from media import prepare_upload
from storage import ApiError


def sample(slot, path):
    if slot not in {f"{kind}s/{n}" for kind in ("image","video") for n in range(9)}:
        raise ValueError("Expected images/0..8 or videos/0..8")
    if not path.is_file() or not 0 < path.stat().st_size <= 512*1024:
        raise ValueError("Sample must be a local file between 1 byte and 512 KiB")
    kind = "image" if slot.startswith("images/") else "video"
    encoded = base64.b64encode(path.read_bytes()).decode("ascii")
    inspected = prepare_upload({kind+"Base64":encoded},"post")
    if inspected.ai_label:
        raise ValueError("Generated media cannot be approved")
    # Never include private metadata or publish the input verbatim by default.
    # Reviewers must share the exact sanitized sample with the device testers.
    if not 0 < len(inspected.data) <= 512*1024:
        raise ValueError("Sanitized sample exceeds 512 KiB")
    return base64.b64encode(inspected.data).decode("ascii")


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("samples",nargs="+",metavar="images/0=PATH|videos/0=PATH")
    args=parser.parse_args()
    proposed={}
    for spec in args.samples:
        key,sep,filename=spec.partition("=")
        if not sep or key in proposed:
            parser.error("Each sample needs a separate slot")
        try:
            proposed[key]=sample(key,Path(filename))
        except (ValueError, OSError, ApiError) as error:
            parser.error(str(error))
    json.dump(proposed,sys.stdout)
    print()


if __name__=="__main__":
    main()
