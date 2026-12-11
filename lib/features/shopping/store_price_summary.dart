import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tavli_ui/tavli_ui.dart';

import '../../data/database.dart';
import '../../domain/basket_comparison.dart';
import 'shopping_providers.dart';

/// „Cena korpe“ po platnu: procena cene liste po prodavnici, samo iz
/// pregledanih veza artikla i namirnice.
///
/// Telefon: sklopljen red iznad liste sa najjeftinijom prodavnicom; dodir
/// otvara poređenje. Računar ([alwaysOpen]): poređenje stalno otvoreno u
/// desnoj koloni, iznad detalja stavke.
///
/// Odeljak se ne prikazuje dok se cene učitavaju, kada učitavanje ne uspe
/// (npr. bez mreže), kada nijedna prodavnica nema cenu i kada je sve kupljeno,
/// jer se lista koristi u radnji, često bez mreže.
class StorePriceSummary extends ConsumerStatefulWidget {
  const StorePriceSummary({
    required this.items,
    this.alwaysOpen = false,
    this.margin = EdgeInsets.zero,
    super.key,
  });

  final List<ShoppingItemRow> items;
  final bool alwaysOpen;

  /// Razmak oko kartice, samo kada se odeljak prikazuje.
  final EdgeInsetsGeometry margin;

  @override
  ConsumerState<StorePriceSummary> createState() => _StorePriceSummaryState();
}

class _StorePriceSummaryState extends ConsumerState<StorePriceSummary> {
  late Future<List<StoreBasketEstimate>> _estimate;
  late String _signature;
  bool _open = false;

  @override
  void initState() {
    super.initState();
    _signature = _itemsSignature(widget.items);
    _estimate = _load();
  }

  @override
  void didUpdateWidget(covariant StorePriceSummary oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = _itemsSignature(widget.items);
    if (next == _signature) return;
    _signature = next;
    _estimate = _load();
  }

  Future<List<StoreBasketEstimate>> _load() =>
      ref.read(storePriceRepositoryProvider).compare(widget.items);

  @override
  Widget build(BuildContext context) {
    ref.listen(storePriceRepositoryProvider, (_, repository) {
      if (mounted) setState(() => _estimate = repository.compare(widget.items));
    });
    if (widget.items.every((item) => item.isBought)) {
      return const SizedBox.shrink();
    }
    return FutureBuilder(
      future: _estimate,
      builder: (context, snapshot) {
        final estimates = snapshot.data ?? const <StoreBasketEstimate>[];
        if (snapshot.connectionState != ConnectionState.done ||
            snapshot.hasError ||
            estimates.isEmpty) {
          return const SizedBox.shrink();
        }
        final open = widget.alwaysOpen || _open;
        final card = TavliCard(
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.alwaysOpen)
                _OpenHeader(count: estimates.length)
              else
                _CollapsedHeader(
                  cheapest: estimates.first,
                  open: _open,
                  onTap: () => setState(() => _open = !_open),
                ),
              if (open) ...[
                for (final (i, estimate) in estimates.indexed)
                  _StoreRow(estimate: estimate, cheapest: i == 0),
                _SourceNote(estimates: estimates),
              ],
            ],
          ),
        );
        return Padding(padding: widget.margin, child: card);
      },
    );
  }
}

class _CollapsedHeader extends StatelessWidget {
  const _CollapsedHeader({
    required this.cheapest,
    required this.open,
    required this.onTap,
  });

  final StoreBasketEstimate cheapest;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Semantics(
      button: true,
      expanded: open,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(TavliRadius.card),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            TavliSpacing.medium,
            TavliSpacing.small,
            TavliSpacing.small,
            TavliSpacing.small,
          ),
          child: Row(
            spacing: TavliSpacing.small,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Cena korpe', style: theme.textTheme.titleMedium),
                    Text(
                      'Najjeftinije: ${storeName(cheapest)} · '
                      '${coverageText(cheapest)}',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Text(
                basketAmount(cheapest.subtotalInParas),
                softWrap: false,
                style: theme.textTheme.titleMedium,
              ),
              SizedBox.square(
                dimension: kMinInteractiveDimension,
                child: Center(
                  child: TavliIcon(
                    open ? TavliIcons.chevronUp : TavliIcons.chevronDown,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OpenHeader extends StatelessWidget {
  const _OpenHeader({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.all(TavliSpacing.medium),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text('Cena korpe', style: theme.textTheme.titleMedium),
          ),
          Text(
            storeCountText(count),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// Jedna prodavnica. Najjeftinija ima podlogu i ivicu od 2 px u boji teme,
/// da se vidi i u tamnim temama; reč „Najjeftinije“ nosi značenje i bez boje.
class _StoreRow extends StatelessWidget {
  const _StoreRow({required this.estimate, required this.cheapest});

  final StoreBasketEstimate estimate;
  final bool cheapest;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final ink = cheapest ? colors.onPrimaryContainer : colors.onSurface;
    final sub = cheapest ? colors.onPrimaryContainer : colors.onSurfaceVariant;
    final row = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: TavliSpacing.medium,
        vertical: TavliSpacing.small,
      ),
      child: Row(
        spacing: TavliSpacing.small,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  storeName(estimate),
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: ink,
                    fontWeight: cheapest ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
                Text.rich(
                  TextSpan(
                    children: [
                      if (cheapest)
                        TextSpan(
                          text: 'Najjeftinije',
                          style: TextStyle(
                            color: colors.primary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      if (cheapest) const TextSpan(text: ' · '),
                      TextSpan(text: coverageText(estimate)),
                    ],
                  ),
                  style: theme.textTheme.bodyMedium?.copyWith(color: sub),
                ),
              ],
            ),
          ),
          Text(
            basketAmount(estimate.subtotalInParas),
            softWrap: false,
            style: theme.textTheme.titleMedium?.copyWith(color: ink),
          ),
        ],
      ),
    );
    if (!cheapest) {
      return DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: colors.outlineVariant)),
        ),
        child: row,
      );
    }
    return Padding(
      padding: const EdgeInsets.all(TavliSpacing.small / 2),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.primaryContainer,
          border: Border.all(color: colors.primary, width: 2),
          borderRadius: BorderRadius.circular(TavliRadius.compact),
        ),
        child: row,
      ),
    );
  }
}

class _SourceNote extends StatelessWidget {
  const _SourceNote({required this.estimates});

  final List<StoreBasketEstimate> estimates;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final oldest = estimates
        .map((e) => e.priceDate)
        .reduce((a, b) => a.isBefore(b) ? a : b);
    final retrieved = estimates
        .map((e) => e.retrievedAt)
        .reduce((a, b) => a.isBefore(b) ? a : b);
    final hosts = {for (final e in estimates) e.source.host}.join(', ');
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: colors.outlineVariant)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(TavliSpacing.medium),
        child: Text(
          'Cene od ${serbianDate(oldest)} iz javnih cenovnika lanca, '
          'preuzeto ${serbianDate(retrieved)}, izvor: $hosts. '
          'U konkretnoj radnji cena može biti drugačija.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// Ime prodavnice: format lanca (npr. „Maxi“), a lanac kada format nema ime.
String storeName(StoreBasketEstimate estimate) {
  final format = estimate.format.trim();
  return format.isEmpty ? estimate.retailer : format;
}

/// „9 od 12 stavki“.
String coverageText(StoreBasketEstimate estimate) =>
    '${estimate.coveredCount} od ${estimate.itemCount} stavki';

/// „3 prodavnice“, „1 prodavnica“, „5 prodavnica“.
String storeCountText(int n) {
  final mod10 = n % 10;
  final mod100 = n % 100;
  final word = mod10 == 1 && mod100 != 11
      ? 'prodavnica'
      : mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)
      ? 'prodavnice'
      : 'prodavnica';
  return '$n $word';
}

/// „≈ 2.340 RSD“: zaokruženo na dinar, tačka za hiljade.
String basketAmount(int paras) {
  final dinars = (paras / 100).round();
  final digits = dinars.abs().toString();
  final buffer = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buffer.write('.');
    buffer.write(digits[i]);
  }
  return '≈ ${dinars < 0 ? '-' : ''}$buffer RSD';
}

/// „1. 12. 2026.“ (datum cenovnika i preuzimanja, UTC).
String serbianDate(DateTime date) =>
    '${date.day}. ${date.month}. ${date.year}.';

String _itemsSignature(List<ShoppingItemRow> items) => jsonEncode([
  for (final item in items)
    [item.id, item.name, item.quantity, item.unit, item.isBought],
]);
