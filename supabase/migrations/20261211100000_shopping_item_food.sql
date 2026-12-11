-- Ručna stavka nabavke izabrana iz kataloga čuva svoju namirnicu. Naziv
-- ostaje izvor prikaza; veza je samo dodatak, pa ukucan tekst i stavke iz
-- recepata ostaju bez nje. Brisanje kućne namirnice ne briše stavku.
alter table public.shopping_items
  add column food_id text references public.foods (id) on delete set null;

-- Veza se prihvata samo ka aktivnoj deljenoj ili sopstvenoj namirnici. Inače
-- se tiho briše (stavka ostaje kao tekst), da poruka iz reda za slanje ne
-- zaglavi sinhronizaciju. Postojeća veza se ne dira: štikliranje stavke čija
-- je namirnica u međuvremenu povučena prolazi, i kroz upsert (INSERT ... ON
-- CONFLICT, gde se okidač za INSERT pokreće pre izmene).
create or replace function private.check_shopping_item_food()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.food_id is null then
    return new;
  end if;
  if tg_op = 'UPDATE' and new.food_id is not distinct from old.food_id then
    return new;
  end if;
  if tg_op = 'INSERT' and exists (
    select 1 from public.shopping_items s
    where s.id = new.id
      and s.household_id = new.household_id
      and s.food_id = new.food_id
  ) then
    return new;
  end if;
  if not exists (
    select 1 from public.foods f
    where f.id = new.food_id
      and f.withdrawn_at is null
      and (f.household_id is null or f.household_id = new.household_id)
  ) then
    new.food_id := null;
  end if;
  return new;
end;
$$;

revoke execute on function private.check_shopping_item_food() from public, anon, authenticated;

create trigger check_shopping_item_food before insert or update on public.shopping_items
  for each row execute function private.check_shopping_item_food();
