-- 018 / D1-010: per-food conversion factors. Shared reviewed rows only;
-- every signed-in user reads them, no client writes; a revision never
-- changes in place; a factor belongs to a shared food; one current revision
-- per food, kind, preparation state and package. Also the "~" flag columns
-- on shopping rows.
begin;
select * from no_plan();

select tests.create_user('a@test.local') as ua \gset
select tests.create_user('b@test.local') as ub \gset
select tests.household_of(:'ua') as ha \gset

insert into public.foods (id, slug, name, category, base_unit, source, reviewed_at) values
  ('00000000-0000-4000-8000-0000000000f1', 'test-jaje', 'test jaje', 'ostalo', 'piece', 'test', now());
insert into public.foods (id, household_id, slug, name, category, base_unit) values
  ('00000000-0000-4000-8000-0000000000f2', :'ha', 'kucno', 'kućno', 'ostalo', 'gram');

-- Shape checks (run as table owner, like a migration).
select lives_ok($$insert into public.food_conversion_factors
  (id, food_id, kind, value, source, source_ref, revision, reviewed_at) values
  ('00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000f1',
   'piece_weight_g', 50, 'USDA FoodData Central', 'FDC 171287', 1, now())$$,
  'a reviewed shared piece weight is accepted');
select throws_ok($$insert into public.food_conversion_factors
  (id, food_id, kind, value, source, source_ref, revision, reviewed_at) values
  ('00000000-0000-4000-8000-0000000000c2', '00000000-0000-4000-8000-0000000000f1',
   'piece_weight_g', 60, 'USDA FoodData Central', 'FDC 171287', 2, now())$$,
  '23505', null, 'a second current revision of the same factor is rejected');
select throws_ok($$insert into public.food_conversion_factors
  (id, food_id, kind, value, source, source_ref, revision, reviewed_at) values
  ('00000000-0000-4000-8000-0000000000c3', '00000000-0000-4000-8000-0000000000f1',
   'density_g_per_ml', 0, 's', 'r', 1, now())$$,
  '23514', null, 'a zero factor is rejected');
select throws_ok($$insert into public.food_conversion_factors
  (id, food_id, kind, value, source, source_ref, revision, reviewed_at) values
  ('00000000-0000-4000-8000-0000000000c3', '00000000-0000-4000-8000-0000000000f1',
   'density_g_per_ml', 'Infinity', 's', 'r', 1, now())$$,
  '23514', null, 'an infinite factor is rejected');
select throws_ok($$insert into public.food_conversion_factors
  (id, food_id, kind, value, source, source_ref, revision, reviewed_at) values
  ('00000000-0000-4000-8000-0000000000c3', '00000000-0000-4000-8000-0000000000f1',
   'density_g_per_ml', 1, ' ', 'r', 1, now())$$,
  '23514', null, 'a factor without a source is rejected');
select throws_ok($$insert into public.food_conversion_factors
  (id, food_id, kind, value, source, source_ref, revision) values
  ('00000000-0000-4000-8000-0000000000c3', '00000000-0000-4000-8000-0000000000f1',
   'density_g_per_ml', 1, 's', 'r', 1)$$,
  '23502', null, 'an unreviewed factor is rejected');
select throws_ok($$insert into public.food_conversion_factors
  (id, food_id, kind, value, source, source_ref, revision, reviewed_at) values
  ('00000000-0000-4000-8000-0000000000c3', '00000000-0000-4000-8000-0000000000f1',
   'package_amount', 400, 's', 'r', 1, now())$$,
  '23514', null, 'a package without unit and package id is rejected');
select throws_ok($$insert into public.food_conversion_factors
  (id, food_id, kind, value, unit, package_id, source, source_ref, revision, reviewed_at) values
  ('00000000-0000-4000-8000-0000000000c3', '00000000-0000-4000-8000-0000000000f1',
   'density_g_per_ml', 1, 'g', 'p', 's', 'r', 1, now())$$,
  '23514', null, 'a density with a package unit is rejected');
select lives_ok($$insert into public.food_conversion_factors
  (id, food_id, kind, value, unit, package_id, source, source_ref, revision, reviewed_at) values
  ('00000000-0000-4000-8000-0000000000c4', '00000000-0000-4000-8000-0000000000f1',
   'package_amount', 10, 'kom', 'kutija-10', 's', 'r', 1, now())$$,
  'a named package with contents is accepted');
select throws_ok($$insert into public.food_conversion_factors
  (id, food_id, kind, value, source, source_ref, revision, reviewed_at) values
  ('00000000-0000-4000-8000-0000000000c5', '00000000-0000-4000-8000-0000000000f2',
   'density_g_per_ml', 1, 's', 'r', 1, now())$$,
  '23514', null, 'a factor on a household food is rejected');
select throws_ok($$insert into public.food_conversion_factors
  (id, food_id, household_id, kind, value, source, source_ref, revision, reviewed_at) values
  ('00000000-0000-4000-8000-0000000000c5', '00000000-0000-4000-8000-0000000000f1',
   '$$ || :'ha' || $$', 'density_g_per_ml', 1, 's', 'r', 1, now())$$,
  '23514', null, 'a household factor row is not allowed yet');

-- Revisions: the value never changes in place; withdrawal plus a new row does.
select throws_ok($$update public.food_conversion_factors set value = 60
  where id = '00000000-0000-4000-8000-0000000000c1'$$,
  '23514', null, 'a reviewed value is not edited in place');
select lives_ok($$update public.food_conversion_factors set withdrawn_at = now()
  where id = '00000000-0000-4000-8000-0000000000c1'$$,
  'a revision can be withdrawn');
select lives_ok($$insert into public.food_conversion_factors
  (id, food_id, kind, value, source, source_ref, revision, reviewed_at) values
  ('00000000-0000-4000-8000-0000000000c2', '00000000-0000-4000-8000-0000000000f1',
   'piece_weight_g', 60, 'USDA FoodData Central', 'FDC 171287', 2, now())$$,
  'the next revision is accepted after withdrawal');
select throws_ok($$insert into public.food_conversion_factors
  (id, food_id, kind, value, source, source_ref, revision, reviewed_at, withdrawn_at) values
  ('00000000-0000-4000-8000-0000000000c6', '00000000-0000-4000-8000-0000000000f1',
   'piece_weight_g', 55, 's', 'r', 2, now(), now())$$,
  '23505', null, 'a revision number is not reused');

-- Client access: read shared, write nothing.
select tests.authenticate_as(:'ua');
select is((select count(*)::int from public.food_conversion_factors
  where food_id = '00000000-0000-4000-8000-0000000000f1'), 3,
  'a signed-in user reads the shared factors');
select throws_ok($$insert into public.food_conversion_factors
  (id, food_id, kind, value, source, source_ref, revision, reviewed_at) values
  ('00000000-0000-4000-8000-0000000000c7', '00000000-0000-4000-8000-0000000000f1',
   'density_g_per_ml', 1, 's', 'r', 1, now())$$,
  '42501', null, 'a client cannot add a factor');
select throws_ok($$update public.food_conversion_factors set withdrawn_at = now()$$,
  '42501', null, 'a client cannot withdraw a factor');
select throws_ok($$delete from public.food_conversion_factors$$,
  '42501', null, 'a client cannot delete a factor');
reset role;

select tests.authenticate_as(:'ub');
select is((select count(*)::int from public.food_conversion_factors
  where food_id = '00000000-0000-4000-8000-0000000000f1'), 3,
  'another household reads the same shared factors');
reset role;

select tests.authenticate_anon();
select throws_ok($$select count(*) from public.food_conversion_factors$$,
  '42501', null, 'anon cannot read factors');
reset role;

-- "~" flag columns default to exact.
select ok((select count(*) from public.food_conversion_factors
  where source like 'USDA FoodData Central%' and withdrawn_at is null) >= 22,
  'the reviewed seed factors are present');

select col_default_is('public', 'shopping_items', 'approximate', 'false',
  'shopping items are exact by default');
select col_default_is('public', 'shopping_contributions', 'approximate', 'false',
  'contributions are exact by default');

select * from finish();
rollback;
