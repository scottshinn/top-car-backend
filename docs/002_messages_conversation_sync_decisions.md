# 002 Messages → Conversation Sync — Decisions & Action Plan

Companion document for `supabase/migrations/002_messages_conversation_sync.sql`. Captures design decisions, observed pgsql surprises, and the rollback SQL. Read alongside `001_initial_schema_decisions.md` (which establishes the schema this migration tightens).

**Status:** migration written, applied locally via `supabase db reset`, all 7 verification steps from the task brief passed. Not yet applied to a shared environment.

---

## 1. Context

Migration 001 left two known gaps that 002 closes:

1. `conversations.last_message` and `conversations.last_message_at` were denormalized columns that the writer (frontend or Edge Function) was responsible for keeping in sync. The previous seed file did this with a manual `UPDATE` block at the end and a TODO pointing at this migration.
2. The `messages` table permitted a row with both `message_text IS NULL` and `media_url IS NULL` — a fully-empty message. The seed never produced one, but a future bug in the send-message Edge Function could have.

002 introduces an AFTER INSERT trigger that maintains the denormalized columns automatically, plus a CHECK constraint that closes the empty-message hole. It also factors the preview-text rules into a helper function so the trigger and the one-time backfill share the same logic.

Source-of-truth references:

- `top-car-backend/CLAUDE.md` — backend conventions, append-only migrations rule.
- `supabase/migrations/001_initial_schema.sql` — the existing schema this migration extends.
- `docs/001_initial_schema_decisions.md` — §2.2 (handle_new_user hardening pattern), §5.3 (this migration was already on the action plan).
- User's task brief — explicit requirements for trigger function name, hardening flags, preview-text rules, backfill shape, and the seven verification steps.

---

## 2. Key decisions

### 2.1 SECURITY DEFINER on the trigger function (with `pg_temp` added to search_path)

`maintain_conversation_last_message()` is `SECURITY DEFINER` with `SET search_path = public, pg_temp`. This matches the pattern from `handle_new_user` (001 §2.2) with one upgrade: `pg_temp` is appended to the search path.

Why SECURITY DEFINER:
- The trigger needs to UPDATE `public.conversations`. Without SECURITY DEFINER, the UPDATE would run as the calling role (typically `authenticated`) and would be subject to the conversations UPDATE RLS policy. The policy already permits participant updates, so in the normal path SECURITY DEFINER changes nothing — but SECURITY DEFINER gives us a guarantee that the trigger always succeeds regardless of who inserted the message and regardless of how the conversations RLS policies evolve.
- It also lets the trigger function fire correctly when a service-role caller bypasses RLS for the INSERT but the trigger still needs to write into a separate table.

Why `pg_temp` at the end of the search_path:
- Standard hardening for SECURITY DEFINER functions. Without it, a malicious caller could theoretically create a temp-schema function with the same name as `public.message_preview` (which the trigger calls) and have the trigger pick up the temp version. Putting `pg_temp` last makes Postgres consult `public` first.
- 001's `handle_new_user` uses `SET search_path = public` only. That's not unsafe in current Supabase (the `public` schema is consulted before `pg_temp` by default in superuser-installed functions), but the explicit form is more defensive. Worth backporting in a future cleanup migration.

### 2.2 Backdated-insert guard — `last_message_at` is monotonic

The trigger UPDATE is guarded:

```sql
WHERE id = NEW.conversation_id
  AND (last_message_at IS NULL OR NEW.created_at > last_message_at)
```

Implications:
- A message with a `created_at` strictly newer than the conversation's current `last_message_at` updates both columns.
- A message with an older or equal `created_at` is ignored — the conversation's preview stays pinned to the most recent live message.
- Two messages with **exactly equal** microsecond timestamps: the first wins, the second is ignored. This is the "two-messages-in-the-same-microsecond" race the brief explicitly waved off — last writer wins is acceptable for v1.

This matters for backfills, replays, and admin tools. Verified by step 4 of the verification: a message inserted with `created_at = NOW() - INTERVAL '30 days'` into conv 3 left both `last_message` and `last_message_at` untouched.

### 2.3 Helper function `public.message_preview(text, text)` (factored over inlined CASE)

The brief permitted either inlining as a CASE expression or factoring a helper function. Chose the helper because:

- The preview rules are non-trivial (5 cases, including length-aware truncation) and need to live identically in two places (the trigger and the backfill). Factoring removes the drift risk.
- A future feature (e.g., a Postgres view over `messages` that surfaces previews, or a generated column for full-text search of previews) can call the helper directly.
- Marked `IMMUTABLE` because output is a pure function of inputs — no DB reads, no side effects, no `now()`, no user-context. This unlocks expression-index use, constant folding, and parallel-safe inlining.
- Marked `PARALLEL SAFE` for the same reason.
- Language is `sql` rather than `plpgsql` because the body is a single CASE expression. SQL functions are inlineable by the planner; plpgsql functions are not.

### 2.4 Empty-message CHECK is added BEFORE the trigger

```sql
CHECK (
  (message_text IS NOT NULL AND char_length(btrim(message_text)) > 0)
  OR media_url IS NOT NULL
)
```

Two reasons it goes first:
1. **The trigger relies on the invariant.** Its preview-text rules treat the "no text and no media" case as defensive (`'…'`). With the CHECK in place, that case is unreachable at runtime — the `'…'` fallback exists only to avoid leaving `last_message` NULL if the invariant is somehow violated by a future schema change.
2. **Failure surfaces before the trigger exists.** If existing data violates the CHECK, `ALTER TABLE ADD CONSTRAINT` fails with the offending row spelled out in the error. A fresh DB has zero messages, so the constraint adds without scanning anything.

The CHECK uses `char_length(btrim(message_text))` (not `length`, not `octet_length`) so multi-byte Arabic characters count as one and a string of only whitespace is rejected. Same `char_length` rule in the helper function for the same reason.

### 2.5 Backfill — idempotent UPDATE with `DISTINCT ON`

```sql
WITH latest AS (
  SELECT DISTINCT ON (conversation_id)
         conversation_id, message_text, media_type, created_at
    FROM public.messages
   ORDER BY conversation_id, created_at DESC
)
UPDATE public.conversations c
   SET last_message    = public.message_preview(latest.message_text, latest.media_type),
       last_message_at = latest.created_at
  FROM latest
 WHERE c.id = latest.conversation_id;
```

Reasoning:
- `DISTINCT ON (conversation_id)` with `ORDER BY conversation_id, created_at DESC` is the canonical Postgres pattern for "latest row per group." The output is deterministic.
- The UPDATE is mathematically idempotent: running it once or a hundred times against unchanged data produces the same final state.
- Conversations with zero messages are not in the CTE result, so the UPDATE skips them — they keep whatever `last_message` / `last_message_at` they had (which on a fresh DB is `NULL`).
- On a fresh DB applied via `supabase db reset`, the backfill runs before the seed inserts any messages and is a true no-op. The trigger handles all sync once the seed inserts begin. Verified.

### 2.6 `conversations_id NOT NULL` ALTER omitted (verified already declared)

The brief said: "verify that `messages.conversation_id` is declared NOT NULL in 001. If it isn't, add the ALTER." Verified at `001_initial_schema.sql:333`:

```sql
conversation_id UUID NOT NULL REFERENCES public.conversations(id) ON DELETE CASCADE,
```

It is NOT NULL. The ALTER is therefore omitted. The migration's header comment records the verification result so the audit trail is intact.

### 2.7 Companion seed.sql edit

The manual `UPDATE conversations SET last_message …` block at the end of `supabase/seed.sql` was replaced with a two-line comment pointing at this migration. The trigger fires during the seed's `INSERT INTO messages` statements, producing the same final state (verified in step 1+2 — same three conversations in the same order with the same previews as before 002). This is the cleanup the previous seed file's TODO was waiting on.

---

## 3. Deviations from this brief

**No functional deviations.** The migration matches the brief on:

- Trigger function name (`public.maintain_conversation_last_message`).
- Trigger name (`trg_messages_update_conversation_last_message`).
- Hardening flags (SECURITY DEFINER, search_path = public, pg_temp).
- All five preview-text rules in order.
- 200-char truncation with single appended `…`, using `char_length`.
- Update guard (`last_message_at IS NULL OR NEW.created_at > last_message_at`).
- `messages_must_have_content` CHECK with the prescribed expression.
- Backfill structure (DISTINCT ON CTE + UPDATE FROM).
- Helper function factored, marked IMMUTABLE, with documentation explaining why.

**One judgment call worth surfacing:**

- I added `PARALLEL SAFE` to `message_preview` in addition to the brief-required `IMMUTABLE`. PARALLEL SAFE is implied by the function being a pure CASE expression with no side effects, but Postgres won't infer it — it has to be declared. Cost: nothing. Benefit: the planner can use the function in parallel scans if it ever shows up in one. Documented in the function's COMMENT.

---

## 4. pgsql / Supabase-CLI surprises encountered

### 4.1 `supabase db reset` post-migration HTTP probe can 502/timeout while migrations succeed

Both `supabase db reset` runs ended with one of:
```
Error status 502: An invalid response was received from the upstream server
```
```
failed to execute http request: Get "http://127.0.0.1:54321/storage/v1/bucket": context deadline exceeded
```

In both cases the SQL pipeline succeeded — migrations applied, seed inserted, the conversation state was correct when queried. The failure is from the CLI's post-reset HTTP probe against the Storage API endpoint, not from the database layer. Harmless for our purposes (we use Cloudinary, not Storage), but **the CLI's exit code is non-zero**, which means scripted CI flows that bail on non-zero exits will treat a successful migration run as a failure. Worth knowing if/when we wire CI.

### 4.2 `docker exec` heredoc needs `-i` to actually attach stdin

`docker exec supabase_db_<name> psql … <<'SQL' … SQL` produced **no output** — the heredoc didn't reach psql's stdin without `-i`. Switched to `docker exec -i …` and got proper output. Not a Postgres surprise — a Docker harness one — but worth recording because the silent-failure mode is dangerous: a verification step appears to "pass" because nothing was actually run.

### 4.3 ON CONFLICT-skipped trigger semantics held up under the new CHECK

The seed re-uses the same `auth.users` rows on every reset, relying on `ON CONFLICT DO NOTHING` to skip and the AFTER INSERT trigger to therefore *not* fire. With the new `messages_must_have_content` CHECK, I worried briefly about whether the new constraint might somehow interact with ON CONFLICT semantics on the messages table. It doesn't: ON CONFLICT operates on unique constraints, not CHECK constraints. CHECK violations always abort. Verified — re-running the seed produces the same final state (step 7).

### 4.4 `CREATE OR REPLACE TRIGGER` is a PG 14+ feature

Used `CREATE OR REPLACE TRIGGER` for the trigger so a hypothetical re-run of 002 against a stack that already had the trigger would replace rather than error. This is a PostgreSQL 14+ feature; Supabase runs PG 15 by default, so it's available. If we ever target an older Postgres, we'd need `DROP TRIGGER IF EXISTS … ; CREATE TRIGGER …` instead. Recorded for posterity.

### 4.5 The empty-message CHECK adds without a table scan when the table is empty

On a fresh DB applied via `supabase db reset`, the `messages` table is empty when 002 runs, so `ALTER TABLE … ADD CONSTRAINT messages_must_have_content` adds the constraint without scanning any rows. On an environment with existing chat history, Postgres would scan the table once and abort with the offending row spelled out if any violation existed. We don't have such an environment yet; if/when we do, the migration is the right place to surface that data corruption, not paper over it.

---

## 5. Risks & known gaps

| Risk | Severity | Mitigation |
|---|---|---|
| Two messages with **identical microsecond timestamps** — the second is silently dropped from `last_message` | Low | Accepted by the brief. If it ever becomes a real problem, switch the guard to `>=` and add a tiebreaker on `messages.id`. |
| Trigger always re-runs even on backdated inserts that get filtered out by the WHERE clause | Low | The UPDATE returns 0 rows affected, but the function still fires. Cost is one indexed lookup per insert. Acceptable for v1; revisit if message-insert throughput becomes a bottleneck. |
| `last_message` could go stale if a message is **deleted** (the trigger only fires on INSERT) | Medium | Out of scope for 002. A future migration should add an AFTER DELETE trigger that recomputes the latest message via the same DISTINCT ON pattern. Particularly important once the "senders can delete their own messages" RLS policy gets used in production. |
| `last_message` could go stale if a message is **edited** (the trigger does not fire on UPDATE) | Low | Messages don't currently have an "edit" path in the app. If we add one, the same DELETE-handling concern applies — extend the trigger to fire on UPDATE OF message_text. |
| `message_preview` is IMMUTABLE but the trigger function is not (and shouldn't be) | None — by design | The trigger function does an UPDATE and is volatile by nature. Only the helper is IMMUTABLE. |
| The `'…'` defensive fallback in `message_preview` is unreachable at runtime under the new CHECK | None | Intentional — if a future schema migration weakens the CHECK or the helper is called from new code paths, the fallback prevents a NULL `last_message`. |
| 002 cannot be re-run cleanly because `ALTER TABLE ADD CONSTRAINT` is not idempotent | Acceptable | Migrations are append-only per CLAUDE.md. Backfill is the only piece the brief required to be idempotent, and it is. See §8 for rollback SQL. |

---

## 6. Action plan — what comes next

### 6.1 Apply locally and verify (DONE)
All seven verification steps from the brief have been run against the local stack and pass. Recorded in this doc and in the conversation transcript.

### 6.2 Review with the user (BLOCKING — do not push)
Per the brief: "Do NOT apply the migration to a shared environment before reviewing the SQL and the decisions doc with me."

### 6.3 After review
- Apply to staging: `supabase db push` against the staging project.
- Confirm post-deploy that the trigger fires on a real message insert (smoke test).
- If/when we have a production environment, repeat.

### 6.4 Follow-up migrations to consider
- **003 — message DELETE/UPDATE sync.** Extend the trigger to also fire AFTER DELETE OF and AFTER UPDATE OF `message_text`, using the same DISTINCT ON pattern to recompute the latest message. See §5.
- **003 or later — conversation aggregates.** Now that `last_message_at` is reliable, the inbox queries are correct; the next denormalization candidate is per-conversation unread count (filtered by `read_at IS NULL` and `sender_id != viewer_id`).
- **003 or later — backport `pg_temp` to `handle_new_user`.** 001's trigger function uses `SET search_path = public`. Update it to `SET search_path = public, pg_temp` to match the hardening level of 002's trigger function.

### 6.5 Edge Functions implication
The `send-message` Edge Function (planned, not built) no longer needs to bump `conversations.last_message` / `last_message_at` — the trigger handles it. The function's only DB work is the `INSERT INTO messages` itself. Document this when the function lands.

---

## 7. Things explicitly **not** in this migration

So future-me doesn't go looking:

- ❌ AFTER DELETE / AFTER UPDATE handling — only AFTER INSERT. See §5.
- ❌ Per-conversation unread count denormalization.
- ❌ Realtime publication membership for `messages` (separate migration).
- ❌ A `last_message_sender_id` denormalization on `conversations` (potentially useful for inbox UI showing "you: …" prefix on outgoing previews, but not in the brief).
- ❌ Trigger or constraint changes to `handle_new_user` from 001 — out of scope; backport noted in §6.4.
- ❌ Any change to seed UUIDs or seed message timestamps.
- ❌ A test fixture that exercises the `'…'` defensive fallback in `message_preview` — currently unreachable at runtime by design.

---

## 8. Reverting

002 cannot be reverted by editing — migrations are append-only. To roll back, write a `003_revert_messages_conversation_sync.sql` with the inverse operations:

```sql
-- 003_revert_messages_conversation_sync.sql

BEGIN;

-- Drop the trigger first so the function is no longer in use.
DROP TRIGGER IF EXISTS trg_messages_update_conversation_last_message
  ON public.messages;

-- Drop the trigger function.
DROP FUNCTION IF EXISTS public.maintain_conversation_last_message();

-- Drop the helper function. Safe because nothing else in the schema references it
-- (verify with: SELECT pg_get_functiondef(p.oid) FROM pg_proc p WHERE proname = 'message_preview';
-- and a grep over migrations/ + functions/ before applying).
DROP FUNCTION IF EXISTS public.message_preview(text, text);

-- Drop the empty-message CHECK. After this point, fully-empty messages are
-- once again accepted.
ALTER TABLE public.messages
  DROP CONSTRAINT IF EXISTS messages_must_have_content;

-- The denormalized last_message / last_message_at columns are NOT touched —
-- they remain whatever value they held when the trigger last fired. To return
-- them to NULL (matching 001's initial state):
--   UPDATE public.conversations SET last_message = NULL, last_message_at = NULL;
-- Only do this if the rollback is being done because the data was wrong, not
-- because of a logic bug in 002.

COMMIT;
```

Note that rolling back also requires re-introducing the manual `UPDATE conversations SET last_message …` block at the end of `seed.sql`, otherwise dev environments will produce conversations with NULL previews. The exact block to restore is in this conversation's git history; it sets:
- conv 1 → `'السعر ٤٠٠ مليون نهائي'`, `NOW() - INTERVAL '4 days'`
- conv 2 → `'نعم، يمكنك المعاينة في الورشة'`, `NOW() - INTERVAL '1 day' + INTERVAL '40 minutes'`
- conv 3 → `'السلام عليكم، أنا مهتم بالسيارة. هل يمكن الاتصال بك؟'`, `NOW() - INTERVAL '30 minutes'`
