# TOP CAR Backend — Frontend Cookbook

This is the "how to call it" companion to `docs/schema.md`. Where the schema doc is "what exists," this doc is paste-into-a-screen recipes.

**Last updated: 2026-04-27.** Tracks schema as of migration 004.

---

## Setup

The frontend is React Native + Expo + TypeScript (`REACT_NATIVE_SETUP.md`). All snippets below assume a typed Supabase client wired up like this. The `Database` type comes from `database.types.ts` at the repo root — regenerate with `./scripts/regen-types.sh`.

```ts
// frontend/src/services/supabase.ts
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
      detectSessionInUrl: false,            // RN doesn't have a URL bar
    },
  }
)

// Convenient row aliases.
export type Profile        = Database['public']['Tables']['profiles']['Row']
export type Car            = Database['public']['Tables']['cars']['Row']
export type CarComment     = Database['public']['Tables']['car_comments']['Row']
export type Conversation   = Database['public']['Tables']['conversations']['Row']
export type Message        = Database['public']['Tables']['messages']['Row']
export type CarWithStats   = Database['public']['Views']['cars_with_stats']['Row']
```

If the frontend lives at `top-car-backend/TopCarApp/` (sibling to `database.types.ts` two levels up), the import path becomes `'../../../database.types'`. Adjust to the actual layout — easiest to set a path alias like `@/database.types` in `tsconfig.json` and stop thinking about it.

The snippets below use `supabase` (the typed client) and the row aliases (`Car`, `Message`, …) without re-importing them in every block.

---

## Authentication

### Google OAuth

```ts
async function signInWithGoogle() {
  const { data, error } = await supabase.auth.signInWithOAuth({
    provider: 'google',
    options: {
      redirectTo: 'topcar://auth-callback',  // matches your Expo deep-link scheme
    },
  })
  if (error) {
    // Show: "تعذّر تسجيل الدخول. حاول مرة أخرى."
    console.error(error)
    return
  }
  // RN: open the returned URL via expo-auth-session / Linking.openURL.
}
```

While waiting: a full-screen spinner with "جاري تسجيل الدخول…" text. Block back-navigation until the in-app browser closes (success or cancel).

### Phone OTP — request code

```ts
async function requestOtp(phone: string) {
  // phone format: '+963944123456' (no spaces, full E.164)
  const { error } = await supabase.auth.signInWithOtp({
    phone,
    options: {
      // Sent to handle_new_user via raw_user_meta_data on first sign-up.
      data: { display_name: undefined },
    },
  })
  if (error) {
    // Common: rate-limit (429) on repeated requests for the same number.
    throw error
  }
}
```

Display "تم إرسال رمز التحقق إلى رقمك" and route to the OTP entry screen. Start a 60-second cooldown before allowing a resend.

### Phone OTP — verify code

```ts
async function verifyOtp(phone: string, token: string) {
  const { data, error } = await supabase.auth.verifyOtp({
    phone,
    token,
    type: 'sms',
  })
  if (error) {
    // 400 = invalid/expired code. Show "رمز خاطئ أو منتهي الصلاحية".
    throw error
  }
  // data.session is set; the trigger created the profile row.
  return data.session
}
```

After verify on first sign-up, `auth.users` has the row, the `handle_new_user` trigger has fired, and `public.profiles` has a row with `display_name` and `phone` populated (or NULL if no `display_name` was passed). Route to an onboarding screen if `profile.city` is NULL.

### Onboarding — fill `city` and `avatar_url`

The trigger doesn't set these. After first sign-in:

```ts
async function completeOnboarding(city: string, avatarUrl: string | null) {
  const { data: { user } } = await supabase.auth.getUser()
  const { error } = await supabase
    .from('profiles')
    .update({ city, avatar_url: avatarUrl })
    .eq('id', user!.id)
  if (error) throw error
}
```

If `display_name` was missed at sign-up (Google OAuth without metadata), include it in the same UPDATE.

### Sign-out

```ts
async function signOut() {
  const { error } = await supabase.auth.signOut()
  if (error) console.error(error)
  // AsyncStorage gets cleared by the client; navigate back to LoginScreen.
}
```

### Session listener

Wire this once in the app root so screens react to token expiry/refresh:

```ts
useEffect(() => {
  const { data: subscription } = supabase.auth.onAuthStateChange((event, session) => {
    if (event === 'SIGNED_OUT' || !session) {
      navigation.reset({ index: 0, routes: [{ name: 'Login' }] })
    }
  })
  return () => subscription.subscription.unsubscribe()
}, [])
```

---

## Cars

### List (paginated)

Use `cars_with_stats` for any list/detail screen — the aggregates are computed in the same query.

```ts
async function listCars(page: number = 0, pageSize: number = 20) {
  const from = page * pageSize
  const to = from + pageSize - 1
  const { data, error, count } = await supabase
    .from('cars_with_stats')
    .select(
      'id, title, price, city, images, view_count, created_at, ' +
      'like_count, dislike_count, rating_count, avg_rating, comment_count',
      { count: 'estimated' }
    )
    .order('created_at', { ascending: false })
    .range(from, to)
  if (error) throw error
  return { rows: data ?? [], count }
}
```

### Get one car by id

```ts
async function getCar(id: string) {
  const { data, error } = await supabase
    .from('cars_with_stats')
    .select('*')
    .eq('id', id)
    .single()                              // throws PGRST116 if 0 rows
  if (error) throw error
  return data as CarWithStats
}
```

The frontend has no reason to read raw `cars` for display — `cars_with_stats` is a strict superset.

### Create a new listing

```ts
async function createCar(input: {
  title: string
  price: number
  description?: string
  phone?: string
  city?: string
  images: string[]                         // Cloudinary URLs, 1–10 entries
}): Promise<Car> {
  const { data: { user } } = await supabase.auth.getUser()
  const { data, error } = await supabase
    .from('cars')
    .insert({ ...input, user_id: user!.id })
    .select()
    .single()
  if (error) throw error
  return data
}
```

The `cardinality(images) BETWEEN 1 AND 10` CHECK enforces image count at the DB. Validate client-side first to give a friendlier error than 23514.

### Update own listing

```ts
async function updateCar(id: string, patch: Partial<Database['public']['Tables']['cars']['Update']>) {
  const { error } = await supabase.from('cars').update(patch).eq('id', id)
  if (error) throw error
}
```

RLS limits this to the owner; passing a `user_id` of someone else fails with 42501 (insufficient privilege).

### Soft-delete own listing

```ts
async function softDeleteCar(id: string) {
  const { error } = await supabase
    .from('cars')
    .update({ deleted_at: new Date().toISOString() })
    .eq('id', id)
  if (error) throw error
}
```

Prefer this over `.delete()`. Hard-delete is allowed by RLS but loses the historical reference (a conversation's `car_id` will dangle if the FK cascades, etc. — actually it cascades to `conversations`, killing them too. Soft-delete is strictly safer).

### Filter by city

```ts
const { data } = await supabase
  .from('cars_with_stats')
  .select('*')
  .eq('city', 'دمشق')
  .order('created_at', { ascending: false })
  .range(0, 19)
```

### Filter by price range

```ts
const { data } = await supabase
  .from('cars_with_stats')
  .select('*')
  .gte('price', 100_000_000)
  .lte('price', 300_000_000)
  .order('price', { ascending: true })
  .range(0, 19)
```

### Search by title (v1: ilike)

```ts
async function searchCars(query: string) {
  const { data, error } = await supabase
    .from('cars_with_stats')
    .select('id, title, price, images, city')
    .ilike('title', `%${query}%`)
    .order('created_at', { ascending: false })
    .range(0, 19)
  if (error) throw error
  return data ?? []
}
```

`textSearch` against the GIN index does **not** work via PostgREST today — see `docs/schema.md` "Things you cannot do (yet)." `ilike` is the v1 approach until a stored generated `tsvector` column is added in a follow-up migration.

### Get a user's own listings

```ts
async function getMyListings(userId: string) {
  const { data, error } = await supabase
    .from('cars_with_stats')
    .select('*')
    .eq('user_id', userId)
    .order('created_at', { ascending: false })
  if (error) throw error
  return data ?? []
}
```

**Known limitation:** the `cars` SELECT policy filters `deleted_at IS NULL` for everyone, including the owner. This query will not return your own soft-deleted listings. To build a "my listings (incl. deleted)" management screen, you'd need either:

- A future RLS policy change (e.g., a second SELECT policy `USING (auth.uid() = user_id)` without the `deleted_at` filter — but be careful, RLS is OR-ed across policies, which would expose soft-deleted cars to *everyone*; the right shape is a single combined `USING ((deleted_at IS NULL) OR auth.uid() = user_id)`), or
- An Edge Function with the service-role key that returns the full set.

Today, the frontend cannot see its own soft-deleted cars. Documented and tracked.

---

## Reactions and ratings

### Toggle like

```ts
async function toggleReaction(carId: string, type: 'like' | 'dislike') {
  const { data: { user } } = await supabase.auth.getUser()
  const { error } = await supabase.from('car_reactions').upsert(
    { car_id: carId, user_id: user!.id, reaction_type: type },
    { onConflict: 'car_id,user_id' }
  )
  if (error) throw error
}

async function removeReaction(carId: string) {
  const { data: { user } } = await supabase.auth.getUser()
  const { error } = await supabase
    .from('car_reactions')
    .delete()
    .eq('car_id', carId)
    .eq('user_id', user!.id)
  if (error) throw error
}
```

The aggregate counts in `cars_with_stats` reflect the change immediately on the next read — but `car_reactions` is **not** in the realtime publication, so other users won't see the count update without a refetch. List screens should refetch on focus.

### Rate

```ts
async function rateCar(carId: string, rating: 1 | 2 | 3 | 4 | 5) {
  const { data: { user } } = await supabase.auth.getUser()
  const { error } = await supabase.from('car_ratings').upsert(
    { car_id: carId, user_id: user!.id, rating },
    { onConflict: 'car_id,user_id' }
  )
  if (error) throw error
}
```

Bounds (1–5) are enforced by a CHECK; out-of-range values get 23514.

### Get current user's reaction / rating on a car

```ts
async function getMyReaction(carId: string) {
  const { data: { user } } = await supabase.auth.getUser()
  const { data, error } = await supabase
    .from('car_reactions')
    .select('reaction_type')
    .eq('car_id', carId)
    .eq('user_id', user!.id)
    .maybeSingle()                        // returns null when no row, no error
  if (error) throw error
  return data?.reaction_type ?? null      // 'like' | 'dislike' | null
}

async function getMyRating(carId: string) {
  const { data: { user } } = await supabase.auth.getUser()
  const { data } = await supabase
    .from('car_ratings')
    .select('rating')
    .eq('car_id', carId)
    .eq('user_id', user!.id)
    .maybeSingle()
  return data?.rating ?? null
}
```

`.maybeSingle()` is the right call here, not `.single()` — "I haven't rated this car yet" is the common case, not an error.

---

## Comments

### List comments on a car (paginated, newest first)

```ts
async function listComments(carId: string, page: number = 0, pageSize: number = 20) {
  const from = page * pageSize
  const to = from + pageSize - 1
  const { data, error } = await supabase
    .from('car_comments')
    .select('id, text, created_at, user_id')
    .eq('car_id', carId)
    .order('created_at', { ascending: false })
    .range(from, to)
  if (error) throw error
  return data ?? []
}
```

The SELECT policy already filters out soft-deleted comments — no `is('deleted_at', null)` needed.

### Add a comment

```ts
async function addComment(carId: string, text: string) {
  const { data: { user } } = await supabase.auth.getUser()
  const { data, error } = await supabase
    .from('car_comments')
    .insert({ car_id: carId, user_id: user!.id, text })
    .select()
    .single()
  if (error) throw error
  return data as CarComment
}
```

### Soft-delete own comment

```ts
async function softDeleteComment(commentId: string) {
  const { error } = await supabase
    .from('car_comments')
    .update({ deleted_at: new Date().toISOString() })
    .eq('id', commentId)
  if (error) throw error
}
```

After this, the row drops out of the next list query (RLS filters it). The view's `comment_count` decrements.

---

## Conversations and messages

### Inbox

List conversations the user participates in, ordered by recency:

```ts
async function loadInbox() {
  const { data: { user } } = await supabase.auth.getUser()
  const { data, error } = await supabase
    .from('conversations')
    .select('id, car_id, buyer_id, seller_id, last_message, last_message_at')
    .or(`buyer_id.eq.${user!.id},seller_id.eq.${user!.id}`)
    .order('last_message_at', { ascending: false, nullsFirst: false })
  if (error) throw error
  return data ?? []
}
```

`nullsFirst: false` puts conversations with no messages yet at the bottom. The composite indexes `conversations_buyer_idx` and `conversations_seller_idx` (both `DESC NULLS LAST`) cover this query.

### Starting a conversation

The buyer initiates — RLS rejects an INSERT where `auth.uid() != buyer_id`. The unique constraint `(car_id, buyer_id, seller_id)` means trying to "start" an existing conversation will fail with 23505.

```ts
async function startConversation(carId: string, sellerId: string): Promise<Conversation> {
  const { data: { user } } = await supabase.auth.getUser()
  const { data, error } = await supabase
    .from('conversations')
    .insert({ car_id: carId, buyer_id: user!.id, seller_id: sellerId })
    .select()
    .single()
  if (error) {
    if (error.code === '23505') {
      // Already exists — fetch instead.
      const { data: existing } = await supabase
        .from('conversations')
        .select('*')
        .eq('car_id', carId)
        .eq('buyer_id', user!.id)
        .eq('seller_id', sellerId)
        .single()
      return existing as Conversation
    }
    throw error
  }
  return data
}
```

### Sending a message

The 002 trigger handles `last_message` / `last_message_at` sync. The frontend only inserts.

```ts
async function sendTextMessage(conversationId: string, text: string) {
  const { data: { user } } = await supabase.auth.getUser()
  const { data, error } = await supabase
    .from('messages')
    .insert({
      conversation_id: conversationId,
      sender_id: user!.id,
      message_text: text,
    })
    .select()
    .single()
  if (error) throw error
  return data as Message
}

async function sendImageMessage(conversationId: string, cloudinaryUrl: string) {
  const { data: { user } } = await supabase.auth.getUser()
  const { data, error } = await supabase
    .from('messages')
    .insert({
      conversation_id: conversationId,
      sender_id: user!.id,
      message_text: null,
      media_url: cloudinaryUrl,
      media_type: 'image',
    })
    .select()
    .single()
  if (error) throw error
  return data as Message
}
```

The CHECK constraint enforces text-or-media. An empty `message_text` with no media gets 23514.

### Listing messages in a conversation

Paginated, newest first (then reverse client-side for the chat-screen render):

```ts
async function loadMessages(conversationId: string, page: number = 0, pageSize: number = 50) {
  const from = page * pageSize
  const to = from + pageSize - 1
  const { data, error } = await supabase
    .from('messages')
    .select('*')
    .eq('conversation_id', conversationId)
    .order('created_at', { ascending: false })
    .range(from, to)
  if (error) throw error
  // The chat screen renders oldest-at-top; reverse here.
  return (data ?? []).reverse()
}
```

The `messages_conversation_created_idx` covers this exactly.

### Marking messages as read

When the recipient opens the conversation:

```ts
async function markRead(conversationId: string) {
  const { data: { user } } = await supabase.auth.getUser()
  const { error } = await supabase
    .from('messages')
    .update({ read_at: new Date().toISOString() })
    .eq('conversation_id', conversationId)
    .neq('sender_id', user!.id)
    .is('read_at', null)
  if (error) throw error
}
```

Only mark messages from the *other* participant as read, and only those still NULL. Without the `is('read_at', null)` filter you'd write to already-read rows on every screen-open.

### Realtime — receiving messages

Subscribe per open conversation. Tear down on unmount.

```ts
import { useEffect } from 'react'

function useConversationRealtime(conversationId: string, onMessage: (m: Message) => void) {
  useEffect(() => {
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
        (payload) => onMessage(payload.new as Message)
      )
      .subscribe()
    return () => {
      supabase.removeChannel(channel)
    }
  }, [conversationId, onMessage])
}
```

The `filter` syntax is PostgREST-style: `column=op.value`. Only one column per filter.

To also see read-receipt updates from the other side:

```ts
.on(
  'postgres_changes',
  {
    event: 'UPDATE',
    schema: 'public',
    table: 'messages',
    filter: `conversation_id=eq.${conversationId}`,
  },
  (payload) => onMessage(payload.new as Message)
)
```

(Chain it onto the same `.channel(...)`. Multiple `.on()` calls are fine.)

### Realtime — inbox updates

`postgres_changes` filters take exactly one column. The inbox needs OR across `buyer_id` and `seller_id`. Two viable patterns:

- Two channels, one per role.
- One broad subscription, filter client-side.

**Recommendation: one broad subscription, filter in the handler.** Simpler teardown, fewer WS messages on a quiet account, no duplicate handling when both buyer and seller refer to the same user (which doesn't happen in this schema, but still).

```ts
function useInboxRealtime(userId: string, onUpdate: (c: Conversation) => void) {
  useEffect(() => {
    const channel = supabase
      .channel('inbox')
      .on(
        'postgres_changes',
        { event: 'UPDATE', schema: 'public', table: 'conversations' },
        (payload) => {
          const row = payload.new as Conversation
          if (row.buyer_id === userId || row.seller_id === userId) {
            onUpdate(row)
          }
        }
      )
      .on(
        'postgres_changes',
        { event: 'INSERT', schema: 'public', table: 'conversations' },
        (payload) => {
          const row = payload.new as Conversation
          if (row.buyer_id === userId || row.seller_id === userId) {
            onUpdate(row)
          }
        }
      )
      .subscribe()
    return () => { supabase.removeChannel(channel) }
  }, [userId, onUpdate])
}
```

RLS gates what the realtime channel actually delivers — non-participant rows won't reach the client even without the JS filter. The client-side check is defensive belt-and-suspenders.

---

## Error handling

### Shapes

- **PostgREST error:** `{ code, message, details, hint }`. `code` is the Postgres SQLSTATE for DB errors, or a `PGRSTxxx` code for PostgREST-layer errors.
- **Auth error:** `{ name, message, status }`. `status` is the HTTP status.
- **Realtime errors:** delivered via the channel state callback. `supabase.channel(...).subscribe((status) => …)` — handle `'CHANNEL_ERROR'` and `'TIMED_OUT'`.

### Codes the frontend will actually see

| Code | Where | Meaning | What to show |
|---|---|---|---|
| `23505` | INSERT/UPSERT | Unique violation (e.g. starting a duplicate conversation, inserting a reaction without UPSERT) | Treat as "already exists" — fetch the existing row and proceed. |
| `23514` | INSERT/UPDATE | CHECK violation: empty message, too many images, rating out of range, negative price. | "بيانات غير صالحة" — the input failed a constraint. Validate client-side first. |
| `23503` | INSERT/UPDATE | FK violation: e.g. message points at a deleted conversation. | Should be unreachable in normal flows. Log and show a generic error. |
| `42501` | any | Insufficient privilege — RLS rejected the operation. | "لا تملك الصلاحية للقيام بهذا الإجراء" — never expose the raw error. |
| `PGRST116` | `.single()` | No rows returned. | If you used `.maybeSingle()`, you get `data: null` instead — prefer it for "may not exist" lookups. For `.single()` calls, decide per call site whether this is "not found" (404 UI) or an empty state. |
| `PGRST301` | any | JWT expired. | Refresh the session via `supabase.auth.refreshSession()` and retry. |
| `400` (auth) | `verifyOtp` | Invalid or expired OTP code. | "رمز خاطئ أو منتهي الصلاحية". |
| `429` (auth) | `signInWithOtp` | Too many OTP requests. | "حاول مرة أخرى بعد دقيقة". Enforce a client-side cooldown. |

A defensive helper that maps codes to Arabic messages keeps the UI consistent:

```ts
export function describeError(error: { code?: string; message?: string }): string {
  switch (error.code) {
    case '23505': return 'هذا العنصر موجود مسبقاً.'
    case '23514': return 'بيانات غير صالحة.'
    case '42501': return 'لا تملك الصلاحية للقيام بهذا الإجراء.'
    case 'PGRST116': return 'لم يتم العثور على البيانات.'
    case 'PGRST301': return 'انتهت الجلسة، يرجى تسجيل الدخول مجدداً.'
    default: return 'حدث خطأ غير متوقع.'
  }
}
```

---

## Performance notes

- **Don't `.select('*')` on list screens.** `cars_with_stats` rows include `description` (potentially long) and `images` (string array). On a list, project only what the card needs:
  ```ts
  .select('id, title, price, images, city, like_count, avg_rating, comment_count')
  ```
- **Paginate everything.** Default to `range(0, 19)` for 20 per page. For inbox and chat, pageSize 50 is reasonable — chat history is small per page.
- **Don't subscribe to realtime on screens that aren't visible.** Tear down channels on unmount (`supabase.removeChannel(channel)`). Lingering channels keep WS pressure on the realtime service.
- **One realtime channel per concept.** A chat screen opens one channel keyed by `conversation:${id}`. The inbox opens one `inbox` channel. Don't open and tear down per-row channels in a list.
- **Cloudinary transformations.** Image URLs are Cloudinary; use the URL params for thumbnails:
  - List screens: `w_400,c_fill,q_auto,f_auto` (400px wide, smart-cropped, auto format/quality).
  - Detail screen / chat fullscreen: `w_1200,q_auto,f_auto`.
  Inject these segments into the URL between `/upload/` and the version path.
- **Refetch strategy.** Like/comment counts on the list are not realtime. Refetch on screen focus (`useFocusEffect` from `@react-navigation/native`).
- **Batch UPSERTs are fine.** UPSERTing a single reaction is one round-trip; doing 100 UPSERTs in a loop is 100 round-trips. If you ever need a bulk path, send an array to `.upsert([...])`.

---

## What's not here yet

- **Push notifications.** No Edge Function exists. When `send-message` ships, the frontend will:
  1. Call the Edge Function instead of inserting directly.
  2. The function inserts the message and triggers an Expo Push to the recipient.
  3. The Realtime subscription still receives the row in real time when the app is foreground.
- **Server-side image upload helper.** Today the frontend uploads to Cloudinary directly using their unsigned upload preset. There's no Edge Function for signed uploads or moderation.
- **Free-text search.** Use `ilike` on `title` (and optionally `description`) for v1. A future migration adds a stored `tsvector` generated column and unlocks `.textSearch()`.
- **Block / report user.** No schema. Add when product asks.
- **My listings, including soft-deleted.** Today the RLS policy hides all `deleted_at IS NOT NULL` rows even from their owner. Either expand RLS (carefully) or add an Edge Function.
- **Edit-message UX.** No preview-recompute on UPDATE. If product asks, a follow-up migration extends the trigger to AFTER UPDATE OF message_text.
- **Live like counts.** `car_reactions` is not in the realtime publication. Refetch on focus instead.
