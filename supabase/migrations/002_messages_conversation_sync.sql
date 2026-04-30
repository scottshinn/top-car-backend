-- ============================================================================
-- TOP CAR — 002 Messages → Conversation sync
-- ============================================================================
-- Maintains conversations.last_message and conversations.last_message_at
-- automatically on every messages INSERT, removing the manual UPDATE block
-- that previously lived at the end of supabase/seed.sql.
--
-- Also tightens two invariants:
--   * messages_must_have_content CHECK — a message must carry either text
--     or media. The 001 schema permitted both NULL, which would have produced
--     a ghost row with no content.
--   * messages.conversation_id NOT NULL was verified in 001 (line 333) and
--     therefore needs no ALTER here. Documented for the audit trail.
-- ============================================================================


-- ----------------------------------------------------------------------------
-- 1. Empty-message CHECK
-- ----------------------------------------------------------------------------
-- Reject rows with neither text nor media. The trigger function below relies
-- on this invariant — its preview-text rules treat the "no text and no media"
-- case as defensive only ('…') and should never be hit at runtime.
ALTER TABLE public.messages
  ADD CONSTRAINT messages_must_have_content
  CHECK (
    (message_text IS NOT NULL AND char_length(btrim(message_text)) > 0)
    OR media_url IS NOT NULL
  );


-- ----------------------------------------------------------------------------
-- 2. Helper: message_preview(text, text)
-- ----------------------------------------------------------------------------
-- Pure function — output depends only on inputs, no DB reads, no side effects.
-- Used by the trigger (per-row, on INSERT) and by the backfill (once, at
-- the bottom of this migration). Factoring keeps the preview rules in one
-- place so the two callers cannot drift.
--
-- Marked IMMUTABLE so the planner can fold constant calls and so the
-- function is callable from generated columns / expression indexes if a
-- future migration wants that.
CREATE OR REPLACE FUNCTION public.message_preview(
  p_text       text,
  p_media_type text
)
RETURNS text
LANGUAGE sql
IMMUTABLE
PARALLEL SAFE
AS $$
  SELECT CASE
    WHEN p_text IS NOT NULL AND char_length(btrim(p_text)) > 0 THEN
      CASE
        WHEN char_length(p_text) > 200
          THEN substring(p_text FROM 1 FOR 200) || '…'
        ELSE p_text
      END
    WHEN p_media_type = 'image' THEN '📷 صورة'
    WHEN p_media_type = 'video' THEN '🎥 فيديو'
    WHEN p_media_type = 'audio' THEN '🎤 رسالة صوتية'
    ELSE '…'
  END;
$$;

COMMENT ON FUNCTION public.message_preview(text, text) IS
  'Pure function. Produces a 1-line inbox preview from a message''s text + media_type. Truncates text at 200 characters (char_length, not octet_length, so multi-byte Arabic counts as one). IMMUTABLE because output is a function of inputs only — usable from the per-row trigger and from the 002 backfill without divergence.';


-- ----------------------------------------------------------------------------
-- 3. Trigger function: maintain_conversation_last_message
-- ----------------------------------------------------------------------------
-- AFTER INSERT on messages. Updates the parent conversation's denormalized
-- last_message + last_message_at, but only if the new message's created_at
-- is strictly newer than the value already stored. The guard means a
-- backdated insert (admin tool, data migration, replay) cannot clobber a
-- live conversation's preview.
--
-- SECURITY DEFINER + pinned search_path matches the hardening pattern from
-- handle_new_user (001 §2.2), with the addition of pg_temp at the end of
-- the search_path to defeat temp-schema function-name hijacks.
CREATE OR REPLACE FUNCTION public.maintain_conversation_last_message()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  UPDATE public.conversations
     SET last_message    = public.message_preview(NEW.message_text, NEW.media_type),
         last_message_at = NEW.created_at
   WHERE id = NEW.conversation_id
     AND (last_message_at IS NULL OR NEW.created_at > last_message_at);
  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION public.maintain_conversation_last_message() IS
  'AFTER INSERT trigger function on public.messages. Keeps conversations.last_message / last_message_at in sync with the newest message. Backdated inserts are ignored (last_message_at strictly increases).';


-- ----------------------------------------------------------------------------
-- 4. Trigger
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TRIGGER trg_messages_update_conversation_last_message
  AFTER INSERT ON public.messages
  FOR EACH ROW
  EXECUTE FUNCTION public.maintain_conversation_last_message();


-- ----------------------------------------------------------------------------
-- 5. Backfill
-- ----------------------------------------------------------------------------
-- Idempotent UPDATE: running this multiple times produces the same final
-- state because DISTINCT ON deterministically picks the latest message per
-- conversation. Running 002 against a fresh DB sees zero messages and is a
-- no-op; running it against an environment that already has chat history
-- produces a correct denormalized state without depending on the trigger
-- having been present at insert time.
WITH latest AS (
  SELECT DISTINCT ON (conversation_id)
         conversation_id,
         message_text,
         media_type,
         created_at
    FROM public.messages
   ORDER BY conversation_id, created_at DESC
)
UPDATE public.conversations c
   SET last_message    = public.message_preview(latest.message_text, latest.media_type),
       last_message_at = latest.created_at
  FROM latest
 WHERE c.id = latest.conversation_id;
