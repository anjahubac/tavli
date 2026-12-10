import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tavli_ui/tavli_ui.dart';

import '../../ai/ai_models.dart';
import '../../ai/recipe_ai.dart';
import '../../domain/cookbook.dart';
import '../../domain/recipe.dart';
import '../../providers.dart';
import '../recipes/ai_preview.dart';
import '../recipes/recipe_form_screen.dart' show RecipeDraft;
import '../recipes/recipe_providers.dart';
import '../recipes/recipe_view.dart';
import '../settings/ai_error_text.dart';
import 'cookbook_errors.dart';
import 'cookbook_providers.dart';

/// Pitanje nad knjigama domaćinstva: odgovor uvek nosi knjigu i stranicu, a
/// kad odgovora u knjigama nema, kaže to (bez izmišljenog izvora).
class CookbookAskScreen extends ConsumerStatefulWidget {
  const CookbookAskScreen({super.key});

  @override
  ConsumerState<CookbookAskScreen> createState() => _CookbookAskScreenState();
}

class _CookbookAskScreenState extends ConsumerState<CookbookAskScreen> {
  final _question = TextEditingController();
  String? _bookId;
  bool _busy = false;
  String? _error;
  CookbookAnswer? _answer;

  /// Pitanje na koje je stigao [_answer]; AI ga koristi za naziv recepta.
  String? _answeredQuestion;

  /// Recept izvučen iz odgovora, pre čuvanja.
  Recipe? _recipe;
  bool _extracting = false;
  bool _saving = false;
  String? _extractError;

  /// AI nije našao ceo recept u odgovoru; nudi se ručni unos.
  bool _notARecipe = false;

  /// Raste sa svakim izvlačenjem; odgovor prekinutog se odbacuje.
  int _request = 0;
  AICancellation? _cancelToken;

  @override
  void initState() {
    super.initState();
    _question.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    _question.dispose();
    super.dispose();
  }

  Future<void> _ask() async {
    final repo = ref.read(cookbookRepositoryProvider);
    final question = _question.text.trim();
    if (repo == null || question.isEmpty || _busy) return;
    _cancelExtract();
    setState(() {
      _busy = true;
      _error = null;
      _answer = null;
    });
    try {
      final answer = await repo.ask(question, bookId: _bookId);
      if (mounted) {
        setState(() {
          _answer = answer;
          _answeredQuestion = question;
        });
      }
    } on Exception catch (e) {
      if (mounted) setState(() => _error = cookbookFailureText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// AI izvlači naziv, sastojke, korake i oznake iz odgovora; knjiga i
  /// strana idu u posebno polje recepta. Čuva se tek posle pregleda.
  Future<void> _extract(CookbookAnswer answer) async {
    if (_extracting) return;
    final request = ++_request;
    _cancelToken?.cancel();
    final cancel = _cancelToken = AICancellation();
    setState(() {
      _extracting = true;
      _extractError = null;
      _notARecipe = false;
      _recipe = null;
    });
    try {
      final r = await ref
          .read(recipeAIProvider)
          .fromCookbookAnswer(
            answer.content,
            question: _answeredQuestion,
            sourceNote: sourceSummary(bookSources(answer.sources)),
            cancel: cancel,
          );
      if (!mounted || request != _request) return;
      setState(() => _recipe = r.value);
    } on Exception catch (e) {
      if (!mounted || request != _request) return;
      setState(() {
        _notARecipe = e is NotARecipeException;
        _extractError = _notARecipe
            ? 'U ovom odgovoru nema celog recepta. Možeš ga uneti ručno.'
            : aiErrorText(e);
      });
    } finally {
      if (mounted && request == _request) setState(() => _extracting = false);
    }
  }

  void _cancelExtract() {
    _cancelToken?.cancel();
    _request++;
    _extracting = false;
    _extractError = null;
    _notARecipe = false;
    _recipe = null;
  }

  /// Ručni unos sa odgovorom kao korakom; izvor ide u posebno polje.
  void _enterManually(CookbookAnswer answer) {
    unawaited(
      context.push(
        '/recipes/new/manual',
        extra: RecipeDraft(
          steps: [answer.content],
          sourceNote: sourceSummary(bookSources(answer.sources)),
        ),
      ),
    );
  }

  Future<void> _save(Recipe recipe) async {
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    await ref.read(recipeRepositoryProvider).create(recipe);
    if (!mounted) return;
    context.go('/recipes/${recipe.id}');
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Recept je sačuvan.')));
  }

  @override
  Widget build(BuildContext context) {
    final books = [
      for (final b in ref.watch(cookbooksProvider).value ?? const <Cookbook>[])
        if (b.status == CookbookStatus.ready) b,
    ];
    final answer = _answer;
    final recipe = _recipe;
    if (recipe != null && answer != null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Recept iz knjige')),
        body: AiRecipePreview(
          recipe: recipe,
          saving: _saving,
          onSave: () => _save(recipe),
          onRetry: () => _extract(answer),
          onDiscard: () => setState(_cancelExtract),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Pitanje o knjigama')),
      body: ReadableScroll(
        children: [
          TavliTextField(
            label: 'Pitanje',
            hint: 'npr. Koliko dugo se kuva pasulj?',
            controller: _question,
            autofocus: true,
            maxLines: 3,
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              const Text('Knjiga'),
              const SizedBox(width: 12),
              Flexible(
                child: DropdownButton<String?>(
                  value: books.any((b) => b.id == _bookId) ? _bookId : null,
                  isExpanded: true,
                  items: [
                    const DropdownMenuItem<String?>(child: Text('Sve knjige')),
                    for (final b in books)
                      DropdownMenuItem<String?>(
                        value: b.id,
                        child: Text(b.title, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (id) => setState(() => _bookId = id),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _busy || _question.text.trim().isEmpty ? null : _ask,
            icon: const Icon(Icons.search),
            label: const Text('Pitaj'),
          ),
          const SizedBox(height: 16),
          if (_busy) const AiBusy('Tražim u knjigama…'),
          if (_error case final error?)
            AiErrorBox(
              error,
              actions: [
                TextButton(
                  onPressed: _ask,
                  child: const Text('Pokušaj ponovo'),
                ),
              ],
            ),
          if (answer != null)
            _AnswerCard(
              answer: answer,
              onSave: _extracting ? null : () => _extract(answer),
            ),
          if (_extracting) ...[
            const SizedBox(height: 16),
            AiBusy(
              'Pravim recept iz odgovora…',
              onCancel: () => setState(_cancelExtract),
            ),
          ],
          if (_extractError case final error? when answer != null) ...[
            const SizedBox(height: 16),
            AiErrorBox(
              error,
              actions: [
                if (!_notARecipe)
                  TextButton(
                    onPressed: () => _extract(answer),
                    child: const Text('Pokušaj ponovo'),
                  ),
                TextButton(
                  onPressed: () => _enterManually(answer),
                  child: const Text('Unesi ručno'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Izvori iz knjiga, bez sačuvanih recepata domaćinstva.
List<CookbookSource> bookSources(List<CookbookSource> sources) => [
  for (final s in sources)
    if (s.recipeId == null) s,
];

/// „Velika kuvarica, str. 10, str. 31": stranice iste knjige idu zajedno.
String sourceSummary(List<CookbookSource> sources) {
  final byBook = <String, List<CookbookSource>>{};
  for (final s in sources) {
    byBook.putIfAbsent(s.bookId, () => []).add(s);
  }
  return byBook.values
      .map(
        (list) =>
            '${list.first.title}, ${list.map((s) => 'str. ${s.page}').join(', ')}',
      )
      .join('; ');
}

class _AnswerCard extends StatelessWidget {
  const _AnswerCard({required this.answer, required this.onSave});

  final CookbookAnswer answer;

  /// null dok AI pravi recept.
  final VoidCallback? onSave;

  @override
  Widget build(BuildContext context) {
    if (!answer.known) {
      return const Card(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Text('Nema odgovora u tvojim knjigama.'),
        ),
      );
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(answer.content),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final s in answer.sources)
                  Chip(label: Text('${s.title}, str. ${s.page}')),
              ],
            ),
            // Odgovor samo iz sačuvanih recepata se ne čuva ponovo.
            if (bookSources(answer.sources).isNotEmpty) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: onSave,
                icon: const Icon(Icons.bookmark_add_outlined),
                label: const Text('Sačuvaj kao recept'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
