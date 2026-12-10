import 'package:drift/drift.dart';

import '../account/auth_controller.dart';
import '../data/database.dart';
import '../data/recipe_photo_store.dart';
import '../domain/ingredient_links.dart';
import '../domain/recipe.dart';
import 'entities.dart';
import 'recipe_link_rollout.dart';
import 'sync_remote.dart';
import 'synced_writer.dart';

/// Ishod jednog slanja.
class UploadResult {
  const UploadResult({
    this.sent = 0,
    this.rejected = 0,
    this.forbidden = false,
    this.stoppedBy,
  });

  final int sent;
  final int rejected;

  /// At least one rejection was an access denial ([PermanentSyncError.forbidden]).
  final bool forbidden;

  /// Privremena greška (nema mreže) ili odbijena sesija; null = sve poslato.
  final SyncError? stoppedBy;

  bool get offline => stoppedBy is TransientSyncError;
  bool get unauthorized => stoppedBy is UnauthorizedSyncError;
}

/// Šalje red izmena (outbox) na server, redom (research R7):
/// uzastopne izmene istog entiteta i vrste idu zajedno (najviše
/// [batchSize]); trajno odbijena izmena se odlaže i ne blokira ostale;
/// privremena greška zaustavlja slanje; slike idu posle podataka i nikad ih
/// ne zaustavljaju.
class Uploader {
  Uploader({
    required this._db,
    required this._remote,
    required this._photos,
    required this._photoStore,
    required this._scope,
    required this._refreshSession,
    this._beforeFavoriteUpload,
    this._recipeLinkRollout = recipeLinkRollout,
    DateTime Function()? clock,
    this.batchSize = 100,
  }) : _clock = clock ?? DateTime.now;

  final AppDatabase _db;
  final SyncRemote _remote;
  final PhotoRemote _photos;
  final RecipePhotoStore _photoStore;
  final AccountScope _scope;

  /// Obnavlja sesiju posle 401; false kad je obnova odbijena.
  final Future<bool> Function() _refreshSession;
  final Future<void> Function()? _beforeFavoriteUpload;
  final RecipeLinkRollout _recipeLinkRollout;
  final DateTime Function() _clock;
  final int batchSize;

  /// Pauze za sliku koja nije poslata: 5 s, 10 s, pa 30 s.
  static const photoBackoff = [
    Duration(seconds: 5),
    Duration(seconds: 10),
    Duration(seconds: 30),
  ];

  Future<UploadResult> run() async {
    var sent = 0, rejected = 0;
    var forbidden = false;
    var refreshed = false;

    Future<SyncError?> attempt(List<OutboxRow> batch) async {
      while (true) {
        try {
          sent += await _send(batch);
          return null;
        } on UnauthorizedSyncError catch (e) {
          await _release(batch);
          if (refreshed) return e;
          refreshed = true;
          if (!await _refreshSession()) return e;
        } on SyncError catch (e) {
          await _release(batch, e);
          return e;
        }
      }
    }

    // Podaci.
    while (true) {
      final batch = await _nextBatch();
      if (batch.isEmpty) break;
      final error = await attempt(batch);
      if (error == null) continue;
      if (error is! PermanentSyncError) {
        return UploadResult(
          sent: sent,
          rejected: rejected,
          forbidden: forbidden,
          stoppedBy: error,
        );
      }
      // Jedan loš red ne sme da obori ostale iz grupe: šalju se pojedinačno.
      for (final entry in batch) {
        final single = await _reload(entry);
        if (single == null) continue;
        final e = await attempt([single]);
        if (e is PermanentSyncError) {
          await _reject(single, e);
          rejected++;
          forbidden |= e.forbidden;
        } else if (e != null) {
          return UploadResult(
            sent: sent,
            rejected: rejected,
            forbidden: forbidden,
            stoppedBy: e,
          );
        }
      }
    }

    // Slike: greška samo odlaže tu sliku.
    for (final entry in await _photoEntries()) {
      try {
        await _sendPhoto(entry);
        sent++;
      } on PermanentSyncError catch (e) {
        await _reject(entry, e);
        rejected++;
        forbidden |= e.forbidden;
      } on SyncError catch (e) {
        await _postpone(entry, e);
        if (e is TransientSyncError) break;
      }
    }
    return UploadResult(sent: sent, rejected: rejected, forbidden: forbidden);
  }

  SimpleSelectStatement<$SyncOutboxTable, OutboxRow> _pending(
    List<String> ops,
  ) {
    final now = _clock();
    return _db.select(_db.syncOutbox)
      ..where(
        (t) =>
            t.accountId.equals(_scope.userId) &
            t.state.equals(OutboxState.pending) &
            t.op.isIn(ops) &
            (t.nextAttemptAt.isNull() |
                t.nextAttemptAt.isSmallerOrEqualValue(now)),
      )
      ..orderBy([(t) => OrderingTerm.asc(t.seq)]);
  }

  /// Prva izmena na redu i uzastopne istog entiteta i vrste; označene kao
  /// "šalje se".
  Future<List<OutboxRow>> _nextBatch() async {
    final candidates = await (_pending(OutboxOp.data)..limit(batchSize)).get();
    if (candidates.isEmpty) return const [];
    final first = candidates.first;
    final batch = [
      for (final e in candidates.takeWhile(
        (e) => e.entity == first.entity && e.op == first.op,
      ))
        e,
    ];
    await _mark(batch, OutboxState.sending);
    return batch;
  }

  Future<List<OutboxRow>> _photoEntries() => _pending(OutboxOp.photo).get();

  Future<OutboxRow?> _reload(OutboxRow e) async {
    final row = await (_db.select(
      _db.syncOutbox,
    )..where((t) => t.seq.equals(e.seq))).getSingleOrNull();
    if (row == null || row.state != OutboxState.pending) return null;
    await _mark([row], OutboxState.sending);
    return row;
  }

  Future<void> _mark(List<OutboxRow> entries, String state) =>
      (_db.update(_db.syncOutbox)
            ..where((t) => t.seq.isIn([for (final e in entries) e.seq])))
          .write(SyncOutboxCompanion(state: Value(state)));

  Future<void> _done(List<OutboxRow> entries) => (_db.delete(
    _db.syncOutbox,
  )..where((t) => t.seq.isIn([for (final e in entries) e.seq]))).go();

  /// Vraća grupu na čekanje (posle greške), sa brojem pokušaja.
  Future<void> _release(List<OutboxRow> entries, [SyncError? error]) async {
    for (final e in entries) {
      await (_db.update(
        _db.syncOutbox,
      )..where((t) => t.seq.equals(e.seq))).write(
        SyncOutboxCompanion(
          state: const Value(OutboxState.pending),
          attempts: Value(error == null ? e.attempts : e.attempts + 1),
          lastError: Value(error?.code ?? e.lastError),
        ),
      );
    }
  }

  Future<void> _reject(OutboxRow e, SyncError error) =>
      (_db.update(_db.syncOutbox)..where((t) => t.seq.equals(e.seq))).write(
        SyncOutboxCompanion(
          state: const Value(OutboxState.rejected),
          attempts: Value(e.attempts + 1),
          lastError: Value(error.code),
        ),
      );

  Future<void> _postpone(OutboxRow e, SyncError error) {
    final wait = photoBackoff[e.attempts.clamp(0, photoBackoff.length - 1)];
    return (_db.update(
      _db.syncOutbox,
    )..where((t) => t.seq.equals(e.seq))).write(
      SyncOutboxCompanion(
        attempts: Value(e.attempts + 1),
        nextAttemptAt: Value(_clock().add(wait)),
        lastError: Value(error.code),
      ),
    );
  }

  /// Šalje grupu i briše je iz reda; vraća broj poslatih izmena.
  Future<int> _send(List<OutboxRow> batch) async {
    final first = batch.first;
    if (first.entity == profileEntity) {
      for (final e in batch) {
        final account = await (_db.select(
          _db.accounts,
        )..where((t) => t.userId.equals(e.recordId))).getSingleOrNull();
        final name = account?.displayName;
        if (name != null) await _remote.updateProfileName(e.recordId, name);
      }
      await _done(batch);
      return batch.length;
    }
    final entity = entityByName(first.entity);
    if (entity == null) {
      await _done(
        batch,
      ); // nepoznat entitet (stariji build): nema šta da se pošalje
      return 0;
    }
    if (entity is FavoriteEntity) await _beforeFavoriteUpload?.call();
    if (first.op == OutboxOp.delete) {
      await _remote.delete(entity.remoteTable, [
        for (final e in batch) e.recordId,
      ], idColumn: entity.remoteId);
      await _done(batch);
      return batch.length;
    }
    final rows = <Map<String, Object?>>[];
    final weekLists = <Map<String, Object?>>[];
    final gone = <OutboxRow>[];
    for (final e in batch) {
      final row = await entity.read(_db, e.recordId);
      if (row == null) {
        gone.add(e); // zapis je u međuvremenu obrisan: brisanje sledi
      } else {
        final payload = entity.toRemote(row);
        if (entity is RecipeEntity && _recipeLinkRollout.enabled) {
          final server = await _fetchRecipeForLinkMerge(e.recordId);
          if (server != null) {
            final rawIngredients = server['ingredients'];
            if (rawIngredients is! List) {
              // Retrying cannot repair server data, and a transient error
              // would hold up every later outbox entry: park this entry only.
              throw const PermanentSyncError('recipe_ingredients_invalid');
            }
            try {
              final rawLocal = payload['ingredients'];
              if (rawLocal is! List<Object?>) {
                throw const FormatException('ingredients');
              }
              final rawLocalIngredients = rawLocal;
              final localIngredients = [
                for (final item in rawLocalIngredients)
                  _parseRecipeIngredient(item),
              ];
              final serverIngredients = [
                for (final item in rawIngredients) _parseRecipeIngredient(item),
              ];
              payload['ingredients'] = _mergeRecipeIngredientJson(
                rawLocalIngredients,
                localIngredients,
                serverIngredients,
              );
            } on FormatException {
              // Never send a recipe when its server ingredient state cannot be
              // safely inspected for links to preserve. Unreadable data does
              // not heal by retrying, so reject this entry instead of
              // blocking the outbox; the server row stays as it is.
              throw const PermanentSyncError('recipe_ingredients_invalid');
            }
          }
        }
        // Nedeljna lista se samo kreira. Ponovljeno slanje ne menja
        // postojeću listu istog ID-ja ni njen updated_at.
        if (row is ShoppingListRow &&
            row.mealPlanId != null &&
            row.periodStart != null) {
          weekLists.add(payload);
        } else {
          rows.add(payload);
        }
      }
    }
    if (gone.isNotEmpty) await _done(gone);
    if (weekLists.isNotEmpty) {
      await _remote.upsert(
        entity.remoteTable,
        weekLists,
        onConflict: entity.remoteId,
        ignoreDuplicates: true,
      );
    }
    if (rows.isNotEmpty) {
      await _remote.upsert(
        entity.remoteTable,
        rows,
        onConflict: entity.remoteConflict,
      );
    }
    await _done([
      for (final e in batch)
        if (!gone.contains(e)) e,
    ]);
    return rows.length + weekLists.length;
  }

  Future<Map<String, Object?>?> _fetchRecipeForLinkMerge(String id) async {
    try {
      return await _remote.fetchRecipe(id, _scope.householdId);
    } on UnauthorizedSyncError {
      rethrow;
    } on SyncError catch (e) {
      // Lost access (e.g. removed from the household): same as a denied
      // upload, so the membership check runs instead of endless retries.
      if (e is PermanentSyncError && e.forbidden) rethrow;
      // A failed read is never permission to upload without link protection.
      throw const TransientSyncError('recipe_read');
    } on Exception catch (_) {
      throw const TransientSyncError('recipe_read');
    }
  }

  List<Map<String, Object?>> _mergeRecipeIngredientJson(
    List<Object?> rawLocal,
    List<Ingredient> local,
    List<Ingredient> server,
  ) {
    final merged = mergeIngredientLinks(local: local, server: server);
    return [
      for (var i = 0; i < merged.length; i++)
        _withPersistedLinkFields(
          Map<String, Object?>.from(_ingredientJson(rawLocal[i])),
          merged[i],
        ),
    ];
  }

  Ingredient _parseRecipeIngredient(Object? value) {
    final json = _ingredientJson(value);
    final name = json['name'];
    final category = json['category'];
    if (name is! String || (category != null && category is! String)) {
      throw const FormatException('ingredient field type');
    }
    return Ingredient.fromJson(json);
  }

  Map<String, dynamic> _ingredientJson(Object? value) {
    if (value is! Map<Object?, Object?>) {
      throw const FormatException('ingredient');
    }
    final json = <String, dynamic>{};
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is! String) throw const FormatException('ingredient');
      json[key] = entry.value;
    }
    return json;
  }

  Map<String, Object?> _withPersistedLinkFields(
    Map<String, Object?> json,
    Ingredient ingredient,
  ) {
    json
      ..remove('foodId')
      ..remove('matchedKey')
      ..remove('linkSource')
      ..remove('unlinkedKey');
    if (ingredient.link case final link?) json.addAll(link.toJson());
    if (ingredient.unlinkedKey case final key?) json['unlinkedKey'] = key;
    return json;
  }

  Future<void> _sendPhoto(OutboxRow e) async {
    final key = '${_scope.householdId}/${photoFileName(e.recordId)}';
    if (e.op == OutboxOp.photoDelete) {
      await _photos.remove([key]);
    } else {
      final bytes = await _photoStore.read(e.recordId);
      // Fajla više nema (slika zamenjena pa obrisana): nema šta da se pošalje.
      if (bytes != null) await _photos.upload(key, bytes);
    }
    await _done([e]);
  }
}
