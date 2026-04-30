# TOP CAR Backend — Decisions Index & Project State

Master decisions / state-of-play document. Write target whenever we pause and want a single place that says "here is everything that's been decided, here is the current state, here is what's open."

Per-migration rationale lives in the individual `00X_*_decisions.md` files. This doc is the **index** and the **cumulative state** — not a substitute for those.

**Last updated:** 2026-04-27 (after the documentation hand-off — schema.md, api.md, generated types, regen script).
**Local stack state:** all four migrations applied via `supabase db reset`, seed loaded, all verification spot checks passing. Nothing pushed to a shared environment.

---

## 1. Migration ledger

| # | File | Title | Applied locally | Pushed | Decisions doc |
|---|---|---|---|---|---|
| 001 | `supabase/migrations/001_initial_schema.sql` | Initial schema (7 tables, RLS, triggers, indexes) | ✅ | ❌ | [`001_initial_schema_decisions.md`](./001_initial_schema_decisions.md) |
| 002 | `supabase/migrations/002_messages_conversation_sync.sql` | Conversation last_message trigger + empty-message CHECK + helper fn | ✅ | ❌ | [`002_messages_conversation_sync_decisions.md`](./002_messages_conversation_sync_decisions.md) |
| 003 | `supabase/migrations/003_aggregates_and_realtime.sql` | `cars_with_stats` view + realtime publication for messages/conversations | ✅ | ❌ | [`003_aggregates_and_realtime_decisions.md`](./003_aggregates_and_realtime_decisions.md) |
| 004 | `supabase/migrations/004_handle_new_user_hardening.sql` | Backport `pg_temp` to `handle_new_user` search_path | ✅ | ❌ | [`004_handle_new_user_hardening_decisions.md`](./004_handle_new_user_hardening_decisions.md) |

**Append-only rule:** none of these are editable now that they've applied locally. Any further change goes in `005_…` or higher.

---

## 2. Seed state

| File | Purpose | Status |
|---|---|---|
| `supabase/seed.sql` | Idempotent dev fixture: 5 Arabic-named users, 12 cars (1 soft-deleted), 26 reactions, 15 ratings, 10 comments (1 soft-deleted), 3 conversations, 9 messages | ✅ Applies cleanly. The manual conversation-sync block was removed when 002 landed; seed now relies on the trigger. |

Decisions: [`seed_data_decisions.md`](./seed_data_decisions.md). Hardcoded UUIDs are deterministic across resets; safe for the frontend to hardcode in screenshot tests.

---

## 3. Cumulative schema state (at end of 004)

### 3.1 Tables — all RLS-enabled

| Table | Soft-delete | Updated-at trigger | Notes |
|---|---|---|---|
| `public.profiles`         | — | ✅ | PK = FK to `auth.users(id)`. Auto-created by `handle_new_user`. |
| `public.cars`             | ✅ `deleted_at` | ✅ | `images TEXT[]`, `cardinality(images) BETWEEN 1 AND 10`; full-text GIN index on title+description. |
| `public.car_reactions`    | — | — | UNIQUE(car_id, user_id). UPSERT to flip. |
| `public.car_ratings`      | — | — | UNIQUE(car_id, user_id). 1–5. |
| `public.car_comments`     | ✅ `deleted_at` | ✅ | |
| `public.conversations`    | — | — | UNIQUE(car_id, buyer_id, seller_id); buyer_id ≠ seller_id; denormalized last_message/at maintained by trigger. |
| `public.messages`         | — | — | `messages_must_have_content` CHECK (text-or-media); `media_type ∈ {image,video,audio}`; self-FK reply_to_id ON DELETE SET NULL. |

### 3.2 Views

| View | Purpose | Security |
|---|---|---|
| `public.cars_with_stats` | `cars.*` + (like_count, dislike_count, rating_count, avg_rating, comment_count) | `security_invoker = true` — RLS still applies. Read-only by design. |

### 3.3 Functions

| Function | Type | Hardening |
|---|---|---|
| `public.set_updated_at()` | Trigger fn (BEFORE UPDATE) | — |
| `public.handle_new_user()` | Trigger fn (AFTER INSERT on auth.users) | SECURITY DEFINER, search_path = `public, pg_temp` (since 004) |
| `public.message_preview(text, text)` | Helper | IMMUTABLE, PARALLEL SAFE, LANGUAGE sql |
| `public.maintain_conversation_last_message()` | Trigger fn (AFTER INSERT on messages) | SECURITY DEFINER, search_path = `public, pg_temp` |

### 3.4 Triggers

| Trigger | Table | Event | Function |
|---|---|---|---|
| `on_auth_user_created` | `auth.users` | AFTER INSERT | `handle_new_user` |
| `profiles_set_updated_at` | `profiles` | BEFORE UPDATE | `set_updated_at` |
| `cars_set_updated_at` | `cars` | BEFORE UPDATE | `set_updated_at` |
| `car_comments_set_updated_at` | `car_comments` | BEFORE UPDATE | `set_updated_at` |
| `trg_messages_update_conversation_last_message` | `messages` | AFTER INSERT | `maintain_conversation_last_message` |

### 3.5 Realtime publication membership (`supabase_realtime`)

| Schema | Table |
|---|---|
| `public` | `messages` |
| `public` | `conversations` |

REPLICA IDENTITY at default (PK only). INSERT events carry full new row; UPDATE/DELETE events carry only PK in the `old` payload.

### 3.6 RLS posture summary

| Table | SELECT | INSERT | UPDATE | DELETE |
|---|---|---|---|---|
| `profiles`        | any auth | self only | self only | — (cascade only) |
| `cars`            | any auth, `deleted_at IS NULL` | owner only | owner only | owner only |
| `car_reactions`   | any auth | self only | self only | self only |
| `car_ratings`     | any auth | self only | self only | self only |
| `car_comments`    | any auth, `deleted_at IS NULL` | self only | self only | self only |
| `conversations`   | participants | buyer-only init | participants | — |
| `messages`        | participants | participants, `sender = auth.uid()` | participants | sender only |

All policies are `TO authenticated`. No `anon` role policies — anonymous users see nothing.

---

## 4. Outstanding work

### 4.1 Migrations on the slate (not yet written)

| Candidate | Source | Why deferred |
|---|---|---|
| Message AFTER DELETE / AFTER UPDATE sync trigger | 002 §6.4, 003 §7.3 | Wait until a delete-message or edit-message UX is actually being built. |
| Materialized view or denormalized counter columns on `cars` | 003 §5 | Wait until EXPLAIN ANALYZE on a real list query shows a problem. |
| `REPLICA IDENTITY FULL` on `messages` / `conversations` | 003 §2.8 | Wait until frontend needs old-row data on UPDATE/DELETE realtime events. |
| Add `car_reactions` to realtime publication | 003 §8 | Wait until live like-counts are an explicit UX requirement. |
| `anon` role read-only policy on `cars` (browse-without-signup) | 001 §2.5 | Product hasn't decided. |

### 4.2 Non-migration work pending

| Item | Why it matters | Status |
|---|---|---|
| Edge Functions toolchain bootstrap | Prereq for any Edge Function. Need `supabase/functions/_shared/{types,cors,auth}.ts`, `tests/_shared/test_helpers.ts`, `docs/api.md` skeleton for Edge Function endpoints. | **Not started.** Has opinions to align on (CORS posture, JWT-validation helper shape). The PostgREST/Realtime cookbook side of `docs/api.md` is now written; Edge Function endpoints will be added to the same file as they ship. |
| Generate `database.types.ts` | Frontend + Edge Function type safety | ✅ Done (2026-04-27). File at repo root: `database.types.ts`. Regenerate via `./scripts/regen-types.sh` after every migration. |
| First Edge Function (`send-message` likely) | Phase 2.2 / 3.1 of `CLAUDE_CODE_CHECKLIST.md`. Inserts message + sends Expo Push. | Blocked on toolchain. |
| `docs/schema.md` for the frontend dev | Hand-off doc — table list, RLS rules, key relationships | ✅ Done (2026-04-27). Paired with `docs/api.md` (PostgREST/Realtime cookbook). See `docs/docs_handoff_decisions.md` for the rationale. |
| Push to a shared environment (staging / prod) | Wider testing | **Not done.** All four migrations are local-only. Next-up — see §7 resume-here checklist. |

### 4.3 Things deliberately not on the slate

- Storage buckets / Storage RLS — Cloudinary-first, may never be needed (001 §6).
- Phone-number format validation in the DB — handled at auth + form layer (001 §6).
- Admin / role flags on profiles — no admin features yet (001 §6).
- Loginable seed users (`encrypted_password` + `auth.identities`) — fixture testing doesn't need them (seed §7).

---

## 5. Cross-cutting decisions to remember

These don't belong to any single migration and shouldn't be re-litigated when reviewing future work.

1. **All RLS policies use `TO authenticated`.** Anon users get nothing. If browse-without-signup ships, narrow `TO anon` policies will be added — never broaden the `authenticated` ones.
2. **Soft delete for user-generated content (cars, comments) only.** Reactions/ratings hard-delete; conversations and messages are kept whole for chat-history integrity.
3. **Trust `auth.uid()`, never the request body's `user_id`.** Edge Functions read the JWT.
4. **Migrations are append-only** once applied locally. Any change to a prior migration's behavior is a new migration with its own decisions doc.
5. **SECURITY DEFINER trigger functions pin `search_path = public, pg_temp`.** As of 004, both functions in this codebase follow the rule.
6. **Hardcoded UUIDs in seed data are deterministic** across resets. Frontend may hardcode them in tests.
7. **Frontend reads from `cars_with_stats` for list/detail screens; writes to `cars` directly.** The view is read-only by design.
8. **`avg_rating` is NULL when no ratings, not 0.** "Not yet rated" ≠ "rated zero."
9. **Cloudinary is the only image host.** ImgBB was dropped; Supabase Storage is unused for v1.
10. **Arabic-first sample data, Syrian-market context.** Cities دمشق/حلب/حمص/اللاذقية, +963 phones, SYP prices in DECIMAL(12,2).

---

## 6. Verified-locally state (as of 2026-04-26 pause)

After `supabase db reset` against a fresh local stack:

- 5 profiles, 12 cars (11 active + 1 soft-deleted), 26 reactions, 15 ratings, 10 comments (9 active + 1 soft-deleted), 3 conversations, 9 messages.
- Trigger-maintained `last_message_at` orders the conversation list correctly (conv 3 → conv 2 → conv 1 by recency).
- `cars_with_stats` view returns 11 rows for `authenticated` (RLS-filtered) and 12 for `postgres` (RLS-bypassed).
- Both `messages` and `conversations` are in `supabase_realtime`.
- `handle_new_user` and `maintain_conversation_last_message` both have `proconfig = {"search_path=public, pg_temp"}`.
- Empty-message INSERT is rejected by `messages_must_have_content`.
- Backdated message INSERT does not move `conversations.last_message_at` backward.

All assertions reproducible by `supabase db reset` plus the spot checks documented in each per-migration decisions doc.

---

## 7. Resume-here checklist for the next session

When picking back up:

1. Read this file.
2. `supabase start` (if the local stack is down) and `supabase db reset` to restore known-good state.
3. Confirm the verified-state checks in §6 still pass — if any fail, treat that as an incident, not a "just rerun" situation.
4. Pick from §4.1 (migrations) or §4.2 (non-migration work). If unsure, the Edge Functions toolchain bootstrap (§4.2) is the highest-leverage next step — it unblocks the entire Edge Functions phase, but has opinions to align on first.
5. Whatever you pick, follow the same pattern: write the change, apply locally, run verification, write the per-item decisions doc, **stop before pushing to a shared environment** until the user reviews.
6. After any migration that changes the `public` schema: run `./scripts/regen-types.sh` and commit the resulting `database.types.ts` diff. Update `docs/schema.md` ("as of migration NNN" line + the touched section) in the same commit. Type drift between `database.types.ts` and the schema is the single most likely source of frontend breakage.

---

## 8. Doc inventory

```
docs/
├── decisions.md                                          # this file — index + state
├── 001_initial_schema_decisions.md                       # full
├── 002_messages_conversation_sync_decisions.md           # full
├── 003_aggregates_and_realtime_decisions.md              # full
├── 004_handle_new_user_hardening_decisions.md            # short — small migration
├── seed_data_decisions.md                                # full
├── docs_handoff_decisions.md                             # documentation-only task: schema.md + api.md + database.types.ts + regen script
├── schema.md                                             # frontend-facing: what exists (tables, views, RLS, realtime, auth)
└── api.md                                                # frontend-facing: how to call it (cookbook, snippets, error codes, perf)
```

Generated artifacts and tooling:

```
database.types.ts                                         # repo root — generated from local schema, do not hand-edit
scripts/regen-types.sh                                    # idempotent regen path — run after every migration
```

When a new migration ships, add `00X_<name>_decisions.md` here and update §1 of this file. Update `schema.md` in the same commit; regen `database.types.ts`.

---

## 9. Known operational quirks

(Things that aren't bugs but will trip up a future session if forgotten.)

- **`supabase db reset` sometimes returns non-zero** from a post-restart Storage HTTP probe (502 / context-deadline timeout) even when SQL succeeded. Check actual DB state, don't trust the exit code alone. Documented in 002 §4.1.
- **`docker exec` heredoc** silently drops stdin without `-i`. Always use `docker exec -i ...` when piping SQL. Documented in 002 §4.2.
- **`COUNT(*)` returns BIGINT**, which PostgREST serializes as a JSON string. Cast counts to INTEGER in views. Documented in 003 §2.5 / §4.3.
- **`CREATE OR REPLACE TRIGGER`** is PG 14+. Fine on Supabase (PG 15) but would need rewriting for older Postgres. Documented in 002 §4.4.
- **`security_invoker = true` on views** is PG 15+. Same as above.
- **`ON CONFLICT DO NOTHING` skips AFTER triggers** for the skipped row. The seed's idempotency relies on this for `auth.users` re-runs not double-firing `handle_new_user`. Documented in seed §4.2.
