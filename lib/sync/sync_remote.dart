import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:supabase/supabase.dart';

import '../data/socket_exception.dart';

/// Greška pri slanju ili preuzimanju. [code] je kod greške (HTTP status ili
/// Postgres kod), nikad sadržaj zapisa.
sealed class SyncError implements Exception {
  const SyncError(this.code);

  final String code;

  @override
  String toString() => '$runtimeType($code)';
}

/// Nema mreže, istek vremena, 5xx ili 429: pokušava se ponovo kasnije.
class TransientSyncError extends SyncError {
  const TransientSyncError(super.code);
}

/// 401: sesiju treba obnoviti.
class UnauthorizedSyncError extends SyncError {
  const UnauthorizedSyncError() : super('401');
}

/// Server trajno odbija zapis (neispravni podaci, prava): ne pokušava se
/// ponovo, ali ne blokira ostale izmene.
class PermanentSyncError extends SyncError {
  const PermanentSyncError(super.code);

  /// RLS (Postgres 42501) or Storage policy (HTTP 403) denial: the account
  /// may have lost access, e.g. after removal from the household.
  bool get forbidden => code == pgInsufficientPrivilege || code == '403';
}

/// Tabele na serveru (PostgREST). Baca [SyncError].
abstract interface class SyncRemote {
  /// Upsert po id-ju ([onConflict]).
  Future<void> upsert(
    String table,
    List<Map<String, Object?>> rows, {
    String onConflict = 'id',
    bool ignoreDuplicates = false,
  });

  Future<void> delete(String table, List<String> ids, {String idColumn = 'id'});

  Future<void> updateProfileName(String userId, String name);

  /// Read only the household-visible recipe rating aggregates.
  Future<List<Map<String, Object?>>> fetchHouseholdRecipeRatingSummaries();

  /// Read one household-visible recipe before a guarded recipe upload.
  Future<Map<String, Object?>?> fetchRecipe(String id, String householdId);

  /// Patch ingredients only if the server still has the previous contents.
  Future<bool> updateRecipeLinks(
    String id,
    String householdId,
    List<Object?> previous,
    List<Object?> next,
  );

  /// Redovi posle (since, afterId), redom po ([timeColumn], [idColumn]).
  Future<List<Map<String, Object?>>> fetchSince(
    String table, {
    required int limit,
    String? since,
    String? afterId,
    String timeColumn = 'updated_at',
    String idColumn = 'id',
  });
}

/// Privatni bucket sa slikama. Baca [SyncError].
abstract interface class PhotoRemote {
  /// Upsert: ponovljeno slanje je bezopasno.
  Future<void> upload(String objectKey, Uint8List jpeg);

  Future<Uint8List> download(String objectKey);

  Future<void> remove(List<String> objectKeys);
}

/// Postgres SQLSTATE za prekršen strani ključ. [classifySyncError] ga
/// prosleđuje kao [SyncError.code], a uploader ga čuva u
/// `sync_outbox.last_error` odbijenog upisa.
const pgForeignKeyViolation = '23503';

/// Postgres SQLSTATE for a row-level security denial.
const pgInsufficientPrivilege = '42501';

/// Kod Postgres/PostgREST/HTTP greške → vrsta greške (research R7).
SyncError classifySyncError(String code) {
  if (code == '401' || code.startsWith('PGRST3')) {
    return const UnauthorizedSyncError();
  }
  final status = code.length == 3 ? int.tryParse(code) : null;
  if (status != null) {
    return status == 408 || status == 429 || status >= 500
        ? TransientSyncError(code)
        : PermanentSyncError(code);
  }
  // Postgres klase: veza, resursi, operator, sistem, konflikt transakcije.
  const transientClasses = {'08', '40', '53', '54', '57', '58', 'XX'};
  if (code.length == 5 && transientClasses.contains(code.substring(0, 2))) {
    return TransientSyncError(code);
  }
  return PermanentSyncError(code);
}

Future<T> _guard<T>(Future<T> Function() action) async {
  try {
    return await action();
  } on PostgrestException catch (e) {
    throw classifySyncError(e.code ?? '500');
  } on StorageException catch (e) {
    final message = e.message.toLowerCase();
    if (message.contains('jwt') || message.contains('"exp"')) {
      throw const UnauthorizedSyncError();
    }
    throw classifySyncError(e.statusCode ?? '500');
  } on SocketException {
    throw const TransientSyncError('offline');
  } on TimeoutException {
    throw const TransientSyncError('timeout');
  } on http.ClientException {
    throw const TransientSyncError('offline');
  }
}

class SupabaseSyncRemote implements SyncRemote {
  SupabaseSyncRemote(this._client);

  final SupabaseClient _client;

  PostgrestQueryBuilder<void> _from(String table) => _client.rest.from(table);

  @override
  Future<void> upsert(
    String table,
    List<Map<String, Object?>> rows, {
    String onConflict = 'id',
    bool ignoreDuplicates = false,
  }) => _guard(() async {
    await _from(
      table,
    ).upsert(rows, onConflict: onConflict, ignoreDuplicates: ignoreDuplicates);
  });

  @override
  Future<void> delete(
    String table,
    List<String> ids, {
    String idColumn = 'id',
  }) => _guard(() async {
    await _from(table).delete().inFilter(idColumn, ids);
  });

  @override
  Future<void> updateProfileName(String userId, String name) =>
      _guard(() async {
        await _from('profiles').update({'display_name': name}).eq('id', userId);
      });

  @override
  Future<List<Map<String, Object?>>> fetchHouseholdRecipeRatingSummaries() =>
      _guard(() async {
        const pageSize = 500;
        final results = <Map<String, Object?>>[];
        for (var offset = 0; ; offset += pageSize) {
          final rows = await _client
              .rpc<List<dynamic>>('get_household_recipe_rating_summaries')
              .order('household_id', ascending: true)
              .order('recipe_id', ascending: true)
              .range(offset, offset + pageSize - 1);
          results.addAll(rows.cast<Map<String, Object?>>());
          if (rows.length < pageSize) return results;
        }
      });

  @override
  Future<Map<String, Object?>?> fetchRecipe(String id, String householdId) =>
      _guard(() async {
        final row = await _from('recipes')
            .select()
            .eq('id', id)
            .eq('household_id', householdId)
            .maybeSingle();
        return row == null ? null : Map<String, Object?>.of(row);
      });

  @override
  Future<bool> updateRecipeLinks(
    String id,
    String householdId,
    List<Object?> previous,
    List<Object?> next,
  ) async {
    final current = await fetchRecipe(id, householdId);
    final version = current?['updated_at'];
    if (version is! String ||
        jsonEncode(current?['ingredients']) != jsonEncode(previous)) {
      return false;
    }
    return _guard(() async {
      final updated = await _from('recipes')
          .update({'ingredients': next})
          .eq('id', id)
          .eq('household_id', householdId)
          .eq('updated_at', version)
          .select('id');
      return updated.isNotEmpty;
    });
  }

  @override
  Future<List<Map<String, Object?>>> fetchSince(
    String table, {
    required int limit,
    String? since,
    String? afterId,
    String timeColumn = 'updated_at',
    String idColumn = 'id',
  }) => _guard(() async {
    var q = _from(table).select();
    if (since != null) {
      q = afterId == null
          ? q.gte(timeColumn, since)
          : q.or(
              '$timeColumn.gt."$since",'
              'and($timeColumn.eq."$since",$idColumn.gt."$afterId")',
            );
    }
    final rows = await q
        .order(timeColumn, ascending: true)
        .order(idColumn, ascending: true)
        .limit(limit);
    return [for (final r in rows) Map<String, Object?>.of(r)];
  });
}

class SupabasePhotoRemote implements PhotoRemote {
  SupabasePhotoRemote(this._client);

  final SupabaseClient _client;

  static const bucket = 'recipe-photos';

  StorageFileApi get _bucket => _client.storage.from(bucket);

  @override
  Future<void> upload(String objectKey, Uint8List jpeg) => _guard(() async {
    await _bucket.uploadBinary(
      objectKey,
      jpeg,
      fileOptions: const FileOptions(upsert: true, contentType: 'image/jpeg'),
    );
  });

  @override
  Future<Uint8List> download(String objectKey) =>
      _guard(() => _bucket.download(objectKey));

  @override
  Future<void> remove(List<String> objectKeys) => _guard(() async {
    await _bucket.remove(objectKeys);
  });
}
