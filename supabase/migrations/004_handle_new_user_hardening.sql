-- ============================================================================
-- TOP CAR — 004 handle_new_user hardening
-- ============================================================================
-- 001's handle_new_user trigger function was created with
--   SET search_path = public
-- Migration 002 introduced the same SECURITY DEFINER pattern with the
-- additional defense
--   SET search_path = public, pg_temp
-- which prevents a malicious caller from creating a temp-schema function
-- with the same name as one this function calls and having Postgres pick
-- it up before the public-schema version.
--
-- This migration backports that defense to handle_new_user. No body
-- changes; only the function-level search_path config is updated.
--
-- See `docs/002_messages_conversation_sync_decisions.md` §6.4 for the
-- backport debt this clears.
-- ============================================================================

ALTER FUNCTION public.handle_new_user()
  SET search_path = public, pg_temp;
