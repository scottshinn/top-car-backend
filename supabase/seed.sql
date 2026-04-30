-- ============================================================================
-- TOP CAR — Seed Data
-- ============================================================================
-- Local development seed data only. Do not run in production. Generates an
-- idempotent fixture set for frontend testing.
--
-- Idempotency: every INSERT uses ON CONFLICT DO NOTHING so re-running this
-- file against an already-seeded DB is a no-op. UPDATEs are naturally
-- idempotent.
--
-- Auth flow note: inserting into auth.users fires the handle_new_user
-- trigger from migration 001, which creates the public.profiles row.
-- We then UPDATE profiles to fill in city / avatar_url (the trigger only
-- copies display_name and phone).
--
-- Hardcoded UUIDs:
--   users:         11111111... 22222222... 33333333... 44444444... 55555555...
--   cars:          c0000000-...-000000000001..12
--   car_comments:  a0000000-...-000000000001..0a
--   conversations: e0000000-...-000000000001..03
--   messages:      f0000000-...-000000000001..09
-- ============================================================================

BEGIN;

-- ----------------------------------------------------------------------------
-- 1. auth.users — display_name in raw_user_meta_data is read by the
--    handle_new_user trigger and copied into public.profiles.
-- ----------------------------------------------------------------------------
INSERT INTO auth.users (
  id,
  instance_id,
  aud,
  role,
  email,
  phone,
  raw_user_meta_data,
  raw_app_meta_data,
  email_confirmed_at,
  phone_confirmed_at,
  created_at,
  updated_at
) VALUES
  ('11111111-1111-1111-1111-111111111111',
   '00000000-0000-0000-0000-000000000000',
   'authenticated', 'authenticated',
   'ahmed@seed.topcar.local', '+963944123456',
   '{"display_name":"أحمد العلي"}'::jsonb,
   '{"provider":"phone","providers":["phone"]}'::jsonb,
   NOW(), NOW(), NOW(), NOW()),

  ('22222222-2222-2222-2222-222222222222',
   '00000000-0000-0000-0000-000000000000',
   'authenticated', 'authenticated',
   'mazen@seed.topcar.local', '+963215551234',
   '{"display_name":"مازن الحلبي"}'::jsonb,
   '{"provider":"phone","providers":["phone"]}'::jsonb,
   NOW(), NOW(), NOW(), NOW()),

  ('33333333-3333-3333-3333-333333333333',
   '00000000-0000-0000-0000-000000000000',
   'authenticated', 'authenticated',
   'rami@seed.topcar.local', '+963933765432',
   '{"display_name":"رامي الخوري"}'::jsonb,
   '{"provider":"phone","providers":["phone"]}'::jsonb,
   NOW(), NOW(), NOW(), NOW()),

  ('44444444-4444-4444-4444-444444444444',
   '00000000-0000-0000-0000-000000000000',
   'authenticated', 'authenticated',
   'sami@seed.topcar.local', '+963988221199',
   '{"display_name":"سامي العبدالله"}'::jsonb,
   '{"provider":"phone","providers":["phone"]}'::jsonb,
   NOW(), NOW(), NOW(), NOW()),

  ('55555555-5555-5555-5555-555555555555',
   '00000000-0000-0000-0000-000000000000',
   'authenticated', 'authenticated',
   'layla@seed.topcar.local', '+963114448888',
   '{"display_name":"ليلى الناصر"}'::jsonb,
   '{"provider":"phone","providers":["phone"]}'::jsonb,
   NOW(), NOW(), NOW(), NOW())
ON CONFLICT (id) DO NOTHING;


-- ----------------------------------------------------------------------------
-- 2. profiles — fill in city and avatar_url (the trigger only sets
--    display_name and phone). UPDATE is idempotent; safe to re-run.
-- ----------------------------------------------------------------------------
UPDATE public.profiles SET
  city       = 'دمشق',
  avatar_url = 'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/avatar_1.jpg'
WHERE id = '11111111-1111-1111-1111-111111111111';

UPDATE public.profiles SET
  city       = 'حلب',
  avatar_url = 'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/avatar_2.jpg'
WHERE id = '22222222-2222-2222-2222-222222222222';

UPDATE public.profiles SET
  city       = 'حمص',
  avatar_url = 'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/avatar_3.jpg'
WHERE id = '33333333-3333-3333-3333-333333333333';

UPDATE public.profiles SET
  city       = 'اللاذقية',
  avatar_url = 'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/avatar_4.jpg'
WHERE id = '44444444-4444-4444-4444-444444444444';

UPDATE public.profiles SET
  city       = 'دمشق',
  avatar_url = 'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/avatar_5.jpg'
WHERE id = '55555555-5555-5555-5555-555555555555';


-- ----------------------------------------------------------------------------
-- 3. cars — 12 listings: 4 Damascus, 3 Aleppo, 3 Homs, 2 Lattakia.
--    Car 7 is soft-deleted to exercise the deleted_at IS NULL filter.
-- ----------------------------------------------------------------------------
INSERT INTO public.cars (
  id, user_id, title, price, description, phone, city, images, view_count, deleted_at, created_at
) VALUES
  -- 1. Damascus — Ahmed
  ('c0000000-0000-0000-0000-000000000001',
   '11111111-1111-1111-1111-111111111111',
   'هيونداي إلنترا 2018',
   425000000.00,
   'بحالة الوكالة، فحص كامل، صيانة دورية في الوكالة، ماشية ١١٠ ألف كم، قابل للتفاوض الجدي',
   '+963944123456', 'دمشق',
   ARRAY[
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_01_1.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_01_2.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_01_3.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_01_4.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_01_5.jpg'
   ],
   87, NULL, NOW() - INTERVAL '12 days'),

  -- 2. Damascus — Ahmed
  ('c0000000-0000-0000-0000-000000000002',
   '11111111-1111-1111-1111-111111111111',
   'كيا ريو 2015',
   235000000.00,
   'اقتصادية بالاستهلاك، حالة ممتازة، إطارات جديدة، فحص شامل متوفر',
   '+963944123456', 'دمشق',
   ARRAY[
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_02_1.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_02_2.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_02_3.jpg'
   ],
   42, NULL, NOW() - INTERVAL '9 days'),

  -- 3. Damascus — Layla
  ('c0000000-0000-0000-0000-000000000003',
   '55555555-5555-5555-5555-555555555555',
   'مرسيدس E200 2012',
   385000000.00,
   'وكالة، صيانة منتظمة، جلد بيج، فتحة سقف، السعر قابل للتفاوض',
   '+963114448888', 'دمشق',
   ARRAY[
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_03_1.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_03_2.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_03_3.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_03_4.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_03_5.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_03_6.jpg'
   ],
   164, NULL, NOW() - INTERVAL '15 days'),

  -- 4. Damascus — Layla
  ('c0000000-0000-0000-0000-000000000004',
   '55555555-5555-5555-5555-555555555555',
   'تويوتا كورولا 2020',
   675000000.00,
   'حالة ممتازة، ماشية ٤٥ ألف كم فقط، السيارة بحالة الوكالة، الفحص متوفر',
   '+963114448888', 'دمشق',
   ARRAY[
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_04_1.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_04_2.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_04_3.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_04_4.jpg'
   ],
   118, NULL, NOW() - INTERVAL '6 days'),

  -- 5. Aleppo — Mazen
  ('c0000000-0000-0000-0000-000000000005',
   '22222222-2222-2222-2222-222222222222',
   'جيلي إمجراند 2022',
   850000000.00,
   'سيارة جديدة تقريبا، ضمان وكالة ساري، استيراد رسمي، حالة ممتازة',
   '+963215551234', 'حلب',
   ARRAY[
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_05_1.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_05_2.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_05_3.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_05_4.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_05_5.jpg'
   ],
   203, NULL, NOW() - INTERVAL '4 days'),

  -- 6. Aleppo — Mazen
  ('c0000000-0000-0000-0000-000000000006',
   '22222222-2222-2222-2222-222222222222',
   'شيري تيجو 2021',
   925000000.00,
   'SUV عائلية، فل أوبشن، شاشة كبيرة، كاميرا خلفية، حساسات، السعر قابل للتفاوض',
   '+963215551234', 'حلب',
   ARRAY[
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_06_1.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_06_2.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_06_3.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_06_4.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_06_5.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_06_6.jpg'
   ],
   76, NULL, NOW() - INTERVAL '3 days'),

  -- 7. Aleppo — Mazen — SOFT-DELETED
  ('c0000000-0000-0000-0000-000000000007',
   '22222222-2222-2222-2222-222222222222',
   'ميتسوبيشي لانسر 2010',
   165000000.00,
   'محركها يعمل بشكل ممتاز، تحتاج بعض الترميم، السعر مغرٍ',
   '+963215551234', 'حلب',
   ARRAY[
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_07_1.jpg'
   ],
   31, NOW() - INTERVAL '2 days', NOW() - INTERVAL '20 days'),

  -- 8. Homs — Rami
  ('c0000000-0000-0000-0000-000000000008',
   '33333333-3333-3333-3333-333333333333',
   'سوزوكي سويفت 2017',
   295000000.00,
   'اقتصادية، صغيرة وسريعة، مناسبة للسيدات، حالة ممتازة',
   '+963933765432', 'حمص',
   ARRAY[
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_08_1.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_08_2.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_08_3.jpg'
   ],
   54, NULL, NOW() - INTERVAL '8 days'),

  -- 9. Homs — Rami
  ('c0000000-0000-0000-0000-000000000009',
   '33333333-3333-3333-3333-333333333333',
   'كيا سيراتو 2019',
   545000000.00,
   'فل كامل، فتحة سقف، شاشة، كاميرا، السيارة بحالة الوكالة',
   '+963933765432', 'حمص',
   ARRAY[
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_09_1.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_09_2.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_09_3.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_09_4.jpg'
   ],
   97, NULL, NOW() - INTERVAL '7 days'),

  -- 10. Homs — Rami
  ('c0000000-0000-0000-0000-00000000000a',
   '33333333-3333-3333-3333-333333333333',
   'مرسيدس C200 2008',
   195000000.00,
   'سيارة كلاسيكية، حالة جيدة جدا، تحتاج صيانة بسيطة، السعر مناسب',
   '+963933765432', 'حمص',
   ARRAY[
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_10_1.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_10_2.jpg'
   ],
   28, NULL, NOW() - INTERVAL '14 days'),

  -- 11. Lattakia — Sami
  ('c0000000-0000-0000-0000-00000000000b',
   '44444444-4444-4444-4444-444444444444',
   'MG ZS 2023',
   1275000000.00,
   'جديدة بالكرتون، استيراد رسمي، ضمان وكالة، فل أوبشن، اللون أبيض لؤلؤي',
   '+963988221199', 'اللاذقية',
   ARRAY[
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_11_1.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_11_2.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_11_3.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_11_4.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_11_5.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_11_6.jpg'
   ],
   312, NULL, NOW() - INTERVAL '2 days'),

  -- 12. Lattakia — Sami
  ('c0000000-0000-0000-0000-00000000000c',
   '44444444-4444-4444-4444-444444444444',
   'تويوتا ياريس 2014',
   215000000.00,
   'اقتصادية جدا، بنزين، حالة ممتازة، فحص شامل متوفر، السعر نهائي تقريبا',
   '+963988221199', 'اللاذقية',
   ARRAY[
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_12_1.jpg',
     'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/car_12_2.jpg'
   ],
   65, NULL, NOW() - INTERVAL '11 days')

ON CONFLICT (id) DO NOTHING;


-- ----------------------------------------------------------------------------
-- 4. car_reactions — ~25 reactions, mostly 'like', a few 'dislike'.
--    INVARIANT (hand-checked, not enforced at DB): no user reacts to a car
--    they own. Ownership map for reference:
--      u1 → cars 1, 2          u2 → cars 5, 6, 7
--      u3 → cars 8, 9, 10      u4 → cars 11, 12       u5 → cars 3, 4
-- ----------------------------------------------------------------------------
INSERT INTO public.car_reactions (car_id, user_id, reaction_type) VALUES
  -- u1 (Ahmed) reacting
  ('c0000000-0000-0000-0000-000000000003', '11111111-1111-1111-1111-111111111111', 'like'),
  ('c0000000-0000-0000-0000-000000000004', '11111111-1111-1111-1111-111111111111', 'like'),
  ('c0000000-0000-0000-0000-000000000005', '11111111-1111-1111-1111-111111111111', 'like'),
  ('c0000000-0000-0000-0000-000000000008', '11111111-1111-1111-1111-111111111111', 'dislike'),
  ('c0000000-0000-0000-0000-000000000009', '11111111-1111-1111-1111-111111111111', 'like'),
  ('c0000000-0000-0000-0000-00000000000b', '11111111-1111-1111-1111-111111111111', 'like'),

  -- u2 (Mazen) reacting
  ('c0000000-0000-0000-0000-000000000001', '22222222-2222-2222-2222-222222222222', 'like'),
  ('c0000000-0000-0000-0000-000000000002', '22222222-2222-2222-2222-222222222222', 'like'),
  ('c0000000-0000-0000-0000-000000000003', '22222222-2222-2222-2222-222222222222', 'like'),
  ('c0000000-0000-0000-0000-000000000008', '22222222-2222-2222-2222-222222222222', 'like'),
  ('c0000000-0000-0000-0000-00000000000b', '22222222-2222-2222-2222-222222222222', 'like'),

  -- u3 (Rami) reacting
  ('c0000000-0000-0000-0000-000000000001', '33333333-3333-3333-3333-333333333333', 'like'),
  ('c0000000-0000-0000-0000-000000000004', '33333333-3333-3333-3333-333333333333', 'like'),
  ('c0000000-0000-0000-0000-000000000005', '33333333-3333-3333-3333-333333333333', 'like'),
  ('c0000000-0000-0000-0000-000000000006', '33333333-3333-3333-3333-333333333333', 'dislike'),
  ('c0000000-0000-0000-0000-00000000000b', '33333333-3333-3333-3333-333333333333', 'like'),

  -- u4 (Sami) reacting
  ('c0000000-0000-0000-0000-000000000001', '44444444-4444-4444-4444-444444444444', 'like'),
  ('c0000000-0000-0000-0000-000000000003', '44444444-4444-4444-4444-444444444444', 'like'),
  ('c0000000-0000-0000-0000-000000000005', '44444444-4444-4444-4444-444444444444', 'like'),
  ('c0000000-0000-0000-0000-000000000006', '44444444-4444-4444-4444-444444444444', 'like'),
  ('c0000000-0000-0000-0000-000000000008', '44444444-4444-4444-4444-444444444444', 'like'),

  -- u5 (Layla) reacting
  ('c0000000-0000-0000-0000-000000000005', '55555555-5555-5555-5555-555555555555', 'like'),
  ('c0000000-0000-0000-0000-000000000006', '55555555-5555-5555-5555-555555555555', 'like'),
  ('c0000000-0000-0000-0000-000000000008', '55555555-5555-5555-5555-555555555555', 'like'),
  ('c0000000-0000-0000-0000-000000000009', '55555555-5555-5555-5555-555555555555', 'dislike'),
  ('c0000000-0000-0000-0000-00000000000b', '55555555-5555-5555-5555-555555555555', 'like')
ON CONFLICT (car_id, user_id) DO NOTHING;


-- ----------------------------------------------------------------------------
-- 5. car_ratings — ~15 ratings, skewed 4–5. Same self-rating invariant.
-- ----------------------------------------------------------------------------
INSERT INTO public.car_ratings (car_id, user_id, rating) VALUES
  ('c0000000-0000-0000-0000-000000000003', '11111111-1111-1111-1111-111111111111', 5),
  ('c0000000-0000-0000-0000-000000000004', '11111111-1111-1111-1111-111111111111', 4),
  ('c0000000-0000-0000-0000-00000000000b', '11111111-1111-1111-1111-111111111111', 5),

  ('c0000000-0000-0000-0000-000000000001', '22222222-2222-2222-2222-222222222222', 4),
  ('c0000000-0000-0000-0000-000000000003', '22222222-2222-2222-2222-222222222222', 5),
  ('c0000000-0000-0000-0000-00000000000b', '22222222-2222-2222-2222-222222222222', 5),

  ('c0000000-0000-0000-0000-000000000001', '33333333-3333-3333-3333-333333333333', 5),
  ('c0000000-0000-0000-0000-000000000004', '33333333-3333-3333-3333-333333333333', 4),
  ('c0000000-0000-0000-0000-000000000005', '33333333-3333-3333-3333-333333333333', 4),

  ('c0000000-0000-0000-0000-000000000003', '44444444-4444-4444-4444-444444444444', 5),
  ('c0000000-0000-0000-0000-000000000005', '44444444-4444-4444-4444-444444444444', 5),
  ('c0000000-0000-0000-0000-000000000008', '44444444-4444-4444-4444-444444444444', 4),

  ('c0000000-0000-0000-0000-000000000005', '55555555-5555-5555-5555-555555555555', 3),
  ('c0000000-0000-0000-0000-000000000008', '55555555-5555-5555-5555-555555555555', 5),
  ('c0000000-0000-0000-0000-00000000000b', '55555555-5555-5555-5555-555555555555', 4)
ON CONFLICT (car_id, user_id) DO NOTHING;


-- ----------------------------------------------------------------------------
-- 6. car_comments — 10 comments. Car 11 has 4 from different users so the
--    discussion UI has something to render. Comment a0000000-...0a is
--    soft-deleted to exercise the deleted_at IS NULL filter.
-- ----------------------------------------------------------------------------
INSERT INTO public.car_comments (id, car_id, user_id, text, deleted_at, created_at) VALUES
  -- Car 11 (MG ZS) — busy thread, 4 comments
  ('a0000000-0000-0000-0000-000000000001',
   'c0000000-0000-0000-0000-00000000000b',
   '11111111-1111-1111-1111-111111111111',
   'هل السعر نهائي؟', NULL, NOW() - INTERVAL '36 hours'),

  ('a0000000-0000-0000-0000-000000000002',
   'c0000000-0000-0000-0000-00000000000b',
   '22222222-2222-2222-2222-222222222222',
   'كم الكيلومترات؟', NULL, NOW() - INTERVAL '30 hours'),

  ('a0000000-0000-0000-0000-000000000003',
   'c0000000-0000-0000-0000-00000000000b',
   '33333333-3333-3333-3333-333333333333',
   'السيارة لا زالت متوفرة؟', NULL, NOW() - INTERVAL '20 hours'),

  ('a0000000-0000-0000-0000-000000000004',
   'c0000000-0000-0000-0000-00000000000b',
   '55555555-5555-5555-5555-555555555555',
   'أين يمكن معاينتها؟', NULL, NOW() - INTERVAL '10 hours'),

  -- Car 5 (Geely Emgrand)
  ('a0000000-0000-0000-0000-000000000005',
   'c0000000-0000-0000-0000-000000000005',
   '11111111-1111-1111-1111-111111111111',
   'هل يوجد ضمان وكالة؟', NULL, NOW() - INTERVAL '2 days'),

  ('a0000000-0000-0000-0000-000000000006',
   'c0000000-0000-0000-0000-000000000005',
   '44444444-4444-4444-4444-444444444444',
   'ما حالة الإطارات؟', NULL, NOW() - INTERVAL '1 day'),

  -- Car 1 (Hyundai Elantra)
  ('a0000000-0000-0000-0000-000000000007',
   'c0000000-0000-0000-0000-000000000001',
   '33333333-3333-3333-3333-333333333333',
   'هل يوجد فحص شامل؟', NULL, NOW() - INTERVAL '5 days'),

  ('a0000000-0000-0000-0000-000000000008',
   'c0000000-0000-0000-0000-000000000001',
   '22222222-2222-2222-2222-222222222222',
   'السعر مغرٍ، هل قابل للتفاوض؟', NULL, NOW() - INTERVAL '4 days'),

  -- Car 8 (Suzuki Swift)
  ('a0000000-0000-0000-0000-000000000009',
   'c0000000-0000-0000-0000-000000000008',
   '55555555-5555-5555-5555-555555555555',
   'ما لون السيارة الحقيقي؟', NULL, NOW() - INTERVAL '3 days'),

  -- Car 3 (Mercedes E200) — SOFT-DELETED
  ('a0000000-0000-0000-0000-00000000000a',
   'c0000000-0000-0000-0000-000000000003',
   '22222222-2222-2222-2222-222222222222',
   'هل يمكنني الاتصال غدا للمعاينة؟',
   NOW() - INTERVAL '1 day', NOW() - INTERVAL '6 days')
ON CONFLICT (id) DO NOTHING;


-- ----------------------------------------------------------------------------
-- 7. conversations — 3 threads. last_message / last_message_at are filled
--    in by the UPDATE block at the bottom of this file.
-- ----------------------------------------------------------------------------
INSERT INTO public.conversations (id, car_id, buyer_id, seller_id, created_at) VALUES
  -- Conv 1: Rami → Ahmed about Hyundai Elantra (short price thread)
  ('e0000000-0000-0000-0000-000000000001',
   'c0000000-0000-0000-0000-000000000001',
   '33333333-3333-3333-3333-333333333333',
   '11111111-1111-1111-1111-111111111111',
   NOW() - INTERVAL '5 days'),

  -- Conv 2: Ahmed → Mazen about Geely Emgrand (text + image)
  ('e0000000-0000-0000-0000-000000000002',
   'c0000000-0000-0000-0000-000000000005',
   '11111111-1111-1111-1111-111111111111',
   '22222222-2222-2222-2222-222222222222',
   NOW() - INTERVAL '3 days'),

  -- Conv 3: Mazen → Sami about MG ZS (single opening message)
  ('e0000000-0000-0000-0000-000000000003',
   'c0000000-0000-0000-0000-00000000000b',
   '22222222-2222-2222-2222-222222222222',
   '44444444-4444-4444-4444-444444444444',
   NOW() - INTERVAL '45 minutes')
ON CONFLICT (id) DO NOTHING;


-- ----------------------------------------------------------------------------
-- 8. messages — 9 total across the 3 conversations. Conv 1 includes a
--    reply_to_id self-reference. Conv 2 includes one image-only message
--    (message_text NULL, media_url + media_type set).
-- ----------------------------------------------------------------------------
INSERT INTO public.messages (
  id, conversation_id, sender_id, message_text, media_url, media_type, reply_to_id, read_at, created_at
) VALUES
  -- Conv 1 (Hyundai Elantra)
  ('f0000000-0000-0000-0000-000000000001',
   'e0000000-0000-0000-0000-000000000001',
   '33333333-3333-3333-3333-333333333333',
   'السلام عليكم، السيارة لا زالت متوفرة؟',
   NULL, NULL, NULL,
   NOW() - INTERVAL '5 days' + INTERVAL '20 minutes',
   NOW() - INTERVAL '5 days'),

  ('f0000000-0000-0000-0000-000000000002',
   'e0000000-0000-0000-0000-000000000001',
   '11111111-1111-1111-1111-111111111111',
   'وعليكم السلام، نعم متوفرة',
   NULL, NULL, NULL,
   NOW() - INTERVAL '5 days' + INTERVAL '1 hour',
   NOW() - INTERVAL '5 days' + INTERVAL '25 minutes'),

  ('f0000000-0000-0000-0000-000000000003',
   'e0000000-0000-0000-0000-000000000001',
   '33333333-3333-3333-3333-333333333333',
   'ما أقل سعر ممكن؟',
   NULL, NULL,
   'f0000000-0000-0000-0000-000000000001',
   NOW() - INTERVAL '5 days' + INTERVAL '2 hours',
   NOW() - INTERVAL '5 days' + INTERVAL '30 minutes'),

  ('f0000000-0000-0000-0000-000000000004',
   'e0000000-0000-0000-0000-000000000001',
   '11111111-1111-1111-1111-111111111111',
   'السعر ٤٠٠ مليون نهائي',
   NULL, NULL, NULL,
   NULL,
   NOW() - INTERVAL '4 days'),

  -- Conv 2 (Geely Emgrand) — text + image
  ('f0000000-0000-0000-0000-000000000005',
   'e0000000-0000-0000-0000-000000000002',
   '11111111-1111-1111-1111-111111111111',
   'هل يمكنني رؤية صور أخرى للداخلية؟',
   NULL, NULL, NULL,
   NOW() - INTERVAL '2 days' + INTERVAL '10 minutes',
   NOW() - INTERVAL '2 days'),

  ('f0000000-0000-0000-0000-000000000006',
   'e0000000-0000-0000-0000-000000000002',
   '22222222-2222-2222-2222-222222222222',
   NULL,
   'https://res.cloudinary.com/dv71fithe/image/upload/v1/seed/chat_emgrand_interior.jpg',
   'image', NULL,
   NOW() - INTERVAL '1 day' + INTERVAL '30 minutes',
   NOW() - INTERVAL '1 day'),

  ('f0000000-0000-0000-0000-000000000007',
   'e0000000-0000-0000-0000-000000000002',
   '11111111-1111-1111-1111-111111111111',
   'ممتاز، شكرا. هل السيارة في حلب الآن؟',
   NULL, NULL, NULL,
   NOW() - INTERVAL '1 day' + INTERVAL '1 hour',
   NOW() - INTERVAL '1 day' + INTERVAL '20 minutes'),

  ('f0000000-0000-0000-0000-000000000008',
   'e0000000-0000-0000-0000-000000000002',
   '22222222-2222-2222-2222-222222222222',
   'نعم، يمكنك المعاينة في الورشة',
   NULL, NULL, NULL,
   NULL,
   NOW() - INTERVAL '1 day' + INTERVAL '40 minutes'),

  -- Conv 3 (MG ZS) — single opener
  ('f0000000-0000-0000-0000-000000000009',
   'e0000000-0000-0000-0000-000000000003',
   '22222222-2222-2222-2222-222222222222',
   'السلام عليكم، أنا مهتم بالسيارة. هل يمكن الاتصال بك؟',
   NULL, NULL, NULL,
   NULL,
   NOW() - INTERVAL '30 minutes')
ON CONFLICT (id) DO NOTHING;


-- conversations.last_message / last_message_at are now maintained
-- automatically by the trigger from migration 002.

COMMIT;
