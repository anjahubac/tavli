import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavli/account/auth_controller.dart';
import 'package:tavli/data/database.dart';
import 'package:tavli/sync/uploader.dart';

import '../helpers/fake_backend.dart';
import '../helpers/fake_photo_store.dart';
import '../helpers/v3_schema.dart';
import '../helpers/v4_schema.dart';

/// v7 tabele potrebne za migracije rejtinga i kataloga.
const _v7RatingTables = [
  'CREATE TABLE accounts (user_id TEXT PRIMARY KEY, email TEXT NOT NULL, display_name TEXT, '
      'household_id TEXT NOT NULL, household_name TEXT NOT NULL, role TEXT NOT NULL, '
      'initial_download_done INTEGER NOT NULL DEFAULT 0, last_pull_at INTEGER, created_at INTEGER NOT NULL)',
  'CREATE TABLE ratings (id TEXT PRIMARY KEY, user_id TEXT, '
      'recipe_id TEXT NOT NULL, stars INTEGER NOT NULL, cooked_at INTEGER '
      'NOT NULL, comment TEXT, is_comfort_food INTEGER NOT NULL DEFAULT 0)',
  'CREATE TABLE sync_outbox (seq INTEGER PRIMARY KEY AUTOINCREMENT, '
      'account_id TEXT NOT NULL, entity TEXT NOT NULL, record_id TEXT NOT NULL, '
      "op TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'pending', "
      'attempts INTEGER NOT NULL DEFAULT 0, next_attempt_at INTEGER, '
      'last_error TEXT, created_at INTEGER NOT NULL)',
];

void main() {
  for (final from in [7, 8, 9]) {
    test('v$from upgrade creates allergen and favorite tables and preserves '
        'the personal outbox', () async {
      final db = AppDatabase(
        NativeDatabase.memory(
          setup: (raw) {
            raw.execute(
              'CREATE TABLE user_profiles (id TEXT PRIMARY KEY, profile_json TEXT NOT NULL)',
            );
            raw.execute("INSERT INTO user_profiles VALUES ('member', '{}')");
            _v7RatingTables.forEach(raw.execute);
            raw.execute(
              'INSERT INTO ratings (id, user_id, recipe_id, stars, cooked_at) '
              "VALUES ('rating', 'member', 'recipe', 4, 1)",
            );
            if (from >= 8) {
              raw.execute(
                'CREATE UNIQUE INDEX ratings_user_recipe_unique ON ratings (user_id, recipe_id)',
              );
              raw.execute(
                'CREATE TABLE rating_summaries (household_id TEXT NOT NULL, '
                'recipe_id TEXT NOT NULL, average_stars REAL NOT NULL, '
                'rating_count INTEGER NOT NULL, PRIMARY KEY (household_id, recipe_id))',
              );
            }
            if (from == 9) {
              raw.execute(
                'ALTER TABLE accounts ADD COLUMN catalog_status TEXT',
              );
            }
            raw.execute(
              "INSERT INTO sync_outbox VALUES (1, 'member', 'taste_profile', 'member', 'upsert', 'pending', 0, NULL, NULL, 1)",
            );
            // v8 is recipe ratings, v9 the food catalog: no member planning tables.
            raw.execute('PRAGMA user_version = $from');
          },
        ),
      );
      addTearDown(db.close);
      expect(await db.select(db.userFavorites).get(), isEmpty);
      expect((await db.select(db.ratings).getSingle()).stars, 4);
      expect(await db.select(db.ratingSummaries).get(), isEmpty);
      expect(await db.select(db.userAllergenSelections).get(), isEmpty);
      expect((await db.select(db.userProfiles).getSingle()).id, 'member');
      expect(
        (await db.select(db.syncOutbox).getSingle()).entity,
        'taste_profile',
      );
    });
  }

  for (final columnExists in [false, true]) {
    test('v11 upgrade marks existing accounts as past the household step '
        '(column already present: $columnExists)', () async {
      final db = AppDatabase(
        NativeDatabase.memory(
          setup: (raw) {
            raw.execute(_v7RatingTables.first);
            raw.execute('ALTER TABLE accounts ADD COLUMN catalog_status TEXT');
            if (columnExists) {
              // Repeated step after user_version was reset.
              raw.execute(
                'ALTER TABLE accounts ADD COLUMN household_ready INTEGER '
                'NOT NULL DEFAULT 1',
              );
            }
            raw.execute(
              'INSERT INTO accounts (user_id, email, household_id, '
              "household_name, role, created_at) VALUES ('u', 'a@b.rs', "
              "'h', 'Kuća', 'owner', 1)",
            );
            raw.execute('PRAGMA user_version = 11');
          },
        ),
      );
      addTearDown(db.close);
      final row = await db.select(db.accounts).getSingle();
      expect(row.householdReady, isTrue);
      expect(row.householdName, 'Kuća');
    });
  }

  test(
    'v12 to v13 preserves catalog foods and adds nutrition columns',
    () async {
      final db = AppDatabase(
        NativeDatabase.memory(
          setup: (raw) {
            raw.execute('''
            CREATE TABLE foods (
              id TEXT PRIMARY KEY NOT NULL, household_id TEXT,
              slug TEXT NOT NULL, name TEXT NOT NULL, category TEXT NOT NULL,
              base_unit TEXT NOT NULL, source TEXT, reviewed_at INTEGER,
              withdrawn_at INTEGER, created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
            raw.execute('''
            INSERT INTO foods
              (id, slug, name, category, base_unit, created_at, updated_at)
            VALUES ('food', 'krompir', 'Krompir', 'ostalo', 'gram', 1, 1)
          ''');
            raw.execute('PRAGMA user_version = 12');
          },
        ),
      );
      addTearDown(db.close);

      final original = await db.select(db.foods).getSingle();
      expect(original.id, 'food');
      expect(original.name, 'Krompir');
      expect(original.kcalPer100g, isNull);
      expect(original.nutritionSourceRef, isNull);
      await db
          .update(db.foods)
          .write(
            const FoodsCompanion(
              kcalPer100g: Value(77),
              nutritionSourceRef: Value('FDC 170026'),
            ),
          );
      final updated = await db.select(db.foods).getSingle();
      expect(updated.kcalPer100g, 77);
      expect(updated.nutritionSourceRef, 'FDC 170026');
    },
  );

  test('v13 to v14 keeps foods unknown and adds allergen columns', () async {
    final db = AppDatabase(
      NativeDatabase.memory(
        setup: (raw) {
          raw.execute('''
            CREATE TABLE foods (
              id TEXT PRIMARY KEY NOT NULL, household_id TEXT,
              slug TEXT NOT NULL, name TEXT NOT NULL, category TEXT NOT NULL,
              base_unit TEXT NOT NULL, source TEXT, reviewed_at INTEGER,
              withdrawn_at INTEGER, created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
          raw.execute('''
            INSERT INTO foods
              (id, slug, name, category, base_unit, created_at, updated_at)
            VALUES ('food', 'mleko', 'Mleko', 'mlečno', 'milliliter', 1, 1)
          ''');
          raw.execute('PRAGMA user_version = 13');
        },
      ),
    );
    addTearDown(db.close);

    final original = await db.select(db.foods).getSingle();
    expect(original.name, 'Mleko');
    expect(original.allergenCodes, isNull);
    await db
        .update(db.foods)
        .write(const FoodsCompanion(allergenCodes: Value('milk')));
    expect((await db.select(db.foods).getSingle()).allergenCodes, 'milk');
  });

  test('v14 to v16 adds the factor cache and recipe source note; '
      'a repeated upgrade does not fail', () async {
    final directory = await Directory.systemTemp.createTemp('tavli-v16-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/cache.sqlite');
    final first = AppDatabase(NativeDatabase(file));
    await first.customStatement(
      'INSERT INTO recipes (id, title, servings, source, ingredients_json, '
      "steps_json, created_at, updated_at) VALUES ('r1', 'Pasulj', 4, "
      "'manual', '[]', '[]', 1, 2)",
    );
    await first.customStatement('DROP TABLE food_conversion_factors');
    await first.customStatement('ALTER TABLE recipes DROP COLUMN source_note');
    await first.customStatement('PRAGMA user_version = 14');
    await first.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    final row = (await upgraded.select(upgraded.recipes).get()).single;
    expect(row.title, 'Pasulj');
    expect(row.sourceNote, isNull);
    expect(await upgraded.select(upgraded.foodFactorCache).get(), isEmpty);
    await upgraded.customStatement('PRAGMA user_version = 14');
    await upgraded.close();

    final again = AppDatabase(NativeDatabase(file));
    addTearDown(again.close);
    expect((await again.select(again.recipes).get()).single.title, 'Pasulj');
  });

  test(
    'v15 to v16 adds the source note without touching conversion data',
    () async {
      final directory = await Directory.systemTemp.createTemp('tavli-v15-');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/cache.sqlite');
      final first = AppDatabase(NativeDatabase(file));
      await first.customStatement(
        'INSERT INTO recipes (id, title, servings, source, ingredients_json, '
        "steps_json, created_at, updated_at) VALUES ('r1', 'Pasulj', 4, "
        "'manual', '[]', '[]', 1, 2)",
      );
      final timestamp = DateTime.utc(2026, 12, 10);
      await first
          .into(first.foodFactorCache)
          .insert(
            FoodFactorCacheCompanion.insert(
              id: 'f1',
              foodId: 'food',
              kind: 'piece_weight_g',
              value: 50,
              source: 'test',
              sourceRef: 'fixture',
              revision: 1,
              reviewedAt: timestamp,
              createdAt: timestamp,
              updatedAt: timestamp,
            ),
          );
      await first.customStatement(
        'ALTER TABLE recipes DROP COLUMN source_note',
      );
      await first.customStatement('PRAGMA user_version = 15');
      await first.close();

      final db = AppDatabase(NativeDatabase(file));
      addTearDown(db.close);
      await db
          .update(db.recipes)
          .write(const RecipesCompanion(sourceNote: Value('Kuvar, str. 12')));
      final recipe = await db.select(db.recipes).getSingle();
      expect((recipe.title, recipe.sourceNote), ('Pasulj', 'Kuvar, str. 12'));
      expect((await db.select(db.foodFactorCache).getSingle()).value, 50);
    },
  );

  test('v14 to v16 keeps foods and creates an empty factor cache', () async {
    final db = AppDatabase(
      NativeDatabase.memory(
        setup: (raw) {
          raw.execute('''
            CREATE TABLE foods (
              id TEXT PRIMARY KEY NOT NULL, household_id TEXT,
              slug TEXT NOT NULL, name TEXT NOT NULL, category TEXT NOT NULL,
              base_unit TEXT NOT NULL, source TEXT, reviewed_at INTEGER,
              withdrawn_at INTEGER, created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
          raw.execute('''
            INSERT INTO foods
              (id, slug, name, category, base_unit, created_at, updated_at)
            VALUES ('food', 'jaje', 'Jaje', 'jaja', 'piece', 1, 1)
          ''');
          raw.execute('PRAGMA user_version = 14');
        },
      ),
    );
    addTearDown(db.close);

    expect((await db.select(db.foods).getSingle()).name, 'Jaje');
    expect(await db.select(db.foodFactorCache).get(), isEmpty);
    await db
        .into(db.foodFactorCache)
        .insert(
          FoodFactorCacheCompanion.insert(
            id: 'f1',
            foodId: 'food',
            kind: 'piece_weight_g',
            value: 50,
            source: 'USDA FoodData Central',
            sourceRef: 'FDC 171287',
            revision: 1,
            reviewedAt: DateTime.utc(2026, 12, 10),
            createdAt: DateTime.utc(2026, 12, 10),
            updatedAt: DateTime.utc(2026, 12, 10),
          ),
        );
    expect((await db.select(db.foodFactorCache).getSingle()).value, 50);
  });

  test(
    'v16 to v17 adds the food link and keeps existing items unlinked',
    () async {
      final db = AppDatabase(
        NativeDatabase.memory(
          setup: (raw) {
            raw.execute(
              'CREATE TABLE shopping_items (id TEXT PRIMARY KEY NOT NULL, '
              'list_id TEXT NOT NULL, name TEXT NOT NULL, quantity REAL, '
              'unit TEXT, category TEXT NOT NULL, '
              'is_bought INTEGER NOT NULL DEFAULT 0, '
              'is_manual INTEGER NOT NULL DEFAULT 0, '
              "from_recipe_ids_json TEXT NOT NULL DEFAULT '[]', "
              'household_id TEXT, purchase_provenance_json TEXT, '
              'approximate INTEGER NOT NULL DEFAULT 0)',
            );
            raw.execute(
              'INSERT INTO shopping_items (id, list_id, name, category) '
              "VALUES ('i1', 'l1', 'pavlaka', 'ostalo')",
            );
            raw.execute('PRAGMA user_version = 16');
          },
        ),
      );
      addTearDown(db.close);

      final item = await db.select(db.shoppingItems).getSingle();
      expect(item.name, 'pavlaka');
      expect(item.foodId, isNull);
      await db
          .update(db.shoppingItems)
          .write(const ShoppingItemsCompanion(foodId: Value('food-1')));
      expect((await db.select(db.shoppingItems).getSingle()).foodId, 'food-1');
    },
  );

  test('v7 to v9 keeps the latest rating and creates both caches', () async {
    final db = AppDatabase(
      NativeDatabase.memory(
        setup: (raw) {
          _v7RatingTables.forEach(raw.execute);
          raw.execute(
            'INSERT INTO ratings (id, user_id, recipe_id, stars, cooked_at) '
            "VALUES ('old', 'u', 'r', 1, 1), ('new', 'u', 'r', 4, 2)",
          );
          raw.execute('PRAGMA user_version = 7');
        },
      ),
    );
    addTearDown(db.close);
    expect((await db.select(db.ratings).get()).single.id, 'new');
    expect(await db.select(db.ratingSummaries).get(), isEmpty);
    expect(await db.select(db.foods).get(), isEmpty);
    expect(await db.select(db.foodAliases).get(), isEmpty);
  });

  group('v7 to v9 keeps pending rating edits', () {
    late FakeBackend backend;
    late AccountScope scope;

    setUp(() async {
      backend = FakeBackend();
      final s = await backend.auth.verifyCode('ana@mail.com', FakeServer.code);
      scope = AccountScope(
        userId: s.userId,
        householdId: backend.server.households[s.userId]!,
      );
    });

    // Dva rejtinga istog recepta (old je ranije kuvan) i upserti u outboxu
    // po redu upisa.
    AppDatabase v7({required List<String> queued}) => AppDatabase(
      NativeDatabase.memory(
        setup: (raw) {
          _v7RatingTables.forEach(raw.execute);
          raw.execute(
            'INSERT INTO ratings (id, user_id, recipe_id, stars, cooked_at, '
            "comment) VALUES ('old', ?, 'r', 5, 1, 'edited'), "
            "('new', ?, 'r', 2, 2, 'kept')",
            [scope.userId, scope.userId],
          );
          for (final id in queued) {
            raw.execute(
              'INSERT INTO sync_outbox (account_id, entity, record_id, op, '
              "created_at) VALUES (?, 'rating', ?, 'upsert', 1)",
              [scope.userId, id],
            );
          }
          raw.execute('PRAGMA user_version = 7');
        },
      ),
    );

    Uploader uploader(AppDatabase db) => Uploader(
      db: db,
      remote: backend.sync,
      photos: backend.photos,
      photoStore: FakePhotoStore(),
      scope: scope,
      refreshSession: () async => true,
    );

    test(
      'an edit of the removed rating moves to the survivor and uploads',
      () async {
        final db = v7(queued: ['old']);
        addTearDown(db.close);

        final rating = (await db.select(db.ratings).get()).single;
        expect(rating.id, 'new');
        expect(rating.stars, 5);
        expect(rating.comment, 'edited');
        expect(rating.cookedAt, DateTime.fromMillisecondsSinceEpoch(2000));
        final queue = await db.select(db.syncOutbox).get();
        expect(queue.map((e) => e.recordId), ['new']);

        final result = await uploader(db).run();

        expect(result.sent, 1);
        expect(await db.select(db.syncOutbox).get(), isEmpty);
        final sent = backend.server.rows('ratings').single;
        expect(sent['id'], 'new');
        expect(sent['stars'], 5);
        expect(sent['comment'], 'edited');
      },
    );

    test('the newest edit wins and the queue keeps one upsert', () async {
      final db = v7(queued: ['old', 'new']);
      addTearDown(db.close);

      final rating = (await db.select(db.ratings).get()).single;
      expect(rating.stars, 2);
      expect(rating.comment, 'kept');
      final queue = await db.select(db.syncOutbox).get();
      expect(queue.map((e) => e.recordId), ['new']);

      await uploader(db).run();

      final sent = backend.server.rows('ratings').single;
      expect(sent['id'], 'new');
      expect(sent['stars'], 2);
    });
  });

  test('postojeća v4 struktura označena kao v3 čuva id-jeve i outbox pri otvaranju', () async {
    final directory = await Directory.systemTemp.createTemp(
      'tavli-migration-test-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/cache.sqlite');
    final before = AppDatabase(NativeDatabase(file));
    await before.customStatement(
      "INSERT INTO recipes (id, title, servings, source, ingredients_json, steps_json, created_at, updated_at, household_id) VALUES ('recipe-kept', 'Test recept', 2, 'manual', '[]', '[]', 1, 2, 'home-kept')",
    );
    await before.customStatement(
      "INSERT INTO recipe_versions (id, recipe_id, recipe_json, created_at, household_id) VALUES ('version-kept', 'recipe-kept', '{}', 1, 'home-kept')",
    );
    await before.customStatement(
      "INSERT INTO shopping_lists (id, name, created_at, household_id) VALUES ('list-kept', 'Test lista', 1, 'home-kept')",
    );
    await before.customStatement(
      "INSERT INTO shopping_items (id, list_id, name, category, household_id) VALUES ('item-kept', 'list-kept', 'Test sastojak', 'ostalo', 'home-kept')",
    );
    await before.customStatement(
      "INSERT INTO user_profiles (id, profile_json) VALUES ('user-kept', '{}')",
    );
    await before.customStatement(
      "INSERT INTO sync_outbox (account_id, entity, record_id, op, created_at) VALUES ('user-kept', 'recipe_version', 'version-kept', 'upsert', 1), ('user-kept', 'shopping_item', 'item-kept', 'upsert', 1)",
    );
    await before.customStatement(
      "INSERT INTO app_settings (key, value) VALUES ('theme', 'borovnica')",
    );
    await before.customStatement('PRAGMA user_version = 3');
    await before.close();

    final after = AppDatabase(NativeDatabase(file));
    addTearDown(after.close);
    expect(
      (await after.select(after.appSettings).get()).single.value,
      'borovnica',
    );
    expect(
      (await after.select(after.recipeVersions).get()).single.id,
      'version-kept',
    );
    expect(
      (await after.select(after.shoppingItems).get()).single.id,
      'item-kept',
    );
    expect(
      (await after.select(after.userProfiles).get()).single.id,
      'user-kept',
    );
    expect(
      (await after.select(after.recipes).get()).single.householdId,
      'home-kept',
    );
    expect(
      (await after.select(after.syncOutbox).get()).map((row) => row.recordId),
      ['version-kept', 'item-kept'],
    );
    expect(
      (await after.customSelect('PRAGMA user_version').getSingle()).read<int>(
        'user_version',
      ),
      after.schemaVersion,
    );
  });

  test('migracija 2 → 3 dodaje vrstu izmene i model, a čuva verzije', () async {
    final executor = NativeDatabase.memory(
      setup: (raw) {
        raw.execute(
          'CREATE TABLE recipe_versions (id INTEGER PRIMARY KEY, '
          'recipe_id TEXT NOT NULL, recipe_json TEXT NOT NULL, '
          'instruction TEXT, created_at INTEGER NOT NULL)',
        );
        raw.execute(
          'INSERT INTO recipe_versions (recipe_id, recipe_json, instruction, '
          "created_at) VALUES ('r1', '{}', 'bez luka', 0)",
        );
        raw.execute('PRAGMA user_version = 2');
      },
    );
    final db = AppDatabase(executor);
    addTearDown(db.close);

    final rows = await db.select(db.recipeVersions).get();
    expect(rows.single.instruction, 'bez luka');
    expect(rows.single.changeKind, 'ai');
    expect(rows.single.changedBy, isNull);
  });

  test('migracija 3 → 4 čuva sve redove, daje tekstualne id-jeve i nove tabele', () async {
    final executor = NativeDatabase.memory(
      setup: (raw) {
        for (final s in v3Schema) {
          raw.execute(s);
        }
        raw.execute(
          "INSERT INTO recipes VALUES ('r1', 'Sarma', 4, 60, 'manual', '[]', "
          "'[]', 'recipe_photos/a.jpg', NULL, 1, 2)",
        );
        raw.execute(
          "INSERT INTO recipes VALUES ('r2', 'Pasulj', 2, NULL, 'ai', '[]', "
          "'[]', NULL, 'Gemini', 1, 2)",
        );
        for (var i = 0; i < 3; i++) {
          raw.execute(
            'INSERT INTO recipe_versions (recipe_id, recipe_json, change_kind, '
            "created_at) VALUES ('r1', '{}', 'ai', $i)",
          );
        }
        raw.execute(
          'INSERT INTO recipe_versions (recipe_id, recipe_json, change_kind, '
          "created_at) VALUES ('r2', '{}', 'manual', 9)",
        );
        raw.execute(
          "INSERT INTO pantry_items (name, category, added_at) VALUES ('so', 'ostalo', 1)",
        );
        raw.execute(
          "INSERT INTO shopping_lists VALUES ('l1', 'Lista', 'p1', 1, 1)",
        );
        raw.execute(
          'INSERT INTO shopping_items (list_id, name, category) '
          "VALUES ('l1', 'mleko', 'ostalo'), ('l1', 'hleb', 'pekara')",
        );
        raw.execute(
          "INSERT INTO meal_plans VALUES ('p1', 1, 2, '[\"lunch\"]', 1, 1)",
        );
        raw.execute(
          'INSERT INTO meal_plan_entries (plan_id, date, meal_type, recipe_id) '
          "VALUES ('p1', 1, 'lunch', 'r1'), ('p1', 2, 'dinner', NULL)",
        );
        raw.execute(
          'INSERT INTO ratings (recipe_id, stars, cooked_at) '
          "VALUES ('r1', 5, 1)",
        );
        raw.execute("INSERT INTO user_profiles VALUES (1, '{\"ljuto\":true}')");
        raw.execute("INSERT INTO app_settings VALUES ('theme', 'dark')");
        raw.execute(
          "INSERT INTO model_statuses (provider, model) VALUES ('gemini', 'm')",
        );
        raw.execute('PRAGMA user_version = 3');
      },
    );
    final db = AppDatabase(executor);
    addTearDown(db.close);

    expect(db.schemaVersion, 17);

    final recipes = await db.select(db.recipes).get();
    expect(recipes.map((r) => r.id), unorderedEquals(['r1', 'r2']));
    expect(recipes.every((r) => r.householdId == null), isTrue);
    expect(
      recipes.firstWhere((r) => r.id == 'r1').imagePath,
      'recipe_photos/a.jpg',
    );

    final versions = await db.select(db.recipeVersions).get();
    expect(versions, hasLength(4));
    expect(versions.map((v) => v.id).toSet(), hasLength(4));
    expect(versions.where((v) => v.recipeId == 'r1'), hasLength(3));
    expect(
      versions.every((v) => RegExp(r'^[0-9a-f]{32}$').hasMatch(v.id)),
      isTrue,
    );
    expect(versions.every((v) => v.householdId == null), isTrue);

    final items = await db.select(db.shoppingItems).get();
    expect(items.map((i) => i.name), unorderedEquals(['mleko', 'hleb']));
    expect(
      items.every((i) => i.listId == 'l1' && i.householdId == null),
      isTrue,
    );
    expect(items.map((i) => i.id).toSet(), hasLength(2));

    final lists = await db.select(db.shoppingLists).get();
    expect(lists.single.householdId, isNull);
    expect(lists.single.mealPlanId, 'p1');

    final entries = await db.select(db.mealPlanEntries).get();
    expect(entries, hasLength(2));
    expect(entries.where((e) => e.recipeId == 'r1'), hasLength(1));
    expect(entries.every((e) => e.planId == 'p1'), isTrue);

    expect((await db.select(db.mealPlans).get()).single.householdId, isNull);
    final pantry = (await db.select(db.pantryItems).get()).single;
    expect(pantry.name, 'so');
    expect(pantry.householdId, isNull);

    final rating = (await db.select(db.ratings).get()).single;
    expect(rating.recipeId, 'r1');
    expect(rating.userId, isNull);

    final profile = (await db.select(db.userProfiles).get()).single;
    expect(profile.id, 'legacy');
    expect(profile.profileJson, '{"ljuto":true}');

    expect((await db.select(db.appSettings).get()).single.value, 'dark');
    expect(await db.select(db.modelStatuses).get(), hasLength(1));
    expect(await db.select(db.accounts).get(), isEmpty);
    expect(await db.select(db.syncOutbox).get(), isEmpty);
    expect(await db.select(db.syncCursors).get(), isEmpty);
  });

  test('migracija 4 → 5 čuva redove i id-jeve, dodaje porcije, nedelje i '
      'tabele nabavke', () async {
    final executor = NativeDatabase.memory(
      setup: (raw) {
        for (final s in v4Schema) {
          raw.execute(s);
        }
        raw.execute(
          "INSERT INTO recipes VALUES ('r1', 'Sarma', 4, 60, 'manual', "
          '\'[{"name":"kupus","quantity":1,"unit":"kom"}]\', \'["Kuvati."]\', '
          "NULL, NULL, 1, 2, 'h1')",
        );
        raw.execute(
          "INSERT INTO meal_plans VALUES ('p1', 1, 2, '[\"lunch\"]', 1, 1, 'h1')",
        );
        raw.execute(
          'INSERT INTO meal_plan_entries (id, plan_id, date, meal_type, '
          "recipe_id, household_id) VALUES ('e1', 'p1', 1, 'lunch', 'r1', 'h1'), "
          "('e2', 'p1', 2, 'dinner', NULL, 'h1')",
        );
        raw.execute(
          "INSERT INTO shopping_lists VALUES ('l1', 'Lista', 'p1', 5, 1, 'h1')",
        );
        raw.execute(
          'INSERT INTO shopping_items (id, list_id, name, category, is_bought, '
          "is_manual, household_id) VALUES ('i1', 'l1', 'mleko', 'ostalo', 1, 0, "
          "'h1'), ('i2', 'l1', 'hleb', 'pekara', 0, 1, 'h1')",
        );
        raw.execute(
          'INSERT INTO pantry_items (id, name, category, added_at, household_id) '
          "VALUES ('o1', 'so', 'ostalo', 1, 'h1')",
        );
        raw.execute(
          'INSERT INTO sync_outbox (account_id, entity, record_id, op, '
          "created_at) VALUES ('u1', 'shopping_item', 'i2', 'upsert', 1)",
        );
        raw.execute('PRAGMA user_version = 4');
      },
    );
    final db = AppDatabase(executor);
    addTearDown(db.close);

    final entries = {
      for (final e in await db.select(db.mealPlanEntries).get()) e.id: e,
    };
    expect(entries.keys, unorderedEquals(['e1', 'e2']));
    expect(entries['e1']!.servings, isNull);
    final snapshot =
        jsonDecode(entries['e1']!.recipeSnapshotJson!) as Map<String, Object?>;
    expect(snapshot['title'], 'Sarma');
    expect(snapshot['servings'], 4);
    expect(snapshot['steps'], ['Kuvati.']);
    expect(
      (snapshot['ingredients']! as List).single,
      containsPair('name', 'kupus'),
    );
    expect(entries['e2']!.recipeSnapshotJson, isNull);

    expect((await db.select(db.mealPlans).get()).single.defaultServings, 2);

    // Stara lista se ne deli na nedelje.
    final list = (await db.select(db.shoppingLists).get()).single;
    expect(list.week, 5);
    expect(list.periodStart, isNull);
    expect(list.periodEnd, isNull);

    final items = {
      for (final i in await db.select(db.shoppingItems).get()) i.id: i,
    };
    expect(items['i1']!.isBought, isTrue);
    expect(items['i2']!.isManual, isTrue);
    expect(items.values.every((i) => i.purchaseProvenanceJson == null), isTrue);

    final pantry = (await db.select(db.pantryItems).get()).single;
    expect(pantry.id, 'o1');
    expect(pantry.confirmedAt, isNull);
    expect(pantry.sourceShoppingItemId, isNull);

    expect(await db.select(db.shoppingSources).get(), isEmpty);
    expect(await db.select(db.shoppingContributions).get(), isEmpty);
    expect(await db.select(db.supplyAllocations).get(), isEmpty);
    expect((await db.select(db.syncOutbox).get()).single.recordId, 'i2');

    // Prijem jedne kupovine je jedinstven; nova tabela prima redove.
    await db.customStatement(
      "UPDATE pantry_items SET source_shopping_item_id = 'i1'",
    );
    await expectLater(
      db.customStatement(
        'INSERT INTO pantry_items (id, name, category, added_at, '
        "source_shopping_item_id) VALUES ('o2', 'mleko', 'ostalo', 1, 'i1')",
      ),
      throwsA(isA<SqliteException>()),
    );
  });

  test('ponovljena v5 migracija (user_version vraćen na 4) ne pada', () async {
    final directory = await Directory.systemTemp.createTemp('tavli-v5-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/cache.sqlite');
    final first = AppDatabase(NativeDatabase(file));
    await first.customStatement(
      'INSERT INTO shopping_lists (id, name, created_at, period_start) '
      "VALUES ('l1', 'Nedelja 1', 1, 1)",
    );
    await first.customStatement('PRAGMA user_version = 4');
    await first.close();

    final again = AppDatabase(NativeDatabase(file));
    addTearDown(again.close);
    expect((await again.select(again.shoppingLists).get()).single.id, 'l1');
    expect(await again.select(again.shoppingSources).get(), isEmpty);
  });

  test('migracija 5 → 6 dodaje oznake recepta, a postojeći recepti ostaju '
      'neoznačeni; ponovljena migracija ne pada', () async {
    final directory = await Directory.systemTemp.createTemp('tavli-v6-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/cache.sqlite');
    final first = AppDatabase(NativeDatabase(file));
    await first.customStatement(
      'INSERT INTO recipes (id, title, servings, source, ingredients_json, '
      "steps_json, created_at, updated_at) VALUES ('r1', 'Sarma', 4, "
      "'manual', '[]', '[]', 1, 2)",
    );
    // Vraćamo bazu na v5 bez kolona oznaka.
    for (final c in [
      'meal_types_json',
      'weight',
      'dish_kind',
      'labels_source',
    ]) {
      await first.customStatement('ALTER TABLE recipes DROP COLUMN $c');
    }
    await first.customStatement('PRAGMA user_version = 5');
    await first.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    final row = (await upgraded.select(upgraded.recipes).get()).single;
    expect(row.id, 'r1');
    expect(row.mealTypesJson, isNull);
    expect(row.labelsSource, isNull);
    await upgraded.customStatement('PRAGMA user_version = 5');
    await upgraded.close();

    final again = AppDatabase(NativeDatabase(file));
    addTearDown(again.close);
    expect((await again.select(again.recipes).get()).single.title, 'Sarma');
  });

  test('migracija 6 → 7 čuva ostavu i dodaje kuvanje, potrošnju i '
      'vreme brojanja; ponovljen korak ne pada', () async {
    final directory = await Directory.systemTemp.createTemp('tavli-v7-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/cache.sqlite');
    final first = AppDatabase(NativeDatabase(file));
    // v6 struktura: bez novih tabela i kolone.
    await first.customStatement('DROP TABLE pantry_consumptions');
    await first.customStatement('DROP TABLE cooked_events');
    await first.customStatement(
      'ALTER TABLE pantry_items DROP COLUMN quantity_set_at',
    );
    await first.customStatement(
      'INSERT INTO pantry_items (id, name, quantity, unit, category, added_at) '
      "VALUES ('o1', 'brašno', 1000, 'g', 'ostalo', 1)",
    );
    await first.customStatement('PRAGMA user_version = 6');
    await first.close();

    final db = AppDatabase(NativeDatabase(file));
    final pantry = (await db.select(db.pantryItems).get()).single;
    expect(pantry.id, 'o1');
    expect(pantry.quantity, 1000);
    expect(pantry.quantitySetAt, isNull);
    expect(await db.select(db.cookedEvents).get(), isEmpty);
    await db.customStatement(
      'INSERT INTO cooked_events (id, plan_entry_id, meal_date, meal_type, '
      'actor_user_id, servings, cooked_at) '
      "VALUES ('k1', 'e1', 1, 'lunch', 'u1', 2, 1)",
    );
    await db.customStatement(
      'INSERT INTO pantry_consumptions (id, event_id, pantry_item_id, '
      "base_unit, micros, created_at) VALUES ('c1', 'k1', 'o1', 'g', 1, 1)",
    );
    await expectLater(
      db.customStatement(
        'INSERT INTO pantry_consumptions (id, event_id, pantry_item_id, '
        "base_unit, micros, created_at) VALUES ('c2', 'k1', 'o1', 'g', 1, 1)",
      ),
      throwsA(isA<SqliteException>()),
    );
    await db.customStatement('PRAGMA user_version = 6');
    await db.close();

    final again = AppDatabase(NativeDatabase(file));
    addTearDown(again.close);
    expect((await again.select(again.cookedEvents).get()).single.id, 'k1');
    expect(await again.select(again.pantryConsumptions).get(), hasLength(1));
  });
  test('migracija 8 → 9 dodaje katalog i čuva ocene; ponovljen korak ne pada', () async {
    final directory = await Directory.systemTemp.createTemp('tavli-v9-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/cache.sqlite');
    final first = AppDatabase(NativeDatabase(file));
    // v8 sadrži ocene i sažetke, bez tabela kataloga.
    await first.customStatement('DROP TABLE food_aliases');
    await first.customStatement('DROP TABLE foods');
    await first.customStatement(
      'ALTER TABLE accounts DROP COLUMN catalog_status',
    );
    await first.customStatement(
      'INSERT INTO pantry_items (id, name, quantity, unit, category, added_at) '
      "VALUES ('o1', 'brašno', 1000, 'g', 'ostalo', 1)",
    );
    await first.customStatement(
      'INSERT INTO accounts (user_id, email, household_id, household_name, role, created_at) '
      "VALUES ('u1', 'u@example.test', 'h1', 'Moje domaćinstvo', 'owner', 1)",
    );
    await first.customStatement(
      'INSERT INTO ratings (id, user_id, recipe_id, stars, cooked_at) '
      "VALUES ('rating-kept', 'u1', 'r1', 4, 1)",
    );
    await first.customStatement('PRAGMA user_version = 8');
    await first.close();

    final db = AppDatabase(NativeDatabase(file));
    expect((await db.select(db.pantryItems).get()).single.id, 'o1');
    expect(await db.select(db.foods).get(), isEmpty);
    expect(await db.select(db.foodAliases).get(), isEmpty);
    final account = await db.select(db.accounts).getSingle();
    expect(account.userId, 'u1');
    expect(account.catalogStatus, isNull);
    expect((await db.select(db.ratings).get()).single.id, 'rating-kept');
    expect(await db.select(db.ratingSummaries).get(), isEmpty);
    await expectLater(
      db.customStatement(
        'INSERT INTO ratings (id, user_id, recipe_id, stars, cooked_at) '
        "VALUES ('duplicate', 'u1', 'r1', 3, 2)",
      ),
      throwsA(isA<SqliteException>()),
    );
    expect(
      await db
          .customSelect(
            "SELECT name FROM sqlite_master WHERE type = 'index' "
            "AND name = 'food_aliases_shared_active'",
          )
          .get(),
      hasLength(1),
    );
    await db.customStatement(
      'INSERT INTO foods (id, slug, name, category, base_unit, created_at, '
      "updated_at) VALUES ('f1', 'jaje', 'jaje', 'ostalo', 'piece', 1, 1)",
    );
    await db.customStatement(
      'INSERT INTO food_aliases (id, food_id, alias, alias_normalized, '
      "created_at, updated_at) VALUES ('a1', 'f1', 'jaja', 'jaja', 1, 1)",
    );
    await db.customStatement('PRAGMA user_version = 8');
    await db.close();

    final again = AppDatabase(NativeDatabase(file));
    addTearDown(again.close);
    expect((await again.select(again.foods).get()).single.id, 'f1');
    expect((await again.select(again.foodAliases).get()).single.id, 'a1');
  });

  test('migracija 8 → 9 obnavlja food_aliases sa starom šemom bez alias_normalized', () async {
    final directory = await Directory.systemTemp.createTemp('tavli-v9-stale-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/cache.sqlite');
    final first = AppDatabase(NativeDatabase(file));
    // Baza iz drugog worktree-a: tabela postoji, ali sa starom šemom.
    await first.customStatement('DROP TABLE food_aliases');
    await first.customStatement(
      'CREATE TABLE food_aliases (id TEXT NOT NULL PRIMARY KEY, '
      'food_id TEXT NOT NULL, household_id TEXT, alias TEXT NOT NULL)',
    );
    await first.customStatement(
      'CREATE UNIQUE INDEX food_aliases_shared_active ON food_aliases (alias) '
      'WHERE household_id IS NULL',
    );
    await first
        .into(first.syncCursors)
        .insert(
          SyncCursorsCompanion.insert(
            accountId: 'u1',
            entity: 'food_alias',
            updatedAt: DateTime.utc(2026, 1, 2),
            lastId: 'a1',
          ),
        );
    await first.customStatement('PRAGMA user_version = 8');
    await first.close();

    final db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);
    expect(await db.select(db.foodAliases).get(), isEmpty);
    // Kursor je obrisan, pa sync ponovo preuzima sve aliase.
    expect(await db.select(db.syncCursors).get(), isEmpty);
    expect(
      await db
          .customSelect(
            "SELECT name FROM sqlite_master WHERE type = 'index' "
            "AND name = 'food_aliases_shared_active'",
          )
          .get(),
      hasLength(1),
    );
  });

  test('migration 10 → 11 adds recipe image columns and the local image '
      'queue; a repeated step does not fail', () async {
    final directory = await Directory.systemTemp.createTemp('tavli-v11-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/cache.sqlite');
    final first = AppDatabase(NativeDatabase(file));
    await first.customStatement(
      'INSERT INTO recipes (id, title, servings, source, ingredients_json, '
      "steps_json, image_path, created_at, updated_at) VALUES ('r1', "
      "'Sarma', 4, 'photo', '[]', '[]', 'recipe_photos/a.jpg', 1, 2)",
    );
    for (final c in ['image_description', 'image_source']) {
      await first.customStatement('ALTER TABLE recipes DROP COLUMN $c');
    }
    await first.customStatement('DROP TABLE recipe_image_jobs');
    await first.customStatement('PRAGMA user_version = 10');
    await first.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    final row = (await upgraded.select(upgraded.recipes).get()).single;
    expect(row.imagePath, 'recipe_photos/a.jpg');
    expect(row.imageDescription, isNull);
    expect(row.imageSource, isNull);
    expect(await upgraded.select(upgraded.recipeImageJobs).get(), isEmpty);
    await upgraded.customStatement('PRAGMA user_version = 10');
    await upgraded.close();

    final again = AppDatabase(NativeDatabase(file));
    addTearDown(again.close);
    expect((await again.select(again.recipes).get()).single.title, 'Sarma');
  });
}
