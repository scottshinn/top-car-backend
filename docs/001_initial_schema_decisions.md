# 001 Initial Schema — Decisions & Action Plan

Companion document for `supabase/migrations/001_initial_schema.sql`. Captures the design decisions, deviations from spec, trade-offs considered, and the work that follows from this migration. Intended for the backend dev (me, future-me) and as a hand-off reference for the frontend dev.

**Status:** migration written, not yet applied to a shared environment. Safe to revise until first `supabase db push`.

---

## 1. Context

Task is the first migration for the TOP CAR Supabase backend (React Native + Supabase rebuild of the Flutter/Firebase app). Source-of-truth references:

- `top-car-backend/CLAUDE.md` — backend conventions (UUID PKs, TIMESTAMPTZ, RLS-on-everything, soft delete preferred for UGC, prices in DECIMAL(12,2) SYP).
- `top-car-docs/ARCHITECTURE_ANALYSIS.md` — high-level target schema (Firestore → Postgres mapping, salvageable feature list).
- User's task brief — explicit table list, ordered for FK dependencies, with required columns and constraints.

No prior migrations exist; `supabase/migrations/` was empty.

---

## 2. Key decisions

### 2.1 `profiles` extends `auth.users` (1:1, PK = FK)

`profiles.id` is both the primary key and a foreign key to `auth.users(id)`. This is the canonical Supabase pattern and gives:

- One profile per auth user, enforced by the PK uniqueness.
- Cascade on auth-user deletion (no orphan profiles).
- Stable identity — every other table can FK to `profiles(id)` and still reach the auth user via the same UUID.

All other tables FK to `profiles(id)` rather than `auth.users(id)`. Reasoning: `auth.uid()` returns the same UUID for both, but FKing to `profiles` keeps app-domain data inside the `public` schema and lets us add denormalized profile columns without a join through `auth.users`.

### 2.2 `handle_new_user` trigger on `auth.users`

`SECURITY DEFINER` function with `SET search_path = public` (defeats search-path hijacking — see Supabase security advisory). Inserts a `profiles` row using `raw_user_meta_data->>'display_name'` if present, plus `auth.users.phone`. The frontend can pass `display_name` in the `signUp` options and it will land in the profile automatically.

Open question (not blocking): if Google OAuth users come in without a `display_name` in metadata, we might want to fall back to `raw_user_meta_data->>'full_name'` or `raw_user_meta_data->>'name'`. Defer until we wire OAuth — easier to know the actual shape Google returns.

### 2.3 Soft delete on `cars` and `car_comments` only

CLAUDE.md says soft-delete is preferred for user-generated content. Applied to `cars` (sellers may delist but still want to reference past listings in conversations) and `car_comments` (so reply chains don't unravel). **Not** applied to:

- `car_reactions`, `car_ratings` — no information value in keeping a deleted like; UPSERT-and-delete is fine.
- `conversations`, `messages` — kept for chat history integrity. We can revisit if abuse-reporting workflows need it.

The SELECT policies on `cars` and `car_comments` filter `deleted_at IS NULL`, so soft-deleted rows are invisible at the DB layer without app-side filtering.

### 2.4 `cardinality(images) BETWEEN 1 AND 10` instead of `array_length`

**Deviation from the task brief.** The brief said `array_length(images, 1) BETWEEN 1 AND 10`. I changed it to `cardinality(...)`. Reasoning:

- `array_length('{}', 1)` returns `NULL`, not `0`.
- `NULL BETWEEN 1 AND 10` evaluates to `NULL`.
- A `CHECK` constraint passes when its expression is `NULL`.
- Net result: an empty array `'{}'` would have **bypassed** the constraint.
- `cardinality(images)` returns `0` for empty arrays, so the check fires correctly.

Behavior is identical for non-empty arrays. Flagging this in the schema doc and in the column comment so it doesn't get reverted in review.

### 2.5 RLS policies — explicit `TO authenticated`

Every policy is scoped `TO authenticated`. Anonymous users (no JWT) get nothing. Rationale:

- The app requires sign-in (Google OAuth or Phone OTP) before any data view, per the existing Flutter UX.
- `auth.uid()` returns NULL for the `anon` role — relying on `auth.uid() = user_id` alone would silently fail-closed for anon and look like permission errors. Being explicit with `TO authenticated` makes the intent obvious.
- If a future "browse-without-signup" UX is introduced, we'll add narrow `TO anon` policies (e.g. read-only on `cars`) in a follow-up migration.

### 2.6 Conversation INSERT — buyer-only

`conversations` INSERT policy requires `auth.uid() = buyer_id`. The seller cannot create a conversation; they reply once the buyer has initiated. This matches the original Flutter UX where a "contact seller" button on a car detail screen kicks off the thread.

UPDATE allows either participant — needed so the sender can refresh `last_message`/`last_message_at` after each send. (Better long-term option: a trigger on `messages` insert that updates the conversation. Deferring to a later migration; see §5.)

### 2.7 Messages — `reply_to_id` self-FK uses `ON DELETE SET NULL`

If a parent message is deleted, the reply should remain visible — losing the reply along with it would be surprising and would cascade-delete unrelated content. `SET NULL` keeps the reply, just unlinks the quote.

### 2.8 Indexes — partial indexes on soft-delete tables

Indexes on `cars(city)`, `cars(created_at DESC)`, and `car_comments(car_id, created_at DESC)` are partial: `WHERE deleted_at IS NULL`. Two reasons:

1. The SELECT policies always filter `deleted_at IS NULL`, so the planner can use these indexes for the common path.
2. Smaller indexes — soft-deleted rows don't occupy index space.

`cars(user_id)` and `messages(sender_id)` are **not** partial because we want to support the seller dashboard ("show me my deleted listings too").

### 2.9 Full-text search — `'simple'` config, GIN index

Used `to_tsvector('simple', coalesce(title, '') || ' ' || coalesce(description, ''))` rather than `'arabic'` or `'english'`. Reasoning:

- The Postgres `'arabic'` text-search config exists but is limited; `'simple'` (no stemming, no stopword removal) is the safest default for mixed Arabic / English / Latinized brand names ("Toyota", "تويوتا", "BMW").
- We can revisit with a proper Arabic analyzer later if search quality is poor — that change is a swap of the index expression and a re-index.

Not a generated column yet — index is on the expression directly. If we end up doing many ranked searches with `ts_rank`, we'll add a stored generated column in a follow-up.

### 2.10 `view_count` is a plain INTEGER counter

Denormalized counter. The task brief said "INT default 0" — kept it simple. Increments will come from an Edge Function on car-detail view (so we can deduplicate per session and avoid bot inflation). Not using a trigger because the increment logic should not run on every naive `UPDATE cars` statement.

### 2.11 No DELETE policies on `profiles` and `conversations`

- **`profiles`:** the only legitimate way for a profile to disappear is via `auth.users` deletion (which cascades). No app-level "delete my profile" action exists, and adding the policy would require us to think about cascading user content first. Deferred.
- **`conversations`:** users don't delete threads in the original UX — they just stop replying. If "leave conversation" or "block" features ship later, we'll add the policy then.

---

## 3. Schema-shape notes for the frontend dev

Already covered in the `docs/schema.md` summary I wrote alongside the migration. Highlights worth re-stating:

- **Trust `auth.uid()`, never `user_id` from request bodies.** Edge Functions read it from the JWT.
- **Always filter `deleted_at IS NULL` is automatic** on `cars`/`car_comments` via RLS — but if you're on the service-role key (admin scripts), you'll see soft-deleted rows. Plan accordingly.
- **`conversations.last_message` / `last_message_at` are denormalized.** Until we add the message-insert trigger, the writer (frontend or Edge Function) is responsible for keeping them in sync. Document this in the chat API contract.
- **Reactions & ratings use UPSERT.** `INSERT ... ON CONFLICT (car_id, user_id) DO UPDATE` to flip a like or change a rating.

---

## 4. Risks & known gaps

| Risk | Severity | Mitigation |
|---|---|---|
| `last_message` drift if frontend forgets to update it | Medium | Add a message-insert trigger in `002_…` to make it automatic. |
| `view_count` inflation from refresh-spam | Low | Edge Function will dedupe per session before incrementing. |
| Search relevance with `'simple'` tsvector | Low | Acceptable for MVP; revisit when query patterns are observable. |
| RLS cost on `messages` (subquery to `conversations` per row) | Low for v1 | Conversation PK is indexed — EXISTS subquery is a single index lookup. Watch in prod. |
| `handle_new_user` runs `SECURITY DEFINER`; bug there = privileged failure | Medium | Function body is a single INSERT with column allowlist; pinned `search_path`. Cover in tests once we add a Deno test harness for triggers. |
| OAuth metadata key for display name (`display_name` vs `full_name` vs `name`) | Low | Defer until OAuth is wired; trivial to change in `002_…`. |

---

## 5. Action plan — what comes next

Ordered by what unblocks the most downstream work. The numbering here is tentative; final numbers come from `CLAUDE_CODE_CHECKLIST.md`.

### 5.1 Apply and verify the migration locally
- `supabase start` (Docker) and `supabase db reset` to apply 001.
- Sanity checks: insert a synthetic auth user, confirm the profile auto-creates; insert a car with `images = '{}'` and confirm the cardinality check rejects it; confirm RLS blocks cross-user updates.
- Capture any failures as a follow-up migration, **not** as edits to 001.

### 5.2 Seed data — `supabase/seed.sql`
- Arabic-first sample data: 4–6 profiles with Syrian phone numbers, 10–15 cars across دمشق / حلب / حمص / اللاذقية, a handful of reactions/ratings/comments, two or three conversations with messages.
- Realistic price ranges in SYP given current inflation (millions–billions).
- Goal: frontend dev can pull and immediately see the app populated.

### 5.3 `002_messages_triggers.sql` (or similar)
- Trigger on `messages` insert → update `conversations.last_message`, `last_message_at`.
- Optional: trigger to set `conversations.last_message_at = created_at` of the latest non-deleted message.

### 5.4 `003_aggregates_or_views.sql`
- View or materialized columns for `cars` showing `like_count`, `dislike_count`, `avg_rating`, `rating_count`, `comment_count`. Either a SQL view (cheap, always-fresh) or denormalized counters + triggers (faster reads, more moving parts). Decide once we know read patterns.

### 5.5 Realtime publication
- Add `messages` to `supabase_realtime` publication so the chat UI can subscribe. Possibly also `car_reactions` for live like-count updates.

### 5.6 Storage buckets (separate migration / config)
- We're using Cloudinary for images, so Supabase Storage is mostly unused. Confirm this is the final call before building any Storage policies. If we end up needing Storage for, say, voice messages, plan that bucket + RLS in a dedicated migration.

### 5.7 Edge Functions (later phase)
- `create-car` (multi-image upload coordination + insert)
- `get-car-detail` (car + aggregates + viewer's own reaction/rating + view_count increment)
- `send-message` (insert message + bump conversation + push notification)
- `react-to-car`, `rate-car` — likely not needed; UPSERT directly via PostgREST is enough.

### 5.8 Tests (Deno) — bootstrapped alongside the first Edge Function
- Migration tests: assert RLS blocks cross-user writes; assert `handle_new_user` creates a profile.
- Per Edge Function: one happy-path, one auth-failure.

---

## 6. Things explicitly **not** in this migration

So future-me doesn't go looking:

- ❌ Seed data — `supabase/seed.sql` (next task).
- ❌ Aggregate views / counters — deferred.
- ❌ Realtime publication membership — separate migration.
- ❌ Storage buckets / Storage RLS — Cloudinary-first, may never be needed.
- ❌ A `users` view exposing `auth.users` columns — RLS on `auth` is fragile; we expose `profiles` instead.
- ❌ Phone-number format validation (`+963…`) at the DB level — handled at the auth layer and in form validation.
- ❌ `is_admin` / role flags on `profiles` — no admin features yet.

---

## 7. Reverting

If we need to throw 001 out before it has been applied to a shared environment:

```bash
supabase db reset            # local: nukes the DB and reapplies migrations
rm supabase/migrations/001_initial_schema.sql
```

Once it's been applied to staging or prod, **do not edit it**. Add a `00X_…` migration that ALTERs / DROPs as needed (per CLAUDE.md §"Migrations are append-only").

---

## 8. Seed data

Companion: `supabase/seed.sql`. Idempotent fixture set — every INSERT uses `ON CONFLICT DO NOTHING`, every UPDATE is naturally idempotent. Safe to run repeatedly against a populated DB; `supabase db reset` runs it automatically against a fresh DB.

### 8.1 Hardcoded UUIDs (deterministic FK targets)

**Users** (5):

| UUID | Display name | City | Phone | Notes |
|---|---|---|---|---|
| `11111111-1111-1111-1111-111111111111` | أحمد العلي    | دمشق     | +963944123456 | mobile |
| `22222222-2222-2222-2222-222222222222` | مازن الحلبي   | حلب      | +963215551234 | Aleppo landline |
| `33333333-3333-3333-3333-333333333333` | رامي الخوري   | حمص      | +963933765432 | mobile |
| `44444444-4444-4444-4444-444444444444` | سامي العبدالله | اللاذقية | +963988221199 | mobile |
| `55555555-5555-5555-5555-555555555555` | ليلى الناصر   | دمشق     | +963114448888 | Damascus landline |

**Other entities** (UUID prefixes, sequential suffix):

- Cars: `c0000000-0000-0000-0000-00000000000{1..c}` (1–12, with 7 soft-deleted)
- Comments: `a0000000-0000-0000-0000-00000000000{1..a}` (1–10, with `…0a` soft-deleted)
- Conversations: `e0000000-0000-0000-0000-00000000000{1..3}`
- Messages: `f0000000-0000-0000-0000-00000000000{1..9}`

Ownership map (used to verify the no-self-react / no-self-rate invariant by hand):
- u1 → cars 1, 2 · u2 → cars 5, 6, 7 · u3 → cars 8, 9, 10 · u4 → cars 11, 12 · u5 → cars 3, 4

### 8.2 Deviations from the seed-task brief

- **None functional.** The fixture content matches the brief: 5 users, 12 cars (4/3/3/2 across Damascus/Aleppo/Homs/Lattakia), 1 soft-deleted car, ~25 reactions (skewed `like` with 3 `dislike`), 15 ratings (skewed 4–5), 10 comments (1 soft-deleted, 4 on car 11), 3 conversations matching the spec shapes (short text thread / text + image / single opener), 1 `reply_to_id` self-reference, manual `last_message` sync with TODO pointing at migration 002.
- **One stylistic note** worth flagging: the brief said "UPDATE profiles to fill in city and avatar_url." I implemented exactly that (five separate `UPDATE … WHERE id = …` statements) rather than a defensive UPSERT. If the trigger ever fails to create the profile but the auth.users insert succeeds, the city/avatar UPDATE will silently affect 0 rows. Fine for seed; flagging in case a future change makes the trigger conditional.

### 8.3 pgsql-specific surprises encountered

- **`auth.users` column requirements.** The brief listed exactly the columns Supabase needs for an inserted auth user to be valid: `instance_id`, `aud`, `role`, `email`, `phone`, `raw_user_meta_data`, `raw_app_meta_data`, `email_confirmed_at`, `phone_confirmed_at`, `created_at`, `updated_at`. Omitted `encrypted_password` deliberately — these seed users are display-only fixtures, not loginable. If we ever want them to be loginable (e.g. for end-to-end auth tests), we'll need `encrypted_password = crypt('password', gen_salt('bf'))` and the `auth` schema's bcrypt machinery. Out of scope here.
- **`ON CONFLICT DO NOTHING` interaction with the `handle_new_user` trigger.** Postgres skips `AFTER INSERT` triggers for rows that don't actually get inserted (i.e. the conflict-resolution path). So on a re-run, `auth.users` inserts no-op, the trigger doesn't re-fire, and we don't double-create profiles. This is the property we wanted; worth noting because it's the load-bearing mechanic for idempotency here.
- **UUID hex digits past 9.** Cars 10–12 and comment 10 use `…00000000000a`, `…b`, `…c` rather than decimal `…010`–`…012`. UUIDs are hex; using decimal-looking suffixes past 9 would be invalid. Cosmetic, but easy to get wrong when copy-pasting.
- **Image-only message.** Set `message_text = NULL` with `media_url` and `media_type = 'image'`. The 001 schema has no CHECK requiring at least one of the two to be non-null, so this passes — but it's a candidate for a future CHECK constraint if image-only chat turns out to be a common pattern and we want stricter shape guarantees.
- **`last_message_at` sort behavior with NULLS.** Conv 3's first message is the only message, but I still set `last_message_at` from it. The inbox indexes (`conversations_buyer_idx`, `…_seller_idx`) use `DESC NULLS LAST`, so a conversation with `last_message_at IS NULL` would sort to the bottom. Worth knowing if we ever start creating conversations with no opener message.
- **Service-role bypass.** `seed.sql` runs as `postgres` superuser, which bypasses RLS. So the buyer-only `conversations` INSERT policy doesn't bite us here even though, semantically, the seed inserts conversations from both buyer and seller perspectives. Roles in the seed are still set "honestly" (buyer = the contacter, seller = car owner) so the data shape mirrors what the policy would produce in prod.

### 8.4 What seed.sql does NOT do

- ❌ Set `view_count` increments via the future Edge Function — it's just a hardcoded value per car.
- ❌ Populate `read_at` for the most recent unread messages (intentional — gives the frontend something to render as "unread").
- ❌ Create any chat media in Cloudinary — URLs are placeholder-shaped (`/v1/seed/...`) and will 404 until real fixtures are uploaded. The frontend should render gracefully on broken image URLs.
- ❌ Seed any `auth.identities` rows. Phone-OTP users in real Supabase have a matching `auth.identities` row; seed users don't. Doesn't matter for read-side fixture testing, but it's why these users can't actually log in.
