-- ============================================================================
-- TOP CAR — 003 Aggregate view + realtime publication
-- ============================================================================
-- Two unrelated frontend-unblockers in one migration:
--
--   1. public.cars_with_stats — a SELECT-only view that exposes every
--      column of public.cars plus per-car aggregates (like_count,
--      dislike_count, rating_count, avg_rating, comment_count). Lets the
--      list / detail screens render without N+1 queries against the
--      individual aggregate tables. Created WITH (security_invoker = true)
--      so the cars / car_reactions / car_ratings / car_comments RLS
--      policies still apply when a non-superuser queries the view.
--
--   2. public.messages and public.conversations are added to the
--      supabase_realtime publication so the chat UI can subscribe to
--      live INSERT/UPDATE events.
--
-- Writes still go to the underlying cars table directly — the view is
-- read-only by design (its GROUP BY subqueries make it non-auto-updatable
-- by PostgREST, which is the desired property).
-- ============================================================================


-- ----------------------------------------------------------------------------
-- 1. cars_with_stats view
-- ----------------------------------------------------------------------------
-- Aggregates are computed via three GROUP BY subqueries LEFT JOINed to
-- cars. COALESCE turns the "no reactions / no comments yet" NULLs into 0.
-- avg_rating is intentionally left NULL when there are no ratings — "not
-- yet rated" is meaningfully different from "rated zero stars" and should
-- not be flattened to 0.
--
-- The view casts COUNT() results to INTEGER. By default COUNT returns
-- BIGINT, which PostgREST serializes as a string in JSON to avoid 53-bit
-- precision loss. Reaction counts in a Syrian car marketplace will fit in
-- INTEGER comfortably.
CREATE OR REPLACE VIEW public.cars_with_stats
WITH (security_invoker = true)
AS
SELECT
  c.*,
  COALESCE(r.like_count, 0)     AS like_count,
  COALESCE(r.dislike_count, 0)  AS dislike_count,
  COALESCE(rt.rating_count, 0)  AS rating_count,
  rt.avg_rating,
  COALESCE(cm.comment_count, 0) AS comment_count
FROM public.cars c
LEFT JOIN (
  SELECT
    car_id,
    COUNT(*) FILTER (WHERE reaction_type = 'like')::INTEGER    AS like_count,
    COUNT(*) FILTER (WHERE reaction_type = 'dislike')::INTEGER AS dislike_count
  FROM public.car_reactions
  GROUP BY car_id
) r ON r.car_id = c.id
LEFT JOIN (
  SELECT
    car_id,
    COUNT(*)::INTEGER              AS rating_count,
    ROUND(AVG(rating)::NUMERIC, 2) AS avg_rating
  FROM public.car_ratings
  GROUP BY car_id
) rt ON rt.car_id = c.id
LEFT JOIN (
  SELECT
    car_id,
    COUNT(*)::INTEGER AS comment_count
  FROM public.car_comments
  WHERE deleted_at IS NULL
  GROUP BY car_id
) cm ON cm.car_id = c.id;

COMMENT ON VIEW public.cars_with_stats IS
  'Read-only projection: every public.cars column plus per-car aggregates (like_count, dislike_count, rating_count, avg_rating, comment_count). security_invoker = true so the underlying RLS policies still apply — soft-deleted cars and soft-deleted comments are filtered out for non-superuser callers. Writes must target public.cars directly.';

-- Supabase grants SELECT on tables in public to authenticated by default,
-- but views need explicit grants. anon stays excluded — the cars SELECT
-- policy is TO authenticated USING (deleted_at IS NULL), so an anon caller
-- on this view would see zero rows even with a grant. Keeping the grant
-- narrow makes the intent obvious.
GRANT SELECT ON public.cars_with_stats TO authenticated;


-- ----------------------------------------------------------------------------
-- 2. Realtime publication
-- ----------------------------------------------------------------------------
-- supabase_realtime is created by Supabase at project init and is the
-- channel the Realtime service tails for change events. Adding tables here
-- lets the frontend subscribe via supabase.channel(...).on('postgres_changes', ...).
--
-- REPLICA IDENTITY is left at the default (PK only). INSERT events always
-- include the full new row regardless of replica identity — that covers
-- the chat-receive path. UPDATE/DELETE events under DEFAULT only carry
-- the PK in their "old" payload. If the frontend ever needs the old
-- message_text on edit / read_at on mark-read, switch to REPLICA IDENTITY
-- FULL in a follow-up migration. Cost is larger WAL on those operations.
ALTER PUBLICATION supabase_realtime ADD TABLE public.messages;
ALTER PUBLICATION supabase_realtime ADD TABLE public.conversations;
