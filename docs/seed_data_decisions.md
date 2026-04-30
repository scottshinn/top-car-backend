# Seed Data — Decisions & Action Plan

Companion document for `supabase/seed.sql`. Captures the design decisions, deviations from spec, and trade-offs taken while building the local-development fixture set. Intended as a stand-alone review artifact — read alongside `001_initial_schema_decisions.md` (which the seed depends on) but not a substitute for it.

**Status:** seed file written, not yet applied. Validated by inspection only — no `supabase db reset` run yet, so any pgsql-specific surprises in §6 are hypothesized, not observed.

---

## 1. Context

Goal: an idempotent fixture set that gives the frontend developer a populated app the moment they pull and run `supabase db reset`. Source-of-truth references:

- `top-car-backend/CLAUDE.md` — Arabic-first rule, Syrian-market localization (cities, +963 phones, SYP prices in DECIMAL(12,2)).
- `supabase/migrations/001_initial_schema.sql` — the schema and the `handle_new_user` trigger we have to interoperate with.
- `docs/001_initial_schema_decisions.md` — the design rationale behind the schema; informs which constraints the seed has to respect.
- User's task brief — explicit row counts, the soft-delete row, conversation shapes, idempotency requirement, manual `last_message` sync with TODO.

No prior seed file existed.

---

## 2. Key decisions

### 2.1 Hardcoded UUIDs everywhere

Every entity referenced by another entity uses a deterministic UUID rather than relying on `gen_random_uuid()` defaults. Pattern:

| Entity | UUID shape | Range |
|---|---|---|
| Users | `NNNNNNNN-NNNN-NNNN-NNNN-NNNNNNNNNNNN` (digit `N` repeated) | 1, 2, 3, 4, 5 |
| Cars | `c0000000-0000-0000-0000-00000000000X` | `1`–`c` (12 cars) |
| Comments | `a0000000-0000-0000-0000-00000000000X` | `1`–`a` (10 comments) |
| Conversations | `e0000000-0000-0000-0000-00000000000X` | `1`–`3` |
| Messages | `f0000000-0000-0000-0000-00000000000X` | `1`–`9` |

Why deterministic UUIDs: idempotency. `ON CONFLICT (id) DO NOTHING` only works if `id` is stable across runs — `gen_random_uuid()` defaults would re-insert duplicates on every run.

Why this pattern specifically: visually identifies the entity type at a glance when debugging, and "all-same-digit" UUIDs are a strong tell that you're looking at seed data, not real data.

### 2.2 Insert path: `auth.users` first, let the trigger create the profile

The schema's `handle_new_user` trigger fires `AFTER INSERT ON auth.users` and creates a `public.profiles` row. The brief required us to **work with** the trigger, not around it.

- `display_name` and `phone` go in via `auth.users.raw_user_meta_data->>'display_name'` and `auth.users.phone` — the trigger reads both.
- `city` and `avatar_url` are filled in by a follow-up `UPDATE public.profiles` because the trigger doesn't touch those columns.

This is the same data path the React Native app will exercise at sign-up time, so the seed doubles as a small integration test of the trigger.

### 2.3 Idempotency mechanics — and why they actually work

Three layers of idempotency:

1. **`auth.users` insert uses `ON CONFLICT (id) DO NOTHING`.** On a second run the rows are skipped — and crucially, AFTER INSERT triggers do NOT fire for skipped rows. So `handle_new_user` doesn't try to re-create the profile (which would fail with a PK violation, aborting the whole transaction).
2. **`UPDATE public.profiles`** is naturally idempotent — re-applying the same value is a no-op.
3. **Every other table** uses either `ON CONFLICT (id) DO NOTHING` (cars, comments, conversations, messages) or `ON CONFLICT (car_id, user_id) DO NOTHING` (reactions, ratings) keyed on the table's unique constraint.

This combination means `supabase db reset` (fresh DB) and re-running `psql -f seed.sql` against a populated DB both produce the same final state.

### 2.4 Realistic data over symmetric data

The brief explicitly warned against "unrealistic-looking round numbers like 100,000,000 for every car." So:

- Prices are intentionally varied: 165M, 195M, 215M, 235M, 295M, 385M, 425M, 545M, 675M, 850M, 925M, 1.275B SYP. Roughly correlated with year and model tier.
- View counts are scattered (28, 31, 42, 54, 65, 76, 87, 97, 118, 164, 203, 312) — not a uniform 100, not all proportional to age.
- Image counts vary 1–6 per car, not all 3.
- Created-at offsets are spread across 2–20 days back, not all `NOW()`.
- Reaction/rating counts per car vary — Car 11 (MG ZS) and Car 5 (Geely) are the "hot" listings, Car 10 (older C200) and Car 12 (Yaris) are quieter.

The frontend rendering this should look like a marketplace, not a unit test fixture.

### 2.5 Self-react / self-rate invariant — comment, not constraint

The brief said: "A user must never react to or rate their own car. Encode that as an assertion in a comment, not a runtime check."

Implemented exactly: a comment block above the reactions/ratings sections lists the ownership map and notes the invariant is hand-checked. No CHECK constraint, no trigger. Rationale (theirs, not mine): if we ever want a "demo seed user that reacts to its own listings" path for a marketing screenshot, a constraint would block it. The seed file is the right place for the rule, not the schema.

### 2.6 The soft-delete row choices

- **Car 7 (Mitsubishi Lancer 2010)** is soft-deleted. Picked an Aleppo car owned by user 2 (who has 3 listings) so user 2 still has 2 visible cars — the deleted one doesn't make their seller-profile look empty.
- **Comment `…0a`** (user 2 on car 3, "هل يمكنني الاتصال غدا للمعاينة؟") is soft-deleted. Picked a car-3 comment so the active comment count on car 3 stays 0 (clean test for a "no comments yet" empty state) while car 11 stays the busy thread.

Both rows have realistic created_at dates and a `deleted_at` strictly later than `created_at`. The frontend's SELECT policy filters them out — visible only via service-role admin queries.

### 2.7 Conversation timestamps and the `last_message_at` sort key

Conversations are staggered to give the inbox UI three distinct sort positions:

| Conv | Buyer → Seller | Last message | last_message_at offset from now |
|---|---|---|---|
| 3 | Mazen → Sami (MG ZS) | "السلام عليكم، أنا مهتم…" | -30 minutes |
| 2 | Ahmed → Mazen (Geely) | "نعم، يمكنك المعاينة…" | -1 day +40 min |
| 1 | Rami → Ahmed (Elantra) | "السعر ٤٠٠ مليون نهائي" | -4 days |

The inbox indexes (`conversations_buyer_idx`, `_seller_idx`, both `DESC NULLS LAST`) order these correctly without app-side sorting.

Each message inside a thread also has staggered `created_at` (offsets like `-5 days +20 minutes`, `+25 minutes`, `+30 minutes`, `-4 days`) so the chat-screen pagination can render a believable timeline rather than 4 messages in the same minute.

### 2.8 `read_at` left NULL on the most recent messages

Each conversation's *latest* message has `read_at = NULL` ("unread"); earlier messages have `read_at` set ~10–60 minutes after their `created_at`. This gives the frontend:

- Inbox unread badges to render (one unread per conversation).
- A way to test "mark as read" actions (set `read_at = NOW()` on the unread row, badge disappears).

If we'd marked everything read, the badge state machine would have nothing to exercise.

### 2.9 Image-only message — `message_text NULL`, `media_url + media_type` set

Conversation 2's middle message is image-only. The 001 schema permits this — there's no CHECK requiring at least one of `(message_text, media_url)` to be non-null. We rely on that gap deliberately; flagged in the schema decisions doc (§8.3) as a candidate for a future stricter constraint.

### 2.10 Manual `last_message` / `last_message_at` sync with a TODO

Three explicit `UPDATE conversations SET last_message = …, last_message_at = …` statements at the end of seed.sql. Comment above them points at migration 002 (the message-insert trigger from `001_initial_schema_decisions.md` §5.3).

When 002 lands and adds the trigger, this whole block can go — but seed.sql is currently the simplest data path that produces a coherent inbox state without depending on a not-yet-written trigger.

### 2.11 Wrapped in a single transaction

`BEGIN; … COMMIT;`. If anything fails (a CHECK violation, an FK that doesn't resolve, a typo in an Arabic literal that breaks UTF-8), nothing is committed and the DB stays in its prior state. Cleaner than partial seed states for debugging.

`ON CONFLICT DO NOTHING` cleanly handles the only expected re-run conflict (PK / unique). Other errors abort the transaction loudly, which is what we want.

### 2.12 Phone format — kept literal, not validated

All phones use `+963` prefix in the format `+963 11 …` (Damascus landline), `+963 21 …` (Aleppo landline), `+963 41 …` (would be Lattakia landline — none used here), `+963 9xx …` (mobile). Stored as a single string with no spaces (e.g. `+963944123456`) so the chat-button "tel:" link works without further parsing.

The schema has no DB-level phone validation (per `001_initial_schema_decisions.md` §6) — that lives at the auth layer and the React Native form layer. Seed data is hand-validated to conform.

---

## 3. Deviations from the seed-task brief

**One stylistic note, no functional deviations.**

- The brief said "UPDATE profiles to fill in city and avatar_url." I implemented exactly that: five separate `UPDATE … WHERE id = …` statements after the auth.users insert. A defensive UPSERT (`INSERT … ON CONFLICT (id) DO UPDATE SET city = EXCLUDED.city, avatar_url = EXCLUDED.avatar_url`) would be marginally more robust against the (very unlikely) case where the trigger fails to create a profile but the auth.users insert succeeds — in that scenario the UPDATE silently affects 0 rows. Followed the brief literally because: (a) the trigger has no failure path in its current form, (b) the brief was prescriptive, (c) loud breakage in an unlikely edge case is preferable to silent recovery. Flagged so a future refactor doesn't have to re-derive the reasoning.

Everything else matches the brief: 5 users with the prescribed `auth.users` columns, 12 cars across the four cities (4/3/3/2), 1 soft-deleted car, ~25 reactions skewed `like` with 3 `dislike`, 15 ratings skewed 4–5, 10 comments with one soft-deleted and 4 on a single car, 3 conversations matching the prescribed shapes (short price thread / text+image / single opener), one `reply_to_id` self-reference, manual `last_message` sync with TODO, BEGIN/COMMIT wrapper, top-of-file disclaimer, section comments, ON CONFLICT DO NOTHING throughout.

---

## 4. pgsql-specific surprises (anticipated)

### 4.1 `auth.users` minimum required columns

Supabase's `auth.users` has many columns, but for an inserted row to be valid you need:

- `id` (UUID PK)
- `instance_id` (UUID, defaults to the zero UUID for the default tenant)
- `aud` (text, `'authenticated'`)
- `role` (text, `'authenticated'`)
- `email` (text, unique)
- `phone` (text, unique-when-not-null)
- `raw_user_meta_data`, `raw_app_meta_data` (jsonb)
- `email_confirmed_at`, `phone_confirmed_at` (so the user is treated as verified)
- `created_at`, `updated_at`

`encrypted_password` is nullable in modern Supabase and is omitted here — these seed users are display-only fixtures, **not loginable**. If a future test needs them to actually log in, add `encrypted_password = crypt('password', gen_salt('bf'))` and seed a matching `auth.identities` row (see §5).

### 4.2 `ON CONFLICT DO NOTHING` and AFTER triggers

The whole idempotency model rests on a Postgres detail worth restating: when `ON CONFLICT DO NOTHING` skips a row, AFTER INSERT triggers do NOT fire for that row. If they did, a second `seed.sql` run would have the trigger try to re-insert into `profiles` and fail with a PK violation, aborting the whole transaction.

This is documented behavior, not a quirk, but it's load-bearing here. If anyone replaces `DO NOTHING` with `DO UPDATE SET …` in the future, the trigger semantics change (UPDATE triggers would fire) — flag for review.

### 4.3 UUID hex digits past 9

Cars 10, 11, 12 and comment 10 use `…00000000000a`, `…b`, `…c` rather than decimal-looking `…010`, `…011`, `…012`. UUIDs are hex; using `010` is **valid syntactically** but means "decimal 16" if you ever try to round-trip the number. Cosmetic for now, but the human eye reading the file should know that `…0a` is the 10th, not "the A series." Easy mistake to make when copy-pasting.

### 4.4 Service-role bypass during seed

`seed.sql` runs as the `postgres` superuser, which bypasses RLS. So the buyer-only `conversations` INSERT policy doesn't bite even though we're notionally inserting from the seller's perspective in some seed conversations. Roles in the seed are still set "honestly" (buyer = the contacter, seller = car owner), so the **data shape** mirrors what the policy would produce in prod — only the **insert path** differs.

### 4.5 Arabic in SQL string literals

Arabic text inside single-quoted SQL strings just works as long as the file is UTF-8 (no BOM needed; Postgres handles either). No apostrophes appear in any Arabic literal in this file, so there's no escaping required. If we ever add a piece of Arabic copy with a single quote, it'll need doubling (`''`) like any other SQL literal.

### 4.6 `last_message_at` with NULL

The inbox indexes use `DESC NULLS LAST`. A conversation with `last_message_at IS NULL` would sort to the bottom of the inbox. Every conversation here has at least one message, so this doesn't bite — but if a future flow ever creates a conversation with no opener message, the inbox UI needs to handle that bottom-sorted ghost.

---

## 5. Risks & known gaps

| Risk | Severity | Mitigation |
|---|---|---|
| Cloudinary placeholder URLs (`/v1/seed/…`) 404 in dev | Low | Frontend already needs to gracefully handle broken image URLs in production. Consider uploading real placeholder assets to the `seed/` Cloudinary folder if developer experience suffers. |
| Seed users can't actually log in (no `encrypted_password`, no `auth.identities`) | Low for fixture testing, Medium when we want auth E2E tests | Add a separate `seed_login.sql` (or extend this file behind a flag) that adds the password + identity rows. |
| Manual `last_message` sync drifts if someone edits message rows directly without re-running seed | Low | Goes away when migration 002 adds the trigger. |
| Hand-checked self-react/self-rate invariant could break on future seed edits | Low | The ownership map is in a comment block at §4 of the seed file. Review the map when editing reactions/ratings. |
| The whole seed file is one transaction — a single bad UTF-8 byte aborts everything | Low | UTF-8 validation happens at file load; broken Arabic would also fail loudly during write. |

---

## 6. Action plan — what comes next

### 6.1 Apply locally and verify
- `supabase db reset` → confirms migration 001 + this seed run cleanly together.
- Spot checks:
  - `SELECT count(*) FROM public.profiles` = 5
  - `SELECT count(*) FROM public.cars WHERE deleted_at IS NULL` = 11 (12 minus the soft-deleted Lancer)
  - `SELECT count(*) FROM public.car_comments WHERE deleted_at IS NULL` = 9 (10 minus the soft-deleted comment)
  - `SELECT id, last_message_at FROM public.conversations ORDER BY last_message_at DESC NULLS LAST` returns conv 3, conv 2, conv 1 in that order.
  - Re-run `psql -f supabase/seed.sql` and confirm all counts unchanged (true idempotency check).

### 6.2 If anything fails
- Fix in `seed.sql` — this file is not a migration and is not append-only.
- If a fix requires a schema change, that goes in a `00X_…` migration, not here.

### 6.3 Once 002 (message-insert trigger) lands
- Remove the manual `UPDATE conversations SET last_message…` block at the bottom of the file. The trigger will keep these in sync automatically once messages are inserted.

### 6.4 If we ever want loginable seed users
- Hash a known password: `crypt('password', gen_salt('bf'))` (requires `pgcrypto`, already enabled).
- Add `encrypted_password` to the auth.users insert.
- Insert matching rows into `auth.identities` with `provider = 'phone'`, `provider_id = <phone>`, `identity_data` JSONB. Match the shape Supabase Auth itself produces.
- Document the chosen seed password somewhere obvious — never use it outside local dev.

### 6.5 Frontend hand-off
- Tell the frontend dev: deterministic UUIDs are stable across resets, so they can hardcode them in screenshot tests and detail-page deep links.
- Surface this doc + `001_initial_schema_decisions.md` §8 in the project README's "running locally" section.

---

## 7. Things explicitly **not** in this seed

So future-me doesn't go looking:

- ❌ Loginable users (no `encrypted_password`, no `auth.identities`).
- ❌ Real images in the placeholder Cloudinary folder.
- ❌ View-count increments via the future `get-car-detail` Edge Function — `view_count` values here are hardcoded.
- ❌ Push-notification tokens on `auth.users` — we don't have that schema yet.
- ❌ Any data exercising the `messages.reply_to_id` ON DELETE SET NULL behavior (the parent message of the reply is never deleted in this seed).
- ❌ Edge cases that violate intentional invariants (e.g. self-reactions, conversations with `buyer_id = seller_id`, more than 10 images on a car, prices < 0). These fixtures represent valid app states, not the boundary cases — those belong in tests, not seed.

---

## 8. Reverting

If we need to throw this seed out and start over:

```bash
supabase db reset            # local: applies migrations + re-runs seed.sql against a fresh DB
# OR, to clear seed data without rerunning migrations:
psql … -c "TRUNCATE public.messages, public.conversations, public.car_comments, public.car_ratings, public.car_reactions, public.cars, public.profiles RESTART IDENTITY CASCADE; DELETE FROM auth.users WHERE id IN ('11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222', '33333333-3333-3333-3333-333333333333', '44444444-4444-4444-4444-444444444444', '55555555-5555-5555-5555-555555555555');"
```

The auth.users delete cascades to profiles (via the FK in 001) and from there to everything else, but the explicit TRUNCATE makes the intent obvious and runs faster on larger tables. Use either path; never both in the same script.
