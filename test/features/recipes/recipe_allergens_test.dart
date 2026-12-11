import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Size;
import 'package:tavli/data/database.dart';
import 'package:tavli/domain/allergen_group.dart';
import 'package:tavli/domain/recipe.dart';
import 'package:tavli/domain/recipe_allergens.dart';
import 'package:tavli/domain/shopping_sync.dart';
import 'package:tavli/features/recipes/recipe_allergens_section.dart';
import 'package:tavli/sync/catalog_status.dart';

import '../../helpers/test_app.dart';

/// (id, naziv, kodovi alergena; null = nije pregledano).
const _foods = [
  ('food-krompir', 'krompir', ''),
  ('food-mleko', 'mleko', 'milk'),
  ('food-jaja', 'jaja', 'eggs'),
  ('food-so', 'so', null),
];

Future<void> _seed(AppDatabase db, {Set<String> own = const {}}) async {
  final t = DateTime.utc(2026, 12, 10);
  await db
      .update(db.accounts)
      .write(
        AccountsCompanion(catalogStatus: Value(CatalogStatus.available.name)),
      );
  for (final (id, name, codes) in _foods) {
    await db
        .into(db.foods)
        .insert(
          FoodsCompanion.insert(
            id: id,
            slug: id,
            name: name,
            category: 'ostalo',
            baseUnit: 'gram',
            allergenCodes: Value(codes),
            allergenReviewedAt: Value(codes == null ? null : t),
            createdAt: t,
            updatedAt: t,
          ),
        );
  }
  final account = await db.select(db.accounts).getSingle();
  await db
      .into(db.userAllergenSelections)
      .insert(
        UserAllergenSelectionsCompanion.insert(
          userId: account.userId,
          groupCodesJson: jsonEncode(own.toList()),
        ),
      );
}

Ingredient _linked(String name, String foodId) => Ingredient(
  name: name,
  quantity: 1,
  unit: 'kom',
  link: IngredientLink(
    foodId: foodId,
    matchedKey: ingredientKey(name),
    linkSource: LinkSource.confirmed,
  ),
);

Recipe _recipe(List<Ingredient> ingredients) => Recipe(
  id: 'alergeni-test',
  title: 'Musaka',
  servings: 4,
  ingredients: ingredients,
  source: RecipeSource.manual,
  createdAt: DateTime.utc(2026, 12, 10),
);

final _musaka = _recipe([
  _linked('krompir', 'food-krompir'),
  _linked('mleko', 'food-mleko'),
  _linked('jaja', 'food-jaja'),
]);

Future<void> _open(
  WidgetTester tester,
  Recipe recipe, {
  Set<String> own = const {},
  Size size = phone,
}) async {
  await pumpTavli(
    tester,
    size: size,
    location: '/recipes/${recipe.id}',
    setup: (db) => _seed(db, own: own),
    recipes: [recipe],
  );
  expect(find.text('Musaka'), findsWidgets);
}

void main() {
  group('ownAllergenWarning', () {
    RecipeAllergens of(Set<AllergenGroup> groups) =>
        RecipeAllergens.resolve(['a'], {'a': groups});

    test('jedan alergen', () {
      expect(
        ownAllergenWarning(of({AllergenGroup.milk, AllergenGroup.eggs}), {
          AllergenGroup.milk,
        }),
        'Sadrži mleko, alergen sa tvoje liste.',
      );
    });

    test('više alergena redom kao u Ukusima', () {
      expect(
        ownAllergenWarning(
          of({AllergenGroup.sesame, AllergenGroup.eggs, AllergenGroup.milk}),
          {AllergenGroup.sesame, AllergenGroup.eggs, AllergenGroup.milk},
        ),
        'Sadrži mleko, jaja i susam, alergene sa tvoje liste.',
      );
    });

    test('bez preklapanja nema upozorenja', () {
      expect(
        ownAllergenWarning(of({AllergenGroup.milk}), {AllergenGroup.fish}),
        isNull,
      );
    });
  });

  testTavli('recept sa mlekom upozorava korisnika koji je izabrao mleko', (
    tester,
  ) async {
    await _open(tester, _musaka, own: {'milk'});

    expect(find.text('Sadrži mleko, alergen sa tvoje liste.'), findsOneWidget);
    expect(find.text('Alergeni'), findsOneWidget);
    expect(find.text('Mleko'), findsOneWidget);
    expect(find.text('Jaja'), findsOneWidget);
    expect(find.bySemanticsLabel('Mleko, tvoj alergen'), findsOneWidget);
    expect(find.text(allergensIncompleteNote), findsNothing);
  });

  testTavli('bez izabranih alergena nema upozorenja, oznake ostaju', (
    tester,
  ) async {
    await _open(tester, _musaka);

    expect(find.textContaining('sa tvoje liste'), findsNothing);
    expect(find.text('Mleko'), findsOneWidget);
    expect(find.text('Jaja'), findsOneWidget);
  });

  testTavli('nepregledan i nepovezan sastojak daju napomenu', (tester) async {
    await _open(
      tester,
      _recipe([
        _linked('mleko', 'food-mleko'),
        _linked('so', 'food-so'),
        const Ingredient(name: 'biber'),
      ]),
      own: {'milk'},
    );

    expect(find.text('Sadrži mleko, alergen sa tvoje liste.'), findsOneWidget);
    expect(find.text(allergensIncompleteNote), findsOneWidget);
  });

  testTavli('pregledani sastojci bez alergena', (tester) async {
    await _open(tester, _recipe([_linked('krompir', 'food-krompir')]));

    expect(find.text('Nema poznatih alergena'), findsOneWidget);
    expect(find.text(allergensIncompleteNote), findsNothing);
  });

  testTavli('staje na širokom ekranu sa dvostrukim tekstom', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _open(tester, _musaka, own: {'milk', 'eggs'}, size: wide);

    expect(tester.takeException(), isNull);
    expect(
      find.text('Sadrži mleko i jaja, alergene sa tvoje liste.'),
      findsOneWidget,
    );
  });
}
