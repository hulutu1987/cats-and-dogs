CREATE TABLE IF NOT EXISTS state (id INTEGER PRIMARY KEY CHECK(id=1), revision INTEGER NOT NULL);
INSERT OR IGNORE INTO state VALUES(1,1);
CREATE TABLE IF NOT EXISTS users (
 id INTEGER PRIMARY KEY AUTOINCREMENT, email TEXT NOT NULL UNIQUE COLLATE NOCASE,
 name TEXT NOT NULL, name_key TEXT, bio TEXT NOT NULL DEFAULT '',
 city TEXT NOT NULL DEFAULT '', website TEXT NOT NULL DEFAULT '', password TEXT NOT NULL, recovery TEXT NOT NULL,
 avatar TEXT NOT NULL DEFAULT ''
);
CREATE TABLE IF NOT EXISTS sessions (
 token TEXT PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users ON DELETE CASCADE,
 device TEXT NOT NULL, expires INTEGER NOT NULL, UNIQUE(user_id,device)
);
CREATE TABLE IF NOT EXISTS posts (
 id INTEGER PRIMARY KEY AUTOINCREMENT, author INTEGER NOT NULL REFERENCES users ON DELETE CASCADE,
 body TEXT NOT NULL DEFAULT '', visibility TEXT NOT NULL, original INTEGER REFERENCES posts ON DELETE CASCADE,
 created INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS posts_author ON posts(author,id DESC);
CREATE INDEX IF NOT EXISTS posts_original ON posts(original);
-- A share is granted to one edition. Editing, withdrawal and moderation
-- invalidate both its own link and any links to reposts of that edition.
CREATE TABLE IF NOT EXISTS post_shares (
 post INTEGER PRIMARY KEY REFERENCES posts(id) ON DELETE CASCADE,
 token TEXT NOT NULL UNIQUE, cover BLOB CHECK(length(cover)<=131072)
);
CREATE TRIGGER IF NOT EXISTS revoke_post_shares AFTER UPDATE OF version, visibility, review_status ON posts
BEGIN
 DELETE FROM post_shares WHERE post=NEW.id OR post IN (SELECT id FROM posts WHERE original=NEW.id);
END;
CREATE TRIGGER IF NOT EXISTS forget_previous_watermark AFTER UPDATE OF name ON users WHEN OLD.name<>NEW.name
BEGIN
 UPDATE post_shares SET cover=NULL WHERE post IN (
  SELECT p.id FROM posts root JOIN posts p ON p.id=root.id OR p.original=root.id WHERE root.author=NEW.id
 );
END;
CREATE TABLE IF NOT EXISTS images (
 post INTEGER PRIMARY KEY REFERENCES posts ON DELETE CASCADE, mime TEXT NOT NULL, data BLOB NOT NULL
);
CREATE TABLE IF NOT EXISTS comments (
 id INTEGER PRIMARY KEY AUTOINCREMENT, post INTEGER NOT NULL REFERENCES posts ON DELETE CASCADE,
 author INTEGER NOT NULL REFERENCES users ON DELETE CASCADE, body TEXT NOT NULL,
 parent INTEGER REFERENCES comments ON DELETE CASCADE, created INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS comment_post ON comments(post,id);
CREATE INDEX IF NOT EXISTS comment_parent ON comments(parent);
CREATE INDEX IF NOT EXISTS comment_roots ON comments(post,parent,id);
CREATE TABLE IF NOT EXISTS blocks (
 owner INTEGER NOT NULL REFERENCES users ON DELETE CASCADE, target INTEGER NOT NULL REFERENCES users ON DELETE CASCADE,
 PRIMARY KEY(owner,target)
);
CREATE INDEX IF NOT EXISTS block_reverse ON blocks(target,owner);
CREATE TABLE IF NOT EXISTS follows (
 follower INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
 followed INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
 created INTEGER NOT NULL,
 PRIMARY KEY(follower,followed),
 CHECK(follower<>followed)
);
CREATE INDEX IF NOT EXISTS follows_reverse ON follows(followed,follower);
CREATE TRIGGER IF NOT EXISTS block_severs_follows AFTER INSERT ON blocks
BEGIN
 DELETE FROM follows WHERE (follower=NEW.owner AND followed=NEW.target)
                       OR (follower=NEW.target AND followed=NEW.owner);
END;
CREATE TABLE IF NOT EXISTS post_votes (
 target INTEGER NOT NULL REFERENCES posts ON DELETE CASCADE, user_id INTEGER NOT NULL REFERENCES users ON DELETE CASCADE,
 value INTEGER NOT NULL CHECK(value IN (-1,1)), PRIMARY KEY(target,user_id)
);
CREATE TABLE IF NOT EXISTS comment_votes (
 target INTEGER NOT NULL REFERENCES comments ON DELETE CASCADE, user_id INTEGER NOT NULL REFERENCES users ON DELETE CASCADE,
 value INTEGER NOT NULL CHECK(value IN (-1,1)), changed_at INTEGER, PRIMARY KEY(target,user_id)
);
CREATE TABLE IF NOT EXISTS notifications (
 id INTEGER PRIMARY KEY AUTOINCREMENT, recipient INTEGER NOT NULL REFERENCES users ON DELETE CASCADE,
 actor INTEGER REFERENCES users ON DELETE CASCADE, kind TEXT NOT NULL,
 post INTEGER REFERENCES posts ON DELETE CASCADE, comment INTEGER REFERENCES comments ON DELETE CASCADE,
 created INTEGER NOT NULL, seen INTEGER NOT NULL DEFAULT 0, message TEXT
);
CREATE INDEX IF NOT EXISTS notice_owner ON notifications(recipient,id DESC);
CREATE TABLE IF NOT EXISTS requests (
 user_id INTEGER NOT NULL REFERENCES users ON DELETE CASCADE, key TEXT NOT NULL, digest TEXT NOT NULL,
 target INTEGER NOT NULL, PRIMARY KEY(user_id,key)
);
CREATE TABLE IF NOT EXISTS reports (
 id INTEGER PRIMARY KEY AUTOINCREMENT, reporter INTEGER REFERENCES users ON DELETE CASCADE,
 post INTEGER REFERENCES posts ON DELETE SET NULL, comment INTEGER REFERENCES comments ON DELETE SET NULL,
 is_comment INTEGER NOT NULL, reason TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'open', created INTEGER NOT NULL,
 decided INTEGER, decision TEXT
);
CREATE TABLE IF NOT EXISTS support (
 id INTEGER PRIMARY KEY AUTOINCREMENT, owner INTEGER NOT NULL REFERENCES users ON DELETE CASCADE, body TEXT NOT NULL,
 status TEXT NOT NULL DEFAULT 'open', reply TEXT NOT NULL DEFAULT '', created INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS push_registrations (
 id INTEGER PRIMARY KEY AUTOINCREMENT, session_token TEXT NOT NULL UNIQUE REFERENCES sessions(token) ON DELETE CASCADE,
 platform TEXT NOT NULL, device_token TEXT NOT NULL, UNIQUE(platform,device_token)
);
CREATE TABLE IF NOT EXISTS push_outbox (
 id INTEGER PRIMARY KEY AUTOINCREMENT, notification INTEGER NOT NULL REFERENCES notifications ON DELETE CASCADE,
 registration INTEGER NOT NULL REFERENCES push_registrations ON DELETE CASCADE, attempts INTEGER NOT NULL DEFAULT 0,
 next_attempt INTEGER NOT NULL DEFAULT 0, lease TEXT, lease_until INTEGER NOT NULL DEFAULT 0,
 UNIQUE(notification,registration)
);
CREATE INDEX IF NOT EXISTS push_due ON push_outbox(next_attempt,lease_until);
CREATE TRIGGER IF NOT EXISTS stage_notice_push AFTER INSERT ON notifications
BEGIN
 INSERT INTO push_outbox(notification,registration)
 SELECT NEW.id,r.id FROM push_registrations r JOIN sessions s ON s.token=r.session_token
 WHERE s.user_id=NEW.recipient AND s.expires>NEW.created;
END;
CREATE TABLE IF NOT EXISTS thumbnails (
 post INTEGER PRIMARY KEY REFERENCES posts ON DELETE CASCADE, data BLOB
);
CREATE TABLE IF NOT EXISTS service_environment (
 id INTEGER PRIMARY KEY CHECK(id=1), environment TEXT NOT NULL CHECK(environment IN ('development','production'))
);
CREATE TABLE IF NOT EXISTS migrations (name TEXT PRIMARY KEY);
CREATE TABLE IF NOT EXISTS post_views (
 post INTEGER NOT NULL REFERENCES posts ON DELETE CASCADE,
 viewer INTEGER NOT NULL REFERENCES users ON DELETE CASCADE,
 day INTEGER NOT NULL, PRIMARY KEY(post,day,viewer)
);
CREATE INDEX IF NOT EXISTS view_reader ON post_views(viewer,day,post);
CREATE INDEX IF NOT EXISTS view_expiry ON post_views(day);
CREATE TABLE IF NOT EXISTS profile_links (
 owner INTEGER PRIMARY KEY REFERENCES users ON DELETE CASCADE, token TEXT NOT NULL UNIQUE
);
CREATE INDEX IF NOT EXISTS recent_comment_participant ON comments(author,created,post);
CREATE INDEX IF NOT EXISTS recent_comment_post ON comments(post,created,author);
CREATE TABLE IF NOT EXISTS post_topics (
 post INTEGER NOT NULL REFERENCES posts ON DELETE CASCADE, key TEXT NOT NULL, name TEXT NOT NULL,
 PRIMARY KEY(post,key)
);
CREATE INDEX IF NOT EXISTS topic_lookup ON post_topics(key,post);
CREATE INDEX IF NOT EXISTS recent_posts ON posts(created,id);
CREATE TABLE IF NOT EXISTS video_posts (
 post INTEGER PRIMARY KEY REFERENCES posts ON DELETE CASCADE, mime TEXT NOT NULL,
 seconds REAL NOT NULL, data BLOB NOT NULL
);
CREATE TABLE IF NOT EXISTS voice_comments (
 comment INTEGER PRIMARY KEY REFERENCES comments ON DELETE CASCADE, mime TEXT NOT NULL,
 seconds REAL NOT NULL, data BLOB NOT NULL
);
CREATE TABLE IF NOT EXISTS media_labels (
 post INTEGER PRIMARY KEY REFERENCES posts ON DELETE CASCADE, label TEXT, inspection TEXT NOT NULL DEFAULT 'untested'
);

CREATE TABLE IF NOT EXISTS anonymous_support (
 id INTEGER PRIMARY KEY AUTOINCREMENT, receipt_hash TEXT NOT NULL UNIQUE, message TEXT NOT NULL,
 reply TEXT NOT NULL DEFAULT '', created INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS anonymous_support_created ON anonymous_support(created);

CREATE TABLE IF NOT EXISTS agreement_receipts (
 owner INTEGER PRIMARY KEY REFERENCES users ON DELETE CASCADE, terms_version TEXT NOT NULL,
 privacy_version TEXT NOT NULL, accepted_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS profile_reports (
 report INTEGER PRIMARY KEY REFERENCES reports ON DELETE CASCADE,
 subject INTEGER NOT NULL REFERENCES users ON DELETE CASCADE,
 reported_name TEXT NOT NULL, reported_bio TEXT NOT NULL, reported_city TEXT, reported_website TEXT,
 reported_avatar_digest TEXT
);
CREATE INDEX IF NOT EXISTS reported_profile_subject ON profile_reports(subject,report);

CREATE TABLE IF NOT EXISTS post_attachments (
 id INTEGER PRIMARY KEY AUTOINCREMENT, post INTEGER NOT NULL REFERENCES posts ON DELETE CASCADE,
 position INTEGER NOT NULL, mime TEXT NOT NULL, data BLOB NOT NULL, preview BLOB,
 seconds REAL, label TEXT, inspection TEXT NOT NULL, width INTEGER, height INTEGER,
 UNIQUE(post,position)
);
-- Retain publication usage on deletion. Removing the account clears its journal.
CREATE TABLE IF NOT EXISTS post_publications (
 post_id INTEGER PRIMARY KEY, owner INTEGER NOT NULL REFERENCES users ON DELETE CASCADE,
 published_at INTEGER NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('standard','long'))
);

CREATE TABLE IF NOT EXISTS reported_editions (
 report INTEGER PRIMARY KEY REFERENCES reports ON DELETE CASCADE,
 post INTEGER REFERENCES posts ON DELETE SET NULL, version INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS attachment_inspection ON post_attachments(inspection,id);
-- Restrict byte comparisons to historical files with a recorded AI declaration.
CREATE INDEX IF NOT EXISTS attachment_ai_source ON post_attachments(post) WHERE label='ai_generated';
CREATE INDEX IF NOT EXISTS legacy_ai_source ON media_labels(post) WHERE label='ai_generated';
