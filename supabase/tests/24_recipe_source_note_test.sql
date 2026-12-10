-- Kuvari: sačuvaj kao recept. Kolona source_note na receptu i njena granica.
begin;
select * from no_plan();

select tests.create_user('note-a@test.local') as ua \gset
select household_id as ha from public.household_members where user_id = :'ua' \gset

select has_column('public', 'recipes', 'source_note', 'recipes.source_note postoji');

select tests.authenticate_as(:'ua');

select lives_ok(
  format($$insert into public.recipes (id, household_id, title, servings, source, ingredients, steps)
    values ('note-1', %L, 'Pasulj', 4, 'ai', '[]', '[]')$$, :'ha'),
  'recept bez napomene se čuva'
);
select is((select source_note from public.recipes where id = 'note-1'), null::text, 'bez napomene je null');

select lives_ok(
  $$update public.recipes set source_note = 'Velika kuvarica, str. 31' where id = 'note-1'$$,
  'član upisuje napomenu o izvoru'
);
select is((select source_note from public.recipes where id = 'note-1'), 'Velika kuvarica, str. 31', 'napomena je sačuvana');

select throws_ok(
  $$update public.recipes set source_note = repeat('a', 301) where id = 'note-1'$$,
  '23514', null, 'napomena duža od 300 znakova se odbija'
);
select throws_ok(
  $$update public.recipes set source_note = '' where id = 'note-1'$$,
  '23514', null, 'prazna napomena se odbija'
);

select * from finish();
rollback;
