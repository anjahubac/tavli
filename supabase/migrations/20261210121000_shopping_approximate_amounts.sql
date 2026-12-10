-- 018 / D1-010: a shopping amount that used a food's density, piece weight or
-- package contents is approximate and shows "~". The flag travels with the
-- contribution (per source) and with the open item built from them, so every
-- device of the household shows the same mark. Older clients do not send the
-- column; an upsert from them keeps the stored value.
alter table public.shopping_contributions
  add column approximate boolean not null default false;
alter table public.shopping_items
  add column approximate boolean not null default false;
