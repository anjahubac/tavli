import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tavli/account/auth_controller.dart';
import 'package:tavli/data/database.dart';
import 'package:tavli/data/store_price_repository.dart';
import 'package:tavli/domain/basket_comparison.dart';
import 'package:tavli/features/shopping/shopping_providers.dart';
import 'package:tavli/features/shopping/store_price_summary.dart';
import 'package:tavli_ui/tavli_ui.dart';

class _FakePrices extends StorePriceRepository {
  _FakePrices(this.result)
    : super(client: null, syncEngine: null, scope: noAccountScope);

  final Future<List<StoreBasketEstimate>> Function() result;

  @override
  Future<List<StoreBasketEstimate>> compare(List<ShoppingItemRow> items) =>
      result();
}

ShoppingItemRow _item(String id, {bool bought = false}) => ShoppingItemRow(
  id: id,
  listId: 'week',
  name: 'mleko $id',
  quantity: 1,
  unit: 'l',
  category: 'ostalo',
  isBought: bought,
  isManual: false,
  fromRecipeIdsJson: '[]',
  approximate: false,
);

StoreBasketEstimate _estimate(
  String format,
  int paras, {
  int covered = 2,
  int uncovered = 0,
}) => StoreBasketEstimate(
  retailer: 'Lanac',
  format: format,
  subtotalInParas: paras,
  covered: [
    BasketCoveredLine(
      name: 'mleko',
      packageCount: 1,
      packageQuantityMicros: 1000000,
      unit: BasketUnit.milliliter,
      lineIds: [for (var i = 0; i < covered; i++) 'l$i'],
    ),
  ],
  uncovered: [
    for (var i = 0; i < uncovered; i++)
      BasketLine(id: 'u$i', name: 'so', unit: BasketUnit.gram),
  ],
  priceDate: DateTime.utc(2026, 12, 3),
  retrievedAt: DateTime.utc(2026, 12, 2),
  source: Uri.parse('https://example.org/cene.csv'),
);

Future<void> _pump(
  WidgetTester tester,
  Future<List<StoreBasketEstimate>> Function() result, {
  List<ShoppingItemRow>? items,
  bool alwaysOpen = false,
  Brightness brightness = Brightness.light,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storePriceRepositoryProvider.overrideWithValue(_FakePrices(result)),
      ],
      child: MaterialApp(
        theme: buildTavliTheme(TavliMotif.bosiljak, brightness),
        home: Scaffold(
          body: ListView(
            children: [
              StorePriceSummary(
                items: items ?? [_item('a'), _item('b')],
                alwaysOpen: alwaysOpen,
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

void main() {
  final two = [
    _estimate('Maxi', 234000),
    _estimate('Europrom', 218000, covered: 1, uncovered: 1),
  ];

  testWidgets('dok se učitava, ništa se ne prikazuje', (tester) async {
    final pending = Completer<List<StoreBasketEstimate>>();
    await _pump(tester, () => pending.future);
    await tester.pump();
    expect(find.text('Cena korpe'), findsNothing);
    expect(find.textContaining('Učitavanje'), findsNothing);
    pending.complete(two);
    await tester.pumpAndSettle();
    expect(find.text('Cena korpe'), findsOneWidget);
  });

  testWidgets('bez mreže (greška) odeljak se sakriva, bez poruke o grešci', (
    tester,
  ) async {
    await _pump(tester, () => Future.error(Exception('offline')));
    await tester.pumpAndSettle();
    expect(find.text('Cena korpe'), findsNothing);
    expect(find.textContaining('ne mogu'), findsNothing);
    expect(find.textContaining('Pokušaj'), findsNothing);
  });

  testWidgets('bez procena odeljak se sakriva, bez broja stavki bez cene', (
    tester,
  ) async {
    await _pump(tester, () async => const []);
    await tester.pumpAndSettle();
    expect(find.text('Cena korpe'), findsNothing);
    expect(find.textContaining('bez potvrđene cene'), findsNothing);
  });

  testWidgets('sve kupljeno: odeljak se sakriva', (tester) async {
    await _pump(tester, () async => two, items: [_item('a', bought: true)]);
    await tester.pumpAndSettle();
    expect(find.text('Cena korpe'), findsNothing);
  });

  testWidgets(
    'telefon: sklopljen red sa najjeftinijom, dodir otvara poređenje',
    (tester) async {
      await _pump(tester, () async => two);
      await tester.pumpAndSettle();
      expect(find.text('Najjeftinije: Maxi · 2 od 2 stavki'), findsOneWidget);
      expect(find.text('≈ 2.340 RSD'), findsOneWidget);
      expect(find.text('Europrom'), findsNothing);

      await tester.tap(find.text('Cena korpe'));
      await tester.pumpAndSettle();
      expect(find.text('Europrom'), findsOneWidget);
      expect(find.text('≈ 2.180 RSD'), findsOneWidget);
      expect(
        find.textContaining(
          'Cene od 3. 12. 2026. iz javnih cenovnika lanca, preuzeto 2. 12. 2026., '
          'izvor: example.org.',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('računar: poređenje je stalno otvoreno', (tester) async {
    await _pump(tester, () async => two, alwaysOpen: true);
    await tester.pumpAndSettle();
    expect(find.text('2 prodavnice'), findsOneWidget);
    expect(find.text('Maxi'), findsOneWidget);
    expect(find.text('Europrom'), findsOneWidget);
    expect(find.text('1 od 2 stavki'), findsOneWidget);
  });

  testWidgets('tamna tema i dug naziv: red se ne preliva', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pump(
      tester,
      () async => [
        _estimate('Delhaize Serbia Shop&Go Express Novi Sad', 1241000),
        ...two,
      ],
      alwaysOpen: true,
      brightness: Brightness.dark,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('≈ 12.410 RSD'), findsOneWidget);
  });

  test('formati', () {
    expect(basketAmount(99), '≈ 1 RSD');
    expect(basketAmount(123456789), '≈ 1.234.568 RSD');
    expect(serbianDate(DateTime.utc(2026, 1, 9)), '9. 1. 2026.');
    expect(storeCountText(1), '1 prodavnica');
    expect(storeCountText(3), '3 prodavnice');
    expect(storeCountText(5), '5 prodavnica');
    expect(storeCountText(12), '12 prodavnica');
    expect(storeCountText(22), '22 prodavnice');
  });
}
