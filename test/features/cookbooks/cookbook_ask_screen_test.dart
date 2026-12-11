import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tavli/data/cookbook_repository.dart';
import 'package:tavli/domain/cookbook.dart';
import 'package:tavli/features/cookbooks/cookbook_providers.dart';

import '../../helpers/fake_cookbooks.dart';
import '../../helpers/test_app.dart';

const _recipeAnswer = CookbookAnswer(
  content:
      'Prebranac: 1 kg pasulja, 3 glavice crnog luka, ulje, aleva paprika. '
      'Pasulj skuvati, luk propržiti, sve složiti u tepsiju i zapeći.',
  sources: [
    CookbookSource(bookId: 'b-ready', title: 'Velika kuvarica', page: 10),
    CookbookSource(bookId: 'b-ready', title: 'Velika kuvarica', page: 31),
  ],
);

const _answer = CookbookAnswer(
  content: 'Pasulj se kuva sat i po na tihoj vatri.',
  sources: [
    CookbookSource(bookId: 'b-ready', title: 'Velika kuvarica', page: 10),
    CookbookSource(bookId: 'b-ready', title: 'Velika kuvarica', page: 31),
  ],
);

void main() {
  late FakeCookbookRepository repo;

  Future<TestApp> open(
    WidgetTester tester, {
    List<Cookbook> books = const [readyBook],
    Size size = phone,
    List<(int, String, Map<String, List<String>>)> ai = const [],
  }) async {
    repo = FakeCookbookRepository(books: books);
    return pumpTavli(
      tester,
      location: '/recipes/cookbooks/ask',
      size: size,
      ai: ai,
      overrides: [cookbookRepositoryProvider.overrideWithValue(repo)],
    );
  }

  Future<void> ask(WidgetTester tester, String question) async {
    await tester.enterText(textField('Pitanje'), question);
    await tester.pump();
    await tapButton(tester, 'Pitaj');
  }

  testTavli('odgovor se prikazuje sa knjigom i stranicom', (tester) async {
    await open(tester);
    repo.answer = _answer;
    await ask(tester, 'Koliko se kuva pasulj?');

    expect(repo.questions, [
      (question: 'Koliko se kuva pasulj?', bookId: null),
    ]);
    expect(
      find.text('Pasulj se kuva sat i po na tihoj vatri.'),
      findsOneWidget,
    );
    expect(find.text('Velika kuvarica, str. 10'), findsOneWidget);
    expect(find.text('Velika kuvarica, str. 31'), findsOneWidget);
  });

  testTavli('prazno pitanje ne može da se pošalje', (tester) async {
    await open(tester);
    expect(tester.widget<ButtonStyleButton>(button('Pitaj')).enabled, isFalse);
    await tester.enterText(textField('Pitanje'), '   ');
    await tester.pump();
    expect(tester.widget<ButtonStyleButton>(button('Pitaj')).enabled, isFalse);
  });

  testTavli('nema odgovora: jasna poruka, bez izvora i bez čuvanja', (
    tester,
  ) async {
    await open(tester);
    await ask(tester, 'Nešto što nije u knjigama');

    expect(find.text('Nema odgovora u tvojim knjigama.'), findsOneWidget);
    expect(find.textContaining('str.'), findsNothing);
    expect(find.text('Sačuvaj kao recept'), findsNothing);
  });

  testTavli('greške imaju svoje poruke i pitanje ostaje u polju', (
    tester,
  ) async {
    await open(tester);
    final cases = <CookbookFailure, String>{
      const CookbookQuotaExceeded(Duration(minutes: 1)):
          'Limit je trenutno potrošen. Pokušaj malo kasnije.',
      const CookbookOffline():
          'Nema veze sa internetom. Knjige i pitanja rade samo uz mrežu.',
      const CookbookServerError():
          'Nešto nije u redu sa serverom. Pokušaj ponovo.',
    };
    for (final MapEntry(:key, :value) in cases.entries) {
      repo.failure = key;
      await ask(tester, 'Pitanje');
      expect(find.text(value), findsOneWidget, reason: key.toString());
    }
    expect(find.text('Pitanje'), findsWidgets);
    expect(
      tester.widget<TextField>(textField('Pitanje')).controller!.text,
      'Pitanje',
    );
  });

  testTavli('izbor knjige se šalje; ponuđene su samo spremne knjige', (
    tester,
  ) async {
    await open(
      tester,
      books: const [
        readyBook,
        Cookbook(
          id: 'p',
          title: 'Torte',
          filename: 't.pdf',
          status: CookbookStatus.processing,
          pages: 10,
          nextPage: 2,
        ),
      ],
    );
    await tester.tap(find.byType(DropdownButton<String?>));
    await tester.pumpAndSettle();
    expect(find.text('Torte'), findsNothing);
    await tester.tap(find.text('Velika kuvarica').last);
    await tester.pumpAndSettle();

    await ask(tester, 'Kako se kuva pasulj?');
    expect(repo.questions.single.bookId, 'b-ready');
  });

  testTavli('čuvanje kao recept: AI izvlači recept, izvor je posebno polje', (
    tester,
  ) async {
    final app = await open(
      tester,
      ai: [
        aiAnswer({
          ...recipeJson('Prebranac', servings: 4),
          'steps': ['Pasulj skuvati.', 'Zapeći u rerni.'],
          'meals': ['lunch'],
          'weight': 'hearty',
          'dishKind': 'cooked',
        }),
      ],
    );
    repo.answer = _recipeAnswer;
    await ask(tester, 'Kako se pravi prebranac?');
    await tapButton(tester, 'Sačuvaj kao recept');

    final prompt = app.adapter.requests.single.data.toString();
    expect(prompt, contains("the user's own cookbook"));
    expect(prompt, contains('Kako se pravi prebranac?'));
    expect(prompt, contains('1 kg pasulja'));
    expect(find.text('Prebranac'), findsOneWidget);
    expect(
      find.text('Izvor: Velika kuvarica, str. 10, str. 31'),
      findsOneWidget,
    );
    expect(find.text('Zapeći u rerni.'), findsOneWidget);
    expect(await app.titles(), isEmpty);

    await tapButton(tester, 'Sačuvaj');

    final row = (await app.db.select(app.db.recipes).get()).single;
    expect(row.title, 'Prebranac');
    expect(row.sourceNote, 'Velika kuvarica, str. 10, str. 31');
    expect(row.stepsJson, isNot(contains('Izvor')));
    expect(row.mealTypesJson, contains('lunch'));
    expect(row.dishKind, 'cooked');
    expect(find.text('Recept je sačuvan.'), findsOneWidget);
    expect(recipeHeading('Prebranac'), findsOneWidget);
    expect(
      find.text('Izvor: Velika kuvarica, str. 10, str. 31'),
      findsOneWidget,
    );
  });

  testTavli('odgovor bez recepta nudi ručni unos sa izvorom', (tester) async {
    final app = await open(
      tester,
      ai: [
        aiAnswer({'error': 'not_a_recipe'}),
      ],
    );
    repo.answer = _answer;
    await ask(tester, 'Koliko se kuva pasulj?');
    await tapButton(tester, 'Sačuvaj kao recept');

    expect(
      find.text('U ovom odgovoru nema celog recepta. Možeš ga uneti ručno.'),
      findsOneWidget,
    );
    expect(find.text('Pokušaj ponovo'), findsNothing);
    await tapButton(tester, 'Unesi ručno');

    expect(find.text('Novi recept'), findsWidgets);
    final steps = tester
        .widget<TextField>(textField('Koraci pripreme (jedan po redu)'))
        .controller!
        .text;
    expect(steps, 'Pasulj se kuva sat i po na tihoj vatri.');
    expect(steps, isNot(contains('Izvor')));
    expect(await app.titles(), isEmpty);
  });

  testTavli('odbaci vraća na odgovor, bez čuvanja', (tester) async {
    final app = await open(tester, ai: [aiAnswer(recipeJson('Prebranac'))]);
    repo.answer = _recipeAnswer;
    await ask(tester, 'Kako se pravi prebranac?');
    await tapButton(tester, 'Sačuvaj kao recept');
    await tapButton(tester, 'Odbaci');

    expect(find.text('Sačuvaj kao recept'), findsOneWidget);
    expect(await app.titles(), isEmpty);
  });

  testTavli('odgovor samo iz sačuvanih recepata nema čuvanje', (tester) async {
    await open(tester);
    repo.answer = const CookbookAnswer(
      content: 'Prebranac iz tvojih recepata.',
      sources: [
        CookbookSource(
          bookId: 'r1',
          title: 'Prebranac',
          page: 0,
          recipeId: 'r1',
        ),
      ],
    );
    await ask(tester, 'Prebranac?');
    expect(find.text('Sačuvaj kao recept'), findsNothing);
  });

  testTavli('veliki odgovor na širokom ekranu staje bez greške', (
    tester,
  ) async {
    await open(tester, size: wide);
    repo.answer = CookbookAnswer(
      content: List.filled(80, 'Pasulj se kuva dugo.').join(' '),
      sources: const [
        CookbookSource(bookId: 'b-ready', title: 'Velika kuvarica', page: 10),
      ],
    );
    await ask(tester, 'Pitanje');
    expect(tester.takeException(), isNull);
  });
}
