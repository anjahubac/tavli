-- Svaka tabela u `public` ima RLS, anon nema nikakva prava, authenticated
-- ima tačno prava iz contracts/server-schema.md. Hvata i buduće tabele.
begin;
select plan(7);

select is(
  array(select c.relname::text from pg_class c
        where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
          and not c.relrowsecurity order by 1),
  array[]::text[],
  'svaka tabela u public ima RLS'
);

select is(
  array(select c.relname::text from pg_class c
        where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm')
          and has_table_privilege('anon', c.oid,
                'select,insert,update,delete,truncate,references,trigger')
        order by 1),
  array[]::text[],
  'anon nema prava ni na jednoj tabeli u public'
);

select is(
  array(select c.relname || ':' || p from pg_class c,
          unnest(array['select', 'insert', 'update', 'delete', 'truncate', 'references', 'trigger']) p
        where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm')
          and has_table_privilege('authenticated', c.oid, p)
        order by 1),
  array[
    'account_sync_signals:select',
    'cookbook_chunks:select', 'cookbooks:delete', 'cookbooks:select',
    'cooked_events:delete', 'cooked_events:insert', 'cooked_events:select', 'cooked_events:update',
    'deletions:select',
    'food_aliases:delete', 'food_aliases:insert', 'food_aliases:select', 'food_aliases:update',
    'food_conversion_factors:select',
    'foods:delete', 'foods:insert', 'foods:select', 'foods:update',
    'household_members:select', 'household_sync_signals:select', 'households:select',
    'meal_plan_entries:delete', 'meal_plan_entries:insert', 'meal_plan_entries:select', 'meal_plan_entries:update',
    'meal_plans:delete', 'meal_plans:insert', 'meal_plans:select', 'meal_plans:update',
    'pantry_consumptions:delete', 'pantry_consumptions:insert', 'pantry_consumptions:select', 'pantry_consumptions:update',
    'pantry_items:delete', 'pantry_items:insert', 'pantry_items:select', 'pantry_items:update',
    'profiles:select',
    'ratings:delete', 'ratings:insert', 'ratings:select', 'ratings:update',
    'recipe_versions:delete', 'recipe_versions:insert', 'recipe_versions:select', 'recipe_versions:update',
    'recipes:delete', 'recipes:insert', 'recipes:select', 'recipes:update',
    'shopping_contributions:delete', 'shopping_contributions:insert', 'shopping_contributions:select', 'shopping_contributions:update',
    'shopping_items:delete', 'shopping_items:insert', 'shopping_items:select', 'shopping_items:update',
    'shopping_lists:delete', 'shopping_lists:insert', 'shopping_lists:select', 'shopping_lists:update',
    'shopping_sources:delete', 'shopping_sources:insert', 'shopping_sources:select', 'shopping_sources:update',
    'store_price_imports:select',
    'store_price_mappings:select',
    'store_price_observations:select',
    'supply_allocations:delete', 'supply_allocations:insert', 'supply_allocations:select', 'supply_allocations:update',
    'taste_profiles:delete', 'taste_profiles:insert', 'taste_profiles:select', 'taste_profiles:update',
    'user_allergen_selections:insert', 'user_allergen_selections:select', 'user_allergen_selections:update',
    'user_favorites:insert', 'user_favorites:select', 'user_favorites:update',
    'user_planning_sharing:select'
  ],
  'authenticated ima tačno dogovorena prava na tabelama'
);

select is(
  array(select a.attname::text from pg_attribute a
        where a.attrelid = 'public.profiles'::regclass and a.attnum > 0 and not a.attisdropped
          and has_column_privilege('authenticated', 'public.profiles'::regclass, a.attname, 'update')
        order by 1),
  array['display_name'],
  'u profiles authenticated menja samo display_name'
);

select is(
  array(select p.proname::text from pg_proc p
        where p.pronamespace = 'public'::regnamespace
          and has_function_privilege('anon', p.oid, 'execute')),
  array[]::text[],
  'anon ne izvršava nijednu funkciju u public'
);

select is(
  array(select n.nspname || '.' || p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
        where n.nspname in ('public', 'private')
          and has_function_privilege('authenticated', p.oid, 'execute')
        order by 1),
  -- CHECK functions and the named RPCs need authenticated execute.
  array[
    'private.is_member', 'private.join_photo_is_published', 'private.recipe_meal_types_valid',
    'private.valid_allergen_selection', 'public.can_search_recipe_vectors', 'public.confirm_household_join',
    'public.enable_recipe_vector_indexing', 'public.get_household_recipe_rating_summaries', 'public.household_invite_token',
    'public.household_members_overview', 'public.household_realtime_eligible',
    'public.prepare_new_household', 'public.preview_household_join',
    'public.rank_recipe_vectors', 'public.regenerate_household_invite', 'public.remove_household_member',
    'public.rename_household',
    'public.saved_recipe_question_candidates', 'public.set_planning_preferences_sharing',
    'public.store_price_offers_for_food_ids', 'public.take_household_removal'
  ],
  'authenticated izvršava samo dozvoljene bezbednosne i validacione funkcije'
);

select is(
  (select public from storage.buckets where id = 'recipe-photos'),
  false,
  'bucket recipe-photos je privatan'
);

select * from finish();
rollback;
