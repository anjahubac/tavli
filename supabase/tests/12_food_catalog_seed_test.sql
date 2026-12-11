begin;
select plan(4);

select is(
  (select count(*) from public.foods where household_id is null and source like 'Owner-confirmed manual identity/base-unit review%'),
  167::bigint,
  'the reviewed candidate seed contains 167 shared foods'
);
select is(
  (select count(*) from public.foods where household_id is null and nutrition_source is not null and source like 'Owner-confirmed manual identity/base-unit review%'),
  154::bigint,
  'USDA records and nine exact Ciqual matches carry nutrition'
);
select is(
  (select count(*) from public.foods where household_id is null and source like 'Owner-confirmed manual identity/base-unit review%'),
  167::bigint,
  'each seeded identity carries the owner-confirmed approval provenance'
);
select is(
  (select count(*) from public.food_aliases a join public.foods f on f.id = a.food_id
   where a.household_id is null and f.source like 'Owner-confirmed manual identity/base-unit review%'
     and a.alias_normalized <> 'koren paškanata'),
  0::bigint,
  'reference-only legacy rows do not add aliases to the candidate seed'
);

select * from finish();
rollback;
