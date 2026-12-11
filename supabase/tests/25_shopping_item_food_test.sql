-- Ručna stavka nabavke iz kataloga: veza ka deljenoj ili sopstvenoj aktivnoj
-- namirnici se čuva; tuđa, povučena ili nepostojeća se briše, a stavka ostaje
-- kao tekst; postojeća veza preživi povlačenje namirnice (i kroz upsert);
-- brisanje kućne namirnice ne briše stavku.
begin;
select * from no_plan();

select tests.create_user('a@test.local') as ua \gset
select tests.create_user('b@test.local') as ub \gset
select tests.household_of(:'ua') as ha \gset
select tests.household_of(:'ub') as hb \gset

insert into public.foods (id, slug, name, category, base_unit, source, reviewed_at) values
  ('00000000-0000-4000-8000-00000000f001', 'pavlaka-test', 'pavlaka', 'Mlečni proizvodi i jaja', 'gram', 'test', now()),
  ('00000000-0000-4000-8000-00000000f002', 'kajmak-test', 'kajmak', 'Mlečni proizvodi i jaja', 'gram', 'test', now());
insert into public.foods (id, household_id, slug, name, category, base_unit) values
  ('00000000-0000-4000-8000-00000000f0a1', :'ha', 'ajvar-a', 'ajvar', 'Ostalo', 'gram'),
  ('00000000-0000-4000-8000-00000000f0b1', :'hb', 'ajvar-b', 'ajvar', 'Ostalo', 'gram');
insert into public.shopping_lists (id, household_id, name) values ('la', :'ha', 'Kupovina');

select tests.authenticate_as(:'ua');

select lives_ok(format($$insert into public.shopping_items (id, household_id, list_id, name, category, is_manual, food_id)
  values ('i_shared', %L, 'la', 'pavlaka', 'ostalo', true, '00000000-0000-4000-8000-00000000f001')$$, :'ha'),
  'A dodaje stavku sa deljenom namirnicom');
select is((select food_id from public.shopping_items where id = 'i_shared'),
  '00000000-0000-4000-8000-00000000f001', 'veza ka deljenoj namirnici se čuva');

select lives_ok(format($$insert into public.shopping_items (id, household_id, list_id, name, category, is_manual, food_id)
  values ('i_own', %L, 'la', 'ajvar', 'ostalo', true, '00000000-0000-4000-8000-00000000f0a1')$$, :'ha'),
  'A dodaje stavku sa svojom namirnicom');
select is((select food_id from public.shopping_items where id = 'i_own'),
  '00000000-0000-4000-8000-00000000f0a1', 'veza ka sopstvenoj namirnici se čuva');

select lives_ok(format($$insert into public.shopping_items (id, household_id, list_id, name, category, is_manual, food_id)
  values ('i_foreign', %L, 'la', 'ajvar', 'ostalo', true, '00000000-0000-4000-8000-00000000f0b1')$$, :'ha'),
  'stavka sa tuđom namirnicom se ne odbija');
select is((select food_id from public.shopping_items where id = 'i_foreign'), null,
  'veza ka namirnici drugog domaćinstva se briše');
select is((select name from public.shopping_items where id = 'i_foreign'), 'ajvar',
  'stavka sa tuđom vezom ostaje kao tekst');

select lives_ok(format($$insert into public.shopping_items (id, household_id, list_id, name, category, is_manual, food_id)
  values ('i_missing', %L, 'la', 'so', 'ostalo', true, '00000000-0000-4000-8000-00000000ffff')$$, :'ha'),
  'stavka sa nepostojećom namirnicom se ne odbija');
select is((select food_id from public.shopping_items where id = 'i_missing'), null,
  'veza ka nepostojećoj namirnici se briše');

select lives_ok(format($$insert into public.shopping_items (id, household_id, list_id, name, category, is_manual)
  values ('i_text', %L, 'la', 'pavlaka', 'ostalo', true)$$, :'ha'),
  'ukucan tekst bez veze prolazi');
select is((select food_id from public.shopping_items where id = 'i_text'), null,
  'ukucan tekst ostaje bez veze');

-- Povlačenje deljene namirnice (kao postgres).
select tests.clear_auth();
update public.foods set withdrawn_at = now() where id = '00000000-0000-4000-8000-00000000f001';
select tests.authenticate_as(:'ua');

select lives_ok($$update public.shopping_items set is_bought = true where id = 'i_shared'$$,
  'štikliranje stavke sa povučenom namirnicom prolazi');
select is((select food_id from public.shopping_items where id = 'i_shared'),
  '00000000-0000-4000-8000-00000000f001', 'postojeća veza ostaje posle povlačenja');

select lives_ok(format($$insert into public.shopping_items (id, household_id, list_id, name, category, is_manual, is_bought, food_id)
  values ('i_shared', %L, 'la', 'pavlaka', 'ostalo', true, false, '00000000-0000-4000-8000-00000000f001')
  on conflict (id) do update set is_bought = excluded.is_bought, food_id = excluded.food_id$$, :'ha'),
  'upsert postojeće stavke sa povučenom namirnicom prolazi');
select is((select food_id from public.shopping_items where id = 'i_shared'),
  '00000000-0000-4000-8000-00000000f001', 'upsert zadržava postojeću vezu');
select is((select is_bought from public.shopping_items where id = 'i_shared'), false,
  'upsert upisuje izmenu stavke');

select lives_ok(format($$insert into public.shopping_items (id, household_id, list_id, name, category, is_manual, food_id)
  values ('i_new_withdrawn', %L, 'la', 'pavlaka', 'ostalo', true, '00000000-0000-4000-8000-00000000f001')$$, :'ha'),
  'nova stavka sa povučenom namirnicom se ne odbija');
select is((select food_id from public.shopping_items where id = 'i_new_withdrawn'), null,
  'nova veza ka povučenoj namirnici se briše');

select lives_ok($$update public.shopping_items set food_id = '00000000-0000-4000-8000-00000000f0b1' where id = 'i_text'$$,
  'izmena veze na tuđu namirnicu se ne odbija');
select is((select food_id from public.shopping_items where id = 'i_text'), null,
  'izmena veze na tuđu namirnicu se briše');

select lives_ok($$update public.shopping_items set food_id = '00000000-0000-4000-8000-00000000f002' where id = 'i_text'$$,
  'izmena veze na aktivnu deljenu namirnicu prolazi');
select is((select food_id from public.shopping_items where id = 'i_text'),
  '00000000-0000-4000-8000-00000000f002', 'nova veza ka aktivnoj namirnici se čuva');

-- Brisanje kućne namirnice ne briše stavku, samo vezu.
select lives_ok($$delete from public.foods where id = '00000000-0000-4000-8000-00000000f0a1'$$,
  'A briše svoju namirnicu');
select is((select count(*) from public.shopping_items where id = 'i_own'), 1::bigint,
  'stavka ostaje posle brisanja namirnice');
select is((select food_id from public.shopping_items where id = 'i_own'), null,
  'veza se briše sa namirnicom');

-- B ne vidi A-ove stavke ni njihove veze.
select tests.authenticate_as(:'ub');
select is((select count(*) from public.shopping_items where household_id = :'ha'), 0::bigint,
  'B ne vidi stavke od A');

select * from finish();
rollback;
