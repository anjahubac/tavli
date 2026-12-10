-- 018 / D1-010: per-food conversion factors
-- (specs/018-ingredient-catalog/unit-conversion-proposal.md).
-- Density (g/ml), piece weight (g/piece) and named package contents for a
-- catalog food. Only reviewed shared rows exist for now: the migration or
-- service_role writes them, clients only read. household_id is kept so a
-- later household override can use the same table, but a check keeps it null
-- until ownership, access and departure rules for those rows ship.
-- A revision never changes in place: a corrected value is a new row with a
-- higher revision and the previous row gets withdrawn_at.

create table public.food_conversion_factors (
  id text primary key check (
    char_length(id) between 1 and 64
    and id ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  ),
  food_id text not null references public.foods (id) on delete cascade,
  household_id uuid references public.households (id) on delete cascade
    check (household_id is null),
  kind text not null
    check (kind in ('density_g_per_ml', 'piece_weight_g', 'package_amount')),
  value double precision not null check (value > 0 and value < 'Infinity'::float8),
  -- Package contents unit (g, ml or kom); null for density and piece weight.
  unit text check (unit is null or unit in ('g', 'ml', 'kom')),
  package_id text check (package_id is null or char_length(package_id) between 1 and 64),
  -- e.g. 'cooked'; null = as sold.
  preparation_state text
    check (preparation_state is null or char_length(preparation_state) between 1 and 64),
  source text not null check (char_length(btrim(source)) between 1 and 500),
  source_ref text not null check (char_length(btrim(source_ref)) between 1 and 500),
  revision integer not null check (revision > 0),
  reviewed_at timestamptz not null,
  withdrawn_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  updated_by uuid default auth.uid(),
  constraint food_conversion_factors_package_shape check (
    (kind = 'package_amount' and unit is not null and package_id is not null)
    or (kind <> 'package_amount' and unit is null and package_id is null)
  )
);

-- One current revision per food, kind, preparation state and package.
create unique index food_conversion_factors_current_key
  on public.food_conversion_factors (
    food_id, kind, coalesce(preparation_state, ''), coalesce(package_id, '')
  )
  where household_id is null and withdrawn_at is null;
create unique index food_conversion_factors_revision_key
  on public.food_conversion_factors (
    food_id, kind, coalesce(preparation_state, ''), coalesce(package_id, ''), revision
  )
  where household_id is null;

create index food_conversion_factors_sync_idx
  on public.food_conversion_factors (household_id, updated_at, id);
create index food_conversion_factors_shared_sync_idx
  on public.food_conversion_factors (updated_at, id) where household_id is null;
create index food_conversion_factors_food_idx on public.food_conversion_factors (food_id);

-- A shared factor belongs to a shared food.
create or replace function private.check_food_conversion_factor()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.foods f
    where f.id = new.food_id and f.household_id is null
  ) then
    raise exception 'faktor pripada samo deljenoj namirnici'
      using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

-- Only withdrawal changes an existing revision; the value and its evidence
-- stay as they were reviewed, so a saved conversion snapshot remains true.
create or replace function private.keep_food_conversion_factor()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if (to_jsonb(new) - 'withdrawn_at' - 'updated_at' - 'updated_by')
     is distinct from (to_jsonb(old) - 'withdrawn_at' - 'updated_at' - 'updated_by') then
    raise exception 'revizija faktora se ne menja; dodaje se nova'
      using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

revoke execute on function private.check_food_conversion_factor() from public, anon, authenticated;
revoke execute on function private.keep_food_conversion_factor() from public, anon, authenticated;

create trigger check_food_conversion_factor
  before insert or update on public.food_conversion_factors
  for each row execute function private.check_food_conversion_factor();
create trigger keep_food_conversion_factor
  before update on public.food_conversion_factors
  for each row execute function private.keep_food_conversion_factor();
create trigger touch_updated_at
  before insert or update on public.food_conversion_factors
  for each row execute function private.touch_updated_at('updated_by');

-- RLS: every signed-in user reads shared rows; nobody writes from a client.
alter table public.food_conversion_factors enable row level security;

grant select on public.food_conversion_factors to authenticated;

create policy "food_conversion_factors: shared or members select"
  on public.food_conversion_factors
  for select to authenticated
  using (household_id is null or private.is_member(household_id));
