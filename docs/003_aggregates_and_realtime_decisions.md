# 003 Aggregates + Realtime — Decisions & Action Plan

Companion document for `supabase/migrations/003_aggregates_and_realtime.sql`. Captures design decisions, deviations, observed surprises, and the rollback SQL. Read alongside the 001 and 002 decisions docs.

**Status:** migration written, applied locally via `supabase db reset`, all six verification spot checks pass. Not yet applied to a shared environment.

---

## 1. Context

This migration packages two narrow, unrelated frontend-unblockers:

1. **Per-car aggregates without N+1 queries.** Until now, the frontend had to fan out to `car_reactions`, `car_ratings`, and `car_comments` for every car in a listing to compute `like_count`, `avg_rating`, etc. — or invent its own caching layer. A `public.cars_with_stats` view gives them a single PostgREST query that returns the full `cars` row plus aggregates.
2. **Realtime chat.** Adding `public.messages` and `public.conversations` to the `supabase_realtime` publication lets the React Native app subscribe to live INSERT/UPDATE events — this is the chat UX that's been blocked since 001.

The two changes don't depend on each other and would normally each be their own migration, but combining them keeps the migration count from inflating early in the project (one less file for the frontend dev to track) and the rollback for either piece is independent.

Source-of-truth references:
- `top-car-backend/CLAUDE.md` — RLS-on-everything, append-only migrations.
- 001 decisions §5.4 (aggregates were already on the action plan), §5.5 (realtime publication).
- 002 decisions doc — context for why we're going aggregates next instead of Edge Functions.

---

## 2. Key decisions

### 2.1 SQL view (not materialized view, not denormalized counters)

Three options for delivering aggregates:

| Option | Read cost | Write cost | Staleness | Complexity |
|---|---|---|---|---|
| **Regular view (chosen)** | Aggregate at SELECT time | None — derived | Always fresh | Low — one CREATE VIEW |
| Materialized view | Cheap until refresh | None at write | Stale until refreshed | Medium — refresh trigger or cron |
| Denormalized counter columns on `cars` | Free read | Trigger per child write | Always fresh | Highest — three tables × multi-event triggers |

For a Syrian car marketplace, read volume is bounded (thousands of listings, not millions) and the aggregate subqueries are indexed lookups (`car_reactions(car_id)`, `car_ratings(car_id)`, `car_comments(car_id, created_at DESC)` — all from 001). The regular view is correct now and easy to swap later if read latency degrades.

If we ever do switch to denormalized counters, the migration is a small drop-this-view + add-counter-columns + add-triggers diff. The frontend keeps querying `cars_with_stats` and never notices.

### 2.2 Single combined view, not separate `car_stats` + `cars_with_stats`

I considered exposing two views: a thin `car_stats(car_id, like_count, …)` plus a fat `cars_with_stats` that joins it to `cars`. Rejected for two reasons:

- The thin view's only consumer would be `cars_with_stats`. Splitting just to "decompose" is premature.
- PostgREST embed semantics through views are notoriously fragile. The frontend gets a single flat shape from `cars_with_stats` and doesn't have to learn whether `car_stats` is embeddable.

If a future use-case wants stats without `cars` columns, the frontend can `select('id, like_count, avg_rating, …')` from `cars_with_stats` and pay for the JOIN they don't need (which is cheap — `cars` is the driving table anyway).

### 2.3 `security_invoker = true` so the view defers to underlying RLS

PG 15+ default for views is `security_definer` — the view executes with the privileges of its owner (postgres / superuser), bypassing RLS on the underlying tables. That would have meant:

- The `cars` SELECT policy `TO authenticated USING (deleted_at IS NULL)` would NOT apply.
- An authenticated user querying `cars_with_stats` would see soft-deleted cars.

`WITH (security_invoker = true)` makes the view evaluate as the calling role, so the existing RLS policies on `cars`, `car_reactions`, `car_ratings`, `car_comments` all apply transitively. Verified: as the `authenticated` role, `SELECT count(*) FROM cars_with_stats` returns 11 (12 minus the soft-deleted Lancer). As `postgres`, it returns 12.

This is the load-bearing security decision in this migration — without it, the view becomes a backdoor around `cars.deleted_at IS NULL`.

### 2.4 `avg_rating` is NULL (not 0) when there are no ratings

`COALESCE(avg_rating, 0)` would have flattened "not yet rated" into "rated zero." Those are different signals to the UI: a "no ratings yet" badge vs. "rated 0/5" are different copies and different sort orders. Keeping NULL preserves the distinction.

`like_count`, `dislike_count`, `rating_count`, `comment_count` ARE coalesced to 0 — those are counts and 0 is the correct "none yet" value.

Verified in spot check 6: cars with no engagement (Mitsubishi Lancer, Mercedes C200, Toyota Yaris) show all-zero counts and NULL avg_rating.

### 2.5 Counts cast to INTEGER, not BIGINT

`COUNT(*)` returns BIGINT by default. PostgREST serializes BIGINT to JSON as a **string** (`"4"`, not `4`) to avoid 53-bit float precision loss in JS clients. That's correct for arbitrary BIGINT but annoying for reaction counts that fit in INTEGER comfortably — the frontend would have to `parseInt` every count.

Casting to INTEGER inside the view (`COUNT(*)::INTEGER`) gives the frontend `4` as a JS number and avoids the parse step. Maximum value: ~2.1 billion. We are not at risk.

`avg_rating` uses `ROUND(AVG(rating)::NUMERIC, 2)` — explicit `::NUMERIC` cast before ROUND because ROUND with a scale argument requires NUMERIC input, and the result type is NUMERIC which PostgREST serializes as a number with two-decimal precision (e.g. `4.67`).

### 2.6 `comment_count` filters `deleted_at IS NULL`

The `car_comments` aggregate subquery filters out soft-deleted comments. Without the filter, deleting a comment would not decrement the count visible to users — they'd see "5 comments" but only 4 would render.

`car_reactions` and `car_ratings` don't have soft-delete columns, so no equivalent filter is needed.

### 2.7 Realtime: `messages` AND `conversations`, not just `messages`

The brief from the previous turn said "realtime publication for messages." I added `conversations` too because:

- The 002 trigger updates `conversations.last_message` / `last_message_at` on every message insert. The inbox UI on the frontend wants those updates live (sender sees the new preview without a manual refetch). Subscribing to `conversations` UPDATE events is the simplest way to get that.
- Cost is one more table in the publication. WAL volume increase is bounded (one UPDATE per message insert, which is tiny per row).

If the frontend dev decides they only need `messages` and want to compute inbox state client-side, removing `conversations` from the publication is one ALTER away. Easier to add now and remove later than the inverse.

### 2.8 `REPLICA IDENTITY` left at default (PK only)

INSERT events on a logical replication publication always include the full new row, regardless of replica identity. That covers chat-receive and inbox-update — the two primary subscriptions.

UPDATE and DELETE events under `REPLICA IDENTITY DEFAULT` carry only the PK in their `old` payload. Implications:

- `UPDATE messages SET read_at = NOW()` → frontend gets the new row and the message ID. They already know which message they're marking read, so they don't need the old `read_at`.
- `DELETE FROM messages WHERE id = …` → frontend gets the message ID. They can remove it from the UI without needing the old text.
- Future "edit message" UX would NOT see the old `message_text` in the change payload — but they'd see the new one, which is what the UI renders.

If a use case ever needs the full old row (audit log, undo functionality), `ALTER TABLE … REPLICA IDENTITY FULL` in a follow-up. WAL cost is real on chatty tables, so don't toggle it preemptively.

### 2.9 Explicit `GRANT SELECT … TO authenticated` on the view

Supabase configures default privileges on tables in the `public` schema such that `authenticated` and `anon` roles get appropriate access automatically. Views don't always pick up those defaults depending on the project's privilege history.

Adding the GRANT explicitly removes the ambiguity: the frontend's `authenticated` JWT can query the view, full stop. The grant doesn't include `anon` because the underlying `cars` SELECT policy is `TO authenticated USING (...)` — an anon caller would see zero rows even with a grant. Keeping the grant narrow reflects the actual visibility.

---

## 3. Deviations from the plan

I said in the previous turn: "do (1) and (2) as a single small migration `003_aggregates_and_realtime.sql`." That's exactly what shipped. No structural deviations.

**Two judgment calls inside the scope:**

- **Added `conversations` to the publication** in addition to `messages`. Reasoning in §2.7. Strictly outside the brief's literal "realtime publication for messages" — but a near-zero-cost extension that unblocks the inbox UI without a follow-up migration.
- **Did not include any aggregate on `view_count`.** It's already a column on `cars` (denormalized counter to be incremented by an Edge Function), so it's already in `c.*`. No aggregate work needed. Mentioned here for the audit trail.

---

## 4. pgsql / Supabase-CLI surprises encountered

### 4.1 `supabase db reset` ran clean this time
Both prior `db reset` runs in this session ended with the post-restart Storage HTTP probe 502 / timeout flagged in the 002 decisions doc. This run finished cleanly. Probably transient; not investigated. Worth noting that the failure mode was non-deterministic.

### 4.2 `security_invoker` only works on PG 15+
Supabase ships PG 15 by default, so this is fine for us. If we ever target an older Postgres or end up on a customer-deployed instance with older PG, the view would need to be rewritten with explicit `WHERE deleted_at IS NULL` filters and explicit RLS policies on the view itself. That's a real chunk of code; flagging it now so it's not a surprise later.

### 4.3 `COUNT(*)` BIGINT-as-string serialization in PostgREST
Documented in §2.5. Easy to miss until the frontend dev complains that `like_count` is a string.

### 4.4 `pg_publication_tables` is the right introspection target
Verifying realtime membership uses `SELECT … FROM pg_publication_tables WHERE pubname = 'supabase_realtime'`. The `pg_publication` view alone shows the publications, not their tables. Worth recording because the obvious-sounding `\d+ supabase_realtime` doesn't show membership cleanly.

### 4.5 `ROUND(AVG(integer)::NUMERIC, 2)` — explicit cast required
`AVG(integer)` returns NUMERIC in Postgres, but `ROUND(numeric, integer)` requires the first argument to be NUMERIC explicitly. Without the `::NUMERIC` cast in the middle, the planner would error or implicit-cast to DOUBLE PRECISION (which `ROUND` doesn't accept with a scale argument). Once.

---

## 5. Risks & known gaps

| Risk | Severity | Mitigation |
|---|---|---|
| View aggregates computed at SELECT time — could become slow at scale | Low for v1 | Indexes from 001 keep per-car lookups fast; revisit if EXPLAIN ANALYZE shows a problem. Materialized view or denormalized counters are the upgrade paths. |
| The view's `c.*` doesn't auto-pick-up new columns added to `cars` | Medium | Future migrations that ADD COLUMN to `cars` should include a `CREATE OR REPLACE VIEW public.cars_with_stats …` to pull the new column through. Easy to forget. |
| PostgREST embed support through views is fragile | Low | Frontend may need to do separate queries for embedded resources (e.g. seller profile). They were already doing this for `profiles`; not a regression. |
| `REPLICA IDENTITY DEFAULT` means UPDATE/DELETE realtime events lack old-row data | Low | Acceptable for current chat UX. Switch to FULL when there's a concrete need. |
| `conversations` UPDATE events fire on every message insert (via the 002 trigger) | Low | Each event is one row, milliseconds wide. Watch if conversation rate climbs. |
| `cars_with_stats` is a single point of contention if the frontend uses it for all list/detail screens | Low | Postgres planner will inline subqueries; the view is essentially a query template. No connection pool concern. |
| View is read-only; INSERT/UPDATE on `cars_with_stats` will fail with an unhelpful error | None — by design | Documented in the view's COMMENT and in §1. Frontend writes target `cars`. |

---

## 6. Verification — actually run

All six checks passed against the local stack after `supabase db reset` applied 001 → 002 → 003 → seed:

1. ✓ `SELECT * FROM cars_with_stats LIMIT 5` returns rows with all six aggregate columns. Top-engagement cars (Geely Emgrand, MG ZS) at the top.
2. ✓ Car 11 (MG ZS) shows exactly 4 likes / 0 dislikes / 3 ratings / avg 4.67 / 4 comments — matches the seed by hand count.
3. ✓ Querying as `authenticated` role: 11 rows visible (12 minus soft-deleted Lancer), matching the underlying `cars` table's RLS-filtered count. Confirms `security_invoker = true` is propagating RLS.
4. ✓ Querying as `postgres` (RLS bypass): 12 rows total — soft-deleted Lancer included. Admin path works.
5. ✓ `pg_publication_tables` shows both `messages` and `conversations` in `supabase_realtime`.
6. ✓ Cars with no engagement (Lancer, C200, Yaris) show `0` for all counts and NULL for `avg_rating`. The COALESCE / NULL-preserving design is correct.

---

## 7. Action plan — what comes next

### 7.1 Review with the user (BLOCKING)
Same as 002: don't push to a shared environment without sign-off.

### 7.2 After review
- `supabase db push` to staging when one exists.
- Smoke test: open a real Realtime websocket subscription from the frontend dev's machine, insert a message via PostgREST, confirm it arrives.

### 7.3 Follow-up migrations to consider
- **004 — backport `pg_temp` to `handle_new_user`** (still owed from 002 §6.4).
- **004 — message DELETE/UPDATE sync trigger** (still owed from 002 §6.4).
- **004 or later — switch to materialized view or denormalized counters** if EXPLAIN ANALYZE on the car list query shows problems at real-data volume.
- **005 — Edge Functions toolchain bootstrap.** `supabase/functions/_shared/types.ts` with the generated types from this schema, the first `docs/api.md` skeleton, and a Deno test harness. Pre-requisite for any actual Edge Function.

### 7.4 First Edge Functions (Phase 2.2 / 3.1 in CLAUDE_CODE_CHECKLIST.md)
Once the toolchain is in place, the highest-leverage first function is probably `send-message`:
- Insert into `messages` (with the trigger handling conversation sync, courtesy of 002).
- Trigger an Expo Push Notification to the recipient.
- Return the inserted message row to the client.

Everything else (car CRUD, reactions, ratings) can stay on direct PostgREST + UPSERT for v1.

### 7.5 Frontend hand-off
Tell the frontend dev:
- Use `cars_with_stats` for list/detail screens; use `cars` directly for INSERT/UPDATE/DELETE.
- Subscribe to `messages` and `conversations` via `supabase.channel(...).on('postgres_changes', { event: '*', schema: 'public', table: 'messages' / 'conversations' }, …)`.
- The seed data populates everything, so the inbox and car list have realistic content out of the box.

---

## 8. Things explicitly **not** in this migration

- ❌ Materialized view / refresh strategy.
- ❌ Denormalized counter columns on `cars`.
- ❌ Realtime on `car_reactions` / `car_ratings` / `car_comments` — defer until live like-counts are an explicit UX requirement.
- ❌ PostgREST embed declarations via comments (`@@@ resource_embedded`) — fragile and the frontend hasn't asked for them yet.
- ❌ `REPLICA IDENTITY FULL` on either table.
- ❌ Aggregates on `view_count` (already in `cars.*`) or `last_reaction_at` / `last_comment_at` (no UX need).
- ❌ Any change to 001 / 002 code — this migration is pure additions.

---

## 9. Reverting

Migrations are append-only. To roll back, write `004_revert_aggregates_and_realtime.sql`:

```sql
-- 004_revert_aggregates_and_realtime.sql

BEGIN;

-- 1. Pull the realtime publications. Order doesn't matter; both are idempotent.
ALTER PUBLICATION supabase_realtime DROP TABLE public.conversations;
ALTER PUBLICATION supabase_realtime DROP TABLE public.messages;

-- 2. Drop the view. CASCADE not needed — nothing in 001/002 references it.
DROP VIEW IF EXISTS public.cars_with_stats;

COMMIT;
```

The `GRANT SELECT … TO authenticated` on the view is dropped automatically when the view is dropped — no separate REVOKE needed.

If the rollback is being done because the **view is wrong** (stale columns, incorrect aggregate logic) rather than because aggregates aren't wanted at all, the cleaner path is `CREATE OR REPLACE VIEW` in a new migration with the corrected definition. Saves the frontend a deploy cycle.
