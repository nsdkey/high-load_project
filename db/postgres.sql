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

-- 3a/4a
CREATE FUNCTION actorState(actor uuid, OUT blocked boolean)
LANGUAGE plpgsql STABLE AS $$
BEGIN
    SELECT a.blocked INTO STRICT blocked FROM accounts a WHERE a.id = actor;
END;
$$;

CREATE FUNCTION can_read_post(actor uuid, p posts) RETURNS boolean
LANGUAGE sql STABLE AS $$
    SELECT NOT p.deleted AND NOT p.hidden AND (
        p.visibility = 'public' OR p.author_id = actor OR EXISTS (
            SELECT 1 FROM friends f
            WHERE f.lo = least(actor, p.author_id) AND f.hi = greatest(actor, p.author_id)
              AND f.accepted_at IS NOT NULL
        )
    );
$$;

CREATE FUNCTION post_item(actor uuid, p posts, extras boolean) RETURNS jsonb
LANGUAGE sql STABLE AS $$
    SELECT jsonb_build_object(
        'id', p.id, 'authorId', p.author_id, 'createdAt', p.created_at,
        'text', p.body, 'photos', p.photos, 'visibility', p.visibility,
        'likes', CASE WHEN extras THEN p.likes END,
        'liked', CASE WHEN extras THEN EXISTS (
            SELECT 1 FROM likes l WHERE l.viewer = actor AND l.post_id = p.id
        ) END
    );
$$;

CREATE VIEW public_candidates AS
SELECT id, created_at, likes FROM posts
WHERE visibility = 'public' AND NOT deleted AND NOT hidden
  AND created_at BETWEEN now() - interval '24 hours' AND now();

-- 3b
CREATE FUNCTION readPublic(actor uuid, page integer, cached_ids uuid[], extras boolean)
RETURNS TABLE (item jsonb) LANGUAGE plpgsql STABLE AS $$
DECLARE
    ids uuid[] := cached_ids;
BEGIN
    IF ids IS NULL OR cardinality(ids) > 20 OR
       (SELECT count(*) FROM public_candidates WHERE id = ANY(ids)) <> cardinality(ids)
    THEN
        ids := ARRAY(
            SELECT r.id FROM ranking r JOIN public_candidates c ON c.id = r.id
            ORDER BY r.score DESC, r.id DESC
            LIMIT 20 OFFSET (page::bigint - 1) * 20
        );
    END IF;

    RETURN QUERY
    SELECT post_item(actor, p, extras)
    FROM unnest(ids) WITH ORDINALITY AS page_ids(id, pos)
    JOIN posts p ON p.id = page_ids.id
    ORDER BY page_ids.pos;
END;
$$;

-- 3c
CREATE FUNCTION photoAccess(actor uuid, post_id uuid, photo_id uuid, OUT digest text)
LANGUAGE plpgsql STABLE AS $$
BEGIN
    SELECT u.digest INTO STRICT digest
    FROM posts p JOIN uploads u ON u.owner_id = p.author_id
    WHERE p.id = post_id AND u.photo_id = $3 AND u.photo_id = ANY(p.photos)
      AND can_read_post(actor, p);
END;
$$;

-- 3d
CREATE FUNCTION readFriends(actor uuid, page integer, extras boolean)
RETURNS TABLE (item jsonb) LANGUAGE sql STABLE AS $$
    WITH confirmed AS (
        SELECT hi AS friend_id FROM friends WHERE lo = actor AND accepted_at IS NOT NULL
        UNION ALL
        SELECT lo AS friend_id FROM friends WHERE hi = actor AND accepted_at IS NOT NULL
    )
    SELECT post_item(actor, p, extras)
    FROM confirmed f JOIN posts p ON p.author_id = f.friend_id
    WHERE NOT p.deleted AND NOT p.hidden
    ORDER BY p.created_at DESC, p.id DESC
    LIMIT 20 OFFSET (page::bigint - 1) * 20;
$$;

-- 3e
CREATE FUNCTION readProfile(actor uuid, author_id uuid, page integer, extras boolean)
RETURNS TABLE (item jsonb) LANGUAGE sql STABLE AS $$
    SELECT post_item(actor, p, extras) FROM posts p
    WHERE p.author_id = $2 AND can_read_post(actor, p)
    ORDER BY p.created_at DESC, p.id DESC
    LIMIT 20 OFFSET (page::bigint - 1) * 20;
$$;

-- 4b
CREATE FUNCTION rememberPhoto(owner_id uuid, digest text, OUT photo_id uuid)
LANGUAGE sql AS $$
    INSERT INTO uploads (owner_id, digest) VALUES ($1, $2) RETURNING photo_id;
$$;

CREATE FUNCTION check_photos(actor uuid, photos uuid[]) RETURNS void
LANGUAGE plpgsql STABLE AS $$
BEGIN
    IF (SELECT count(*) FROM uploads WHERE owner_id = actor AND photo_id = ANY(photos))
       <> cardinality(photos) THEN
        RAISE NO_DATA_FOUND USING MESSAGE = 'Фото отсутствует или недоступно автору';
    END IF;
END;
$$;

-- 4c
CREATE FUNCTION savePost(actor uuid, body text, photos uuid[], visibility text, OUT post_id uuid)
LANGUAGE plpgsql AS $$
BEGIN
    PERFORM check_photos(actor, photos);
    INSERT INTO posts (author_id, body, photos, visibility)
    VALUES (actor, body, photos, visibility) RETURNING id INTO post_id;
END;
$$;

-- 4d
CREATE FUNCTION writeLike(actor uuid, post_id uuid, desired boolean, OUT liked boolean)
LANGUAGE plpgsql AS $$
BEGIN
    PERFORM 1 FROM posts p WHERE p.id = post_id AND can_read_post(actor, p) FOR UPDATE;
    IF NOT FOUND THEN
        RAISE NO_DATA_FOUND;
    END IF;

    IF desired THEN
        INSERT INTO likes (viewer, post_id) VALUES (actor, post_id) ON CONFLICT DO NOTHING;
    ELSE
        DELETE FROM likes l WHERE l.viewer = actor AND l.post_id = $2;
    END IF;

    IF FOUND THEN
        UPDATE posts SET likes = likes + CASE WHEN desired THEN 1 ELSE -1 END
        WHERE id = post_id;
    END IF;
    liked := desired;
END;
$$;

-- 4e
CREATE FUNCTION updatePost(actor uuid, post_id uuid, body text, photos uuid[], visibility text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    PERFORM check_photos(actor, photos);
    UPDATE posts SET body = $3, photos = $4, visibility = $5
    WHERE id = post_id AND author_id = actor AND NOT deleted;
    IF NOT FOUND THEN
        RAISE NO_DATA_FOUND;
    END IF;
END;
$$;

-- 4f
CREATE FUNCTION markPostDeleted(actor uuid, post_id uuid) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE posts SET deleted = true WHERE id = post_id AND author_id = actor;
    IF NOT FOUND THEN
        RAISE NO_DATA_FOUND;
    END IF;
END;
$$;

-- 8
CREATE FUNCTION refreshRank() RETURNS void LANGUAGE sql AS $$
    DELETE FROM ranking;
    INSERT INTO ranking (id, score)
    SELECT id, likes * 86401 + floor(extract(epoch FROM created_at))::bigint
    FROM public_candidates;
$$;

-- 12a
CREATE FUNCTION createAccount(login text, password_hash text, OUT account_id uuid)
LANGUAGE sql AS $$
    INSERT INTO accounts (login, password_hash) VALUES ($1, $2) RETURNING id;
$$;

-- 12b
CREATE FUNCTION readCredentials(login text)
RETURNS TABLE (account_id uuid, password_hash text, blocked boolean) LANGUAGE sql STABLE AS $$
    SELECT a.id, a.password_hash, a.blocked FROM accounts a WHERE a.login = $1;
$$;

CREATE FUNCTION check_moderator(actor uuid) RETURNS void LANGUAGE plpgsql STABLE AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM accounts WHERE id = actor AND moderator AND NOT blocked) THEN
        RAISE INSUFFICIENT_PRIVILEGE;
    END IF;
END;
$$;

-- 13a
CREATE FUNCTION updatePostHidden(actor uuid, post_id uuid, hidden boolean) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    PERFORM check_moderator(actor);
    UPDATE posts SET hidden = $3 WHERE id = post_id AND NOT deleted;
    IF NOT FOUND THEN
        RAISE NO_DATA_FOUND;
    END IF;
END;
$$;

-- 13b
CREATE FUNCTION updateUserBlocked(actor uuid, user_id uuid, blocked boolean) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    PERFORM check_moderator(actor);
    UPDATE accounts SET blocked = $3 WHERE id = user_id;
    IF NOT FOUND THEN
        RAISE NO_DATA_FOUND;
    END IF;
END;
$$;
