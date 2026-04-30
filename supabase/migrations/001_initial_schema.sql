-- ============================================================================
-- TOP CAR — 001 Initial Schema
-- ============================================================================
-- Creates the core marketplace tables: profiles, cars, car_reactions,
-- car_ratings, car_comments, conversations, messages.
--
-- Conventions (per CLAUDE.md):
--   * UUID PKs via gen_random_uuid()
--   * TIMESTAMPTZ timestamps with DEFAULT NOW()
--   * Soft delete (deleted_at) on user-generated content (cars, comments)
--   * Prices in DECIMAL(12,2) — Syrian Pound, inflation-tolerant
--   * RLS enabled on every table; policies scoped to authenticated role
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- ----------------------------------------------------------------------------
-- Generic updated_at trigger function — applied to tables with updated_at
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$;


-- ============================================================================
-- 1. profiles
-- ============================================================================
CREATE TABLE public.profiles (
  id           UUID        PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  display_name TEXT,
  phone        TEXT,
  city         TEXT,
  avatar_url   TEXT,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE  public.profiles            IS 'App-specific profile data — one row per auth.users row, populated by handle_new_user trigger.';
COMMENT ON COLUMN public.profiles.id         IS 'Mirrors auth.users.id. Cascade-deletes when the auth user is removed.';
COMMENT ON COLUMN public.profiles.phone      IS 'Public-display phone in Syrian +963 format. The authenticated phone lives in auth.users.phone.';
COMMENT ON COLUMN public.profiles.avatar_url IS 'Cloudinary URL for the profile photo.';

CREATE TRIGGER profiles_set_updated_at
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- Auto-insert a profiles row whenever a new auth.users row is created.
-- SECURITY DEFINER so it bypasses RLS; search_path pinned to defeat hijacking.
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO public.profiles (id, display_name, phone)
  VALUES (
    NEW.id,
    NEW.raw_user_meta_data->>'display_name',
    NEW.phone
  );
  RETURN NEW;
END;
$$;

CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Profiles are viewable by authenticated users"
  ON public.profiles FOR SELECT
  TO authenticated
  USING (true);

CREATE POLICY "Users can insert their own profile"
  ON public.profiles FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = id);

CREATE POLICY "Users can update their own profile"
  ON public.profiles FOR UPDATE
  TO authenticated
  USING (auth.uid() = id)
  WITH CHECK (auth.uid() = id);
-- No DELETE policy: profiles are removed only via auth.users cascade.


-- ============================================================================
-- 2. cars
-- ============================================================================
CREATE TABLE public.cars (
  id          UUID          PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     UUID          NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  title       TEXT          NOT NULL,
  price       DECIMAL(12,2) NOT NULL CHECK (price >= 0),
  description TEXT,
  phone       TEXT,
  city        TEXT,
  images      TEXT[]        NOT NULL CHECK (cardinality(images) BETWEEN 1 AND 10),
  view_count  INTEGER       NOT NULL DEFAULT 0,
  deleted_at  TIMESTAMPTZ,
  created_at  TIMESTAMPTZ   NOT NULL DEFAULT NOW(),
  updated_at  TIMESTAMPTZ   NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE  public.cars             IS 'Car listings. Soft-deleted via deleted_at — queries must filter WHERE deleted_at IS NULL.';
COMMENT ON COLUMN public.cars.price       IS 'Listing price in SYP. DECIMAL(12,2) tolerates inflation-era values.';
COMMENT ON COLUMN public.cars.images      IS 'Cloudinary image URLs. cardinality (1–10) is enforced; array_length is unsafe because it returns NULL for empty arrays.';
COMMENT ON COLUMN public.cars.view_count  IS 'Denormalized view counter incremented by the car-detail Edge Function.';
COMMENT ON COLUMN public.cars.deleted_at  IS 'Soft-delete timestamp. NULL means active.';

CREATE INDEX cars_city_idx       ON public.cars (city)              WHERE deleted_at IS NULL;
CREATE INDEX cars_created_at_idx ON public.cars (created_at DESC)   WHERE deleted_at IS NULL;
CREATE INDEX cars_user_id_idx    ON public.cars (user_id);
CREATE INDEX cars_search_idx     ON public.cars
  USING GIN (to_tsvector('simple', coalesce(title, '') || ' ' || coalesce(description, '')));

CREATE TRIGGER cars_set_updated_at
  BEFORE UPDATE ON public.cars
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.cars ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Active cars are viewable by authenticated users"
  ON public.cars FOR SELECT
  TO authenticated
  USING (deleted_at IS NULL);

CREATE POLICY "Users can insert their own cars"
  ON public.cars FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users can update their own cars"
  ON public.cars FOR UPDATE
  TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users can delete their own cars"
  ON public.cars FOR DELETE
  TO authenticated
  USING (auth.uid() = user_id);


-- ============================================================================
-- 3. car_reactions
-- ============================================================================
CREATE TABLE public.car_reactions (
  id            UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  car_id        UUID        NOT NULL REFERENCES public.cars(id)     ON DELETE CASCADE,
  user_id       UUID        NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  reaction_type TEXT        NOT NULL CHECK (reaction_type IN ('like', 'dislike')),
  created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (car_id, user_id)
);

COMMENT ON TABLE public.car_reactions IS 'Like/dislike per (car, user). UPSERT on (car_id, user_id) to flip a reaction.';

CREATE INDEX car_reactions_car_id_idx  ON public.car_reactions (car_id);
CREATE INDEX car_reactions_user_id_idx ON public.car_reactions (user_id);

ALTER TABLE public.car_reactions ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Reactions are viewable by authenticated users"
  ON public.car_reactions FOR SELECT
  TO authenticated
  USING (true);

CREATE POLICY "Users can insert their own reactions"
  ON public.car_reactions FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users can update their own reactions"
  ON public.car_reactions FOR UPDATE
  TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users can delete their own reactions"
  ON public.car_reactions FOR DELETE
  TO authenticated
  USING (auth.uid() = user_id);


-- ============================================================================
-- 4. car_ratings
-- ============================================================================
CREATE TABLE public.car_ratings (
  id         UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  car_id     UUID        NOT NULL REFERENCES public.cars(id)     ON DELETE CASCADE,
  user_id    UUID        NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  rating     INTEGER     NOT NULL CHECK (rating BETWEEN 1 AND 5),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (car_id, user_id)
);

COMMENT ON TABLE public.car_ratings IS '1–5 star rating per (car, user). UPSERT on (car_id, user_id) to change a rating.';

CREATE INDEX car_ratings_car_id_idx  ON public.car_ratings (car_id);
CREATE INDEX car_ratings_user_id_idx ON public.car_ratings (user_id);

ALTER TABLE public.car_ratings ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Ratings are viewable by authenticated users"
  ON public.car_ratings FOR SELECT
  TO authenticated
  USING (true);

CREATE POLICY "Users can insert their own ratings"
  ON public.car_ratings FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users can update their own ratings"
  ON public.car_ratings FOR UPDATE
  TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users can delete their own ratings"
  ON public.car_ratings FOR DELETE
  TO authenticated
  USING (auth.uid() = user_id);


-- ============================================================================
-- 5. car_comments
-- ============================================================================
CREATE TABLE public.car_comments (
  id         UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  car_id     UUID        NOT NULL REFERENCES public.cars(id)     ON DELETE CASCADE,
  user_id    UUID        NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  text       TEXT        NOT NULL,
  deleted_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE  public.car_comments            IS 'Comments on a car listing. Soft-deleted via deleted_at.';
COMMENT ON COLUMN public.car_comments.deleted_at IS 'Soft-delete timestamp. NULL means visible.';

CREATE INDEX car_comments_car_id_created_idx ON public.car_comments (car_id, created_at DESC) WHERE deleted_at IS NULL;
CREATE INDEX car_comments_user_id_idx        ON public.car_comments (user_id);

CREATE TRIGGER car_comments_set_updated_at
  BEFORE UPDATE ON public.car_comments
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.car_comments ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Active comments are viewable by authenticated users"
  ON public.car_comments FOR SELECT
  TO authenticated
  USING (deleted_at IS NULL);

CREATE POLICY "Users can insert their own comments"
  ON public.car_comments FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users can update their own comments"
  ON public.car_comments FOR UPDATE
  TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users can delete their own comments"
  ON public.car_comments FOR DELETE
  TO authenticated
  USING (auth.uid() = user_id);


-- ============================================================================
-- 6. conversations
-- ============================================================================
CREATE TABLE public.conversations (
  id              UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  car_id          UUID        NOT NULL REFERENCES public.cars(id)     ON DELETE CASCADE,
  buyer_id        UUID        NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  seller_id       UUID        NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  last_message    TEXT,
  last_message_at TIMESTAMPTZ,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (car_id, buyer_id, seller_id),
  CHECK (buyer_id <> seller_id)
);

COMMENT ON TABLE  public.conversations                 IS 'One conversation per (car, buyer, seller). last_message/at are denormalized for inbox listing.';
COMMENT ON COLUMN public.conversations.last_message    IS 'Denormalized text of the latest message — updated when a message is sent.';
COMMENT ON COLUMN public.conversations.last_message_at IS 'Denormalized timestamp of the latest message — sort key for the inbox.';

CREATE INDEX conversations_buyer_idx  ON public.conversations (buyer_id,  last_message_at DESC NULLS LAST);
CREATE INDEX conversations_seller_idx ON public.conversations (seller_id, last_message_at DESC NULLS LAST);
CREATE INDEX conversations_car_idx    ON public.conversations (car_id);

ALTER TABLE public.conversations ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Participants can view their conversations"
  ON public.conversations FOR SELECT
  TO authenticated
  USING (auth.uid() = buyer_id OR auth.uid() = seller_id);

-- Buyer initiates the conversation (seller is the car owner).
CREATE POLICY "Buyers can create conversations they are part of"
  ON public.conversations FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = buyer_id);

-- Either side may update last_message / last_message_at when sending.
CREATE POLICY "Participants can update their conversations"
  ON public.conversations FOR UPDATE
  TO authenticated
  USING (auth.uid() = buyer_id OR auth.uid() = seller_id)
  WITH CHECK (auth.uid() = buyer_id OR auth.uid() = seller_id);
-- No DELETE policy: conversations are not user-deletable from the API.


-- ============================================================================
-- 7. messages
-- ============================================================================
CREATE TABLE public.messages (
  id              UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  conversation_id UUID        NOT NULL REFERENCES public.conversations(id) ON DELETE CASCADE,
  sender_id       UUID        NOT NULL REFERENCES public.profiles(id)      ON DELETE CASCADE,
  message_text    TEXT,
  media_url       TEXT,
  media_type      TEXT        CHECK (media_type IN ('image', 'video', 'audio')),
  reply_to_id     UUID        REFERENCES public.messages(id) ON DELETE SET NULL,
  read_at         TIMESTAMPTZ,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE  public.messages             IS 'Messages within a conversation. Real-time subscriptions read from here.';
COMMENT ON COLUMN public.messages.read_at     IS 'Set when the recipient opens the conversation. NULL = unread.';
COMMENT ON COLUMN public.messages.reply_to_id IS 'Self-reference for quoted replies. ON DELETE SET NULL so deleting the parent does not remove the reply.';

CREATE INDEX messages_conversation_created_idx ON public.messages (conversation_id, created_at DESC);
CREATE INDEX messages_sender_idx               ON public.messages (sender_id);
CREATE INDEX messages_reply_to_idx             ON public.messages (reply_to_id) WHERE reply_to_id IS NOT NULL;

ALTER TABLE public.messages ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Participants can read messages in their conversations"
  ON public.messages FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.conversations c
      WHERE c.id = messages.conversation_id
        AND (auth.uid() = c.buyer_id OR auth.uid() = c.seller_id)
    )
  );

CREATE POLICY "Participants can send messages in their conversations"
  ON public.messages FOR INSERT
  TO authenticated
  WITH CHECK (
    auth.uid() = sender_id
    AND EXISTS (
      SELECT 1 FROM public.conversations c
      WHERE c.id = messages.conversation_id
        AND (auth.uid() = c.buyer_id OR auth.uid() = c.seller_id)
    )
  );

-- Either participant may update (e.g. set read_at). The CHECK keeps updates inside the conversation.
CREATE POLICY "Participants can update messages in their conversations"
  ON public.messages FOR UPDATE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.conversations c
      WHERE c.id = messages.conversation_id
        AND (auth.uid() = c.buyer_id OR auth.uid() = c.seller_id)
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.conversations c
      WHERE c.id = messages.conversation_id
        AND (auth.uid() = c.buyer_id OR auth.uid() = c.seller_id)
    )
  );

CREATE POLICY "Senders can delete their own messages"
  ON public.messages FOR DELETE
  TO authenticated
  USING (auth.uid() = sender_id);
