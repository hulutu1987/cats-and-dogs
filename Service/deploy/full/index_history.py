"""Derive the one-time atomic indexes from an exported pre-quota /live snapshot.

Run offline. Apply the emitted object only as a PATCH under /live during a
coordinated rollout. It contains personal data, never commit either file.
"""
import json
import re
import sys

DAY_MS = 86_400_000


def indexes(room):
    if set(room) - {"events", "media"}:
        raise ValueError("An existing index or an unknown path would be overwritten")
    handles, names, claims, by_period, receipts, blocks = {}, {}, {}, {}, {}, {}
    events = room["events"]
    for key in sorted(events, key=lambda k: (events[k]["created"], k)):
        e = events[key]
        owner, op = e["uid"], e["op"]
        if not re.fullmatch(r"[1-9][0-9]{15}", key) or not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", owner):
            raise ValueError("Unexpected identity or event key")
        if op == "profile":
            handles[owner] = key
        elif op == "block":
            blocks.setdefault(owner, {})[e["target"]] = key
        elif op in ("post", "repost"):
            request = e.get("requestId")
            if request:
                if not re.fullmatch(r"[a-zA-Z0-9_-]{1,80}", request):
                    raise ValueError("Historical request id requires manual mapping")
                previous = receipts.setdefault(owner, {}).setdefault(op, {})
                if request in previous:
                    continue
                previous[request] = key
            day = e["created"] // DAY_MS
            long = e.get("kind") == "long"
            period = ("long", (day + 3) // 7) if long else ("standard", day)
            pos = by_period.get((owner, period), 0) + 1
            by_period[owner, period] = pos
            # Extra historical publications remain readable. Excess grants do not carry over.
            slot = "w" if long else "s" + str(min(pos, 3))
            claims.setdefault(owner, {})[slot] = key
    for owner, key in handles.items():
        name = events[key]["name"].lower()
        if name in names or not name or re.search(r"[.#$\[\]/\x00-\x1f\x7f]", name):
            raise ValueError("An existing nickname needs resolution; no user was changed")
        names[name] = owner
    return {k: v for k, v in dict(handles=handles, names=names, limits=claims,
                                  receipts=receipts, blocks=blocks).items() if v}


if __name__ == "__main__":
    json.dump(indexes(json.load(sys.stdin)), sys.stdout, ensure_ascii=False)
