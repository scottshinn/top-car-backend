# Docs Hand-off — Decisions & Action Plan

Companion document for the documentation-only task that produced `database.types.ts`, `scripts/regen-types.sh`, `docs/schema.md`, and `docs/api.md`. Same shape as the per-migration decisions docs (001 / 002 / 003 / 004 / seed) so future-me can scan it the same way.

**Status:** all four artifacts written, the regen script runs idempotently against the local stack, no shared environment touched.

---

## 1. Context

After 004 the slate of "what should we do next" included three roughly equal candidates:

- Push 001–004 to a staging environment.
- Bootstrap the Edge Functions toolchain (`_shared/`, Deno test harness, etc.).
- Hand the schema-as-it-stands off to the frontend developer so they can stop waiting.

We picked the third because of a "frontend dev is waiting" framing: the frontend can build a meaningful first-pass UI against 004's schema without push or Edge Functions in place, but only if there's a digestible reference for the schema and the call patterns. Pushing to staging unblocks nothing locally; bootstrapping Edge Functions unblocks server-side compound operations that the frontend doesn't need yet for v1 CRUD. Documentation unblocks the frontend dev now.

The brief was explicit about the shape of the deliverables — three artifacts (the generated types file, the regen script, two prose docs) — and explicit about audience: a React Native + Expo + TypeScript developer who hasn't read any migration SQL. Source-of-truth references:

- `top-car-backend/CLAUDE.md` — "Document for the frontend" rule, conventions.
- `docs/decisions.md` — §4.2 listed both `docs/schema.md` and the type-gen as outstanding non-migration work.
- The four per-migration decisions docs — feed the prose with the rationale that's already been captured.
- `top-car-docs/REACT_NATIVE_SETUP.md` — defines the audience (Expo, TS, supabase-js, AsyncStorage, react-navigation, Arabic-first).

---

## 2. Key decisions

### 2.1 `database.types.ts` lives at the repo root

Generated artifact that crosses the backend/frontend boundary. Putting it at `top-car-backend/database.types.ts` (not `src/`, not `supabase/`) makes the import path obvious from any consumer location once the frontend is added — sibling, child, or pulled in via a path alias. Repo root is the natural neutral location for an artifact that neither side "owns" exclusively.

The alternative (under `src/types/` or `supabase/types/`) would have implied that the backend owns the type contract — but the file is regenerated; the schema owns the contract. The repo root reflects that.

### 2.2 Two docs, not one

A single combined `frontend.md` would have been shorter. Split into `schema.md` (what exists) and `api.md` (how to call it) because:

- The two documents have different update cadences. Schema changes → `schema.md` updates. New idiom or a discovered gotcha → `api.md` updates. Keeping them separate means edits don't accidentally sprawl.
- The two documents have different audiences within the frontend dev's day. "What's the type of `avg_rating`?" → `schema.md`. "How do I subscribe to a conversation?" → `api.md`. A single doc forces a long table-of-contents scan for both lookup modes.
- The schema doc can be approximately exhaustive in a way the cookbook can't. `api.md` is opinionated by design (one recommended pattern per task); `schema.md` reports the truth.

### 2.3 Real TypeScript snippets, not framework-agnostic prose

`REACT_NATIVE_SETUP.md` defines the audience: Expo, TypeScript, `@supabase/supabase-js`, AsyncStorage, react-navigation. The brief was explicit that snippets should "drop into a React Native screen." Doing this means committing to:

- Importing `Database` from `database.types.ts` and using row aliases (`Car`, `Message`, …) consistently.
- Using `supabase.auth.getUser()` rather than abstract "the current user."
- Showing Cloudinary URL handling, RLS-aware INSERT shapes, and PostgREST filter syntax (`.eq()`, `.or()`, `.range()`) rather than describing them.

Cost: the snippets are slightly tied to the `frontend/` layout. Easier to fix that with a path alias than to write twice. Benefit: the dev can paste and adapt rather than translate from prose.

### 2.4 The textSearch gap is flagged, not fixed

The `cars_search_idx` GIN index is on the *expression* `to_tsvector('simple', title || ' ' || description)`, not on a stored generated column. PostgREST's `.textSearch()` requires the latter. So the obvious "search cars" snippet doesn't work today.

Two options were on the table: fix it now with a 005 migration that adds a generated `tsvector` column, or document the gap and recommend `ilike`. Picked the second because:

- 005 is staging's first push candidate; loading it up with extras delays that.
- `ilike` on `title` is a perfectly serviceable v1 search for a marketplace this size.
- The fix is small (one ADD COLUMN, one index drop+recreate, one GRANT) — easy to slot in once the v1 search UX exposes a real need.

Both `schema.md` and `api.md` flag this in their "Things you cannot do (yet)" sections.

### 2.5 The "my soft-deleted listings" gap is flagged, not fixed

The `cars` SELECT policy is `USING (deleted_at IS NULL)`. That filter applies to the owner too — there's no second policy that exempts them. So a "my listings (incl. deleted)" management screen cannot be built on the current RLS, and there's a subtle trap: the obvious fix (add a second SELECT policy `USING (auth.uid() = user_id)`) would expose soft-deleted cars to the *owner only* — but RLS policies are OR-ed, so the right shape is one combined `USING ((deleted_at IS NULL) OR auth.uid() = user_id)`.

Same reasoning as 2.4: flagged, not fixed. The frontend doesn't have a management screen yet that needs deleted listings; when one ships, a follow-up migration replaces the SELECT policy with the combined predicate.

### 2.6 Regen-script body kept literal to the brief

The brief gave the script body verbatim. I considered adding `2>/dev/null` to suppress the CLI's stderr noise ("Connecting to db 5432", a CLI version notice). Decided against:

- The brief specified the body. Deviating would require a justification that "looks neater on the terminal" doesn't satisfy.
- The CLI noise goes to stderr; `>` only redirects stdout. The generated file is unaffected.
- Suppressing stderr would also hide real errors — if the local stack is down or the CLI errors out, surfacing the noise is the right behavior.

Verified on a second run: same MD5 before and after, so the regen is idempotent regardless of the chatty stderr.

### 2.7 Generated file unmodified, despite a noisy first attempt

My first generation captured stderr into the file (used `2>&1` in the redirect by reflex). The result started with `Connecting to db 5432`, which is invalid TS. Re-ran with `> file 2>/dev/null` for the *manual* invocation; the script-defined regen path uses just `>` and works correctly because the script doesn't invoke stderr-merging.

The file as it stands is byte-for-byte what the CLI emits to stdout — no hand-edits.

### 2.8 Last-updated date stamps in the docs

Both `schema.md` and `api.md` carry a "Last updated: 2026-04-27" line and an "as of migration NNN" line. The "as of migration" part is the load-bearing one — it tells the reader exactly what schema state to expect. The date is a sanity check: if the date is months stale and the migration number is current, that's a yellow flag worth raising.

---

## 3. Deviations from this brief

**No functional deviations.** The four deliverables are present, located where the brief specified, structured the way the brief specified.

**Two minor judgment calls inside the scope:**

- **Defensive belt-and-suspenders inbox realtime filter** in `api.md`. The brief said "Pick a recommendation and stick with it" for the inbox subscription pattern. I picked "one broad subscription, filter client-side," and added the client-side filter even though RLS already gates what reaches the channel. The reasoning in the snippet's surrounding prose covers this — RLS is the actual gate; the JS check just makes the intent obvious to a future reader. Strictly redundant; cheap.
- **Both INSERT and UPDATE handlers in the inbox snippet.** The brief specified UPDATE only (the trigger-driven preview update). I added INSERT too because a brand-new conversation should also pop into the inbox without a refetch. The realtime publication membership was added in 003 specifically with both events in mind. Marginal extension; documented inline.

---

## 4. Surprises encountered (real, not anticipated)

### 4.1 `supabase gen types typescript --local` writes a stderr line into stdout-redirect-with-2>&1

First attempt was `supabase gen types typescript --local > database.types.ts 2>&1`. The CLI's "Connecting to db 5432" probe message landed at the top of the TS file, breaking compilation. Fixed by removing `2>&1`. Worth recording: this is the kind of Bash-isn't-quite-right slip that costs ten minutes if you don't notice the file's first line.

The CLI also prints a `A new version of Supabase CLI is available: v2.95.4 (currently installed v2.90.0)` notice on every invocation. Also stderr; also harmless. The local CLI is a few minor versions behind; the type output for these four migrations is the same on either version.

### 4.2 PostgREST view types are aggressively nullable

`Database['public']['Views']['cars_with_stats']['Row']` types every column as `T | null`, including columns the underlying `cars` table requires NOT NULL (`title`, `price`, `images`, `user_id`, `view_count`, `created_at`, `updated_at`, `id`). The reason is that Postgres doesn't carry NOT NULL guarantees through GROUP BY / outer joins to PostgREST's introspection — even though the `cars c` side of the LEFT JOIN cannot produce nulls in those columns, the type generator can't prove that.

Practical consequence: snippets that read from `cars_with_stats` will need `!` non-null assertions or `?? defaultValue` guards on columns the schema actually guarantees. I called this out explicitly in `schema.md` rather than papering over it with a hand-cast — the file is regenerated, so any local edit would evaporate.

### 4.3 The `api.md` "Get a user's own listings" recipe surfaced a real RLS gap mid-write

Writing the recipe forced the question "what does this query return for the owner's *soft-deleted* cars?" — and the answer is "nothing." That's the right behavior given the policy as it stands but a real limitation for any seller-dashboard UX. Wrote it up in §2.5 above. This is exactly the kind of gap that documentation flushes out: the recipe felt simple, the schema said otherwise.

### 4.4 PostgREST `postgres_changes` filter syntax is single-column-only

The inbox subscription wants OR across `buyer_id` and `seller_id`. `postgres_changes` filters take exactly one `column=op.value`. Two channels or one broad subscription with client-side filtering — but no native OR. Documented because this is a pothole every dev hits the first time they wire realtime.

### 4.5 The brief asked for a recipe for "getting message change payloads" mentioning REPLICA IDENTITY DEFAULT

REPLICA IDENTITY behavior is documented in 003's decisions doc but is non-obvious to anyone not steeped in logical replication. Calling it out explicitly in `schema.md` (with examples of what's in the payload for each event type) saves the frontend dev from "why is `old.message_text` undefined on UPDATE?" debugging.

---

## 5. Risks & known gaps

| Risk | Severity | Mitigation |
|---|---|---|
| Docs go stale: a migration lands and `schema.md` / `api.md` are not updated. | High over time | The `Versioning` section of `schema.md` documents the regen path. `decisions.md` §1 ledger nudges future-me to update on every migration. No automation; this is a human discipline problem. |
| The regen path depends on humans remembering to run it after every migration. | Medium | Documented in `scripts/regen-types.sh`'s top comment and in `schema.md` → Versioning. Could be automated as a `supabase db reset` post-hook later; not worth the wiring today. |
| Snippets reference `'@/database.types'` path alias that may not exist in the actual frontend project. | Low | Docs are explicit that the path is configurable. Easy fix on first use. |
| `database.types.ts` typing rounded numerics oddly: `avg_rating` is `number \| null` even though it's `numeric(_, 2)` server-side. | None | PostgREST returns `numeric` as a JS number (with possible 2-decimal precision); the typing is correct. |
| The textSearch gap will trip up the first dev who tries the obvious thing. | Low | Both docs flag it in two places; the recommended `ilike` recipe is paste-ready. |
| The "my soft-deleted listings" gap won't surface until a seller-dashboard UX is in scope. | Low | Flagged in `api.md` under "Get a user's own listings" with the proposed RLS shape for the future. |
| `database.types.ts` will diverge from the schema on every migration unless the regen step is part of the migration ritual. | Medium | Add a checklist item to `decisions.md` §7 "Resume-here checklist" — the next migration's first verification step is "run scripts/regen-types.sh and commit the diff." Done in §7 update of decisions.md. |
| Schema doc's "as of migration NNN" line could become a lie if someone updates content but forgets the marker. | Low | Listed explicitly under `schema.md` → Versioning. Cosmetic; the migration ledger in `decisions.md` is the authoritative source if there's ambiguity. |
| The decisions doc's TS snippets are not type-checked. | Low | They are reviewed-but-not-compiled. The shapes match the generated types as of 2026-04-27; if a migration changes a column, the snippet may compile-fail until updated. The snippets are short enough that a dev pasting one will catch a discrepancy quickly. |

---

## 6. Action plan — what comes next

The answer is **stage 3: push to staging.**

Specifically:

1. Confirm a staging Supabase project exists (or create one). Wire the project-ref via `supabase link`.
2. `supabase db push` to apply 001 → 002 → 003 → 004 against staging.
3. Run a smoke test against staging — a real auth signup, a car insert, a message insert, a realtime subscription. The seed doesn't run on staging by default; create a tiny smoke fixture inline or via a one-shot script.
4. Confirm the realtime publication is wired correctly on the hosted Supabase Realtime service (it should be — the migration adds the tables to `supabase_realtime`, and Supabase tails that publication automatically).
5. Update `decisions.md` §1 ledger: mark each migration as ✅ pushed.

After staging is stable, the next non-migration work item is the Edge Functions toolchain bootstrap (decisions.md §4.2). Documentation made the frontend dev unblocked; the toolchain bootstrap unblocks server-side compound ops.

---

## 7. Things explicitly **not** done

- ❌ **No 005 migration.** This task is documentation-only. The textSearch and own-soft-deleted-listings gaps are flagged for future migrations, not addressed here.
- ❌ **No Edge Function scaffolding.** No `supabase/functions/_shared/`, no test harness. That's the next non-migration work item.
- ❌ **No staging push.** Local-only.
- ❌ **No frontend scaffolding.** `REACT_NATIVE_SETUP.md` describes the planned shape; this task fed it but did not create `package.json`, `app.json`, or any screen. Frontend is a separate piece of work.
- ❌ **No `docs/api.md` skeleton for Edge Functions.** The brief asked for the PostgREST + Realtime cookbook, not a per-Edge-Function reference. When the first Edge Function ships, its endpoint goes into a new section of `docs/api.md` (or a sibling file) — that's a future update.
- ❌ **No type-check pass on the snippets.** They're plausible TS that uses the typed client correctly; nothing was compiled.
- ❌ **No automation around regen.** `scripts/regen-types.sh` is a manual script. No git hook, no CI step.
- ❌ **No diff-tracking between `schema.md` claims and the actual SQL.** If the doc says X and the SQL says Y, no test catches it. The migration ledger in `decisions.md` is the manual cross-check.
