-- Shared aliases for catalog gaps found by scripts/catalog_coverage.py
-- on evals/capstone/traces/catalog-names-after-2.jsonl (2026-12-10).
-- Each alias names the same food, never a similar one.
insert into public.food_aliases (
  id, food_id, household_id, alias, alias_normalized, created_at, updated_at
) values
  ('7c2f291c-019e-5a87-9ab0-5d35b6f0c0fe', 'c3686606-0946-55a4-8d84-196e3321962b', null, 'kore za gibanicu', 'kore za gibanicu', now(), now()),
  ('3d06c666-8479-54c3-90a4-979eff39e0c6', 'bda6d96d-5c33-5ef9-b4c2-10dd67264be9', null, 'paradajz pelat', 'paradajz pelat', now(), now()),
  ('f2795293-85d1-521a-b953-1fea40e19505', '310a38ba-55c3-5d58-985f-2df899c0abb8', null, 'slaninica', 'slaninica', now(), now()),
  ('a89985fa-9014-59d7-a75b-71ee003b272d', 'b584119a-dded-5956-866e-dae021b599e7', null, 'sveži peršun', 'sveži peršun', now(), now()),
  ('79a1b97c-b7ae-5f89-9d52-9447a034106c', '7d68394e-c798-545e-bf19-9bd792607cfb', null, 'zelena boranija', 'zelena boranija', now(), now()),
  ('f7e3e0c7-b452-5f99-92a7-07332a6afc05', 'b9b9dc10-d882-5701-82c9-e12d19dffb7a', null, 'koren paškanata', 'koren paškanata', now(), now()),
  ('6d2e6a03-8548-5116-8c22-de288aa2ece9', '269c056e-2432-5d56-a357-bfc7b96559a0', null, 'suvi biljni začin', 'suvi biljni začin', now(), now())
on conflict (id) do nothing;
