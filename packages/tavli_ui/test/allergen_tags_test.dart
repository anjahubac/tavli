import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tavli_ui/tavli_ui.dart';

import 'content_test.dart' show pump;

void main() {
  group('TavliAllergenTags', () {
    testWidgets('svoj alergen u boji upozorenja, ostali neutralni', (
      tester,
    ) async {
      await pump(
        tester,
        const TavliAllergenTags(
          tags: [(label: 'Mleko', isOwn: true), (label: 'Jaja', isOwn: false)],
        ),
      );
      final context = tester.element(find.text('Mleko'));
      final warning = TavliStatusColors.of(context).warning;
      Color fill(String label) =>
          (tester
                      .widget<DecoratedBox>(
                        find
                            .ancestor(
                              of: find.text(label),
                              matching: find.byType(DecoratedBox),
                            )
                            .first,
                      )
                      .decoration
                  as BoxDecoration)
              .color!;
      expect(fill('Mleko'), warning.background);
      expect(fill('Jaja'), isNot(warning.background));
      expect(find.bySemanticsLabel('Mleko, tvoj alergen'), findsOneWidget);
      expect(tester.getSize(find.bySemanticsLabel('Jaja')).height, 28);
    });

    testWidgets('bez oznaka i napomene: nema poznatih alergena', (
      tester,
    ) async {
      await pump(tester, const TavliAllergenTags(tags: []));
      expect(find.text('Nema poznatih alergena'), findsOneWidget);
    });

    testWidgets('napomena zamenjuje „nema poznatih“', (tester) async {
      await pump(
        tester,
        const TavliAllergenTags(tags: [], note: 'Podaci nisu potpuni.'),
      );
      expect(find.text('Podaci nisu potpuni.'), findsOneWidget);
      expect(find.text('Nema poznatih alergena'), findsNothing);
    });
  });
}
