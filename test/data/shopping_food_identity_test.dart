import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavli/account/auth_controller.dart';
import 'package:tavli/data/database.dart';
import 'package:tavli/data/shopping_repository.dart';
import 'package:tavli/domain/recipe.dart';
import 'package:tavli/domain/shopping_source.dart';
import 'package:tavli/domain/shopping_sync.dart';
import 'package:tavli/sync/catalog_status.dart';
import 'package:tavli/sync/recipe_link_rollout.dart';
import 'package:tavli/sync/synced_writer.dart';

const _scope = AccountScope(userId: 'user-1', householdId: 'home-1');
final _now = DateTime.utc(2026, 11, 23);

void main() {
  late AppDatabase db;
  late ShoppingRepository repository;

  ShoppingRepository build(RecipeLinkRollout rollout) => ShoppingRepository(
    db,
    scope: _scope,
    writer: SyncedWriter(db, accountId: _scope.userId),
    recipeLinkRollout: rollout,
  );

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repository = build(
      const RecipeLinkRollout(
        allDevicesAtCompatibleBuild: true,
        oldOutboxesDrained: true,
      ),
    );
  });

  tearDown(() => db.close());

  Future<void> catalogStatus(CatalogStatus status) => db
      .into(db.accounts)
      .insert(
        AccountsCompanion.insert(
          userId: _scope.userId,
          email: 'test@example.com',
          householdId: _scope.householdId,
          householdName: 'Test',
          role: 'owner',
          catalogStatus: Value(status.name),
          createdAt: _now,
        ),
      );

  Future<void> food(String id, {String? householdId, DateTime? withdrawnAt}) =>
      db
          .into(db.foods)
          .insert(
            FoodsCompanion.insert(
              id: id,
              householdId: Value(householdId),
              slug: id,
              name: 'Maslac',
              category: 'mlečni proizvodi i jaja',
              baseUnit: 'gram',
              withdrawnAt: Value(withdrawnAt),
              createdAt: _now,
              updatedAt: _now,
            ),
          );

  Ingredient linked(
    String name,
    double quantity,
    String foodId, {
    String? key,
  }) => Ingredient(
    name: name,
    quantity: quantity,
    unit: 'g',
    link: IngredientLink(
      foodId: foodId,
      matchedKey: key ?? ingredientKey(name),
      linkSource: LinkSource.confirmed,
    ),
  );

  test(
    'groups visible active IDs; stale, withdrawn and foreign links fall back',
    () async {
      await catalogStatus(CatalogStatus.available);
      await food('shared');
      await food('foreign', householdId: 'home-2');
      await food('withdrawn', withdrawnAt: _now);

      await repository.addRecipePreparation(
        snapshot: RecipeSnapshot(
          title: 'Test',
          baseServings: 2,
          ingredients: [
            linked('maslac domaći', 100, 'shared'),
            linked('putar', 150, 'shared'),
            linked('strani sastojak', 30, 'foreign'),
            linked('stari naziv', 40, 'shared', key: 'old-name'),
            linked('povučeni sastojak', 50, 'withdrawn'),
          ],
        ),
        servings: 2,
        originKey: 'test-recipe',
      );

      final items = await db.select(db.shoppingItems).get();
      expect(items, hasLength(4));
      final canonical = items.singleWhere((item) => item.name == 'Maslac');
      expect(canonical.quantity, 250);
      expect(canonical.unit, 'g');
      expect(
        items.map((item) => item.name),
        containsAll(['strani sastojak', 'stari naziv', 'povučeni sastojak']),
      );
      final contributions = await db.select(db.shoppingContributions).get();
      expect(
        contributions.where((c) => c.ingredientKey == ingredientKey('Maslac')),
        hasLength(1),
      );
    },
  );

  test('pantry stock under the catalog name covers linked demand', () async {
    await catalogStatus(CatalogStatus.available);
    await food('shared');
    await db
        .into(db.pantryItems)
        .insert(
          PantryItemsCompanion.insert(
            id: 'pantry-butter',
            name: 'maslac',
            quantity: const Value(100),
            unit: const Value('g'),
            category: 'mlečni proizvodi i jaja',
            addedAt: _now,
            confirmedAt: Value(_now),
            householdId: Value(_scope.householdId),
          ),
        );

    await repository.addRecipePreparation(
      snapshot: RecipeSnapshot(
        title: 'Test',
        baseServings: 2,
        ingredients: [
          linked('maslac domaći', 100, 'shared'),
          linked('putar', 150, 'shared'),
        ],
      ),
      servings: 2,
      originKey: 'pantry-covered',
    );

    final item = (await db.select(db.shoppingItems).get()).single;
    expect(item.name, 'Maslac');
    expect(item.quantity, 150);
  });

  test('catalog failure never merges by an unverified link', () async {
    await catalogStatus(CatalogStatus.failed);
    await food('shared');

    await repository.addRecipePreparation(
      snapshot: RecipeSnapshot(
        title: 'Test',
        baseServings: 2,
        ingredients: [
          linked('maslac domaći', 100, 'shared'),
          linked('putar', 150, 'shared'),
        ],
      ),
      servings: 2,
      originKey: 'failed-catalog',
    );

    expect(await db.select(db.shoppingItems).get(), hasLength(2));
    expect(
      (await db.select(db.shoppingContributions).get()).every(
        (c) => c.ingredientKey != ingredientKey('Maslac'),
      ),
      isTrue,
    );
  });

  RecipeSnapshot butterRecipe() => RecipeSnapshot(
    title: 'Test',
    baseServings: 2,
    ingredients: [
      linked('maslac domaći', 100, 'shared'),
      linked('putar', 150, 'shared'),
    ],
  );

  Future<void> setStatus(CatalogStatus status) =>
      (db.update(db.accounts)..where((t) => t.userId.equals(_scope.userId)))
          .write(AccountsCompanion(catalogStatus: Value(status.name)));

  test('a catalog status change keeps linked demand under one key', () async {
    await catalogStatus(CatalogStatus.available);
    await food('shared');
    await repository.addRecipePreparation(
      snapshot: butterRecipe(),
      servings: 2,
      originKey: 'stable-key',
    );
    final before = await db.select(db.shoppingContributions).get();
    final itemsBefore = await db.select(db.shoppingItems).get();
    expect(itemsBefore.single.name, 'Maslac');

    await setStatus(CatalogStatus.failed);
    await repository.reconcileSupply();
    await setStatus(CatalogStatus.notOnServer);
    await repository.reconcileSupply();

    final after = await db.select(db.shoppingContributions).get();
    expect(
      {for (final c in after) c.id: c.ingredientKey},
      {for (final c in before) c.id: c.ingredientKey},
    );
    final itemsAfter = await db.select(db.shoppingItems).get();
    expect(
      [for (final i in itemsAfter) i.id],
      [for (final i in itemsBefore) i.id],
    );
    expect(itemsAfter.single.name, 'Maslac');
    expect(itemsAfter.single.quantity, 250);
  });

  test('links are ignored while the rollout guard is closed', () async {
    repository = build(const RecipeLinkRollout());
    await catalogStatus(CatalogStatus.available);
    await food('shared');
    await repository.addRecipePreparation(
      snapshot: butterRecipe(),
      servings: 2,
      originKey: 'closed-rollout',
    );

    final items = await db.select(db.shoppingItems).get();
    expect(
      items.map((i) => i.name),
      unorderedEquals(['maslac domaći', 'putar']),
    );
  });

  group('nabavka po namirnici', () {
    Future<void> onion() => db
        .into(db.foods)
        .insert(
          FoodsCompanion.insert(
            id: 'onion',
            slug: 'crni-luk',
            name: 'Crni luk',
            category: 'povrće',
            baseUnit: 'gram',
            createdAt: _now,
            updatedAt: _now,
          ),
        )
        .then(
          (_) => db
              .into(db.foodAliases)
              .insert(
                FoodAliasesCompanion.insert(
                  id: 'onion-alias',
                  foodId: 'onion',
                  alias: 'luk crni',
                  aliasNormalized: ingredientKey('luk crni'),
                  createdAt: _now,
                  updatedAt: _now,
                ),
              ),
        );

    Ingredient onionIn(String name, double grams) => Ingredient(
      name: name,
      quantity: grams,
      unit: 'g',
      link: IngredientLink(
        foodId: 'onion',
        matchedKey: ingredientKey(name),
        linkSource: LinkSource.confirmed,
      ),
    );

    Future<void> prepare(String origin, Ingredient i) =>
        repository.addRecipePreparation(
          snapshot: RecipeSnapshot(
            title: origin,
            baseServings: 2,
            ingredients: [i],
          ),
          servings: 2,
          originKey: origin,
        );

    test('crni luk from three recipes is one item with the sum', () async {
      await catalogStatus(CatalogStatus.available);
      await onion();
      await prepare('sarma', onionIn('crni luk', 100));
      await prepare('gulaš', onionIn('Crni luk', 200));
      await prepare('pasulj', onionIn('luk crni', 50));

      final item = (await db.select(db.shoppingItems).get()).single;
      expect(item.name, 'Crni luk');
      expect(item.quantity, 350);
      expect(item.unit, 'g');
    });

    test('plan list and recipe list give the same result', () async {
      await catalogStatus(CatalogStatus.available);
      await onion();
      final ingredients = [onionIn('crni luk', 100), onionIn('luk crni', 50)];
      final snapshot = RecipeSnapshot(
        title: 'Test',
        baseServings: 2,
        ingredients: ingredients,
      );
      await repository.addRecipePreparation(
        snapshot: snapshot,
        servings: 2,
        originKey: 'recipe-list',
      );
      final byRecipe = [
        for (final c in await db.select(db.shoppingContributions).get())
          (c.ingredientKey, c.unitGroup, c.micros, c.name),
      ];

      final monday = DateTime.utc(2026, 11, 23);
      await db
          .into(db.mealPlans)
          .insert(
            MealPlansCompanion.insert(
              id: 'p1',
              startDate: monday,
              endDate: DateTime.utc(2026, 11, 29),
              mealTypesJson: '["lunch"]',
              createdAt: monday,
              householdId: Value(_scope.householdId),
            ),
          );
      await db
          .into(db.mealPlanEntries)
          .insert(
            MealPlanEntriesCompanion.insert(
              id: 'e1',
              planId: 'p1',
              date: monday,
              mealType: 'lunch',
              recipeSnapshotJson: Value(jsonEncode(snapshot.toJson())),
              householdId: Value(_scope.householdId),
            ),
          );
      await repository.reconcilePlan('p1');
      final all = [
        for (final c in await db.select(db.shoppingContributions).get())
          (c.ingredientKey, c.unitGroup, c.micros, c.name),
      ];
      // Both sources produce the same contribution; no extra keys appear.
      expect(all, hasLength(2));
      expect(all.toSet(), {byRecipe.single});
    });

    test('pantry stock under an alias covers the catalog item', () async {
      await catalogStatus(CatalogStatus.available);
      await onion();
      await db
          .into(db.pantryItems)
          .insert(
            PantryItemsCompanion.insert(
              id: 'pantry-onion',
              name: 'luk crni',
              quantity: const Value(60),
              unit: const Value('g'),
              category: 'povrće',
              addedAt: _now,
              confirmedAt: Value(_now),
              householdId: Value(_scope.householdId),
            ),
          );
      await prepare('sarma', onionIn('crni luk', 100));

      final item = (await db.select(db.shoppingItems).get()).single;
      expect(item.name, 'Crni luk');
      expect(item.quantity, 40);
    });

    test(
      'turning links on keeps a bought item and adds no duplicate',
      () async {
        await catalogStatus(CatalogStatus.available);
        await onion();
        final closed = build(const RecipeLinkRollout());
        await closed.addRecipePreparation(
          snapshot: RecipeSnapshot(
            title: 'Sarma',
            baseServings: 2,
            ingredients: [onionIn('luk crni', 100)],
          ),
          servings: 2,
          originKey: 'sarma',
        );
        final before = (await db.select(db.shoppingItems).get()).single;
        expect(before.name, 'luk crni');
        await closed.setBought([before.id], bought: true);

        await repository.reconcileSupply();

        final items = await db.select(db.shoppingItems).get();
        final bought = items.where((i) => i.isBought).toList();
        expect(bought.single.id, before.id);
        expect(bought.single.quantity, 100);
        // Already purchased demand must not come back as a new open item.
        expect(items.where((i) => !i.isBought), isEmpty);
      },
    );
  });

  group('conversion factors', () {
    Future<void> egg() => db
        .into(db.foods)
        .insert(
          FoodsCompanion.insert(
            id: 'egg',
            slug: 'jaje',
            name: 'jaje',
            category: 'mlečni proizvodi i jaja',
            baseUnit: 'piece',
            createdAt: _now,
            updatedAt: _now,
          ),
        );

    Future<void> pieceWeight(
      String id,
      double grams, {
      int revision = 1,
      DateTime? withdrawnAt,
    }) => db
        .into(db.foodFactorCache)
        .insert(
          FoodFactorCacheCompanion.insert(
            id: id,
            foodId: 'egg',
            kind: 'piece_weight_g',
            value: grams,
            source: 'test',
            sourceRef: 'test',
            revision: revision,
            reviewedAt: _now,
            withdrawnAt: Value(withdrawnAt),
            createdAt: _now,
            updatedAt: _now,
          ),
        );

    Ingredient eggs(String name, double quantity, String unit) => Ingredient(
      name: name,
      quantity: quantity,
      unit: unit,
      link: IngredientLink(
        foodId: 'egg',
        matchedKey: ingredientKey(name),
        linkSource: LinkSource.confirmed,
      ),
    );

    Future<void> prepare() => repository.addRecipePreparation(
      snapshot: RecipeSnapshot(
        title: 'Palačinke',
        baseServings: 2,
        ingredients: [eggs('jaja', 2, 'kom'), eggs('jaje', 100, 'g')],
      ),
      servings: 2,
      originKey: 'test-recipe',
    );

    test('"2 jaja" and "100 g jaja" become one approximate item', () async {
      await catalogStatus(CatalogStatus.available);
      await egg();
      await pieceWeight('old', 60, withdrawnAt: _now);
      await pieceWeight('current', 50, revision: 2);

      await prepare();

      final item = (await db.select(db.shoppingItems).get()).single;
      expect(item.name, 'jaje');
      expect(item.quantity, 4);
      expect(item.unit, 'kom');
      expect(item.approximate, isTrue);
      final contribution =
          (await db.select(db.shoppingContributions).get()).single;
      expect(contribution.unitGroup, 'count:kom');
      expect(contribution.approximate, isTrue);
    });

    test('without a factor the amounts stay separate and exact', () async {
      await catalogStatus(CatalogStatus.available);
      await egg();

      await prepare();

      final items = await db.select(db.shoppingItems).get();
      expect(
        items.map((i) => (i.quantity, i.unit)),
        unorderedEquals([(2.0, 'kom'), (100.0, 'g')]),
      );
      expect(items.every((i) => !i.approximate), isTrue);
    });

    test(
      'a factor does not cancel existing coverage in the recipe unit',
      () async {
        await catalogStatus(CatalogStatus.available);
        await egg();
        await pieceWeight('current', 50);
        await db
            .into(db.pantryItems)
            .insert(
              PantryItemsCompanion.insert(
                id: 'pantry-egg',
                name: 'jaje',
                quantity: const Value(100),
                unit: const Value('g'),
                category: 'mlečni proizvodi i jaja',
                addedAt: _now,
                confirmedAt: Value(_now),
                householdId: Value(_scope.householdId),
              ),
            );

        await prepare();

        final item = (await db.select(db.shoppingItems).get()).single;
        expect((item.quantity, item.unit, item.approximate), (2, 'kom', false));
        final allocation = (await db.select(db.supplyAllocations).get()).single;
        expect(
          (allocation.pantryItemId, allocation.micros),
          ('pantry-egg', 100000000),
        );
      },
    );

    test('factors are not read while the catalog is unreadable', () async {
      await catalogStatus(CatalogStatus.failed);
      await egg();
      await pieceWeight('current', 50);

      await prepare();

      expect(await db.select(db.shoppingItems).get(), hasLength(2));
    });
  });

  group('ručna stavka iz kataloga', () {
    test(
      'izabrana namirnica čuva vezu, ukucan tekst je nikad ne dobija',
      () async {
        await catalogStatus(CatalogStatus.available);
        await food('shared');
        final listId = await repository.recipeList();

        await repository.addManual(listId, 'Maslac', foodId: 'shared');
        await repository.addManual(listId, 'Maslac');

        final items = await db.select(db.shoppingItems).get();
        expect(items.where((i) => i.foodId == 'shared'), hasLength(1));
        expect(items.where((i) => i.foodId == null), hasLength(1));
        expect(items.every((i) => i.isManual), isTrue);
        final outbox = await db.select(db.syncOutbox).get();
        expect(outbox.where((r) => r.entity == 'shopping_item'), hasLength(2));
      },
    );

    test(
      'povučena, strana i nepoznata namirnica ostavljaju običan tekst',
      () async {
        await catalogStatus(CatalogStatus.available);
        await food('foreign', householdId: 'home-2');
        await food('withdrawn', withdrawnAt: _now);
        final listId = await repository.recipeList();

        for (final id in ['foreign', 'withdrawn', 'missing']) {
          await repository.addManual(listId, 'Maslac $id', foodId: id);
        }

        final items = await db.select(db.shoppingItems).get();
        expect(items, hasLength(3));
        expect(items.every((i) => i.foodId == null), isTrue);
      },
    );

    test('katalog nije čitljiv: stavka se čuva kao tekst', () async {
      await catalogStatus(CatalogStatus.failed);
      await food('shared');
      final listId = await repository.recipeList();

      await repository.addManual(listId, 'Maslac', foodId: 'shared');

      expect((await db.select(db.shoppingItems).getSingle()).foodId, isNull);
    });
  });
}
