import 'dart:async';

import 'package:drift/drift.dart';

import '../account/auth_controller.dart';
import '../data/database.dart';
import '../data/food_catalog_reader.dart';
import '../domain/food_matcher.dart';
import 'catalog_status.dart';
import 'downloader.dart';
import 'legacy_mover.dart';
import 'photo_sync.dart';
import 'sync_remote.dart';
import 'synced_writer.dart';
import 'uploader.dart';

/// Stanje čuvanja u nalogu (FR-018), prikazano u "Profilu".
sealed class SyncStatus {
  const SyncStatus();
}

class AllSaved extends SyncStatus {
  const AllSaved();
}

class Sending extends SyncStatus {
  const Sending();
}

class Waiting extends SyncStatus {
  const Waiting(this.count);

  final int count;
}

/// Neke izmene je server trajno odbio (ima prednost u prikazu).
class Rejected extends SyncStatus {
  const Rejected(this.count);

  final int count;
}

/// Duži posao posle prijave: prebacivanje starih podataka, preuzimanje.
enum SyncPhase { moving, downloading }

/// Whether a pull needs another attempt after a transient sync error.
enum PullOutcome { settled, retryableFailure }

typedef TimerFactory = Timer Function(Duration, void Function());

/// Raspored slanja i preuzimanja za jedan prijavljen nalog (research R13).
/// Slanje: posle prijave, pokretanja, povratka u aplikaciju i svake lokalne
/// izmene (1 s pauze), a bez mreže ponovo posle 5 s, 10 s, pa na 30 s.
/// Preuzimanje (posle slanja): posle prijave i pokretanja, a pri povratku u
/// aplikaciju samo ako je prošlo bar [pullEvery].
class SyncEngine {
  SyncEngine({
    required this._db,
    required this._scope,
    required this._uploader,
    this._downloader,
    this._photoSync,
    this._legacyMover,
    this.onUnauthorized,
    this.onForbidden,
    this.refreshSession,
    this.afterPull,
    TimerFactory? timer,
    DateTime Function()? clock,
    this.debounce = const Duration(seconds: 1),
    this.pullEvery = const Duration(minutes: 15),
  }) : _timer = timer ?? Timer.new,
       _clock = clock ?? DateTime.now;

  final AppDatabase _db;
  final AccountScope _scope;
  final Uploader _uploader;
  final Downloader? _downloader;
  final PhotoSync? _photoSync;
  final LegacyMover? _legacyMover;
  final TimerFactory _timer;
  final DateTime Function() _clock;
  final Duration debounce;
  final Duration pullEvery;

  /// Obnavlja sesiju posle 401 pri preuzimanju; false kad je odbijena.
  final Future<bool> Function()? refreshSession;

  /// Sesija je odbijena i posle obnove: nazad na prijavu.
  final Future<void> Function()? onUnauthorized;

  /// The server denied a write by RLS or Storage policy: the account may have
  /// lost access (e.g. removed from the household), so membership is checked
  /// again. Called at most once at a time and never during a membership check.
  final Future<void> Function()? onForbidden;

  /// Posle svakog uspešnog preuzimanja: lokalne projekcije koje zavise od
  /// više tabela (npr. oznaka „skuvano“ iz zapisa kuvanja).
  final Future<void> Function()? afterPull;

  static const backoff = [
    Duration(seconds: 5),
    Duration(seconds: 10),
    Duration(seconds: 30),
  ];

  final _status = StreamController<SyncStatus>.broadcast();
  final _phase = StreamController<SyncPhase?>.broadcast();
  final _moved = StreamController<int>.broadcast();

  /// Prebačeni stari podaci su stigli na server (broj zapisa): tada se
  /// prikazuje "Tvoji recepti i liste su sačuvani u nalogu.".
  Stream<int> get movedSaved => _moved.stream;

  /// Kao [movedSaved], ali i događaj koji se desio pre pretplate.
  Stream<int> watchMovedSaved() async* {
    if (_movedSent case final n?) yield n;
    yield* _moved.stream;
  }

  var _movedWaiting = 0;
  int? _movedSent;
  SyncStatus _current = const AllSaved();
  SyncPhase? _currentPhase;

  Timer? _debounceTimer;
  Timer? _retryTimer;
  var _failures = 0;
  var _running = false;
  var _again = false;
  var _stopped = false;
  Future<void>? _inFlight;

  SyncStatus get status => _current;
  SyncPhase? get phase => _currentPhase;

  /// Trenutno stanje pa promene.
  Stream<SyncStatus> watchStatus() async* {
    yield _current;
    yield* _status.stream;
  }

  Stream<SyncPhase?> watchPhase() async* {
    yield _currentPhase;
    yield* _phase.stream;
  }

  /// Posle prijave ili pokretanja aplikacije: slanje pa preuzimanje.
  Future<void> onStart() => _startup = _start();
  Future<void>? _startup;

  Future<void> _start() async {
    // Slanje prekinuto gašenjem aplikacije: te izmene opet čekaju.
    await (_db.update(_db.syncOutbox)..where(
          (t) =>
              t.accountId.equals(_scope.userId) &
              t.state.equals(OutboxState.sending),
        ))
        .write(const SyncOutboxCompanion(state: Value(OutboxState.pending)));
    await _moveLegacy();
    await push();
    await pull();
  }

  /// Pre prvog preuzimanja: podaci od pre naloga prelaze u nalog.
  Future<void> _moveLegacy() async {
    final mover = _legacyMover;
    if (mover == null || _stopped || !await mover.needsMove()) return;
    setPhase(SyncPhase.moving);
    try {
      _movedWaiting = await mover.moveIfNeeded(_scope);
    } finally {
      setPhase(null);
    }
  }

  /// Povratak u aplikaciju.
  Future<void> onResume() async {
    await push();
    final account = await _account();
    final last = account?.lastPullAt;
    if (last == null || _clock().difference(last) >= pullEvery) await pull();
  }

  Future<AccountRow?> _account() => (_db.select(
    _db.accounts,
  )..where((t) => t.userId.equals(_scope.userId))).getSingleOrNull();

  Completer<void>? _pullFinished;
  var _pullDeferred = 0;

  /// Broj redova koje poslednje preuzimanje nije moglo da primeni (0 = sve
  /// je primenjeno). Odvojeno od `lastPullAt`, koji beleži da je preuzimanje
  /// prošlo do kraja.
  int get pullDeferred => _pullDeferred;

  Completer<void>? _membershipCheck;

  /// Waits for old-scope work and suspends sync during server reconciliation.
  Future<T> reconcileMembership<T>(Future<T> Function() action) async {
    if (_membershipCheck != null) {
      throw StateError('Membership check in progress');
    }
    final finished = _membershipCheck = Completer<void>();
    try {
      await _inFlight;
      await _pullFinished?.future;
      return await action();
    } finally {
      _membershipCheck = null;
      finished.complete();
      kick();
    }
  }

  /// Matcher za aktivni nalog koristi poslednji sačuvani ishod i bez mreže.
  Future<FoodMatcher> catalogMatcher({bool catalogJustPulled = false}) =>
      _db.transaction(() async {
        final account = await _account();
        if (_stopped ||
            account?.householdId != _scope.householdId ||
            (!catalogJustPulled && account?.initialDownloadDone != true)) {
          return AliasFoodMatcher(const []);
        }
        final status = CatalogStatus.values.asNameMap()[account?.catalogStatus];
        if (status == null) return AliasFoodMatcher(const []);
        return FoodCatalogReader(_db).matcherFor(
          FoodLookupScope(householdId: _scope.householdId),
          status: status,
        );
      });

  /// A Realtime check may arrive after an ongoing pull read the changed table.
  Future<PullOutcome> pullAfterCurrent() async {
    await _startup;
    while (!_stopped) {
      final underway = _membershipCheck?.future ?? _pullFinished?.future;
      if (underway == null) return pull();
      await underway;
    }
    return PullOutcome.settled;
  }

  /// Preuzima izmene sa servera (prvi put sve, uz traku "Preuzimam…").
  Future<PullOutcome> pull() async {
    final downloader = _downloader;
    if (_stopped ||
        _membershipCheck != null ||
        downloader == null ||
        _pullFinished != null) {
      return PullOutcome.settled;
    }
    final finished = _pullFinished = Completer<void>();
    var adoptedWeek = false;
    var outcome = PullOutcome.settled;
    try {
      // Prevezivanje lokalnih redova i slanje njihovog starog ID-ja ne smeju
      // da teku istovremeno.
      if (_running) await _inFlight;
      if (_stopped) return PullOutcome.settled;
      final first = !((await _account())?.initialDownloadDone ?? false);
      if (first) setPhase(SyncPhase.downloading);
      final result = await _download(downloader);
      adoptedWeek = result.adoptedWeek;
      if (_stopped) return PullOutcome.settled;
      await (_db.update(_db.accounts)..where(
            (t) =>
                t.userId.equals(_scope.userId) &
                t.householdId.equals(_scope.householdId),
          ))
          .write(AccountsCompanion(catalogStatus: Value(result.catalog.name)));
      if (_stopped) return PullOutcome.settled;
      await afterPull?.call();
      // Preuzimanje je stiglo do kraja i kad je neki red odložen: taj red
      // ostaje ispred sačuvane pozicije i ponovo se pokušava pri sledećem
      // preuzimanju, bez trake "Preuzimam…" i bez preuzimanja pri svakom
      // povratku u aplikaciju.
      _pullDeferred = result.deferred;
      await (_db.update(
        _db.accounts,
      )..where((t) => t.userId.equals(_scope.userId))).write(
        AccountsCompanion(
          initialDownloadDone: const Value(true),
          lastPullAt: Value(_clock()),
        ),
      );
      setPhase(null);
      // Recepti su već upotrebljivi; slike stižu posle.
      await _photoSync?.fetchMissing();
    } on UnauthorizedSyncError {
      setPhase(null);
      if (!_stopped) await onUnauthorized?.call();
    } on TransientSyncError {
      // Nastavlja se od sačuvane pozicije.
      setPhase(null);
      outcome = PullOutcome.retryableFailure;
    } on PermanentSyncError {
      setPhase(null);
    } finally {
      _pullFinished = null;
      finished.complete();
      if (!_stopped) await refreshStatus();
    }
    if (adoptedWeek && !_stopped) await push();
    return _stopped ? PullOutcome.settled : outcome;
  }

  Future<({int deferred, bool adoptedWeek, CatalogStatus catalog})> _download(
    Downloader downloader,
  ) async {
    try {
      return await downloader.run();
    } on UnauthorizedSyncError {
      if (!(await refreshSession?.call() ?? false)) rethrow;
      return downloader.run();
    }
  }

  /// Zona u kojoj je engine napravljen. [kick] se zove iz drift
  /// transakcije, a tajmeri i upiti ne smeju da ostanu u njenoj zoni.
  final Zone _zone = Zone.current;

  /// Posle lokalne izmene: šalje se posle kratke pauze (spaja više izmena).
  void kick() => _zone.run(() {
    if (_stopped) return;
    _debounceTimer?.cancel();
    _debounceTimer = _timer(debounce, () => unawaited(push()));
    unawaited(refreshStatus());
  });

  /// Šalje sve što čeka. Ako slanje već traje, ponavlja se posle njega.
  Future<void> push() {
    if (_stopped || _membershipCheck != null) return Future.value();
    final pullFinished = _pullFinished;
    if (pullFinished != null) return pullFinished.future.then((_) => push());
    if (_running) {
      _again = true;
      return _inFlight ?? Future.value();
    }
    return _inFlight = _push();
  }

  Future<void> _push() async {
    _running = true;
    _retryTimer?.cancel();
    var refreshRatings = false;
    try {
      do {
        _again = false;
        final ratingChanges = await _hasRatingChanges();
        if (await _waitingCount() > 0) _emit(const Sending());
        final result = await _uploader.run();
        if (_stopped) return;
        if (result.forbidden) _checkAccess();
        if (result.unauthorized) {
          await onUnauthorized?.call();
          return;
        }
        if (result.offline) {
          _scheduleRetry();
          return;
        }
        refreshRatings |= ratingChanges;
        _failures = 0;
        if (await _hasPostponedPhotos()) _scheduleRetry();
        if (_movedWaiting > 0 && await _waitingCount() == 0) {
          _movedSent = _movedWaiting;
          _moved.add(_movedWaiting);
          _movedWaiting = 0;
        }
      } while (_again && !_stopped);
    } finally {
      _running = false;
      if (!_stopped) await refreshStatus();
    }
    // Pull waits for an active upload, so release the upload slot first.
    if (refreshRatings) await pull();
  }

  var _accessCheck = false;
  var _accessCheckPending = false;

  /// Runs [onForbidden] outside the upload: the membership check waits for the
  /// active upload, so awaiting it here would deadlock.
  void _checkAccess() {
    final check = onForbidden;
    if (check == null || _stopped) return;
    if (_accessCheck) {
      _accessCheckPending = true;
      return;
    }
    _accessCheck = true;
    _zone.run(
      () => unawaited(
        Future(() async {
          try {
            // An upload can be denied while reconciliation waits for it.
            await _membershipCheck?.future;
            // The engine may have stopped (sign-out, household switch)
            // between the denial and this callback.
            if (!_stopped) await check();
          } on Object {
            // Nothing is logged: the error may carry account details.
          } finally {
            _accessCheck = false;
            final recheck = _accessCheckPending;
            _accessCheckPending = false;
            if (recheck && !_stopped) _checkAccess();
          }
        }),
      ),
    );
  }

  void _scheduleRetry() {
    final wait = backoff[_failures.clamp(0, backoff.length - 1)];
    _failures++;
    _retryTimer?.cancel();
    _retryTimer = _timer(wait, () => unawaited(push()));
  }

  Future<int> _count(String state) async {
    final n = _db.syncOutbox.seq.count();
    final q = _db.selectOnly(_db.syncOutbox)
      ..addColumns([n])
      ..where(
        _db.syncOutbox.accountId.equals(_scope.userId) &
            _db.syncOutbox.state.equals(state),
      );
    return (await q.getSingle()).read(n) ?? 0;
  }

  Future<int> _waitingCount() async =>
      await _count(OutboxState.pending) + await _count(OutboxState.sending);

  Future<bool> _hasRatingChanges() async =>
      await (_db.select(_db.syncOutbox)
            ..where(
              (t) =>
                  t.accountId.equals(_scope.userId) &
                  t.entity.equals('rating') &
                  t.state.isIn([OutboxState.pending, OutboxState.sending]),
            )
            ..limit(1))
          .getSingleOrNull() !=
      null;

  Future<bool> _hasPostponedPhotos() async =>
      await (_db.select(_db.syncOutbox)
            ..where(
              (t) =>
                  t.accountId.equals(_scope.userId) &
                  t.state.equals(OutboxState.pending) &
                  t.nextAttemptAt.isNotNull(),
            )
            ..limit(1))
          .getSingleOrNull() !=
      null;

  /// Računa stanje iz reda izmena.
  Future<void> refreshStatus() async {
    if (_stopped) return;
    final rejected = await _count(OutboxState.rejected);
    final waiting = await _waitingCount();
    _emit(
      rejected > 0
          ? Rejected(rejected)
          : _running && waiting > 0
          ? const Sending()
          : waiting > 0
          ? Waiting(waiting)
          : const AllSaved(),
    );
  }

  void _emit(SyncStatus s) {
    if (_stopped) return;
    _current = s;
    _status.add(s);
  }

  void setPhase(SyncPhase? p) {
    if (_stopped || p == _currentPhase) return;
    _currentPhase = p;
    _phase.add(p);
  }

  /// Odjava ili promena naloga: bez daljeg slanja.
  void stop() {
    _stopped = true;
    _debounceTimer?.cancel();
    _retryTimer?.cancel();
    unawaited(_status.close());
    unawaited(_phase.close());
    unawaited(_moved.close());
  }
}
