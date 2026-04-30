# TOP CAR Backend — Schema Reference

## Reading this doc

This is generated prose, not generated SQL. It reflects the schema as of migration `004_handle_new_user_hardening.sql`. **Last updated: 2026-04-27.** Regenerate by hand whenever a migration lands. The source of truth is the migration files in `supabase/migrations/`; this doc exists for ergonomic lookup, not as the contract. If something here disagrees with the SQL, the SQL wins — open a PR against this file.

The companion file is `docs/api.md` — that's the cookbook of "how to call it." This doc is "what exists."

---

## Quick orientation

- **Backend stack:** Supabase = PostgreSQL 15 + PostgREST (auto-generated REST API) + Realtime (logical replication over WebSocket) + GoTrue (Auth).
- **All tables live in the `public` schema.** RLS is enabled on every one of them.
- **Anonymous users see nothing.** Every RLS policy is `TO authenticated`. The frontend must complete sign-in (Google OAuth or Phone OTP, +963) before any read or write.
- **Trust `auth.uid()`, never the `user_id` from a request body.** PostgREST + RLS enforce this for direct table writes; Edge Functions read it from the JWT.
- **Frontend reads from `cars_with_stats` for list/detail screens. Writes target the base `cars` table.** The view is read-only.
- **Realtime subscriptions on `messages` and `conversations`** drive the chat receive path and inbox live-updates.
- **Cloudinary is the only image host.** Supabase Storage is unused. Image URLs are stored as plain `TEXT` in `cars.images` and `messages.media_url`.

The generated TypeScript types live at the repo root in `database.types.ts`. Regenerate with `./scripts/regen-types.sh`.

The TypeScript snippets in this doc assume a typed Supabase client wired up like:

```ts
// frontend/src/services/supabase.ts (or equivalent)
import { createClient } from '@supabase/supabase-js'
import AsyncStorage from '@react-native-async-storage/async-storage'
import type { Database } from '../../../database.types'

export const supabase = createClient<Database>(
  process.env.EXPO_PUBLIC_SUPABASE_URL!,
  process.env.EXPO_PUBLIC_SUPABASE_ANON_KEY!,
  {
    auth: {
      storage: AsyncStorage,
      autoRefreshToken: true,
      persistSession: true,
      detectSessionInUrl: false,
    },
  }
)
```

The exact import path for `Database` depends on where the frontend code lives relative to the repo root. Examples below import from `'@/database.types'` for brevity — adapt to the project's path alias.

---

## Tables

### profiles

App-side profile data, one row per `auth.users` row, populated automatically by the `handle_new_user` trigger.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | FK to `auth.users(id)` ON DELETE CASCADE. Equal to `auth.uid()` for the signed-in user. |
| `display_name` | `text \| null` | Set by trigger from `auth.users.raw_user_meta_data->>'display_name'`. May be NULL on Google OAuth users until the app fills it in. |
| `phone` | `text \| null` | Public-display phone (Syrian +963 format). The authenticated phone is in `auth.users.phone`. |
| `city` | `text \| null` | NOT set by the trigger. App must populate via UPDATE after sign-up. |
| `avatar_url` | `text \| null` | Cloudinary URL. NOT set by the trigger. |
| `created_at` | `timestamptz` | `DEFAULT NOW()`. |
| `updated_at` | `timestamptz` | Maintained by the `set_updated_at` trigger on UPDATE. |

**Constraints:** PK is also FK to `auth.users`, so cascade-delete on auth user removal. No unique constraints beyond the PK. No CHECKs.

**RLS (what the frontend sees):**
- **SELECT:** any authenticated user can read every profile (it's a marketplace — sellers need to be visible).
- **INSERT:** only `auth.uid() = id`. In practice the frontend never INSERTs into `profiles` — the trigger handles it.
- **UPDATE:** only `auth.uid() = id`. A user can update their own profile only.
- **DELETE:** no policy. Profiles disappear only when the underlying `auth.users` row is deleted.

**Common queries:**

```ts
// Get the signed-in user's profile.
import type { Database } from '@/database.types'
type Profile = Database['public']['Tables']['profiles']['Row']

const { data: { user } } = await supabase.auth.getUser()
const { data: profile, error } = await supabase
  .from('profiles')
  .select('id, display_name, phone, city, avatar_url')
  .eq('id', user!.id)
  .single<Profile>()
```

```ts
// Update city + avatar after onboarding.
const { error } = await supabase
  .from('profiles')
  .update({ city: 'دمشق', avatar_url: cloudinaryUrl })
  .eq('id', user!.id)
```

```ts
// Look up a seller by id (e.g. on a car detail screen).
const { data: seller } = await supabase
  .from('profiles')
  .select('display_name, city, avatar_url, phone')
  .eq('id', sellerId)
  .single()
```

---

### cars

Car listings. Soft-deleted via `deleted_at` — rows with a non-NULL `deleted_at` are invisible at the DB layer (the SELECT policy filters them).

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | `DEFAULT gen_random_uuid()`. |
| `user_id` | `uuid` | FK to `profiles(id)` ON DELETE CASCADE. The seller. |
| `title` | `text` | Required. |
| `price` | `numeric(12,2)` | Required. SYP. CHECK `price >= 0`. Inflation-tolerant width. |
| `description` | `text \| null` | Free text. |
| `phone` | `text \| null` | Display phone for this listing. Often the same as `profiles.phone` but per-listing in case the seller wants a different contact. |
| `city` | `text \| null` | Damascus, Aleppo, Homs, Lattakia, etc. (Arabic). |
| `images` | `text[]` | Cloudinary URLs. **CHECK `cardinality(images) BETWEEN 1 AND 10`** — at least one, at most ten. |
| `view_count` | `integer` | Denormalized counter. Frontend should not increment directly; the future `get-car-detail` Edge Function will dedupe per session. |
| `deleted_at` | `timestamptz \| null` | Soft-delete marker. NULL = active. |
| `created_at` | `timestamptz` | `DEFAULT NOW()`. |
| `updated_at` | `timestamptz` | Maintained by trigger on UPDATE. |

**Constraints worth knowing:**
- **`cardinality(images) BETWEEN 1 AND 10`.** Inserting `images: []` fails. Inserting more than 10 fails. The `cardinality(...)` form (not `array_length`) was chosen specifically because `array_length('{}', 1)` returns NULL, which would have bypassed the check.
- **`price >= 0`.** Negative prices fail.
- A GIN index over `to_tsvector('simple', title || description)` exists for full-text search — see "Things you cannot do (yet)" for why PostgREST `textSearch` doesn't work against it today.

**RLS:**
- **SELECT:** any authenticated user, but only rows with `deleted_at IS NULL`. Soft-deleted cars are invisible to the frontend.
- **INSERT:** only when `auth.uid() = user_id`. You can only post your own listings.
- **UPDATE:** only the owner (`auth.uid() = user_id`).
- **DELETE:** only the owner. In practice prefer soft-delete (`UPDATE … SET deleted_at = NOW()`) over hard-delete to keep references in conversations intact.

**Common queries:**

```ts
// Create a new listing.
const { data, error } = await supabase
  .from('cars')
  .insert({
    user_id: user!.id,                    // must match auth.uid() or RLS rejects
    title: 'هيونداي إلنترا 2018',
    price: 195_000_000,
    description: 'حالة ممتازة، فحص كامل',
    phone: '+963944123456',
    city: 'دمشق',
    images: [cloudinaryUrl1, cloudinaryUrl2],
  })
  .select()
  .single()
```

```ts
// Update own listing.
const { error } = await supabase
  .from('cars')
  .update({ price: 185_000_000 })
  .eq('id', carId)
  // RLS already filters to owner; the .eq() narrows to the row.
```

```ts
// Soft-delete own listing.
const { error } = await supabase
  .from('cars')
  .update({ deleted_at: new Date().toISOString() })
  .eq('id', carId)
```

For list/detail reads, use `cars_with_stats` instead — see Views below.

---

### car_reactions

Per-(car, user) like-or-dislike. UPSERT to flip.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | `DEFAULT gen_random_uuid()`. |
| `car_id` | `uuid` | FK to `cars(id)` ON DELETE CASCADE. |
| `user_id` | `uuid` | FK to `profiles(id)` ON DELETE CASCADE. |
| `reaction_type` | `text` | CHECK `IN ('like', 'dislike')`. |
| `created_at` | `timestamptz` | `DEFAULT NOW()`. |

**Constraints:** `UNIQUE(car_id, user_id)` — one reaction per user per car. The unique constraint is the `onConflict` target for UPSERT.

**RLS:**
- **SELECT:** any authenticated user. (The aggregates view depends on this.)
- **INSERT/UPDATE/DELETE:** only `auth.uid() = user_id`.

The schema does not enforce "you cannot react to your own car" — that's a UX rule, not a DB rule. Hide the like/dislike buttons on your own listings client-side.

**Common queries:**

```ts
// Toggle a like (UPSERT).
const { error } = await supabase
  .from('car_reactions')
  .upsert(
    { car_id: carId, user_id: user!.id, reaction_type: 'like' },
    { onConflict: 'car_id,user_id' }
  )
```

```ts
// Get the current user's reaction on a specific car.
const { data, error } = await supabase
  .from('car_reactions')
  .select('reaction_type')
  .eq('car_id', carId)
  .eq('user_id', user!.id)
  .maybeSingle()                          // null if not yet reacted
```

```ts
// Remove a reaction (un-like).
const { error } = await supabase
  .from('car_reactions')
  .delete()
  .eq('car_id', carId)
  .eq('user_id', user!.id)
```

---

### car_ratings

1–5 star ratings, one per (car, user). UPSERT to change.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | |
| `car_id` | `uuid` | FK to `cars(id)`. |
| `user_id` | `uuid` | FK to `profiles(id)`. |
| `rating` | `integer` | CHECK `BETWEEN 1 AND 5`. |
| `created_at` | `timestamptz` | |

**Constraints:** `UNIQUE(car_id, user_id)`. CHECK `rating BETWEEN 1 AND 5`.

**RLS:** identical shape to `car_reactions`. SELECT for any authenticated user; INSERT/UPDATE/DELETE for self only.

**Common queries:**

```ts
// Rate a car (UPSERT — same call for first-time rate or change).
const { error } = await supabase
  .from('car_ratings')
  .upsert(
    { car_id: carId, user_id: user!.id, rating: 5 },
    { onConflict: 'car_id,user_id' }
  )
```

```ts
// Get the current user's rating on a specific car.
const { data, error } = await supabase
  .from('car_ratings')
  .select('rating')
  .eq('car_id', carId)
  .eq('user_id', user!.id)
  .maybeSingle()
```

---

### car_comments

Comments on a car listing. Soft-deleted via `deleted_at`.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | |
| `car_id` | `uuid` | FK to `cars(id)` ON DELETE CASCADE. |
| `user_id` | `uuid` | FK to `profiles(id)` ON DELETE CASCADE. |
| `text` | `text` | Required. |
| `deleted_at` | `timestamptz \| null` | NULL = visible. |
| `created_at` | `timestamptz` | |
| `updated_at` | `timestamptz` | Maintained by trigger. |

**Constraints:** none beyond the FKs and NOT NULLs.

**RLS:**
- **SELECT:** any authenticated user, only rows with `deleted_at IS NULL`.
- **INSERT/UPDATE/DELETE:** only `auth.uid() = user_id`.

**Common queries:**

```ts
// List comments on a car (newest first).
import type { Database } from '@/database.types'
type Comment = Database['public']['Tables']['car_comments']['Row']

const { data: comments, error } = await supabase
  .from('car_comments')
  .select('id, text, created_at, user_id')
  .eq('car_id', carId)
  .order('created_at', { ascending: false })
  .range(0, 19)                           // 20 per page
```

```ts
// Add a comment.
const { error } = await supabase
  .from('car_comments')
  .insert({ car_id: carId, user_id: user!.id, text: 'هل السعر قابل للتفاوض؟' })
```

```ts
// Soft-delete own comment.
const { error } = await supabase
  .from('car_comments')
  .update({ deleted_at: new Date().toISOString() })
  .eq('id', commentId)
```

---

### conversations

One conversation per `(car, buyer, seller)` triple. Denormalized `last_message` + `last_message_at` columns are maintained automatically by a trigger — **the frontend MUST NOT update them.**

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | |
| `car_id` | `uuid` | FK to `cars(id)`. The car the conversation is about. |
| `buyer_id` | `uuid` | FK to `profiles(id)`. The user who reached out. |
| `seller_id` | `uuid` | FK to `profiles(id)`. The car owner. |
| `last_message` | `text \| null` | Trigger-maintained preview text. ≤ 200 chars; image messages render as `'📷 صورة'`, video as `'🎥 فيديو'`, audio as `'🎤 رسالة صوتية'`. |
| `last_message_at` | `timestamptz \| null` | Trigger-maintained. Inbox sort key. NULL until the first message is sent. |
| `created_at` | `timestamptz` | |

**Constraints:**
- **`UNIQUE(car_id, buyer_id, seller_id)`** — only one conversation per car-buyer-seller combo.
- **`CHECK (buyer_id <> seller_id)`** — you cannot start a conversation with yourself.
- The `last_message_at` update is monotonic: backdated message inserts (created_at older than the current `last_message_at`) do NOT clobber the preview. This matters for admin/replay tools, not for normal app use.

**RLS:**
- **SELECT:** participants only — `auth.uid() = buyer_id OR auth.uid() = seller_id`.
- **INSERT:** **buyer-only.** The seller cannot create a conversation; they reply once the buyer initiates. `auth.uid() = buyer_id` is enforced.
- **UPDATE:** either participant. (Used by the trigger via SECURITY DEFINER, but a participant could in principle write — don't.)
- **DELETE:** no policy. Threads are not user-deletable.

**Frontend rule: never write to `last_message` or `last_message_at` directly.** The 002 trigger handles them on every `messages` INSERT. Setting them by hand will appear to work, but the next real message insert will overwrite, and a backdated insert plus a manual write will produce drift.

**Common queries:**

```ts
// Start a conversation as a buyer.
const { data: conversation, error } = await supabase
  .from('conversations')
  .insert({
    car_id: carId,
    buyer_id: user!.id,                   // must be auth.uid() (RLS)
    seller_id: car.user_id,               // the car's owner
  })
  .select()
  .single()
```

```ts
// Inbox — list conversations the user participates in, newest activity first.
const { data, error } = await supabase
  .from('conversations')
  .select('id, car_id, buyer_id, seller_id, last_message, last_message_at')
  .or(`buyer_id.eq.${user!.id},seller_id.eq.${user!.id}`)
  .order('last_message_at', { ascending: false, nullsFirst: false })
```

---

### messages

Chat messages. The realtime publication tails this table — chat-receive subscribes here.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | |
| `conversation_id` | `uuid` | FK to `conversations(id)` ON DELETE CASCADE. NOT NULL. |
| `sender_id` | `uuid` | FK to `profiles(id)`. |
| `message_text` | `text \| null` | Optional — see CHECK below. |
| `media_url` | `text \| null` | Cloudinary URL for image/video/audio. |
| `media_type` | `text \| null` | CHECK `IN ('image', 'video', 'audio')`. |
| `reply_to_id` | `uuid \| null` | Self-FK to `messages(id)` ON DELETE SET NULL. Quoted-reply target. If the parent is deleted, the reply remains but the quote-link clears. |
| `read_at` | `timestamptz \| null` | NULL = unread. Set by the recipient. |
| `created_at` | `timestamptz` | |

**Constraints:**
- **`messages_must_have_content` CHECK:** every message must carry either non-empty text *or* a media URL. Specifically: `(message_text IS NOT NULL AND char_length(btrim(message_text)) > 0) OR media_url IS NOT NULL`. Empty/whitespace-only messages with no media are rejected. `char_length` (not `octet_length`) means a single Arabic character counts as one.
- **Image-only messages** are valid: `message_text: null`, `media_url: <cloudinary>`, `media_type: 'image'`. The trigger renders the preview as `'📷 صورة'`.
- `media_type` without `media_url` is allowed schema-wise but pointless — set both together.

**RLS:**
- **SELECT:** participants only. Implemented as an `EXISTS` subquery against `conversations` — i.e. you can read messages in a conversation iff you're its buyer or seller.
- **INSERT:** participants only AND `auth.uid() = sender_id`. You can't impersonate the other side.
- **UPDATE:** participants only. Used to set `read_at`. Either participant can update — keep updates narrow on the client (only set `read_at`; don't mutate text).
- **DELETE:** sender only.

**No edit-message UX exists today.** If you UPDATE `message_text`, the trigger does NOT recompute the conversation preview — it only fires AFTER INSERT. Same for DELETE: deleting the most recent message will leave a stale `last_message`. Documented as a known gap.

**Common queries:** see `docs/api.md` for the full chat cookbook (subscribe, send, mark-read).

---

## Views

### cars_with_stats

A read-only projection that gives the frontend every column from `cars` plus per-car aggregates in a single query. **This is the view list/detail screens should use.**

```
cars.* + like_count + dislike_count + rating_count + avg_rating + comment_count
```

- `like_count`, `dislike_count`, `rating_count`, `comment_count` are **`integer`** (cast inside the view, not `bigint`). Default to **0** when no rows exist for that car. They arrive as JS numbers, not strings — no `parseInt` needed.
- `avg_rating` is **`numeric(_, 2)` and is NULL when `rating_count = 0`.** Render "no ratings yet" for that case — do **not** show "0.00 stars". (Coalescing avg to 0 was an explicit non-decision: rated-zero is not the same signal as not-yet-rated.)
- `comment_count` filters out soft-deleted comments. Soft-deleted comments don't increment.
- The view is **read-only.** `INSERT`/`UPDATE`/`DELETE` against `cars_with_stats` will fail (the GROUP BYs make it non-auto-updatable). All writes target `cars` directly.
- The view was created `WITH (security_invoker = true)`. RLS on `cars`, `car_reactions`, `car_ratings`, `car_comments` applies transitively — as `authenticated` you see the same set of cars as `SELECT * FROM cars` would return (i.e. soft-deleted cars are filtered out).

**TypeScript type:** `Database['public']['Views']['cars_with_stats']['Row']`. Note that every column is typed `T | null` even though the underlying `cars` table requires most of them to be NOT NULL — that's how PostgREST type generation handles views. In practice the only fields that can actually be NULL on a real row are `deleted_at`, `description`, `phone`, `city` (matching the base table), and `avg_rating`.

**Example list query:**

```ts
import type { Database } from '@/database.types'
type CarWithStats = Database['public']['Views']['cars_with_stats']['Row']

const { data: cars, error } = await supabase
  .from('cars_with_stats')
  .select(
    'id, title, price, city, images, view_count, created_at, ' +
    'like_count, dislike_count, rating_count, avg_rating, comment_count'
  )
  .order('created_at', { ascending: false })
  .range(0, 19)                           // 20 per page

if (error) throw error
const list: CarWithStats[] = cars ?? []
```

---

## Realtime

Both `messages` and `conversations` are members of the `supabase_realtime` publication. The frontend subscribes via `supabase.channel(...).on('postgres_changes', ...)`.

`REPLICA IDENTITY` is at the default (PK only). This matters for what's in the change payload:

- **INSERT events carry the full new row.** This is what makes chat-receive work — the new message arrives complete.
- **UPDATE and DELETE events carry only the PK in the `old` payload.** The `new` payload on UPDATE has the full new row. So:
  - `UPDATE messages SET read_at = NOW()` → handler gets the new row plus the message id. Good for "mark read" UI sync.
  - `DELETE FROM messages WHERE id = …` → handler gets the message id. Enough to remove from the UI; the old text is gone.
  - A future "edit message" UX would NOT see the old `message_text` in the payload, only the new one.

If a use case ever needs the old row on UPDATE/DELETE, switch to `REPLICA IDENTITY FULL` in a follow-up migration. Don't toggle preemptively — WAL volume rises.

### messages

**Why subscribe:** chat-receive. When a chat screen is open for conversation X, subscribe to inserts on messages where `conversation_id = X`.

```ts
const channel = supabase
  .channel(`conversation:${conversationId}`)
  .on(
    'postgres_changes',
    {
      event: 'INSERT',
      schema: 'public',
      table: 'messages',
      filter: `conversation_id=eq.${conversationId}`,
    },
    (payload) => {
      // payload.new is the full inserted row (typed as Database['public']['Tables']['messages']['Row'])
      handleIncomingMessage(payload.new)
    }
  )
  .subscribe()

// On unmount:
supabase.removeChannel(channel)
```

`filter` syntax is PostgREST-style (`column=op.value`). Only one `=eq.` per filter; for an OR across columns use a broader subscription and filter client-side.

### conversations

**Why subscribe:** inbox live-updates. The 002 trigger updates `last_message` and `last_message_at` on every message INSERT — subscribing to UPDATEs on `conversations` lets the inbox screen reorder rows without a manual refetch.

```ts
const channel = supabase
  .channel('inbox')
  .on(
    'postgres_changes',
    {
      event: 'UPDATE',
      schema: 'public',
      table: 'conversations',
      // postgres_changes filters take exactly one column. Subscribe broadly
      // and filter in the handler, OR open two channels (buyer + seller).
      // Recommended: one channel, filter client-side. See api.md.
    },
    (payload) => {
      const row = payload.new
      if (row.buyer_id === userId || row.seller_id === userId) {
        applyInboxUpdate(row)
      }
    }
  )
  .subscribe()
```

---

## Auth

- **Two providers:** Google OAuth and Phone OTP (Syrian numbers, +963 prefix).
- A new row in `auth.users` fires the `on_auth_user_created` trigger, which calls `handle_new_user()` (SECURITY DEFINER, `search_path = public, pg_temp` since 004). The trigger inserts a `profiles` row populated from:
  - `profiles.id` ← `auth.users.id`
  - `profiles.display_name` ← `auth.users.raw_user_meta_data->>'display_name'`
  - `profiles.phone` ← `auth.users.phone`
- **`city` and `avatar_url` are NOT set by the trigger.** The app must populate them via a `profiles` UPDATE after sign-up (an onboarding screen).
- **Pass `display_name` in the `signUp` options.data** so the trigger picks it up:

  ```ts
  await supabase.auth.signUp({
    phone: '+963944123456',
    options: { data: { display_name: 'أحمد العلي' } },
  })
  ```

- **OAuth metadata key** for display name: the trigger reads `display_name`. Google OAuth typically returns `name` or `full_name`; if the trigger is wired up before OAuth fully works for these users, the profile lands with `display_name = NULL` and the app should treat that as "needs onboarding."

---

## Soft-delete model

Two tables soft-delete: `cars` and `car_comments`. Their SELECT RLS policies filter `deleted_at IS NULL`, so the frontend sees soft-deleted rows as if they don't exist. To "delete" from the frontend:

```ts
// Soft-delete a car.
await supabase
  .from('cars')
  .update({ deleted_at: new Date().toISOString() })
  .eq('id', carId)

// Soft-delete a comment.
await supabase
  .from('car_comments')
  .update({ deleted_at: new Date().toISOString() })
  .eq('id', commentId)
```

Reactions, ratings, conversations, messages — these **hard-delete** (or, for chat tables, have no delete UI). A reaction or rating is reversible by a second UPSERT or a hard-delete; no information is preserved.

**A consequence worth knowing:** the SELECT policy on `cars` filters `deleted_at IS NULL` for *everyone*, including the owner. So a "my listings (including deleted)" management screen cannot be built on the current RLS — see "Things you cannot do (yet)."

---

## Common-pattern recipes

### Toggling a like

UPSERT against the unique `(car_id, user_id)` constraint:

```ts
await supabase.from('car_reactions').upsert(
  { car_id, user_id: user!.id, reaction_type: 'like' },
  { onConflict: 'car_id,user_id' }
)
```

To switch like → dislike, change `reaction_type`. To remove the reaction, `.delete()`.

### Rating a car

Same UPSERT shape as reactions:

```ts
await supabase.from('car_ratings').upsert(
  { car_id, user_id: user!.id, rating: 5 },
  { onConflict: 'car_id,user_id' }
)
```

### Sending a message (text)

Insert into `messages`. The 002 trigger updates `conversations.last_message` and `last_message_at` automatically — **don't touch `conversations` directly.**

```ts
await supabase.from('messages').insert({
  conversation_id,
  sender_id: user!.id,
  message_text: 'السعر قابل للتفاوض؟',
})
```

### Sending a message (image)

Upload to Cloudinary first (client-side, with the unsigned upload preset). Then:

```ts
await supabase.from('messages').insert({
  conversation_id,
  sender_id: user!.id,
  message_text: null,                     // image-only — text omitted
  media_url: cloudinaryUrl,
  media_type: 'image',
})
```

The CHECK requires text-or-media. The preview will render as `'📷 صورة'`.

### Listing a user's inbox

```ts
const { data } = await supabase
  .from('conversations')
  .select('id, car_id, buyer_id, seller_id, last_message, last_message_at')
  .or(`buyer_id.eq.${user!.id},seller_id.eq.${user!.id}`)
  .order('last_message_at', { ascending: false, nullsFirst: false })
```

### Searching cars by free-text

**Known gap.** The intuitive call would be `.textSearch('title_description_fts', query, { config: 'simple' })`, but PostgREST's `textSearch` requires a stored generated tsvector column. The current schema has only an *expression* GIN index over `to_tsvector('simple', title || ' ' || description)`, not a generated column. So PostgREST text search is unavailable today.

**v1 approach: use `ilike` on title (and optionally description).**

```ts
const { data } = await supabase
  .from('cars_with_stats')
  .select('id, title, price, images, city')
  .ilike('title', `%${query}%`)
  .order('created_at', { ascending: false })
  .range(0, 19)
```

A follow-up migration that adds `cars.title_description_fts` as a `GENERATED ALWAYS AS (to_tsvector('simple', …)) STORED` column would unlock proper textSearch. Tracked in `docs/decisions.md` §4.1 as a candidate.

---

## Things you cannot do (yet)

- **No push notifications.** No Edge Functions exist yet — no `send-message` function, no Expo Push integration.
- **No avatar upload helper.** Cloudinary is client-side only; no signed-upload endpoint or pre-signed URL flow on the backend.
- **No edit/delete sync for messages.** The conversation `last_message` is recomputed only AFTER INSERT. Editing or deleting the most recent message would leave a stale preview. There's no edit-message UX in the app today, and the senders-can-delete-own-messages RLS policy isn't exercised by any UI.
- **No live like-count updates.** `car_reactions` is not in the realtime publication. Like counts refresh on the next list-screen pull.
- **No browse-without-signup.** All RLS policies are `TO authenticated`. Anonymous callers see nothing. If product wants a public browse path, a follow-up migration must add narrow `TO anon` policies on `cars` (and the view).
- **No "my listings including soft-deleted" view.** The `cars` SELECT policy filters `deleted_at IS NULL` even for the owner. A seller-dashboard "see your deleted listings" screen would need either a service-role admin path (Edge Function) or a permissive RLS policy update.
- **No PostgREST text search on cars.** See "Searching cars by free text" above. Use `ilike` until a stored tsvector column is added.
- **No block / report user.** No schema for it.
- **No view of `last_message_sender_id`.** The conversation row tells you who the buyer and seller are but not who sent the most recent preview. The frontend can derive this by looking up the latest message — slightly wasteful, but correct.

---

## Versioning

This doc is hand-maintained per migration. When a migration lands:

1. Update the relevant table section in this file.
2. Bump "as of migration NNN" at the top.
3. Regenerate `database.types.ts` via `./scripts/regen-types.sh` and commit.

There's no automation to keep this doc in sync — the schema is the source of truth. If something looks wrong here while the SQL looks right, trust the SQL.
