# 004 handle_new_user Hardening — Decisions

Companion document for `supabase/migrations/004_handle_new_user_hardening.sql`. Tiny migration; tiny doc.

**Status:** applied locally via `supabase db reset`, verified in three spot checks. Not yet pushed to a shared environment.

---

## 1. Context

`docs/002_messages_conversation_sync_decisions.md` §6.4 flagged a hardening drift between the two SECURITY DEFINER trigger functions in this codebase:

| Function | Source migration | search_path |
|---|---|---|
| `public.handle_new_user`               | 001 | `public`         |
| `public.maintain_conversation_last_message` | 002 | `public, pg_temp` |

Both are SECURITY DEFINER. Both call other functions in `public` (the `handle_new_user` body INSERTs into `public.profiles`; `maintain_conversation_last_message` calls `public.message_preview`). Without `pg_temp` appended, a malicious caller could in principle `CREATE FUNCTION pg_temp.profiles(…)` (or any other name the trigger references) and have Postgres find their version before the real one when the trigger fires.

This migration brings 001's function up to the same hardening level as 002's. No body change.

---

## 2. Key decision: `ALTER FUNCTION SET` vs `CREATE OR REPLACE FUNCTION`

Two valid ways to change a function's `search_path`:

- **`ALTER FUNCTION public.handle_new_user() SET search_path = public, pg_temp;`** (chosen) — touches only the function's per-session config. The body is left intact and isn't even parsed by this migration.
- **`CREATE OR REPLACE FUNCTION public.handle_new_user() … SET search_path = public, pg_temp …`** — re-declares the entire function.

Chose ALTER FUNCTION because:
- The audit trail is precise: this migration changed exactly one config flag, nothing else. A grep of the file says so plainly.
- No risk of body drift. CREATE OR REPLACE requires copy-pasting the function body from 001; if the body diverges, that's a silent change.
- If the body ever needs editing in the future, that's a separate migration with its own review.

---

## 3. Verification (run, not planned)

After `supabase db reset` applied 001 → 002 → 003 → 004 → seed:

1. ✓ `SELECT proname, proconfig FROM pg_proc WHERE proname = 'handle_new_user'` returns `{"search_path=public, pg_temp"}` — backport landed.
2. ✓ Same query for `maintain_conversation_last_message` returns the same — confirms 002's function was already correct and is unaffected by this migration.
3. ✓ Inserting a synthetic `auth.users` row with display_name in `raw_user_meta_data` and a Syrian phone fired the trigger correctly: `public.profiles` got the new row with the expected `display_name = 'اختبار 004'` and `phone = '+963900000004'`. Behavior unchanged.

---

## 4. Risks & known gaps

None new. The migration is strictly additive-defensive — it can only narrow the function's effective search path, never widen it. The only downside path is "we forgot to do this." This migration is the answer to that.

---

## 5. Reverting

```sql
-- 005_revert_handle_new_user_hardening.sql

ALTER FUNCTION public.handle_new_user()
  SET search_path = public;
```

That returns the function to 001's original config. There is no scenario where reverting this is correct except "the new search_path broke something specific" — and the migration is small enough that diagnosing that breakage would surface a real bug in 001's body (e.g., implicit reference to a function that lives outside `public`). No real bug expected; documented for completeness.

---

## 6. Things explicitly not in this migration

- ❌ The `messages` AFTER DELETE / AFTER UPDATE trigger extension still owed from 002 §6.4. Deferred until there's a concrete UX that exercises it.
- ❌ Edge Function toolchain bootstrap (`_shared/types.ts`, CORS helper, auth helper, test harness, `docs/api.md` skeleton). Separate piece of work; not a migration.
- ❌ Any change to 002's or 003's functions/views. Both already have correct hardening / RLS posture.
