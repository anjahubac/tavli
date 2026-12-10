import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tavli_ui/tavli_ui.dart';

import '../../data/database.dart';
import '../../domain/food_matcher.dart';
import '../../domain/recipe_format.dart' show formatQuantity;
import '../../domain/shopping_sync.dart' show ingredientKey;
import '../../providers.dart';
import '../pantry/add_pantry_item_sheet.dart' show catalogSearchProvider;
import '../pantry/pantry_amount_form.dart';

String _suggestedUnit(FoodBaseUnit? base) => switch (base) {
  FoodBaseUnit.gram => 'g',
  FoodBaseUnit.milliliter => 'ml',
  _ => 'kom',
};

/// „Dodaj stavku“ u Nabavci, kao „Dodaj namirnicu“ u Ostavi: pretraga
/// kataloga, pa količina (nije obavezna) i jedinica. Izabrana namirnica čuva
/// vezu sa katalogom; ono čega nema dodaje se kao tekst. Stavka istog naziva
/// iz recepata se sabira sa ručnom.
Future<void> showAddShoppingItemSheet(
  BuildContext context, {
  required Future<String> Function() listId,
  required List<ShoppingItemRow> items,
  String query = '',
}) => showTavliSheet<void>(
  context,
  title: 'Dodaj stavku',
  builder: (_) =>
      AddShoppingItemSheet(listId: listId, items: items, initialQuery: query),
);

class AddShoppingItemSheet extends ConsumerStatefulWidget {
  const AddShoppingItemSheet({
    super.key,
    required this.listId,
    required this.items,
    this.initialQuery = '',
  });

  /// Lista u koju ide stavka (pravi je po potrebi).
  final Future<String> Function() listId;

  /// Stavke liste, za oznaku „Već u nabavci“.
  final List<ShoppingItemRow> items;
  final String initialQuery;

  @override
  ConsumerState<AddShoppingItemSheet> createState() =>
      _AddShoppingItemSheetState();
}

class _AddShoppingItemSheetState extends ConsumerState<AddShoppingItemSheet> {
  late final _search = TextEditingController(text: widget.initialQuery);
  late String _query = widget.initialQuery;

  /// Izabrana stavka (korak „količina“); `null` je korak „pretraga“.
  String? _name;
  String? _foodId;
  String _category = 'ostalo';
  String _unit = 'kom';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _pick(String name, {FoodIdentity? food}) => setState(() {
    _name = name;
    _foodId = food?.id;
    _category = food?.category ?? 'ostalo';
    _unit = _suggestedUnit(food?.baseUnit);
  });

  Future<void> _save(double? quantity, String? unit) async {
    final name = _name;
    if (name == null) return;
    final navigator = Navigator.of(context);
    await ref
        .read(shoppingRepositoryProvider)
        .addManualToList(
          widget.listId,
          name,
          quantity: quantity,
          unit: quantity == null ? null : unit,
          category: _category,
          foodId: _foodId,
        );
    if (mounted) navigator.pop();
  }

  /// Otvorena stavka istog naziva u ovoj listi, ili null.
  ShoppingItemRow? _open(String name) {
    final key = ingredientKey(name);
    return widget.items
        .where((i) => !i.isBought && ingredientKey(i.name) == key)
        .firstOrNull;
  }

  @override
  Widget build(BuildContext context) =>
      _name == null ? _searchStep(context) : _quantityStep(context);

  Widget _searchStep(BuildContext context) {
    final theme = Theme.of(context);
    final query = _query.trim();
    final found = ref.watch(catalogSearchProvider(query)).value ?? const [];
    final exact = found.any(
      (f) => ingredientKey(f.name) == ingredientKey(query),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: TavliSpacing.medium,
      children: [
        TavliSearchField(
          hint: 'Potraži namirnicu',
          controller: _search,
          autofocus: true,
          onChanged: (q) => setState(() => _query = q),
          onSubmitted: (_) {
            if (query.isEmpty) return;
            if (found.isNotEmpty) {
              _pick(found.first.name, food: found.first);
            } else {
              _pick(query);
            }
          },
        ),
        if (query.isNotEmpty)
          Flexible(
            child: SingleChildScrollView(
              child: TavliListGroup(
                children: [
                  for (final f in found)
                    TavliListRow(
                      key: ValueKey(f.id),
                      title: f.name,
                      subtitle: _open(f.name) == null ? null : 'Već u nabavci',
                      onTap: () => _pick(f.name, food: f),
                    ),
                  if (!exact)
                    TavliListRow(
                      title: 'Dodaj „$query“ kao novu stavku',
                      leading: const TavliIcon(TavliIcons.add),
                      onTap: () => _pick(query),
                    ),
                ],
              ),
            ),
          ),
        Text(
          'Namirnice iz kataloga se sabiraju sa istim namirnicama iz '
          'recepata; ono čega nema dodaješ kao novu stavku.',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _quantityStep(BuildContext context) {
    final theme = Theme.of(context);
    final name = _name!;
    final existing = _open(name);
    final existingAmount = existing?.quantity == null
        ? null
        : '${formatQuantity(existing!.quantity!)}'
              '${existing.unit == null ? '' : ' ${existing.unit}'}';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: TavliSpacing.medium,
      children: [
        Row(
          children: [
            TavliIconButton(
              glyph: TavliIcons.back,
              semanticLabel: 'Nazad na pretragu',
              onPressed: () => setState(() => _name = null),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, style: theme.textTheme.titleMedium),
                  if (existing != null)
                    Text(
                      existingAmount == null
                          ? 'Već u nabavci'
                          : 'Već u nabavci: $existingAmount',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
        PantryAmountForm(
          key: ValueKey(name),
          initialUnit: _unit,
          saveLabel: 'Dodaj u nabavku',
          note:
              'Bez količine stavka stoji samo sa nazivom. Ako je već u '
              'nabavci, količina se dodaje na postojeću.',
          onSave: (value) => unawaited(_save(value.quantity, value.unit)),
        ),
      ],
    );
  }
}
