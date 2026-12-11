begin;
select plan(14);

select is(
  (select count(*) from public.foods
   where household_id is null and source like 'Owner-confirmed legacy identity/base-unit review%'),
  171::bigint,
  'all 171 owner-approved historical reference foods are seeded'
);
select is(
  (select count(*) from public.foods where household_id is null),
  338::bigint,
  'the shared catalog holds 338 foods'
);
select is(
  (select count(*) from public.foods
   where household_id is null and nutrition_source is not null
     and source like 'Owner-confirmed legacy identity/base-unit review%'),
  168::bigint,
  'USDA records and two exact Ciqual matches carry nutrition'
);
select is(
  (select count(*) from public.food_aliases where household_id is null),
  333::bigint,
  'historical aliases and the seven catalog-gap aliases are shared aliases'
);
select is(
  (select string_agg(a.alias_normalized || '=' || f.slug, ',' order by a.alias_normalized collate "C")
   from public.food_aliases a join public.foods f on f.id = a.food_id
   where a.alias_normalized in ('kore za gibanicu', 'paradajz pelat', 'slaninica', 'sveži peršun',
     'zelena boranija', 'koren paškanata', 'suvi biljni začin')),
  'kore za gibanicu=kore-za-pitu,koren paškanata=paskanat,paradajz pelat=pelat,slaninica=slanina,suvi biljni začin=zacinska-mesavina,sveži peršun=persun,zelena boranija=boranija',
  'catalog-gap aliases resolve to the same food'
);
select is(
  (select count(*) from public.food_aliases where alias_normalized in ('brašno t-400', 'brašno t-500')),
  0::bigint,
  'disputed flour aliases are omitted'
);
select is(
  (select count(*) from public.food_aliases a
   join public.foods f on lower(f.name) = a.alias_normalized and f.household_id is null
   where a.household_id is null),
  0::bigint,
  'no shared alias repeats a canonical food name'
);
select is(
  (select f.slug from public.food_aliases a join public.foods f on f.id = a.food_id
   where a.alias_normalized = 'krompira'),
  'krompir',
  'an inflected alias resolves to its food'
);
select is(
  (select count(*) from public.foods
   where source like 'Owner-confirmed legacy identity/base-unit review%' and allergen_codes is not null
     and allergen_source_ref like '%(reviewed by Uroš Milutinović)'),
  152::bigint,
  'the 152 reviewed reference foods carry a named allergen review'
);
select is(
  (select count(*) from public.foods
   where source like 'Owner-confirmed legacy identity/base-unit review%' and allergen_codes is null),
  0::bigint,
  'products whose allergens depend on the label carry conservative may-contain codes'
);
select is(
  (select allergen_codes from public.foods where slug = 'losos'),
  array['fish'],
  'salmon is fish'
);
select is(
  (select allergen_codes from public.foods where slug = 'psenicno-brasno'),
  array['gluten'],
  'wheat flour contains gluten'
);
select is(
  (select allergen_codes from public.foods where slug = 'hleb'),
  array['gluten'],
  'bread contains gluten'
);
select is(
  (select allergen_codes from public.foods where slug = 'kobasica'),
  array['gluten', 'milk', 'soy', 'mustard', 'celery'],
  'sausage carries conservative may-contain codes'
);

select * from finish();
rollback;
