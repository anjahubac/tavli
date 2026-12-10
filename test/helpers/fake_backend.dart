import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:tavli/account/account_api.dart';
import 'package:tavli/account/auth_gateway.dart';
import 'package:tavli/domain/account.dart' show HouseholdMember;
import 'package:tavli/sync/sync_remote.dart';

/// Server u memoriji: nalozi sa domaćinstvom, tabele sa upsert-om po id-ju,
/// tragovi brisanja (brisanje pobeđuje), redosled po (updated_at, id),
/// slike i ubačene greške. Bez RLS-a: vidi se samo ono što pripada
/// trenutno prijavljenom nalogu ([FakeAuth.current]).
class FakeServer {
  /// Kod koji "stiže" e-poštom.
  static const code = '123456';

  final users = <String, String>{}; // email → userId
  final profiles = <String, Map<String, Object?>>{}; // userId → profil
  final households = <String, String>{}; // userId → householdId
  final roles = <String, String>{}; // userId → uloga (bez unosa: owner)
  final tables = <String, Map<String, Map<String, Object?>>>{};
  final photos = <String, Uint8List>{};
  final revoked = <String>{}; // userId-jevi kojima je sesija opozvana
  final removals =
      <String, String>{}; // userId → domaćinstvo iz kog je uklonjen

  bool offline = false;

  /// Novi nalog još nije izabrao domaćinstvo (kao na serveru).
  bool newAccountNeedsHousehold = false;

  String householdName(String householdId) =>
      table('households')[householdId]?['name'] as String? ??
      'Moje domaćinstvo';

  /// Sledeći poziv(i) baca(ju) ovu grešku.
  final failures = <SyncError>[];
  SyncError? ratingSummaryFailure;

  /// Posle toliko upisanih redova sledeći upsert pukne (prekinuto slanje).
  int? interruptAfterRows;

  /// Odbija upsert reda sa ovim id-jem (trajna greška, npr. 23514).
  final rejectIds = <String>{};

  /// Slanje slika baca grešku.
  bool photoUploadFails = false;

  /// Like RLS: a write into a household the caller is not a member of is
  /// denied with 42501. Off by default so tests can seed any household.
  bool enforceMembership = false;

  /// Like a Storage policy: photo uploads are denied with 403.
  bool photoUploadForbidden = false;

  /// Broj poziva po vrsti, za proveru grupisanja.
  final calls = <String>[];

  var _tick = 0;
  var _n = 0;

  /// Vreme na serveru raste sa svakim upisom (po sekundu, da bi pozicija
  /// preuzimanja bila jasna i sa sekundnom tačnošću lokalne baze).
  String _now() =>
      DateTime.utc(2026, 11).add(Duration(seconds: ++_tick)).toIso8601String();

  /// Posle toliko uspešnih preuzimanja sledeće pukne (prekinuto preuzimanje).
  int? fetchesBeforeFailure;
  void Function(String table)? beforeFetch;

  Map<String, Map<String, Object?>> table(String name) =>
      tables.putIfAbsent(name, () => {});

  /// Redovi tabele sa servera (bez meta kolona) — za provere u testovima.
  List<Map<String, Object?>> rows(String name) => [...table(name).values];

  String userFor(String email) => users.putIfAbsent(email, () {
    final uid = 'user-${++_n}';
    final hid = 'home-$_n';
    households[uid] = hid;
    table('households')[hid] = {
      'id': hid,
      'name': 'Moje domaćinstvo',
      'updated_at': _now(),
    };
    profiles[uid] = {
      'id': uid,
      'email': email,
      'display_name': null,
      // Postojeći testovi počinju posle koraka „Tvoje domaćinstvo“; novi
      // nalog ga dobija sa newAccountNeedsHousehold.
      'household_setup_done': !newAccountNeedsHousehold,
      'updated_at': _now(),
    };
    return uid;
  });

  void _check() {
    if (offline) throw const TransientSyncError('offline');
    if (failures.isNotEmpty) throw failures.removeAt(0);
  }

  static const _entityOf = {
    'recipes': 'recipe',
    'recipe_versions': 'recipe_version',
    'shopping_lists': 'shopping_list',
    'shopping_items': 'shopping_item',
    'pantry_items': 'pantry_item',
    'meal_plans': 'meal_plan',
    'meal_plan_entries': 'meal_plan_entry',
    'cooked_events': 'cooked_event',
    'shopping_sources': 'shopping_source',
    'shopping_contributions': 'shopping_contribution',
    'supply_allocations': 'supply_allocation',
    'ratings': 'rating',
    'taste_profiles': 'taste_profile',
    'user_allergen_selections': 'allergen_selection',
    'user_favorites': 'favorite',
    'foods': 'food',
    'food_aliases': 'food_alias',
    'food_conversion_factors': 'food_conversion_factor',
  };

  /// Katalog namirnica: deljeni redovi (bez domaćinstva) vide svi.
  static const _catalogTables = {
    'foods',
    'food_aliases',
    'food_conversion_factors',
  };

  /// Preuzimanje ovih tabela baca PGRST205 (stariji server bez tabele).
  final missingTables = <String>{};

  /// Preuzimanje ovih tabela baca 42501 (odbijen pristup).
  final deniedTables = <String>{};

  /// Roditelji po stranim ključevima: dete obrisanog roditelja se preskače.
  static const _parentsOf = {
    'recipe_versions': [('recipe', 'recipe_id')],
    'shopping_items': [('shopping_list', 'list_id')],
    'meal_plan_entries': [('meal_plan', 'plan_id')],
    'cooked_events': [('meal_plan_entry', 'plan_entry_id')],
    'ratings': [('recipe', 'recipe_id')],
    'shopping_sources': [
      ('shopping_list', 'list_id'),
      ('meal_plan_entry', 'plan_entry_id'),
    ],
    'shopping_contributions': [
      ('shopping_source', 'source_id'),
      ('shopping_item', 'shopping_item_id'),
    ],
    'supply_allocations': [
      ('shopping_contribution', 'contribution_id'),
      ('pantry_item', 'pantry_item_id'),
      ('shopping_item', 'purchased_shopping_item_id'),
    ],
  };

  bool _deleted(String entity, Object? id) =>
      id != null && table('deletions').containsKey('$entity/$id');

  void upsert(String name, List<Map<String, Object?>> rows, String key) {
    _check();
    calls.add('upsert:$name:${rows.length}');
    for (final r in rows) {
      if (interruptAfterRows case final n?) {
        if (n <= 0) {
          interruptAfterRows = null;
          throw const TransientSyncError('interrupted');
        }
        interruptAfterRows = n - 1;
      }
      final conflictColumns = key.split(',');
      Map<String, Object?>? existing;
      if (key != 'id') {
        for (final candidate in table(name).values) {
          if (conflictColumns.every(
            (column) => candidate[column] == r[column],
          )) {
            existing = candidate;
            break;
          }
        }
      }
      final id =
          (existing?['id'] ?? (conflictColumns.length == 1 ? r[key] : r['id']))!
              as String;
      if (rejectIds.contains(id)) throw const PermanentSyncError('23514');
      final entity = _entityOf[name]!;
      if (_deleted(entity, id)) continue;
      if (_parentsOf[name]?.any((p) => _deleted(p.$1, r[p.$2])) ?? false) {
        continue;
      }
      if (name == 'shopping_lists' &&
          r['meal_plan_id'] != null &&
          r['period_start'] != null &&
          table(name).values.any(
            (existing) =>
                existing['id'] != id &&
                existing['meal_plan_id'] == r['meal_plan_id'] &&
                existing['period_start'] == r['period_start'],
          )) {
        throw const PermanentSyncError('23505');
      }
      if (name == 'shopping_items' &&
          !table('shopping_lists').containsKey(r['list_id'])) {
        throw const PermanentSyncError(pgForeignKeyViolation);
      }
      final row = {...?table(name)[id], ...r, 'updated_at': _now()};
      if (existing != null && key == 'user_id,recipe_id') row['id'] = id;
      // Kao kolona koju računa baza (generated always).
      if (name == 'supply_allocations') {
        row['supply_id'] =
            row['purchased_shopping_item_id'] ?? row['pantry_item_id'];
      }
      table(name)[id] = row;
    }
  }

  void delete(String name, List<String> ids, String key) {
    _check();
    calls.add('delete:$name:${ids.length}');
    for (final id in ids) {
      _deleteRow(name, id, key);
    }
  }

  void _deleteRow(String name, String id, String key) {
    final row = table(name).remove(id);
    if (row == null) return;
    final entity = _entityOf[name]!;
    table('deletions')['$entity/$id'] = {
      'id': '$entity/$id',
      'entity': entity,
      'record_id': id,
      'household_id': row['household_id'],
      'user_id': row.containsKey('household_id') ? null : row['user_id'],
      'deleted_at': _now(),
    };
    // Kaskade kao na serveru.
    void cascade(String child, String column) {
      for (final c in [...table(child).values]) {
        if (c[column] == id) _deleteRow(child, c['id']! as String, 'id');
      }
    }

    void setNull(String child, String column) {
      for (final c in table(child).values) {
        if (c[column] == id) {
          c[column] = null;
          c['updated_at'] = _now();
        }
      }
    }

    switch (name) {
      case 'recipes':
        cascade('recipe_versions', 'recipe_id');
        cascade('ratings', 'recipe_id');
        setNull('meal_plan_entries', 'recipe_id');
        setNull('shopping_sources', 'recipe_id');
      case 'shopping_lists':
        cascade('shopping_items', 'list_id');
        cascade('shopping_sources', 'list_id');
      case 'meal_plans':
        cascade('meal_plan_entries', 'plan_id');
        setNull('shopping_lists', 'meal_plan_id');
      case 'meal_plan_entries':
        cascade('shopping_sources', 'plan_entry_id');
        cascade('cooked_events', 'plan_entry_id');
      case 'shopping_items':
        setNull('shopping_contributions', 'shopping_item_id');
        setNull('pantry_items', 'source_shopping_item_id');
        cascade('supply_allocations', 'purchased_shopping_item_id');
      case 'pantry_items':
        cascade('supply_allocations', 'pantry_item_id');
      case 'foods':
        cascade('food_aliases', 'food_id');
        cascade('food_conversion_factors', 'food_id');
      case 'shopping_sources':
        cascade('shopping_contributions', 'source_id');
      case 'shopping_contributions':
        cascade('supply_allocations', 'contribution_id');
    }
  }

  bool _visible(Map<String, Object?> row, String userId) {
    if (row['household_id'] case final h?) return households[userId] == h;
    if (row['user_id'] case final u?) return u == userId;
    return row['id'] == userId; // profiles
  }

  List<Map<String, Object?>> fetchSince(
    String name,
    String userId, {
    required int limit,
    String? since,
    String? afterId,
    required String timeColumn,
    required String idColumn,
  }) {
    _check();
    beforeFetch?.call(name);
    if (fetchesBeforeFailure case final n?) {
      fetchesBeforeFailure = n == 0 ? null : n - 1;
      if (n == 0) throw const TransientSyncError('interrupted');
    }
    if (missingTables.contains(name)) {
      throw const PermanentSyncError('PGRST205');
    }
    if (deniedTables.contains(name)) {
      throw const PermanentSyncError('42501');
    }
    calls.add('fetch:$name');
    final source = name == 'profiles' ? profiles.values : table(name).values;
    final sorted =
        [
          for (final r in source)
            if (name == 'households'
                ? households[userId] == r['id']
                : _visible(r, userId) ||
                      (_catalogTables.contains(name) &&
                          r['household_id'] == null))
              Map<String, Object?>.of(r),
        ]..sort((a, b) {
          final t = (a[timeColumn]! as String).compareTo(
            b[timeColumn]! as String,
          );
          return t != 0
              ? t
              : (a[idColumn]! as String).compareTo(b[idColumn]! as String);
        });
    final out = <Map<String, Object?>>[];
    for (final r in sorted) {
      if (since != null) {
        final t = r[timeColumn]! as String;
        final c = t.compareTo(since);
        if (c < 0) continue;
        if (c == 0 && (r[idColumn]! as String).compareTo(afterId ?? '') <= 0) {
          continue;
        }
      }
      out.add(r);
      if (out.length == limit) break;
    }
    // Kao JSON preko mreže.
    return [
      for (final r in out) jsonDecode(jsonEncode(r)) as Map<String, Object?>,
    ];
  }

  /// Briše sve što pripada nalogu (kao Edge Function delete-account).
  void deleteAccount(String userId) {
    final hid = households.remove(userId);
    for (final t in tables.values) {
      t.removeWhere(
        (_, r) =>
            (hid != null && r['household_id'] == hid) || r['user_id'] == userId,
      );
    }
    photos.removeWhere((k, _) => hid != null && k.startsWith('$hid/'));
    profiles.remove(userId);
    users.removeWhere((_, u) => u == userId);
  }
}

/// Lažni Supabase Auth nad [FakeServer].
class FakeAuth implements AuthGateway {
  FakeAuth(this.server);

  final FakeServer server;
  final _changes = StreamController<AuthSession?>.broadcast();

  AuthSession? current;
  final sentCodes = <String>[];

  /// Sledeći poziv baca ovu grešku.
  AuthFailure? failNext;

  /// Koliko puta je sesija obnovljena.
  int refreshes = 0;

  /// Mejlovi za potvrdu adrese (registracija i "Pošalji mejl ponovo").
  final sentConfirmations = <String>[];

  /// Adrese registrovane, a još nepotvrđene (kodom ili linkom).
  final unconfirmed = <String>{};

  /// Server ne traži potvrdu adrese (kao cloud pre uključivanja "Confirm
  /// email"): registracija odmah prijavljuje.
  bool autoconfirm = false;

  /// Linkovi za potvrdu: kod iz linka → e-pošta (iskorišćen link se briše).
  final _links = <String, String>{};
  var _linkN = 0;

  /// Link iz mejla za potvrdu nove adrese (kao da ga je GoTrue poslao).
  Uri linkFor(String email) {
    final code = 'link-${++_linkN}';
    _links[code] = email;
    return Uri.parse('$authCallbackUrl?code=$code');
  }

  AuthSession sessionFor(String email) {
    final uid = server.userFor(email);
    return AuthSession(
      userId: uid,
      email: email,
      json: jsonEncode({
        'user': {'id': uid, 'email': email},
        'refresh_token': 'fake-refresh-${server._n}',
      }),
    );
  }

  void _check() {
    if (failNext case final f?) {
      failNext = null;
      throw f;
    }
    if (server.offline) throw const Offline();
  }

  @override
  Future<void> sendCode(String email) async {
    _check();
    if (!server.users.containsKey(email)) throw const NoAccount();
    sentCodes.add(email);
  }

  @override
  Future<AuthSession?> signUp(String email) async {
    _check();
    if (server.users.containsKey(email) && !unconfirmed.contains(email)) {
      throw const AlreadyRegistered();
    }
    server.userFor(email);
    if (autoconfirm) return current = sessionFor(email);
    unconfirmed.add(email);
    sentConfirmations.add(email);
    return null;
  }

  @override
  Future<void> resendConfirmation(String email) async {
    _check();
    sentConfirmations.add(email);
  }

  @override
  Future<AuthSession> verifyCode(String email, String code) async {
    _check();
    if (code != FakeServer.code) throw const WrongCode();
    unconfirmed.remove(email);
    return current = sessionFor(email);
  }

  @override
  Future<AuthSession> exchangeLink(Uri link) async {
    _check();
    final email = _links.remove(link.queryParameters['code']);
    if (email == null) throw const LinkExpired();
    unconfirmed.remove(email);
    return current = sessionFor(email);
  }

  AuthSession _restoreFrom(String json) {
    final user =
        (jsonDecode(json) as Map<String, Object?>)['user']!
            as Map<String, Object?>;
    final uid = user['id']! as String;
    if (!server.profiles.containsKey(uid)) throw const AccountGone();
    if (server.revoked.contains(uid)) throw const SessionRevoked();
    return current = AuthSession(
      userId: uid,
      email: user['email']! as String,
      json: json,
    );
  }

  @override
  Future<AuthSession> restore(String sessionJson) async {
    _check();
    return _restoreFrom(sessionJson);
  }

  @override
  Future<AuthSession> refresh() async {
    _check();
    final c = current;
    if (c == null) throw const SessionRevoked();
    refreshes++;
    final s = _restoreFrom(c.json);
    _changes.add(s);
    return s;
  }

  @override
  Stream<AuthSession?> get sessionChanges => _changes.stream;

  @override
  Future<void> signOutLocal() async => current = null;

  Future<void> close() => _changes.close();
}

class FakeAccountApi implements AccountApi {
  FakeAccountApi(this.server, this.auth);

  final FakeServer server;
  final FakeAuth auth;

  /// Brisanje naloga baca ovu grešku.
  DeleteFailure? deleteFails;
  Future<void> Function()? beforeFetch;
  String? joinTargetHousehold;
  String? joinFailureStatus;

  /// Household names by ID; others are "Moje domaćinstvo".
  final householdNames = <String, String>{};

  /// Pregled traži potvrdu brisanja (osoba je poslednji član izvora).
  bool joinRequiresAck = true;
  int? lastJoinAck;
  int joinCalls = 0;

  @override
  Future<RemoteAccount> fetch() async {
    await beforeFetch?.call();
    if (server.offline) throw const Offline();
    final uid = auth.current!.userId;
    final p = server.profiles[uid]!;
    return RemoteAccount(
      userId: uid,
      email: p['email']! as String,
      displayName: p['display_name'] as String?,
      householdId: server.households[uid]!,
      householdName:
          householdNames[server.households[uid]] ??
          server.householdName(server.households[uid]!),
      role: server.roles[uid] ?? 'owner',
      householdSetupDone: p['household_setup_done'] as bool? ?? true,
    );
  }

  /// Pozivnica domaćinstva; vidi je svaki član.
  String? inviteToken = 'K7M4P9RX5TQ8';

  /// Kod koji dobija sledeća zamena pozivnice.
  String nextInviteToken = 'W2N6-H3JD-8VQC';
  int regenerateCalls = 0;
  int renameCalls = 0;

  @override
  Future<RenameHouseholdResult> renameHousehold(String name) async {
    renameCalls++;
    if (server.offline) throw const Offline();
    final uid = auth.current!.userId;
    if ((server.roles[uid] ?? 'owner') != 'owner') {
      return RenameHouseholdResult.notAllowed;
    }
    final clean = name.trim();
    if (clean.isEmpty || clean.runes.length > 40) {
      return RenameHouseholdResult.invalidName;
    }
    final hid = server.households[uid]!;
    server.table('households')[hid] = {
      ...?server.table('households')[hid],
      'id': hid,
      'name': clean,
    };
    server.profiles[uid]!['household_setup_done'] = true;
    return RenameHouseholdResult.renamed;
  }

  @override
  Future<List<HouseholdMember>> householdMembers() async {
    if (server.offline) throw const Offline();
    final home = server.households[auth.current!.userId];
    return [
      for (final MapEntry(key: uid, value: hid) in server.households.entries)
        if (hid == home)
          HouseholdMember(
            userId: uid,
            role: server.roles[uid] ?? 'owner',
            displayName: server.profiles[uid]?['display_name'] as String?,
          ),
    ];
  }

  @override
  Future<String> householdInviteToken() async {
    if (server.offline) throw const Offline();
    final token = inviteToken;
    if (token == null) throw const Unavailable();
    return token;
  }

  @override
  Future<String> regenerateHouseholdInvite() async {
    regenerateCalls++;
    if (server.offline) throw const Offline();
    if ((server.roles[auth.current!.userId] ?? 'owner') != 'owner') {
      throw const Unavailable();
    }
    return inviteToken = nextInviteToken.replaceAll('-', '');
  }

  /// Domaćinstvo koje je napravio `prepareNewHousehold` (kod → naziv).
  final newHouseholds = <String, String>{};
  int prepareNewCalls = 0;

  @override
  Future<String> prepareNewHousehold(String name) async {
    prepareNewCalls++;
    if (server.offline) throw const Offline();
    final token = 'N${(newHouseholds.length + 1).toString().padLeft(11, '0')}';
    newHouseholds[token] = name.trim();
    return token;
  }

  @override
  Future<HouseholdPreview> previewHouseholdJoin(String token) async {
    if (newHouseholds[token] case final name?) {
      return HouseholdPreview(
        householdName: name,
        sourceHouseholdId: server.households[auth.current!.userId]!,
        requiresSourceDeletionAcknowledgement: joinRequiresAck,
      );
    }
    if (joinTargetHousehold == null) throw const Unavailable();
    return HouseholdPreview(
      householdName: 'Zajedničko domaćinstvo',
      sourceHouseholdId: server.households[auth.current!.userId]!,
      requiresSourceDeletionAcknowledgement: joinRequiresAck,
    );
  }

  @override
  Future<HouseholdJoinResult> confirmHouseholdJoin({
    required String token,
    required String expectedSourceHouseholdId,
    required JoinRecipeChoice recipeChoice,
    required bool acknowledgeSourceDeletion,
    required String operationId,
  }) async {
    joinCalls++;
    lastJoinAck = acknowledgeSourceDeletion ? 1 : 0;
    if (joinFailureStatus case final status?) {
      return HouseholdJoinResult(status: status);
    }
    if (newHouseholds[token] case final name?) {
      // Prvi član novog domaćinstva je vlasnik (server: own_new_household).
      final uid = auth.current!.userId;
      if (server.households[uid] != expectedSourceHouseholdId) {
        return const HouseholdJoinResult(status: 'stale_source');
      }
      final hid = 'new-$token';
      server.table('households')[hid] = {'id': hid, 'name': name};
      server.households[uid] = hid;
      server.roles[uid] = 'owner';
      return HouseholdJoinResult(status: 'joined', account: await fetch());
    }
    if (joinTargetHousehold case final destination?) {
      final uid = auth.current!.userId;
      if (server.households[uid] != expectedSourceHouseholdId) {
        return const HouseholdJoinResult(status: 'stale_source');
      }
      server.households[uid] = destination;
      server.roles[uid] = 'member';
      server.profiles[uid]!['household_setup_done'] = true;
      return HouseholdJoinResult(status: 'joined', account: await fetch());
    }
    throw const Unavailable();
  }

  /// Uklanjanje kao na serveru: samo član istog domaćinstva, ne sebe.
  @override
  Future<String> removeHouseholdMember(String memberId) async {
    if (server.offline) throw const Offline();
    final uid = auth.current!.userId;
    if (memberId == uid) return 'invalid_request';
    final home = server.households[uid];
    if (home == null || server.households[memberId] != home) {
      return 'not_allowed';
    }
    server.removals[memberId] = home;
    server.households[memberId] = 'home-$memberId';
    server.roles[memberId] = 'owner';
    return 'removed';
  }

  @override
  Future<bool> takeHouseholdRemoval(String previousHouseholdId) async {
    if (server.offline) throw const Offline();
    final uid = auth.current!.userId;
    if (server.removals[uid] != previousHouseholdId) return false;
    server.removals.remove(uid);
    return true;
  }

  @override
  Future<void> deleteAccount() async {
    if (server.offline) throw const DeleteOffline();
    if (deleteFails case final f?) throw f;
    server.deleteAccount(auth.current!.userId);
  }
}

class FakeSyncRemote implements SyncRemote {
  FakeSyncRemote(this.server, this.auth);

  final FakeServer server;
  final FakeAuth auth;
  Future<void> Function()? beforeUpsert;
  SyncError? recipeReadFailure;

  String get _uid => auth.current?.userId ?? '';

  /// Opozvana ili obrisana sesija: server odgovara 401.
  void _checkSession() {
    final uid = auth.current?.userId;
    if (uid != null &&
        (server.revoked.contains(uid) || !server.profiles.containsKey(uid))) {
      throw const UnauthorizedSyncError();
    }
  }

  @override
  Future<void> upsert(
    String table,
    List<Map<String, Object?>> rows, {
    String onConflict = 'id',
    bool ignoreDuplicates = false,
  }) async {
    await beforeUpsert?.call();
    _checkSession();
    if (server.enforceMembership &&
        rows.any(
          (r) =>
              r['household_id'] != null &&
              r['household_id'] != server.households[_uid],
        )) {
      throw const PermanentSyncError(pgInsufficientPrivilege);
    }
    server.upsert(table, [
      for (final r in rows)
        if (!ignoreDuplicates ||
            !server
                .rows(table)
                .any((existing) => existing[onConflict] == r[onConflict]))
          jsonDecode(jsonEncode(r)) as Map<String, Object?>,
    ], onConflict);
  }

  @override
  Future<void> delete(
    String table,
    List<String> ids, {
    String idColumn = 'id',
  }) async {
    _checkSession();
    server.delete(table, ids, idColumn);
  }

  @override
  Future<void> updateProfileName(String userId, String name) async {
    _checkSession();
    server._check();
    server.calls.add('profile');
    server.profiles[userId]!
      ..['display_name'] = name
      ..['updated_at'] = server._now();
  }

  @override
  Future<List<Map<String, Object?>>>
  fetchHouseholdRecipeRatingSummaries() async {
    _checkSession();
    server._check();
    server.calls.add('rating_summaries');
    if (server.ratingSummaryFailure case final failure?) throw failure;
    final householdId = server.households[_uid];
    final totals = <String, (int sum, int count)>{};
    for (final rating in server.rows('ratings')) {
      final recipeId = rating['recipe_id']! as String;
      final recipe = server.table('recipes')[recipeId];
      if (recipe?['household_id'] != householdId) continue;
      final current = totals[recipeId] ?? (0, 0);
      totals[recipeId] = (
        current.$1 + (rating['stars']! as int),
        current.$2 + 1,
      );
    }
    return [
      for (final entry in totals.entries)
        {
          'household_id': householdId,
          'recipe_id': entry.key,
          'average_stars': (entry.value.$1 / entry.value.$2).toStringAsFixed(1),
          'rating_count': entry.value.$2,
        },
    ];
  }

  @override
  Future<Map<String, Object?>?> fetchRecipe(
    String id,
    String householdId,
  ) async {
    _checkSession();
    server._check();
    server.calls.add('fetch:recipe');
    if (recipeReadFailure case final failure?) throw failure;
    if (server.households[_uid] != householdId) return null;
    final row = server.table('recipes')[id];
    if (row == null || row['household_id'] != householdId) return null;
    return jsonDecode(jsonEncode(row)) as Map<String, Object?>;
  }

  @override
  Future<bool> updateRecipeLinks(
    String id,
    String householdId,
    List<Object?> previous,
    List<Object?> next,
  ) async {
    final current = await fetchRecipe(id, householdId);
    if (current == null ||
        jsonEncode(current['ingredients']) != jsonEncode(previous)) {
      return false;
    }
    server.table('recipes')[id]!
      ..['ingredients'] = jsonDecode(jsonEncode(next))
      ..['updated_at'] = server._now();
    return true;
  }

  @override
  Future<List<Map<String, Object?>>> fetchSince(
    String table, {
    required int limit,
    String? since,
    String? afterId,
    String timeColumn = 'updated_at',
    String idColumn = 'id',
  }) async {
    _checkSession();
    return server.fetchSince(
      table,
      _uid,
      limit: limit,
      since: since,
      afterId: afterId,
      timeColumn: timeColumn,
      idColumn: idColumn,
    );
  }
}

class FakePhotoRemote implements PhotoRemote {
  FakePhotoRemote(this.server);

  final FakeServer server;

  /// Objekti koji (još) ne mogu da se preuzmu.
  final missing = <String>{};

  @override
  Future<void> upload(String objectKey, Uint8List jpeg) async {
    server._check();
    if (server.photoUploadFails) throw const TransientSyncError('503');
    if (server.photoUploadForbidden) throw const PermanentSyncError('403');
    server.calls.add('photo:upload');
    server.photos[objectKey] = jpeg;
  }

  @override
  Future<Uint8List> download(String objectKey) async {
    server._check();
    final p = server.photos[objectKey];
    if (p == null || missing.contains(objectKey)) {
      throw const PermanentSyncError('404');
    }
    return p;
  }

  @override
  Future<void> remove(List<String> objectKeys) async {
    server._check();
    objectKeys.forEach(server.photos.remove);
  }
}

/// Sve lažne granice nad jednim serverom.
class FakeBackend {
  FakeBackend({FakeServer? sharedServer})
    : server = sharedServer ?? FakeServer() {
    auth = FakeAuth(server);
    accounts = FakeAccountApi(server, auth);
    sync = FakeSyncRemote(server, auth);
    photos = FakePhotoRemote(server);
  }

  final FakeServer server;
  late final FakeAuth auth;
  late final FakeAccountApi accounts;
  late final FakeSyncRemote sync;
  late final FakePhotoRemote photos;
}
