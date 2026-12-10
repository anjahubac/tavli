import 'dart:async';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavli/account/auth_controller.dart';
import 'package:tavli/data/database.dart';
import 'package:tavli/data/recipe_rating_repository.dart';
import 'package:tavli/sync/downloader.dart';
import 'package:tavli/sync/photo_sync.dart';
import 'package:tavli/sync/sync_engine.dart';
import 'package:tavli/sync/sync_remote.dart';
import 'package:tavli/sync/synced_writer.dart';
import 'package:tavli/sync/uploader.dart';

import '../helpers/fake_backend.dart';
import '../helpers/fake_photo_store.dart';
import '../helpers/fake_timers.dart';

void main() {
  late AppDatabase db;
  late FakeBackend backend;
  late AccountScope scope;
  late SyncedWriter writer;
  late FakeTimers timers;
  late SyncEngine engine;
  late List<SyncStatus> seen;
  var unauthorized = 0;
  var forbidden = 0;
  var refreshOk = true;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    backend = FakeBackend();
    timers = FakeTimers();
    unauthorized = 0;
    forbidden = 0;
    refreshOk = true;
    final s = await backend.auth.verifyCode('ana@mail.com', FakeServer.code);
    scope = AccountScope(
      userId: s.userId,
      householdId: backend.server.households[s.userId]!,
    );
    engine = SyncEngine(
      db: db,
      scope: scope,
      uploader: Uploader(
        db: db,
        remote: backend.sync,
        photos: backend.photos,
        photoStore: FakePhotoStore(),
        scope: scope,
        refreshSession: () async => refreshOk,
      ),
      timer: timers.call,
      onUnauthorized: () async => unauthorized++,
      onForbidden: () => engine.reconcileMembership(() async {
        forbidden++;
      }),
    );
    writer = SyncedWriter(db, accountId: scope.userId, onChange: engine.kick);
    seen = [];
    engine.watchStatus().listen(seen.add);
  });
  tearDown(() async {
    engine.stop();
    await pumpQueue();
    await db.close();
  });

  Future<void> addRecipe(String id) async {
    await db
        .into(db.recipes)
        .insertOnConflictUpdate(
          RecipesCompanion.insert(
            id: id,
            title: id,
            servings: 2,
            source: 'manual',
            ingredientsJson: '[]',
            stepsJson: '[]',
            createdAt: DateTime.utc(2026),
            updatedAt: DateTime.utc(2026),
            householdId: Value(scope.householdId),
          ),
        );
    await writer.upsert('recipe', id);
  }

  test('pokretanje šalje sve što čeka', () async {
    await addRecipe('a');
    timers.pending.clear(); // izmena pre pokretanja
    await engine.onStart();
    expect(backend.server.table('recipes').keys, ['a']);
    expect(engine.status, isA<AllSaved>());
    expect(seen.whereType<Sending>(), isNotEmpty);
  });

  test('prekinuto slanje (sending) ponovo čeka posle pokretanja', () async {
    await addRecipe('a');
    await db
        .update(db.syncOutbox)
        .write(const SyncOutboxCompanion(state: Value(OutboxState.sending)));
    await engine.onStart();
    expect(backend.server.table('recipes').keys, ['a']);
  });

  test('lokalna izmena: slanje posle 1 s pauze', () async {
    await addRecipe('a');
    await addRecipe('b');
    expect(timers.durations, [const Duration(seconds: 1)]);
    await pumpQueue();
    expect(engine.status, isA<Waiting>());
    expect(backend.server.table('recipes'), isEmpty);

    await timers.fire();
    expect(backend.server.table('recipes'), hasLength(2));
    // Each recipe is read first so catalog links on the server are kept.
    expect(backend.server.calls, [
      'fetch:recipe',
      'fetch:recipe',
      'upsert:recipes:2',
    ]);
    expect(engine.status, isA<AllSaved>());
  });

  test('bez mreže: "čeka slanje" i ponovo posle 5, 10, pa 30 s', () async {
    backend.server.offline = true;
    await addRecipe('a');
    await addRecipe('b');
    await timers.fire();
    expect(engine.status, isA<Waiting>());
    expect((engine.status as Waiting).count, 2);
    expect(timers.durations, [const Duration(seconds: 5)]);

    await timers.fire();
    expect(timers.durations, [const Duration(seconds: 10)]);
    await timers.fire();
    expect(timers.durations, [const Duration(seconds: 30)]);
    await timers.fire();
    expect(timers.durations, [const Duration(seconds: 30)]);

    backend.server.offline = false;
    await timers.fire();
    expect(engine.status, isA<AllSaved>());
    expect(timers.pending, isEmpty);
    expect(backend.server.table('recipes'), hasLength(2));
  });

  test('odbijena izmena ima prednost u prikazu', () async {
    backend.server.rejectIds.add('a');
    await addRecipe('a');
    await engine.push();
    expect(engine.status, isA<Rejected>());
    expect((engine.status as Rejected).count, 1);
    backend.server.offline = true;
    await addRecipe('b');
    await timers.fire();
    expect(engine.status, isA<Rejected>());
  });

  test('povratak u aplikaciju šalje', () async {
    await addRecipe('a');
    timers.pending.clear();
    await engine.onResume();
    expect(backend.server.table('recipes').keys, ['a']);
  });

  test('odbijena sesija i posle obnove: javlja kontroleru', () async {
    refreshOk = false;
    await addRecipe('a');
    backend.server.failures.addAll(const [
      UnauthorizedSyncError(),
      UnauthorizedSyncError(),
    ]);
    await timers.fire();
    expect(unauthorized, 1);
    expect(backend.server.table('recipes'), isEmpty);
  });

  test(
    'permission denial rechecks membership after the upload stops',
    () async {
      await addRecipe('a');
      backend.server.failures.addAll(const [
        PermanentSyncError('42501'),
        PermanentSyncError('42501'),
      ]);
      await timers.fire();
      expect(forbidden, 1);
      expect(backend.server.table('recipes'), isEmpty);
      expect(engine.status, isA<Rejected>());
    },
  );

  test('stop gasi tajmere i slanje', () async {
    await addRecipe('a');
    engine.stop();
    expect(timers.pending, isEmpty);
    await engine.push();
    expect(backend.server.table('recipes'), isEmpty);
  });

  group('odbijanje zbog prava', () {
    late SyncEngine guarded;
    late Completer<void> checkDone;
    var checks = 0;

    setUp(() {
      checks = 0;
      checkDone = Completer<void>();
      guarded = SyncEngine(
        db: db,
        scope: scope,
        uploader: Uploader(
          db: db,
          remote: backend.sync,
          photos: backend.photos,
          photoStore: FakePhotoStore(),
          scope: scope,
          refreshSession: () async => refreshOk,
        ),
        timer: timers.call,
        onUnauthorized: () async => unauthorized++,
        onForbidden: () {
          checks++;
          return checkDone.future;
        },
      );
    });
    tearDown(() {
      if (!checkDone.isCompleted) checkDone.complete();
      guarded.stop();
    });

    /// The user was removed: RLS denies writes into the old household.
    void removeFromHousehold() {
      backend.server.enforceMembership = true;
      backend.server.households[scope.userId] = 'new-home';
    }

    test('odbijanje tokom provere zakazuje jednu dodatnu proveru', () async {
      await addRecipe('a');
      await addRecipe('b');
      removeFromHousehold();
      await guarded.push();
      await pumpQueue();
      expect(checks, 1);
      expect(unauthorized, 0);

      // A second denial while the check runs does not start another one.
      await addRecipe('c');
      await guarded.push();
      await pumpQueue();
      expect(checks, 1);

      // Multiple denials in the gap before membership reconciliation starts
      // must coalesce into one follow-up check, not disappear.
      await addRecipe('c2');
      await guarded.push();
      await pumpQueue();
      expect(checks, 1);

      checkDone.complete();
      await pumpQueue();
      expect(checks, 2);
      checkDone = Completer<void>();
      await addRecipe('d');
      await guarded.push();
      await pumpQueue();
      expect(checks, 3);
    });

    test(
      'privremena, offline, 401 i druge trajne greške ne pokreću proveru',
      () async {
        await addRecipe('a');
        backend.server.failures.add(const TransientSyncError('503'));
        await guarded.push();
        backend.server.offline = true;
        await guarded.push();
        backend.server.offline = false;
        refreshOk = false;
        backend.server.failures.addAll(const [
          UnauthorizedSyncError(),
          UnauthorizedSyncError(),
        ]);
        await guarded.push();
        refreshOk = true;
        await addRecipe('los');
        backend.server.rejectIds.add('los');
        await guarded.push();
        await pumpQueue();
        expect(checks, 0);
        expect(unauthorized, 1);
      },
    );

    test('posle stop-a se provera ne pokreće', () async {
      await addRecipe('a');
      removeFromHousehold();
      await guarded.push();
      // Sign-out lands between the denial and the scheduled check.
      guarded.stop();
      await pumpQueue();
      expect(checks, 0);
    });

    test(
      'greška u proveri ne izlazi van engine-a i ne blokira sledeću',
      () async {
        var failing = 0;
        final throwing = SyncEngine(
          db: db,
          scope: scope,
          uploader: Uploader(
            db: db,
            remote: backend.sync,
            photos: backend.photos,
            photoStore: FakePhotoStore(),
            scope: scope,
            refreshSession: () async => true,
          ),
          timer: timers.call,
          onForbidden: () async {
            failing++;
            throw StateError('nalog');
          },
        );
        addTearDown(throwing.stop);
        await addRecipe('a');
        removeFromHousehold();
        await throwing.push();
        await pumpQueue();
        await addRecipe('b');
        await throwing.push();
        await pumpQueue();
        expect(failing, 2);
      },
    );

    test('odbijanje čeka završetak tekuće provere članstva', () async {
      await addRecipe('a');
      removeFromHousehold();
      final push = guarded.push();
      final finish = Completer<void>();
      final check = guarded.reconcileMembership(() => finish.future);
      await push;
      await pumpQueue();
      expect(checks, 0);

      finish.complete();
      await check;
      await pumpQueue();
      expect(checks, 1);
    });
  });

  group('preuzimanje', () {
    late SyncEngine full;
    late List<SyncPhase?> phases;
    Future<void> Function()? afterPull;
    var now = DateTime.utc(2026, 11, 1, 12);

    setUp(() async {
      now = DateTime.utc(2026, 11, 1, 12);
      afterPull = null;
      await db
          .into(db.accounts)
          .insert(
            AccountsCompanion.insert(
              userId: scope.userId,
              email: 'ana@mail.com',
              householdId: scope.householdId,
              householdName: 'Moje domaćinstvo',
              role: 'owner',
              createdAt: now,
            ),
          );
      full = SyncEngine(
        db: db,
        scope: scope,
        uploader: Uploader(
          db: db,
          remote: backend.sync,
          photos: backend.photos,
          photoStore: FakePhotoStore(),
          scope: scope,
          refreshSession: () async => true,
        ),
        downloader: Downloader(db: db, remote: backend.sync, scope: scope),
        photoSync: PhotoSync(
          db: db,
          remote: backend.photos,
          store: FakePhotoStore(),
          scope: scope,
        ),
        timer: timers.call,
        clock: () => now,
        afterPull: () async => afterPull?.call(),
      );
      writer = SyncedWriter(db, accountId: scope.userId, onChange: full.kick);
      phases = [];
      full.watchPhase().listen(phases.add);
      backend.server.upsert('pantry_items', [
        {
          'id': 'o1',
          'household_id': scope.householdId,
          'name': 'so',
          'category': 'ostalo',
          'added_at': '2026-10-30T10:00:00.000Z',
        },
      ], 'id');
    });
    tearDown(() => full.stop());

    test(
      'rating upload completes and refreshes the household summary',
      () async {
        await addRecipe('rated');
        final ratings = RecipeRatingRepository(
          db,
          writer: writer,
          scope: scope,
        );
        await ratings.save(recipeId: 'rated', stars: 4);

        await full.push().timeout(const Duration(seconds: 5));

        expect(backend.server.table('ratings'), hasLength(1));
        final summary = await ratings.watchHouseholdSummary('rated').first;
        expect(summary?.averageStars, 4);
        expect(summary?.ratingCount, 1);
        expect(full.status, isA<AllSaved>());
      },
    );

    Future<AccountRow> account() => db.select(db.accounts).getSingle();

    test('posle prijave: prvo slanje, pa celo preuzimanje', () async {
      await addRecipe('a');
      timers.pending.clear();
      backend.server.calls.clear();
      await full.onStart();
      expect(backend.server.calls.take(2), [
        'fetch:recipe',
        'upsert:recipes:1',
      ]);
      expect(backend.server.calls, contains('fetch:pantry_items'));
      expect(
        backend.server.calls.indexOf('upsert:recipes:1'),
        lessThan(backend.server.calls.indexOf('fetch:recipes')),
      );
      expect(await db.select(db.pantryItems).get(), hasLength(1));
      expect(phases, [null, SyncPhase.downloading, null]);
      final a = await account();
      expect(a.initialDownloadDone, isTrue);
      expect(a.lastPullAt!.isAtSameMomentAs(now), isTrue);
    });

    test('kasnije pokretanje: bez trake "Preuzimam…"', () async {
      await full.onStart();
      phases.clear();
      await full.onStart();
      expect(phases, isEmpty);
    });

    test(
      'posle preuzimanja poziva afterPull, kad su redovi već upisani',
      () async {
        var after = 0;
        final engine2 = SyncEngine(
          db: db,
          scope: scope,
          uploader: Uploader(
            db: db,
            remote: backend.sync,
            photos: backend.photos,
            photoStore: FakePhotoStore(),
            scope: scope,
            refreshSession: () async => true,
          ),
          downloader: Downloader(db: db, remote: backend.sync, scope: scope),
          timer: timers.call,
          clock: () => now,
          afterPull: () async {
            expect(await db.select(db.pantryItems).get(), hasLength(1));
            after++;
          },
        );
        addTearDown(engine2.stop);
        await engine2.pull();
        expect(after, 1);
      },
    );

    test(
      'provera članstva čeka preuzimanje i pauzira sinhronizaciju',
      () async {
        final pulling = Completer<void>();
        final finishPull = Completer<void>();
        afterPull = () {
          pulling.complete();
          return finishPull.future;
        };
        final pull = full.pull();
        await pulling.future;

        final checking = Completer<void>();
        final finishCheck = Completer<void>();
        final check = full.reconcileMembership(() {
          checking.complete();
          return finishCheck.future;
        });
        try {
          await pumpQueue();
          expect(checking.isCompleted, isFalse);
          finishPull.complete();
          await checking.future;

          backend.server.calls.clear();
          await addRecipe('during-check');
          await full.push();
          await full.pull();
          expect(backend.server.calls, isEmpty);
        } finally {
          if (!finishPull.isCompleted) finishPull.complete();
          finishCheck.complete();
          await pull;
          await check;
        }

        await full.push();
        expect(backend.server.calls, ['fetch:recipe', 'upsert:recipes:1']);
      },
    );

    test(
      'a realtime pull follows a pull that already read the changed table',
      () async {
        final firstApplied = Completer<void>();
        final releaseFirst = Completer<void>();
        afterPull = () async {
          if (firstApplied.isCompleted) return;
          firstApplied.complete();
          await releaseFirst.future;
        };

        final first = full.pull();
        await firstApplied.future;
        backend.server.upsert('pantry_items', [
          {
            'id': 'o2',
            'household_id': scope.householdId,
            'name': 'biber',
            'category': 'ostalo',
            'added_at': '2026-10-30T10:00:00.000Z',
          },
        ], 'id');
        final following = full.pullAfterCurrent();
        expect(await db.select(db.pantryItems).get(), hasLength(1));
        releaseFirst.complete();
        await Future.wait([first, following]);
        expect(await db.select(db.pantryItems).get(), hasLength(2));
      },
    );

    test(
      'realtime pull reports transient download failures for retry',
      () async {
        backend.server.failures.add(const TransientSyncError('503'));
        expect(await full.pullAfterCurrent(), PullOutcome.retryableFailure);
        expect((await account()).lastPullAt, isNull);

        backend.server.failures.add(const PermanentSyncError('403'));
        expect(await full.pullAfterCurrent(), PullOutcome.settled);
        expect((await account()).lastPullAt, isNull);

        expect(await full.pullAfterCurrent(), PullOutcome.settled);
        expect((await account()).lastPullAt, isNotNull);
      },
    );

    test('povratak u aplikaciju preuzima tek posle 15 minuta', () async {
      await full.onStart();
      backend.server.calls.clear();
      now = now.add(const Duration(minutes: 14));
      await full.onResume();
      expect(backend.server.calls.where((c) => c.startsWith('fetch')), isEmpty);
      now = now.add(const Duration(minutes: 1));
      await full.onResume();
      expect(backend.server.calls, contains('fetch:recipes'));
    });

    test(
      'bez mreže: preuzimanje ne javlja grešku, nastavlja se kasnije',
      () async {
        backend.server.offline = true;
        await full.onStart();
        expect(phases.last, isNull);
        expect((await account()).initialDownloadDone, isFalse);
        backend.server.offline = false;
        await full.onStart();
        expect((await account()).initialDownloadDone, isTrue);
      },
    );
  });
}
