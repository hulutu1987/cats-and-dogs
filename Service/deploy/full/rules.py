#!/usr/bin/env python3
"""Emit invite-only Realtime Database rules. Prefer uid=... after test registration.

Usage: python3 rules.py email=test@example.com uid=anotherFirebaseUser > database.rules.json
Email invitations only check the Authentication claim, not who owns the inbox.
The private /approved/image value must be provisioned separately by an admin.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys


def invitation(spec):
    kind, _, value = spec.partition("=")
    patterns = {"email": r"[a-zA-Z0-9._+%-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,63}", "uid": r"[A-Za-z0-9_-]{1,128}"}
    if kind not in patterns or len(value) > 254 or not re.fullmatch(patterns[kind], value):
        raise ValueError("Expected uid=FirebaseUserId or email=test@example.com")
    claim = "auth.uid" if kind == "uid" else "auth.token.email"
    return f"{claim} === '{value}'"


def one_of(expr, values):
    return "(" + " || ".join(f"{expr} === '{v}'" for v in values.split()) + ")"


def valid_id(expr):
    return f"{expr}.length === 16 && {expr}.matches(/^[1-9][0-9]+$/)"


def rules(invites):
    clauses = sorted(set(invitation(spec) for spec in invites))
    if not clauses:
        raise ValueError("An invitation is required")
    invited = "auth != null && (" + " || ".join(clauses) + ")"
    create = f"{invited} && !data.exists() && newData.exists() && {valid_id('$id')}"
    events = "root.child('live/events')"
    # At /live/{events,media}/$id, these snapshots include both sides of a multi-path
    # PATCH. All other checks still use the previously committed root, including
    # invitations, the approved image, ownership and reply targets.
    sibling = "newData.parent().parent()"
    media_after = f"{sibling}.child('media').child($id)"
    event_after = f"{sibling}.child('events').child($id)"
    target = f"{events}.child(newData.child('target').val())"
    parent = f"{events}.child(newData.child('parentId').val())"
    is_post = one_of(target + ".child('op').val()", "post repost")
    is_comment = target + ".child('op').val() === 'comment'"
    same_thread = f"{parent}.child('op').val() === 'comment' && {parent}.child('target').val() === newData.child('target').val()"
    recipient = f"{events}.child({target}.child('target').val()).child('uid').val()"
    reply_owner = f"{events}.child({target}.child('parentId').val()).child('uid').val()"
    notice = (one_of(target + ".child('op').val()", "comment vote repost")
              + f" && {target}.child('uid').val() !== auth.uid"
              + f" && {target}.child('value').val() !== 0"
              + f" && ({recipient} === auth.uid || ({target}.hasChild('parentId') && {reply_owner} === auth.uid))")
    def approved_sample(kind, expr="newData.val()"):
        values = [f"root.child('approved/{kind}').val()"]
        values += [f"root.child('approved/{kind}s/{i}').val()" for i in range(9)]
        return "(" + " || ".join(f"{expr} === {item}" for item in values) + ")"

    base64_text = r"/^[A-Za-z0-9+\/]+=?=?$/"
    # ftypM4A major brand at offset 4. This checks the container prefix only.
    audio = r"/^AAAA[A-Za-z0-9+\/]GZ0eXBNNEEg[A-Za-z0-9+\/]+=?=?$/"
    has_text = r"(newData.child('text').isString() && newData.child('text').val().replace(' ', '').replace('\n','').replace('\r','').replace('\t','').length > 0)"
    body = f"({has_text} || newData.hasChild('blob'))"
    needs_target = "newData.child('target').isString() && "
    # Every new publication points at a unique server-timed slot. The paired
    # index rule below prevents reuse within the same UTC day / Monday week.
    slot = "newData.child('slot').val()"
    op_name = "newData.child('op').val()"
    kind = "newData.child('kind').val()"
    claim = (f"(({kind} === 'standard' && {one_of(slot, 's1 s2 s3')}) || "
             f"({kind} === 'long' && {slot} === 'w' && {op_name} === 'post'))"
             f" && {sibling}.child('limits').child(auth.uid).child({slot}).val() === $id"
             f" && (!newData.hasChild('requestId') || {sibling}.child('receipts').child(auth.uid)"
             f".child({op_name}).child(newData.child('requestId').val()).val() === $id)")
    new_name = "newData.child('name').val().toLowerCase()"
    old_handle = "root.child('live/handles').child(auth.uid)"
    old_name = f"{events}.child({old_handle}.val()).child('name').val().toLowerCase()"
    profile_claim = (f"newData.child('name').isString() && {sibling}.child('handles').child(auth.uid).val() === $id"
                     f" && {sibling}.child('names').child({new_name}).val() === auth.uid"
                     f" && (!{old_handle}.exists() || {old_name} === {new_name} || "
                     f"!{sibling}.child('names').child({old_name}).exists())")
    peer = "newData.child('target').val()"
    def no_block(a, b):
        ref = f"root.child('live/blocks').child({a}).child({b})"
        return f"(!{ref}.exists() || {events}.child({ref}.val()).child('value').val() === 0)"
    def permitted(actor):
        return no_block("auth.uid", actor) + " && " + no_block(actor, "auth.uid")
    parent_allowed = permitted(parent + ".child('uid').val()")
    interaction = permitted(target + ".child('uid').val()")
    direct = needs_target + f"{peer} !== auth.uid && newData.hasChild('value')"
    # A gallery event names scalar slots m0..m8. Each slot either uploads an
    # approved byte string in the same transaction, or keeps an attachment by
    # index from the author's immediately preceding edition.
    article = f"({kind} === 'long' || ({op_name} === 'edit' && {target}.child('kind').val() === 'long'))"
    header = ("newData.hasChildren(['articleTitle','articleLead','m0'])"
              f" && {has_text} && newData.child('m0').val() !== 'video'"
              " && newData.child('layout').val() === 'stack' && newData.child('placement').val() === 'after'")
    article_shape = (f"({article} ? ({header}) : (!newData.hasChild('articleTitle') && !newData.hasChild('articleLead')))")
    gallery_shape = ("(!newData.hasChild('m0') || (!newData.hasChild('blob') && !newData.hasChild('imageRef')"
                     " && !newData.hasChild('clearMedia')))")
    operations = {
        "profile": profile_claim,
        "post": f"({body} || newData.hasChild('imageRef') || newData.hasChild('m0')) && {claim}",
        "comment": needs_target + f"{is_post} && {body} && {interaction} && (!newData.hasChild('parentId') || ({same_thread} && {parent_allowed}))",
        "vote": needs_target + f"({is_post} || {is_comment}) && {interaction} && newData.hasChild('value')",
        "follow": direct + " && " + permitted(peer),
        "block": direct + f" && {sibling}.child('blocks').child(auth.uid).child({peer}).val() === $id",
        "view": needs_target + is_post + " && " + interaction,
        "read": needs_target + notice,
        "repost": needs_target + is_post + " && " + claim + " && " + interaction,
        "edit": needs_target + f"{target}.child('op').val() === 'post' && {target}.child('uid').val() === auth.uid"
                f" && newData.hasChild('version') && ({has_text} || newData.hasChild('m0') || (!newData.hasChild('clearMedia')"
                f" && ({target}.child('blob').val() === 'image' || {target}.hasChild('imageRef'))))",
    }
    dispatch = " || ".join(f"(newData.child('op').val() === '{key}' && {condition})" for key, condition in operations.items())
    op = "newData.parent().child('op').val()"
    val = "newData.val()"
    plain = "newData.getPriority() === null"
    def field(test, ops=None):
        guard = one_of(op, ops) + " && " if ops else ""
        return {".validate": f"{plain} && {guard}({test})"}

    def string(n):
        return f"newData.isString() && newData.val().length <= {n}"

    # A preset identifier or a single, bounded JPEG crop. A rules engine
    # can check the envelope, not decode pixels. Keep this permission local
    # to the author's authenticated profile, separate from post media.
    avatar = (string(65541) + r" && (newData.val() === '' || newData.val().matches(/^(cat|dog)_(0[1-9]|10)$/)"
              r" || (newData.val().length > 405 && newData.val().length % 4 === 1"
              r" && newData.val().matches(/^jpeg:\/9j\/[A-Za-z0-9+\/]+([Pfv\/]\/Z|\/2Q==|\/9k=)$/)))")

    origin = string(80) + r" && !newData.val().contains('\n') && !newData.val().contains('\r') && !newData.val().contains('\t')"
    media_matches = (
        f"{media_after}.isString() && ("
        f"(newData.child('blob').val() === 'image' && {approved_sample('image', media_after+'.val()')}) || "
        f"(newData.child('blob').val() === 'audio' && {media_after}.val().matches({audio})))"
    )
    # A reference may reuse a committed original, never a new sibling in the
    # same PATCH. The media read stays on the original post's existing path.
    source = f"{events}.child({val})"
    original = f"root.child('live/media').child({val})"
    direct_image = (
        f"newData.isString() && {valid_id(val)} && {val} !== $id"
        f" && {source}.child('op').val() === 'post' && {source}.child('blob').val() === 'image'"
        f" && !{source}.hasChild('imageRef') && {original}.isString() && {approved_sample('image', original+'.val()')}"
    )
    event = {
        ".write": create,
        ".validate": f"{plain} && newData.hasChildren(['uid','created','op']) && ({dispatch})"
                     f" && {article_shape} && {gallery_shape}"
                     f" && (!newData.hasChild('blob') || ({media_matches}))"
                     f" && (!newData.hasChild('imageRef') || (!newData.hasChild('blob') && !{media_after}.exists()))",
        "uid": field("newData.isString() && newData.val() === auth.uid"),
        "created": field("newData.isNumber() && newData.val() === now"),
        "op": field("newData.isString()"),
        "name": field(string(40) + r" && newData.val().length > 0 && !newData.val().contains('/')"
                      r" && !newData.val().beginsWith(' ') && !newData.val().endsWith(' ') && !newData.val().contains('  ')", "profile"),
        "bio": field(string(300), "profile"),
        "avatar": field(avatar, "profile"),
        "city": field(string(60) + r" && !newData.val().contains('\r') && !newData.val().contains('\n') && !newData.val().contains('\t')", "profile"),
        "website": field(string(200) + r" && (newData.val() === '' || newData.val().matches(/^https:\/\/[a-zA-Z0-9][a-zA-Z0-9.-]*(:[0-9]{1,5})?([\/?#][^ ]*)?$/))", "profile"),
        "kind": field(one_of(val, "standard long"), "post repost"),
        "slot": field(one_of(val, "s1 s2 s3 w"), "post repost"),
        "text": field(string(20000) + f" && ({op} !== 'comment' || {val}.length <= 1000)"
                      f" && ({val}.length <= 3000 || newData.parent().child('kind').val() === 'long'"
                      f" || ({op} === 'edit' && {events}.child(newData.parent().child('target').val()).child('kind').val() === 'long'))",
                      "post comment repost edit"),
        "deviceModel": field(origin, "post repost"),
        "locationCity": field(origin, "post repost"),
        "layout": field(one_of(val, "grid grid4 grid6 grid9 horizontal stack"), "post repost edit"),
        "articleTitle": field(origin + r" && newData.val().replace(' ', '').length > 0", "post edit"),
        "articleLead": field(string(240) + r" && newData.val().replace(' ', '').replace('\n','').replace('\r','').replace('\t','').length > 0", "post edit"),
        "clearMedia": field("newData.val() === true", "edit"),
        "placement": field(one_of(val, "before after"), "post repost edit"),
        "target": field(f"newData.isString() && (({op} === 'follow' || {op} === 'block') ? (newData.val().length <= 128 && newData.val().matches(/^[A-Za-z0-9_-]+$/)) : ({valid_id(val)}))", "comment vote follow block view read repost edit"),
        "parentId": field("newData.isString() && " + valid_id(val), "comment"),
        "value": field(f"newData.isNumber() && ({val} === 0 || {val} === 1 || ({op} === 'vote' && {val} === -1))", "vote follow block"),
        "version": field(f"newData.isNumber() && {val} > 0 && {val} % 1 === 0", "edit"),
        "requestId": field(string(80) + r" && newData.val().matches(/^[a-zA-Z0-9_-]+$/)"),
        "blob": field(f"({op} === 'post' && {val} === 'image') || ({op} === 'comment' && {val} === 'audio')"),
        "imageRef": field(direct_image, "post"),
        "$other": {".validate": False},
    }
    # Non-cover paragraph positions are present exactly for long posts. Requiring
    # each predecessor excludes sparse or out-of-order slot keys.
    for i in range(9):
        uploaded = f"newData.parent().parent().parent().child('gallery').child($id).child('{i}')"
        upload = f"({one_of(val, 'image video')} && {uploaded}.isString())"
        retain = f"({op} === 'edit' && newData.isString() && {val}.matches(/^keep[0-8]$/))"
        check = f"({upload} || {retain})"
        if i:
            check += (f" && newData.parent().hasChild('m{i-1}')"
                      f" && newData.parent().hasChild('p{i}') === newData.parent().hasChild('articleTitle')")
            event["p"+str(i)] = field(f"newData.parent().hasChildren(['m{i}','articleTitle'])"
                                      f" && newData.isNumber() && {val}%1 === 0 && {val} >= 0 && {val} <= 20001", "post edit")
        event["m"+str(i)] = field(check, "post edit")
    # No media may be staged, overwritten or appended to a committed gallery.
    # The private list holds the exact bytes approved by an operator, by kind.
    owner_event = "newData.parent().parent().parent().child('events').child($id)"
    slot_kind = owner_event + ".child('m' + $slot).val()"
    gallery = {
        ".write": f"{create} && !{events}.child($id).exists() && $slot.matches(/^[0-8]$/)"
                  f" && {owner_event}.child('uid').val() === auth.uid",
        ".read": f"{invited} && $slot.matches(/^[0-8]$/) && "
                 + one_of(events + ".child($id).child('m' + $slot).val()", "image video"),
        ".validate": f"{plain} && {string(699052)} && {val}.length > 0 && {val}.length % 4 === 0"
                     f" && ({val}.length < 699052 || {val}.endsWith('=')) && {val}.matches({base64_text})"
                     f" && (({slot_kind} === 'image' && {approved_sample('image')})"
                     f" || ({slot_kind} === 'video' && {approved_sample('video')}))",
    }
    blob = {
        ".write": f"{create} && !{events}.child($id).exists()",
        ".read": f"{invited} && " + one_of(events + ".child($id).child('blob').val()", "image audio"),
        # Allow a legacy first PUT only while there is no event. If the same
        # PATCH creates this event, it must reference this attachment.
        ".validate": f"{plain} && (!{event_after}.exists() || {event_after}.hasChild('blob'))"
                     f" && {string(699052)} && {val}.length > 0 && {val}.length % 4 === 0"
                     f" && (({approved_sample('image')} && {val}.matches({base64_text})) || {val}.matches({audio}))",
    }
    # All pointers must refer to a brand-new validated event of the same
    # owner in this atomic PATCH. Deletions skip .validate, so reject them in .write.
    def pointer(depth, match, extra="true"):
        path = "newData" + ".parent()" * depth
        linked = path + ".child('events').child(newData.val())"
        owner = " && auth.uid === $owner" if depth >= 3 else ""
        return {
            ".write": f"{invited}{owner} && newData.exists() && ({extra})",
            ".validate": f"{plain} && newData.isString() && {valid_id(val)} && !{events}.child({val}).exists()"
                         f" && {linked}.child('uid').val() === auth.uid && ({match.replace('@', linked)})",
        }
    prior_time = events + ".child(data.val()).child('created').val()"
    elapsed = (f"!data.exists() || {prior_time} < ($slot === 'w' ? "
               "now - ((now + 259200000) % 604800000) : now - (now % 86400000))")
    limit_rule = pointer(3, "@.child('slot').val() === $slot", elapsed)
    handle = pointer(2, "@.child('op').val() === 'profile'")
    handle[".write"] += " && $owner === auth.uid"
    own_after = sibling + ".child('handles').child(auth.uid).val()"
    after_name = f"{sibling}.child('events').child({own_after}).child('name').val().toLowerCase()"
    name_rule = {
        ".write": f"{invited} && (!data.exists() || data.val() === auth.uid) && "
                  f"((newData.val() === auth.uid && $name === {after_name}) || "
                  f"(!newData.exists() && data.val() === auth.uid && $name !== {after_name}))",
        ".validate": plain,
    }
    receipt = pointer(4, "@.child('op').val() === $op && @.child('requestId').val() === $request",
                      "!data.exists() && ($op === 'post' || $op === 'repost')")
    block = pointer(3, "@.child('op').val() === 'block' && @.child('target').val() === $peer")
    # An explicit export lives outside all subscriptions. Never grant a read
    # on /live, the shares collection, profile records or the media store.
    shared_path = "newData.child"
    ref = lambda key: f"{events}.child({shared_path}('{key}').val())"
    src, row, edition = ref("source"), ref("post"), ref("edition")
    author = lambda e: f"{events}.child(root.child('live/handles').child({e}.child('uid').val()).val()).child('name').val()"
    original = "newData.child('source').val()"
    repost = f"newData.child('post').val() !== {original}"
    allowed = " && ".join([
        f"{src}.child('op').val() === 'post'",
        permitted(src + ".child('uid').val()"),
        permitted(row + ".child('uid').val()"),
        f"(!({repost}) || ({row}.child('op').val() === 'repost' && {row}.child('target').val() === {original}))",
        f"(newData.child('edition').val() === {original} || ({edition}.child('op').val() === 'edit' && "
        f"{edition}.child('uid').val() === {src}.child('uid').val() && {edition}.child('target').val() === {original}))",
        f"newData.child('name').val() === {author(src)}",
        f"newData.child('created').val() === {src}.child('created').val()",
        f"(newData.child('text').val() === {edition}.child('text').val() || (!{edition}.hasChild('text') && newData.child('text').val() === ''))",
        f"newData.child('title').val() === {edition}.child('articleTitle').val()",
        f"newData.child('lead').val() === {edition}.child('articleLead').val()",
        f"(({repost}) ? (newData.child('by').val() === {author(row)} && "
        f"(newData.child('note').val() === {row}.child('text').val() || (!{row}.hasChild('text') && newData.child('note').val() === ''))) "
        ": (!newData.hasChild('by') && !newData.hasChild('note')))",
    ])
    # An image derivative can accompany a post that contains a photograph.
    # Event-only edits can keep media from the preceding edition.
    photo = " || ".join(
        [f"{src}.child('blob').val() === 'image'", f"{src}.hasChild('imageRef')"] +
        [f"{event}.child('m{i}').val() === 'image'" for event in (src, edition) for i in range(9)] +
        [f"({edition}.child('m{i}').isString() && {edition}.child('m{i}').val().beginsWith('keep'))" for i in range(9)])
    allowed += f" && (!newData.hasChild('cover') || (!{edition}.hasChild('clearMedia') && ({photo})))"
    export = {
        ".read": "$token.matches(/^[a-f0-9]{32}$/) && data.exists()",
        ".write": f"{invited} && !data.exists() && newData.exists() && $token.matches(/^[a-f0-9]{{32}}$/)",
        ".validate": "newData.hasChildren(['post','source','edition','name','created','text']) && " + allowed,
        **{k: {".validate": "newData.isString() && " + valid_id("newData.val()")} for k in ("post", "source", "edition")},
        **{k: {".validate": "newData.isString()"} for k in ("text", "name", "by", "note", "title", "lead")},
        "created": {".validate": "newData.isNumber()"},
        "cover": {".validate": r"newData.isString() && newData.val().length <= 174764 && newData.val().matches(/^\/9j\/[a-zA-Z0-9+\/]+=?=?$/)"},
        "$other": {".validate": False},
    }
    return {"rules": {".read": False, ".write": False, "live": {
        "limits": {"$owner": {"$slot": limit_rule}}, "handles": {"$owner": handle},
        "names": {"$name": name_rule}, "blocks": {"$owner": {"$peer": block}},
        "receipts": {"$owner": {"$op": {"$request": receipt}}},
        "events": {".read": invited, "$id": event}, "media": {"$id": blob},
        "gallery": {"$id": {"$slot": gallery}}, "shared": {"$token": export}
    }}}


def inherit_invites(document):
    """Offline-only upgrade of a previously generated invitation policy."""
    try:
        acl = document["rules"]["live"]["events"][".read"]
        if not isinstance(acl, str) or not acl.startswith("auth != null && (") or not acl.endswith(")"):
            raise ValueError
        entries = acl[len("auth != null && ("):-1].split(" || ")
        specs = []
        for entry in entries:
            match = re.fullmatch(r"auth\.(uid|token\.email) === '([^']+)'", entry)
            if not match:
                raise ValueError
            specs.append(("uid=" if match[1]=="uid" else "email=")+match[2])
        result = rules(specs)
        if result["rules"]["live"]["events"][".read"] != acl:
            raise ValueError
        if document == result:
            return result
        previous = json.loads(json.dumps(result))
        del previous["rules"]["live"]["events"]["$id"]["avatar"]
        if document == previous:
            return result
        del previous["rules"]["live"]["shared"]
        if document == previous:
            return result
        # Fingerprint only the fixed pre-gallery template, with the complete
        # dynamic invitation expression removed from all nine gates. Refuse
        # to silently discard an operator's custom restrictions.
        canonical = json.dumps(document, sort_keys=True, separators=(",",":"))
        shape = canonical.replace(acl, "<invited>")
        if (canonical.count(acl) != 9 or hashlib.sha256(shape.encode()).hexdigest() !=
                "8a28bda97e32f7dfbff6b3c746403285f3b5f94a226c0f43bad5b79d7aaca779"):
            raise ValueError
        return result
    except (KeyError, TypeError, ValueError):
        raise ValueError("Unknown or modified rule template. Review the previous policy manually.") from None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("invites", nargs="*", metavar="uid=ID|email=ADDRESS")
    parser.add_argument("--inherit-invites", type=Path, metavar="RULES", help="Read invitations from an offline rule backup")
    args = parser.parse_args()
    if args.inherit_invites and args.invites:
        parser.error("Do not combine an inherited policy and explicit invitations")
    try:
        if args.inherit_invites:
            document = inherit_invites(json.loads(args.inherit_invites.read_text(encoding="utf-8")))
        else:
            document = rules(args.invites)
    except (OSError, ValueError) as exc:
        parser.error(str(exc))
    json.dump(document, sys.stdout, indent=2)
    print()


if __name__ == "__main__":
    main()
