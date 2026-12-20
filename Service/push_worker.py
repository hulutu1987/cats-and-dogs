#!/usr/bin/env python3
"""Deliver staged post-interaction notifications through the optional Node provider."""
import argparse
import json
import os
import select
from pathlib import Path
import secrets
import subprocess
import time

from api import fetch_notification
from server import DEFAULT_DB
from storage import connect, now


def claim(db):
    """Lease a pending row, dropping items invalidated since the event was written."""
    db.execute("BEGIN IMMEDIATE")
    try:
        while True:
            ts = now()
            row = db.execute("""
                SELECT q.id,q.notification,q.registration,q.attempts,r.platform,r.device_token,s.user_id,s.expires
                FROM push_outbox q JOIN push_registrations r ON r.id=q.registration
                JOIN sessions s ON s.token=r.session_token
                WHERE q.next_attempt<=? AND q.lease_until<=? ORDER BY q.id LIMIT 1""",(ts,ts)).fetchone()
            if row is None:
                db.commit()
                return None
            notice = fetch_notification(db,row["user_id"],row["notification"]) if row["expires"]>ts else None
            if notice is None or notice["seen"]:
                db.execute("DELETE FROM push_outbox WHERE id=?",(row["id"],))
                continue
            lease = secrets.token_hex(16)
            db.execute("UPDATE push_outbox SET lease=?,lease_until=? WHERE id=?",(lease,ts+90,row["id"]))
            db.commit()
            return row,lease
    except BaseException:
        db.rollback()
        raise


class Transport:
    """One bounded, credential-aware provider process per worker; keep it warm across jobs."""
    def __init__(self):
        self.process = None

    def close(self):
        if self.process is not None:
            self.process.kill()
            self.process.wait()
            self.process.stdin.close()
            self.process.stdout.close()
            self.process = None

    def __call__(self,payload):
        try:
            if self.process is None or self.process.poll() is not None:
                self.close()
                self.process = subprocess.Popen(["node",str(Path(__file__).with_name("push_transport.mjs"))],
                                                stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL)
            self.process.stdin.write((json.dumps(payload)+"\n").encode())
            self.process.stdin.flush()
            expiry = time.monotonic()+55
            buf = b""
            while not buf.endswith(b"\n"):
                deadline = expiry - time.monotonic()
                if deadline <= 0 or not select.select([self.process.stdout],[],[],deadline)[0]:
                    raise TimeoutError
                chunk = os.read(self.process.stdout.fileno(),512)
                if not chunk or len(buf)+len(chunk)>512:
                    raise ValueError
                buf += chunk
            value = json.loads(buf)
            return value.get("status","retry") if isinstance(value,dict) else "retry"
        except (OSError,ValueError,subprocess.SubprocessError):
            self.close()
            return "retry"


def deliver_one(db, send):
    job = claim(db)
    if job is None:
        return False
    row, lease = job
    status = send({"platform":row["platform"],"token":row["device_token"],"notificationId":str(row["notification"])})
    db.execute("BEGIN IMMEDIATE")
    try:
        owned = db.execute("SELECT 1 FROM push_outbox WHERE id=? AND lease=?",(row["id"],lease)).fetchone()
        if owned is not None:
            if status == "invalid":
                db.execute("DELETE FROM push_registrations WHERE id=?",(row["registration"],))
            elif status == "sent":
                db.execute("DELETE FROM push_outbox WHERE id=?",(row["id"],))
            else:
                attempts = row["attempts"]+1
                delay = min(24*3600,30*2**min(attempts-1,12))
                db.execute("UPDATE push_outbox SET attempts=?,next_attempt=?,lease=NULL,lease_until=0 WHERE id=?",
                           (attempts,now()+delay,row["id"]))
        db.commit()
    except BaseException:
        db.rollback()
        raise
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--once",action="store_true",help="Drain currently eligible jobs, then exit")
    parser.add_argument("--db",type=Path,default=DEFAULT_DB)
    args = parser.parse_args()
    if not args.db.is_file():
        parser.error("Start the service before running the push worker.")
    db = connect(args.db)
    provider = Transport()
    try:
        while True:
            if not deliver_one(db,provider):
                if args.once:
                    return
                time.sleep(2)
    except KeyboardInterrupt:
        pass
    finally:
        provider.close()
        db.close()


if __name__ == "__main__":
    main()
