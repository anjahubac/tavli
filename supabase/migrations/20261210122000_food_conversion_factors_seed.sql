-- 018 / D1-010: reviewed shared conversion factors (owner-approved rows of
-- specs/018-ingredient-catalog/research/conversion-factor-proposals.csv).
-- The project owner approved all 22 rows on 2026-12-10.
-- Ids are uuid5 of food id + kind, so a re-run inserts nothing new.
insert into public.food_conversion_factors
  (id, food_id, kind, value, source, source_ref, revision, reviewed_at)
values
  ('aaf0942b-da72-559f-a435-d56827515d16', '8ed18f4e-68ae-583e-a0d1-66d415feefb4', 'piece_weight_g', 50, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 171287: 1 large', 1, now()),
  ('02f386a6-9fe6-53da-a26d-0149620e4c98', 'b5c4f5b5-25fa-5270-8b04-f7f5eaa087e2', 'piece_weight_g', 110, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 170000: 1 medium (2-1/2" dia)', 1, now()),
  ('af3d2990-c57b-5253-8542-2cb1bc1baa0d', '988ce800-1d6d-5d1a-a191-a0e40f7ee8c5', 'piece_weight_g', 3, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 169230: 1 clove', 1, now()),
  ('66a4a055-eaf5-5250-a9d4-e0d31ed7dbd2', '40df5dc3-1a6e-5e97-81ae-152124959466', 'piece_weight_g', 213, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 170026: 1 potato medium (2-1/4" to 3-1/4" dia)', 1, now()),
  ('bac7ddba-aaa8-53b9-93d6-68d91c9d2532', '108ec118-6af4-51d4-803d-b6bd596f2e20', 'piece_weight_g', 123, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 170457: 1 medium whole (2-3/5" dia)', 1, now()),
  ('c32f280e-4ae1-5bf9-9a0a-91958cb577b3', 'fedf9a8b-1c2c-5991-9b09-190594d176bd', 'piece_weight_g', 61, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 170393: 1 medium', 1, now()),
  ('4b846831-2f65-5cb9-8130-581877b1c234', '5196d39d-59bd-5ba7-9759-42edeadfa575', 'piece_weight_g', 119, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 170108: 1 medium (approx 2-3/4" long, 2-1/2" dia)', 1, now()),
  ('507bcdfc-246b-573e-a52c-f9973c38291f', '5926f883-d257-5abf-a489-af08224b3ee2', 'piece_weight_g', 58, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 167746: 1 fruit (2-1/8" dia)', 1, now()),
  ('973cda11-370e-50a1-93ea-825f55ba8948', '680c06cb-6c59-51e8-8c86-d89ed273fa98', 'piece_weight_g', 182, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 171688: 1 medium (3" dia)', 1, now()),
  ('e682f52b-e3c0-58ec-9bf2-cbcd9a139543', '5818c391-1656-5393-9f7e-2a324a5b86f2', 'piece_weight_g', 118, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 173944: 1 medium (7" to 7-7/8" long)', 1, now()),
  ('b14542a6-c999-5b49-9ccc-80ff44462931', '7189303e-69a7-57ad-83b4-cfd5525514c5', 'density_g_per_ml', 0.5283, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 168894: 1 cup = 125 g', 1, now()),
  ('d964390d-9ac9-5d92-a709-a3b3afd270aa', 'b1ac6018-4b32-51c0-ab8c-8e407e142952', 'density_g_per_ml', 0.5283, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 168894: 1 cup = 125 g', 1, now()),
  ('5b0aebac-197a-59ec-becf-648f5e104089', '4ca2b665-84f0-5aa6-9164-6b7facfa6de2', 'density_g_per_ml', 0.8454, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 169655: 1 cup = 200 g', 1, now()),
  ('a061002b-d805-54c5-9f66-630c6fa1c6ce', '3ff61186-c944-5e06-8e16-8ab7bb2ec4c1', 'density_g_per_ml', 1.2173, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 173468: 1 tsp = 6 g', 1, now()),
  ('c95782b2-1527-5f4c-9298-006fc6832307', '6aca4737-79a6-57aa-8c02-e6c7d0848613', 'density_g_per_ml', 1.0313, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 171265: 1 cup = 244 g', 1, now()),
  ('3bb93c35-c466-5b32-ac73-e84defee43d2', '74729959-e1bc-5107-aef8-3c328e4b0b03', 'density_g_per_ml', 1.0356, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 171284: 1 cup (8 fl oz) = 245 g', 1, now()),
  ('a3053608-c5f6-5d3e-a0d9-d54b7daca0eb', '585c0272-121f-5eb4-8cab-f0e27fb7bc19', 'density_g_per_ml', 0.9722, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 171257: 1 cup = 230 g', 1, now()),
  ('cadd2f46-5375-5d7e-8996-bdd68862344b', '341d8189-828a-53f9-a26e-822e8d146f15', 'density_g_per_ml', 0.9595, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 173410: 1 cup = 227 g', 1, now()),
  ('e1a15670-9b5f-5480-9909-e220f34c7ab4', '65655e3c-f38c-56f8-a6fe-6c99d6981034', 'density_g_per_ml', 0.7819, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 168877: 1 cup = 185 g', 1, now()),
  ('1bd5a71c-3f7c-5187-8315-06ed4bd002a2', '2a94de76-73aa-5300-83fe-5fd204e326d7', 'density_g_per_ml', 1.4202, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 169640: 1 tbsp = 21 g', 1, now()),
  ('2039a5c3-168b-506a-8c29-02602f06dab0', 'c213e070-52c1-5aa2-950b-5812986df1e3', 'density_g_per_ml', 0.9197, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 171025: 1 tbsp = 13.6 g', 1, now()),
  ('252fe37b-fa02-5d50-944c-cd4a75cf49a2', '1991f05a-d20d-50d2-bc2e-b9c0a10aac35', 'density_g_per_ml', 0.913, 'USDA FoodData Central, SR Legacy 2018-04', 'FDC 171413: 1 tbsp = 13.5 g', 1, now())
on conflict (id) do nothing;
