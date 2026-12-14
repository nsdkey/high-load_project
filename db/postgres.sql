CREATE TABLE accounts (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    login text NOT NULL UNIQUE CHECK (login ~ '^[a-z0-9_]{3,32}$'),
    password_hash text NOT NULL,
    moderator boolean NOT NULL DEFAULT false,
    blocked boolean NOT NULL DEFAULT false
);

CREATE TABLE friends (
    lo uuid REFERENCES accounts, hi uuid REFERENCES accounts,
    accepted_at timestamptz, PRIMARY KEY (lo, hi),
    CHECK (lo < hi)
);
CREATE INDEX friends_hi ON friends (hi, lo);

CREATE TABLE uploads (
    owner_id uuid REFERENCES accounts, photo_id uuid DEFAULT gen_random_uuid(), digest text NOT NULL,
    PRIMARY KEY (owner_id, photo_id)
);

CREATE TABLE posts (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(), author_id uuid NOT NULL REFERENCES accounts,
    created_at timestamptz NOT NULL DEFAULT now(), body text NOT NULL,
    photos uuid[] NOT NULL, visibility text NOT NULL CHECK (visibility IN ('public','friends')),
    hidden boolean NOT NULL DEFAULT false,
    deleted boolean NOT NULL DEFAULT false, likes bigint NOT NULL DEFAULT 0,
    CHECK (length(body) <= 5000 AND cardinality(photos) <= 10),
    CHECK (body <> '' OR cardinality(photos) > 0)
);
CREATE INDEX author_posts ON posts (author_id, created_at DESC, id DESC);
CREATE INDEX recent_public ON posts (created_at) WHERE visibility = 'public' AND NOT deleted AND NOT hidden;

CREATE TABLE likes (viewer uuid REFERENCES accounts, post_id uuid REFERENCES posts, PRIMARY KEY (viewer, post_id));

CREATE TABLE ranking (
    id uuid PRIMARY KEY REFERENCES posts(id) ON DELETE CASCADE,
    score bigint NOT NULL
);
CREATE INDEX rank_page ON ranking (score DESC, id DESC);

-- Операции из CONTRACTS (связь, имя, входные параметры, результат)
-- 3a/4a  actorState(actor uuid) → blocked boolean
-- 3b     readPublic(actor uuid, page integer, cached_ids uuid[], extras boolean) → строки (item jsonb)
-- 3c     photoAccess(actor uuid, post_id uuid, photo_id uuid) → digest text
-- 3d     readFriends(actor uuid, page integer, extras boolean) → строки (item jsonb)
-- 3e     readProfile(actor uuid, author_id uuid, page integer, extras boolean) → строки (item jsonb)
-- 4b     rememberPhoto(owner_id uuid, digest text) → photo_id uuid
-- 4c     savePost(actor uuid, body text, photos uuid[], visibility text) → post_id uuid
-- 4d     writeLike(actor uuid, post_id uuid, desired boolean) → liked boolean
-- 8      refreshRank() → void
-- 4e     updatePost(actor uuid, post_id uuid, body text, photos uuid[], visibility text) → void
-- 4f     markPostDeleted(actor uuid, post_id uuid) → void
-- 12a    createAccount(login text, password_hash text) → account_id uuid
-- 12b    readCredentials(login text) → строки (account_id uuid, password_hash text, blocked boolean)
-- 13a    updatePostHidden(actor uuid, post_id uuid, hidden boolean) → void
-- 13b    updateUserBlocked(actor uuid, user_id uuid, blocked boolean) → void
