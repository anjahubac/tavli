import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tavli_ui/tavli_ui.dart';

import '../../data/food_catalog_reader.dart';
import '../../domain/allergen_group.dart';
import '../../domain/recipe.dart';
import '../../domain/recipe_allergens.dart';
import '../../providers.dart';
import '../settings/tastes/taste_labels.dart';
import '../settings/tastes/tastes_providers.dart';
import 'recipe_nutrition_line.dart' show RecipeNutritionKey, recipeNutritionKey;

/// Alergeni recepta iz veza sastojaka sa katalogom (lokalni keš, radi i bez
/// mreže). Nepovezan ili nepregledan sastojak se ne računa kao bezbedan.
final recipeAllergensProvider = FutureProvider.autoDispose
    .family<RecipeAllergens, RecipeNutritionKey>((ref, key) {
      final ingredients = [
        for (final item in jsonDecode(key.ingredients) as List<Object?>)
          Ingredient.fromJson(item! as Map<String, dynamic>),
      ];
      return FoodCatalogReader(ref.watch(databaseProvider))
          .allergensForRecipe([for (final i in ingredients) i.link?.foodId]);
    });

const allergensIncompleteNote =
    'Podaci o alergenima nisu potpuni: neki sastojci nisu provereni. '
    'Proveri pakovanje.';

String _label(AllergenGroup group) =>
    allergenChoices.firstWhere((choice) => choice.$1 == group).$2;

/// Alergeni redom kao u izboru u Ukusima.
List<AllergenGroup> _ordered(Iterable<AllergenGroup> groups) => [
  for (final (group, _, _) in allergenChoices)
    if (groups.contains(group)) group,
];

/// „Sadrži mleko, alergen sa tvoje liste.“ ili
/// „Sadrži mleko i jaja, alergene sa tvoje liste.“; null bez preklapanja.
String? ownAllergenWarning(
  RecipeAllergens allergens,
  Set<AllergenGroup> ownSelection,
) {
  final own = _ordered(allergens.groups.where(ownSelection.contains));
  if (own.isEmpty) return null;
  final names = [for (final g in own) _label(g).toLowerCase()];
  final list = names.length == 1
      ? names.single
      : '${names.sublist(0, names.length - 1).join(', ')} i ${names.last}';
  return names.length == 1
      ? 'Sadrži $list, alergen sa tvoje liste.'
      : 'Sadrži $list, alergene sa tvoje liste.';
}

/// Upozorenje za korisnikove alergene i red „Alergeni“ ispod oznaka recepta
/// (odobren predlog A/B/C). Čita samo izbor aktivnog naloga.
class RecipeAllergensSection extends ConsumerWidget {
  const RecipeAllergensSection({required this.recipe, super.key});

  final Recipe recipe;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (recipe.ingredients.isEmpty) return const SizedBox.shrink();
    final allergens = ref
        .watch(recipeAllergensProvider(recipeNutritionKey(recipe)))
        .value;
    if (allergens == null) return const SizedBox.shrink();
    final own =
        ref.watch(allergenSelectionProvider).value ?? const <AllergenGroup>{};
    final warning = ownAllergenWarning(allergens, own);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: TavliSpacing.small + 2,
      children: [
        if (warning != null)
          Semantics(
            liveRegion: true,
            child: TavliNotice(tone: TavliNoticeTone.warning, message: warning),
          ),
        TavliAllergenTags(
          tags: [
            for (final group in _ordered(allergens.groups))
              (label: _label(group), isOwn: own.contains(group)),
          ],
          note: allergens.isComplete ? null : allergensIncompleteNote,
        ),
      ],
    );
  }
}
