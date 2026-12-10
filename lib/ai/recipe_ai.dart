import '../domain/ids.dart';
import '../domain/ingredient_links.dart';
import '../domain/recipe.dart';
import 'ai_models.dart';
import 'ai_response_validator.dart';
import 'ai_router.dart';
import 'prompts.dart';

class NotARecipeException implements Exception {
  const NotARecipeException();

  @override
  String toString() => 'Na slici nije pronađen recept.';
}

/// Funkcije aplikacije koje prave i menjaju recepte preko [AIRouter]-a.
class RecipeAI {
  RecipeAI(this._router, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final AIRouter _router;
  final DateTime Function() _clock;

  Future<AIResult<Recipe>> fromImage(
    AIImage image, {
    String? imagePath,
    AICancellation? cancel,
  }) {
    return _router
        .run(
          AIRequest(
            task: AITask.recipeFromImage,
            system: recipeSystemPrompt,
            prompt: recipeFromImagePrompt(),
            images: [image],
            temperature: 0.1,
          ),
          (json) {
            if (json['error'] == 'not_a_recipe') {
              throw const NotARecipeException();
            }
            return _build(json, RecipeSource.photo, imagePath: imagePath);
          },
          cancel: cancel,
        )
        .then(_stampModel);
  }

  Future<AIResult<Recipe>> fromDishName(
    String dishName, {
    int servings = 2,
    String? notes,
    AICancellation? cancel,
  }) {
    return _router
        .run(
          AIRequest(
            task: AITask.recipeFromName,
            system: recipeSystemPrompt,
            prompt: recipeFromNamePrompt(
              dishName,
              servings: servings,
              notes: notes,
            ),
            temperature: 0.7,
          ),
          (json) => _build(json, RecipeSource.ai),
          cancel: cancel,
        )
        .then(_stampModel);
  }

  /// Kuvari: recept iz odgovora nad knjigama. [sourceNote] (knjiga i
  /// strana) ide u posebno polje recepta, ne u korake. Odgovor koji nije
  /// recept baca [NotARecipeException].
  Future<AIResult<Recipe>> fromCookbookAnswer(
    String answer, {
    required String sourceNote,
    String? question,
    AICancellation? cancel,
  }) {
    return _router
        .run(
          AIRequest(
            task: AITask.recipeFromCookbook,
            system: recipeSystemPrompt,
            prompt: recipeFromCookbookPrompt(answer, question: question),
            temperature: 0.1,
          ),
          (json) {
            if (json['error'] == 'not_a_recipe') {
              throw const NotARecipeException();
            }
            return _build(
              json,
              RecipeSource.ai,
            ).copyWith(sourceNote: cleanSourceNote(sourceNote));
          },
          cancel: cancel,
        )
        .then(_stampModel);
  }

  /// Vraća novu verziju recepta; id, izvor i slika ostaju isti.
  Future<AIResult<Recipe>> refine(
    Recipe current,
    String instruction, {
    AICancellation? cancel,
  }) {
    return _router
        .run(
          AIRequest(
            task: AITask.recipeRefine,
            system: recipeSystemPrompt,
            prompt: refineRecipePrompt(current, instruction),
          ),
          (json) {
            final parsed = recipeFromAiResponse(
              json,
              id: current.id,
              source: current.source,
              createdAt: current.createdAt,
              imagePath: current.imagePath,
            );
            // AI ne vraća veze sa katalogom; nepromenjeni sastojci ih
            // zadržavaju iz sačuvanog recepta (ugovor #30).
            final refined = parsed.copyWith(
              ingredients: carryIngredientLinks(
                from: current.ingredients,
                to: parsed.ingredients,
              ),
            );
            // R10: izmena ne sme tiho da obriše korake recepta koji ih ima;
            // router tada pita ponovo.
            if (current.steps.isNotEmpty && refined.steps.isEmpty) {
              throw const FormatException('R10');
            }
            // Opis slike i izvor slike ostaju; nov opis samo kad ga nije bilo.
            final kept = refined.copyWith(
              imageDescription: current.imageDescription,
              imageSource: current.imageSource,
            );
            // AI ne menja oznake koje je postavio korisnik, a bez novih
            // oznaka zadržava postojeće.
            if (current.labels.isUserSet || kept.labels.isEmpty) {
              return kept.copyWith(labels: current.labels);
            }
            return kept;
          },
          cancel: cancel,
        )
        .then(_stampModel);
  }

  /// Rezervni poziv (TRELLO-130): opis gotovog jela za AI sliku kad ga
  /// recept nema (npr. recepti iz plana). Vraća očišćen opis.
  Future<String> describeImage(Recipe recipe, {AICancellation? cancel}) =>
      _router
          .run(
            AIRequest(
              task: AITask.recipeImageDescription,
              system: imageDescriptionSystemPrompt,
              prompt: imageDescriptionPrompt(recipe),
              temperature: 0.3,
            ),
            (json) =>
                aiImageDescription(json['image_description']) ??
                (throw const FormatException('I1')),
            cancel: cancel,
          )
          .then((r) => r.value);

  Recipe _build(
    Map<String, dynamic> json,
    RecipeSource source, {
    String? imagePath,
  }) => recipeFromAiResponse(
    json,
    id: newId(),
    source: source,
    createdAt: _clock(),
    imagePath: imagePath,
  );

  AIResult<Recipe> _stampModel(AIResult<Recipe> r) {
    final v = r.value;
    return AIResult(
      Recipe(
        id: v.id,
        title: v.title,
        servings: v.servings,
        prepMinutes: v.prepMinutes,
        ingredients: v.ingredients,
        steps: v.steps,
        source: v.source,
        imagePath: v.imagePath,
        createdAt: v.createdAt,
        answeredBy: r.model.label,
        labels: v.labels,
        imageDescription: v.imageDescription,
        imageSource: v.imageSource,
        sourceNote: v.sourceNote,
      ),
      r.model,
      r.attempts,
      origin: r.origin,
    );
  }
}
