import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tavli_ui/tavli_ui.dart';

import '../../domain/recipe_format.dart';

/// Jedinice za izbor kod količine u ostavi.
const pantryUnits = ['kom', 'g', 'kg', 'ml', 'l'];

typedef PantryFormValue = ({
  String? name,
  double? quantity,
  String? unit,
  bool amountChanged,
});

/// Količina (nije obavezna) sa minus/plus i jedinicom, i dugme za čuvanje.
/// Zajedničko za „Dodaj namirnicu“, izmenu količine i pregled slike.
/// Kada postoji [initialName], naziv se takođe može izmeniti.
class PantryAmountForm extends StatefulWidget {
  const PantryAmountForm({
    super.key,
    required this.saveLabel,
    required this.onSave,
    this.initialName,
    this.initialQuantity,
    this.initialUnit = 'kom',
    this.note,
  });

  final String? initialName;
  final double? initialQuantity;
  final String initialUnit;
  final String saveLabel;
  final ValueChanged<PantryFormValue> onSave;

  /// Napomena ispod izbora jedinice.
  final String? note;

  @override
  State<PantryAmountForm> createState() => _PantryAmountFormState();
}

class _PantryAmountFormState extends State<PantryAmountForm> {
  late final _initialAmount = widget.initialQuantity == null
      ? ''
      : formatQuantity(widget.initialQuantity!);
  late final _quantity = TextEditingController(text: _initialAmount);
  late String? _name = widget.initialName;
  late String _unit = widget.initialUnit;

  @override
  void dispose() {
    _quantity.dispose();
    super.dispose();
  }

  static double? _parseAmount(String text) {
    final v = double.tryParse(text.trim().replaceAll(',', '.'));
    return v != null && v.isFinite && v > 0 ? v : null;
  }

  void _step(double by) {
    final next = ((_parseAmount(_quantity.text) ?? 0) + by)
        .clamp(0, 1e6)
        .toDouble();
    setState(() => _quantity.text = next <= 0 ? '' : formatQuantity(next));
  }

  void _save() {
    final quantity = _parseAmount(_quantity.text);
    widget.onSave((
      name: _name?.trim(),
      quantity: quantity,
      unit: quantity == null ? null : _unit,
      amountChanged:
          quantity != _parseAmount(_initialAmount) ||
          (quantity != null && _unit != widget.initialUnit),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final form = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: TavliSpacing.medium,
      children: [
        if (widget.initialName case final name?)
          TavliTextField(
            label: 'Naziv',
            initialValue: name,
            onChanged: (value) => setState(() => _name = value),
          ),
        Text('Količina (nije obavezna)', style: theme.textTheme.titleSmall),
        Row(
          spacing: TavliSpacing.small,
          children: [
            TavliIconButton(
              glyph: const TavliIconData('minus', ['M5 12h14']),
              semanticLabel: 'Manje',
              onPressed: () => _step(-1),
            ),
            Expanded(
              child: TavliTextField(
                controller: _quantity,
                hint: '0',
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                ],
                onChanged: (_) => setState(() {}),
              ),
            ),
            TavliIconButton(
              glyph: TavliIcons.add,
              semanticLabel: 'Više',
              onPressed: () => _step(1),
            ),
          ],
        ),
        Text('Jedinica', style: theme.textTheme.titleSmall),
        TavliChoice<String>.chips(
          options: [
            for (final u in {...pantryUnits, widget.initialUnit})
              TavliOption(u, u),
          ],
          selected: _unit,
          onChanged: (u) => setState(() => _unit = u),
        ),
        if (widget.note case final note?)
          Text(
            note,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        TavliButton.primary(
          label: widget.saveLabel,
          onPressed: _name?.trim().isEmpty == true ? null : _save,
        ),
      ],
    );
    return widget.initialName == null
        ? form
        : SingleChildScrollView(child: form);
  }
}
