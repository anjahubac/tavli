begin;
select * from no_plan();

select is((select count(*)::int from public.store_price_mappings where source_id = 'delhaize'),
  121, 'all reviewed Delhaize mappings were inserted (no catalog slug missing)');
select is((select count(distinct food_id)::int from public.store_price_mappings
  where source_id = 'delhaize'), 24, 'mappings cover 24 catalog foods');
select is((select count(*)::int from public.store_price_mappings
  where evidence_url not like 'https://www.maxi.rs/online/search?q=%'), 0,
  'every mapping carries its retailer evidence link');
select is((select count(*)::int from public.store_price_mappings m
  join public.foods f on f.id = m.food_id
  where f.base_unit <> m.package_unit or f.household_id is not null), 0,
  'mapping units match the shared food base unit');
select is((select package_quantity_micros from public.store_price_mappings m
  join public.foods f on f.id = m.food_id
  where f.slug = 'jaje' and m.retailer_format = 'Maxi'), 10000000::bigint,
  'a pack of ten eggs is stored as ten pieces');

select * from finish();
rollback;
