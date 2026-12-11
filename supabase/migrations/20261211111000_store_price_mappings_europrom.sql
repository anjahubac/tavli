-- 024 / D1-018: reviewed barcode -> catalog food mappings for Europrom.
-- Reviewed by the project owner on 2026-12-11 from the sheet
-- predlog-veza-za-pregled.csv (package size read from the product name).
-- Evidence: the owner accepted the Europrom open-data price list on data.gov.rs
-- (the file that contains the barcode and product name); it is not a product page.
insert into public.store_price_mappings
  (source_id, retailer_format, barcode, food_id, package_quantity_micros,
   package_unit, evidence_url, reviewed_at, reviewed_by)
select 'europrom', 'Europrom', v.barcode, f.id, v.quantity * 1000000, v.unit,
       'https://data.gov.rs/sr/datasets/r/7bcd8e5e-a89f-4dc8-9b7d-70ce27e31096',
       now(), 'project owner'
  from (values
    ('brasno-t-400', 'gram', '8601300046013', 1000),
    ('brasno-t-500', 'gram', '8601300046006', 1000),
    ('secer', 'gram', '8606103146014', 1000),
    ('so', 'gram', '3870009000014', 1000),
    ('maslinovo-ulje', 'milliliter', '0000000014357', 1000),
    ('sirce', 'milliliter', '8606006110976', 1000),
    ('jaje', 'piece', '0000000064201', 10),
    ('mleko', 'milliliter', '3838800040578', 1000),
    ('jogurt', 'milliliter', '8601500137504', 1500),
    ('kisela-pavlaka', 'gram', '8600103781718', 380),
    ('maslac', 'gram', '8601500111122', 125),
    ('beli-sir', 'gram', '8601500119777', 500),
    ('kackavalj', 'gram', '8606111811270', 200),
    ('pirinac', 'gram', '8606012187337', 900),
    ('spagete', 'gram', '8606020310536', 400),
    ('paradajz-pire', 'gram', '3850104073656', 500),
    ('pasulj', 'gram', '8606020315852', 500),
    ('socivo', 'gram', '8606012183032', 500),
    ('ovsene-pahuljice', 'gram', '8600102277106', 250),
    ('kvasac', 'gram', '8606015715414', 10),
    ('prasak-za-pecivo', 'gram', '8606020311960', 10),
    ('kakao', 'gram', '8606020315029', 100),
    ('piletina', 'gram', '8600295004114', 350),
    ('slanina', 'gram', '8600763039655', 100)
  ) as v(slug, unit, barcode, quantity)
  join public.foods f on f.slug = v.slug and f.household_id is null
on conflict (source_id, retailer_format, barcode) do nothing;
