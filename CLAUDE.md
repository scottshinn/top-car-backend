# CLAUDE.md — TOP CAR Backend

This file gives Claude Code the context it needs to work effectively in this repo. Read this first on every session before doing anything else.

## What we're building

**TOP CAR** is a car buying-and-selling marketplace for the Syrian market. The original product was a Flutter app backed by Firebase + a custom Node API. We are rebuilding it as:

- **Frontend:** React Native (Expo, TypeScript) — built by another developer
- **Backend:** Supabase (PostgreSQL + Auth + Storage + Edge Functions) — **this repo, built by me with Claude Code**
- **Media:** Cloudinary for car images and chat media (kept from the original stack)
- **Push:** Expo Push Notifications

This repo is the **backend only**. The frontend lives elsewhere and consumes Supabase via `@supabase/supabase-js` and Edge Function HTTP endpoints.

## Planning documents — read these before substantive work

These files in the project root contain the full plan and are the source of truth. When in doubt, defer to them rather than improvising:

- **`PROJECT_OVERVIEW.md`** — What the original Flutter app does, every feature it has, and the existing data model. Use this to understand product scope and feature parity expectations.
- **`ARCHITECTURE_ANALYSIS.md`** — Why we chose React Native + Supabase, what's salvageable from the Flutter app, the target PostgreSQL schema (high-level), and the migration plan from Firestore. **This is the most important doc for backend decisions.**
- **`CLAUDE_CODE_CHECKLIST.md`** — The phased build plan. Every Claude Code task in this project is one of the numbered items in here (1.1, 1.2, 2.1, …). When starting a task, find it in this file and follow that prompt.
- **`REACT_NATIVE_SETUP.md`** — How the frontend is structured, what its TypeScript types look like, and what shape it expects API responses in. Use this when designing Edge Function return shapes so the frontend doesn't have to reshape data.
- **`TOOLS_INSTALLATION_CHECKLIST.md`** — Local environment setup. Mostly historical context, but useful when debugging tooling issues.
- **`COMPILATION_FIX_GUIDE.md`** and **`QUICK_START_GUIDE.md`** — Notes from the old Flutter project. Mostly irrelevant to backend work — ignore unless explicitly asked.

If a planning doc and this file disagree, **ask before acting**. Don't silently pick one.

## Tech stack and conventions

**Database**
- PostgreSQL via Supabase (local dev runs in Docker via `supabase start`)
- All schema changes go in `supabase/migrations/` as numbered SQL files (`001_initial_schema.sql`, `002_…`). Never edit a migration after it's been applied to a shared environment — add a new one.
- All tables have RLS enabled. No table ships without RLS policies.
- UUIDs for all primary keys (`gen_random_uuid()`).
- Timestamps use `TIMESTAMPTZ` with `DEFAULT NOW()`.
- Soft delete (a `deleted_at` column) is preferred over hard delete for user-generated content.

**Edge Functions**
- Written in TypeScript on Deno (Supabase Edge Functions runtime).
- One function per logical operation. Keep them small.
- Every function validates input, checks auth, returns typed JSON, and handles errors with proper HTTP status codes.
- Shared types live in `supabase/functions/_shared/types.ts`. Shared helpers in `supabase/functions/_shared/`.

**Auth**
- Supabase Auth handles Google OAuth and Phone OTP (Syrian numbers, `+963` prefix).
- A trigger creates a row in `public.profiles` whenever a new `auth.users` row is inserted.
- Never trust `user_id` from the request body — always read it from the JWT.

**Naming**
- Tables: `snake_case`, plural (`cars`, `car_reactions`, `messages`).
- Columns: `snake_case`.
- Edge Functions: `kebab-case` directory names (`get-user-profile`, `create-car`).
- TypeScript types: `PascalCase` (`Car`, `Message`, `Conversation`).

**Localization**
- All user-facing text is Arabic-first. Sample data and seed data must be in Arabic with realistic Syrian context (cities like دمشق، حلب، حمص، اللاذقية).
- Phone validation must accept `+963` Syrian format.
- Prices are in Syrian Pounds (SYP) unless explicitly noted; store as `DECIMAL(12,2)` to handle inflation-era values.

## Project structure

```
top-car-backend/
├── CLAUDE.md                         # This file
├── PROJECT_OVERVIEW.md               # Planning docs (read-only reference)
├── ARCHITECTURE_ANALYSIS.md
├── CLAUDE_CODE_CHECKLIST.md
├── REACT_NATIVE_SETUP.md
├── TOOLS_INSTALLATION_CHECKLIST.md
├── supabase/
│   ├── config.toml                   # Local Supabase config
│   ├── migrations/                   # Numbered SQL migrations
│   ├── seed.sql                      # Sample data (Arabic, Syrian cities)
│   └── functions/
│       ├── _shared/                  # Shared types and helpers
│       └── <function-name>/
│           └── index.ts
├── src/                              # Any Node/TS scripts (seeders, admin tools)
├── tests/                            # Deno tests for Edge Functions
├── docs/                             # Generated API docs for the frontend dev
├── .env                              # NEVER commit this
├── .env.example                      # Template, safe to commit
└── package.json
```

## Workflow rules

1. **Find the task in `CLAUDE_CODE_CHECKLIST.md` before starting.** Each task has a prepared prompt — that's the spec. If the user asks for "task 1.1," they mean the prompt under "Task 1.1" in that file.
2. **Migrations are append-only.** Never modify `001_initial_schema.sql` after it's been applied. Add `002_…`, `003_…` instead.
3. **RLS is not optional.** Every new table gets RLS policies in the same migration.
4. **Validate early.** Edge Functions validate inputs at the top and return `400` with a clear message on bad input.
5. **No secrets in code.** API keys, service role keys, Cloudinary secrets — all in `.env`, referenced via `Deno.env.get(...)` in Edge Functions.
6. **Document for the frontend.** When an Edge Function is finished, add or update its entry in `docs/api.md` with the request shape, response shape, error cases, and a curl example. The frontend developer reads this doc, not the source.
7. **Test before declaring done.** For Edge Functions, write at least one happy-path Deno test and one auth-failure test in `tests/`.

## What the original Flutter app's data looked like (for migration context)

- **Firestore `conversations/{id}`** with subcollection `messages/{id}` → migrating to PostgreSQL `conversations` + `messages` tables (FK relationship).
- **Custom Node API** at `http://46.225.180.178:3000` with routes `POST /upload`, `POST /cars`, `GET /cars`, `GET /cars/:id/interactions`, `POST /cars/:id/reaction`, `POST /cars/:id/rating`, `GET|POST /cars/:id/comments` → all of these become Supabase Edge Functions or direct PostgREST queries.
- **Firebase Storage** for chat media → migrating to Cloudinary (already used for chat in the Flutter app, so the frontend code mostly carries over).
- **ImgBB** as a fallback image host → dropped. Cloudinary only.

The frontend dev does not need a 1:1 endpoint mapping — they'll use the Supabase client directly for simple CRUD and call Edge Functions only for compound operations (multi-table writes, image processing, notifications).

## When in doubt

- Defer to `ARCHITECTURE_ANALYSIS.md` for design questions.
- Defer to `CLAUDE_CODE_CHECKLIST.md` for what to build next.
- Defer to `REACT_NATIVE_SETUP.md` for what response shape the frontend wants.
- Ask the user when these conflict or when the task is ambiguous. Don't guess on schema or auth decisions — those are expensive to change later.
