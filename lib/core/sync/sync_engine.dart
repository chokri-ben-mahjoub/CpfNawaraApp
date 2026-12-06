import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../data/local_database.dart';
import '../team/team_service.dart';
import 'firebase_config.dart';
import 'firebase_rest.dart';
import 'firestore_value.dart';

/// Petit stockage clé/valeur (dernière synchronisation par table...) :
/// SharedPreferences dans l'app, mémoire dans les tests.
abstract class SyncStore {
  Future<String?> read(String key);
  Future<void> write(String key, String? value);
}

class MemorySyncStore implements SyncStore {
  final _values = <String, String>{};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
  }
}

class SyncReport {
  final int pushed;
  final int pulled;
  const SyncReport({required this.pushed, required this.pulled});
}

/// Nombre de lignes par écriture groupée (max Firestore : 500 écritures,
/// chaque ligne s'accompagne d'une entrée du journal d'audit).
const _pushBatch = 200;

/// Taille d'une page de lecture.
const _pullPage = 500;

/// Recouvrement entre deux lectures : un document écrit juste avant la
/// lecture précédente, mais devenu visible juste après, n'est pas oublié.
const _pullOverlap = Duration(minutes: 2);

const _epoch = '1970-01-01T00:00:00Z';

/// Synchronisation bidirectionnelle entre la base locale (SQLite) et
/// Firestore, où les données de l'entreprise sont partagées sous
/// `companies/<cid>/<table>/<id>` :
///
/// 1. lecture des documents modifiés depuis la dernière synchronisation
///    (`syncedAt` > dernière date connue), fusionnés dans la base locale ;
/// Taille maximale (caractères base64) d'une pièce jointe envoyée au serveur.
const maxSyncedAttachmentChars = 900000;

/// Firestore refuse un document de plus de 1 Mo : tant que la pièce jointe et
/// le certificat réunis dépassent [maxSyncedAttachmentChars], on écarte le
/// plus gros (il reste sur l'appareil, il n'est juste pas envoyé).
void limitSyncedFiles(Map<String, Object?> data) {
  int len(String k) => data[k] is String ? (data[k] as String).length : 0;
  while (len('attachment') + len('coa') > maxSyncedAttachmentChars) {
    data[len('attachment') >= len('coa') ? 'attachment' : 'coa'] = null;
  }
}

/// 2. envoi des lignes modifiées localement (`dirty = 1`) et des suppressions
///    (`sync_deletions`) des tables que le rôle du compte peut modifier,
///    horodatées par le serveur (`syncedAt`), avec une entrée du journal
///    d'audit par ligne.
///
/// En cas de conflit (même ligne modifiée sur deux appareils), la version
/// la plus récente (`updated_at`) l'emporte. La base locale reste la source
/// des écrans : sans réseau, l'app fonctionne normalement et rattrape au
/// retour du réseau.
class SyncEngine {
  final Future<Database> Function() openDatabase;
  final FirestoreRest firestore;
  final FirebaseRestConfig config;
  final SyncStore store;

  SyncEngine({required this.openDatabase, required this.firestore, required this.config, required this.store});

  final _columns = <String, Set<String>>{};

  /// Clé de stockage propre au projet, à l'entreprise ([scope]) et au compte.
  String _key(String scope, String name, String suffix) =>
      'sync3_${name}_${config.projectId}_${scope.replaceAll('/', '_')}_$suffix';

  /// Première connexion de ce compte à l'entreprise [scope]
  /// (`companies/{cid}`) sur cet appareil : les données saisies ici (hors
  /// données de démarrage jamais modifiées) des tables que le rôle peut
  /// modifier seront envoyées.
  Future<void> prepareFirstSync(String scope, String uid, {Set<String>? writable, Map<String, Set<String>> writableRows = const {}}) async {
    final key = _key(scope, 'initialized', uid);
    if (await store.read(key) != null) return;
    final db = await openDatabase();
    for (final table in LocalDatabase.dataTables) {
      if (writable == null || writable.contains(table)) {
        await db.update(table, {'dirty': 1}, where: 'updated_at > 0');
      } else if (writableRows[table] case final ids? when ids.isNotEmpty) {
        await db.update(table, {'dirty': 1}, where: 'updated_at > 0 and ${_idIn(ids)}', whereArgs: ids.toList());
      }
    }
    await store.write(key, DateTime.now().toIso8601String());
  }

  /// Lit d'abord les changements des autres appareils (une version distante
  /// plus récente remplace une modification locale plus ancienne), puis
  /// envoie ce qui reste à envoyer — dans l'ordre inverse, un appareil
  /// pourrait écraser sur le serveur une version plus récente venue
  /// d'ailleurs.
  ///
  /// [writable] : tables que le compte peut modifier (toutes par défaut) ;
  /// les modifications locales des autres tables sont abandonnées au profit
  /// de la version de l'équipe. [actor] : auteur inscrit au journal d'audit.
  ///
  /// [scope] : chemin des données de l'entreprise (`companies/{cid}`).
  Future<SyncReport> sync(
    AuthSession session, {
    required String scope,
    Set<String>? writable,
    Map<String, Set<String>> writableRows = const {},
    AuditActor? actor,
  }) async {
    final allowed = writable ?? LocalDatabase.dataTables.toSet();
    await _discardForbidden(scope, session, allowed, writableRows);
    final pulled = await _pull(scope, session);
    final pushed = await _push(scope, session, allowed, actor, writableRows);
    return SyncReport(pushed: pushed, pulled: pulled);
  }

  /// Réparation : oublie où en est la lecture de chaque table, donc la
  /// prochaine synchronisation relit tout depuis le serveur. Les modifications
  /// locales en attente ne sont PAS touchées (la plus récente l'emporte).
  Future<void> resetPullCursors(String scope, String uid) async {
    for (final table in LocalDatabase.dataTables) {
      await store.write(_key(scope, 'last', '${uid}_$table'), null);
    }
  }

  /// Modifications locales d'une table que le rôle ne permet pas d'envoyer
  /// (ex: puits modifié avant de rejoindre l'équipe en opérateur) : elles
  /// sont abandonnées et la table est relue entièrement depuis Firestore.
  Future<void> _discardForbidden(
    String scope,
    AuthSession session,
    Set<String> allowed,
    Map<String, Set<String>> writableRows,
  ) async {
    final db = await openDatabase();
    for (final table in LocalDatabase.dataTables) {
      if (allowed.contains(table)) continue;
      // Lignes précises autorisées (ex: date/heure du relevé des bouteilles
      // de gaz) : seules les autres lignes modifiées sont abandonnées.
      final ids = writableRows[table] ?? const <String>{};
      final dirty = ids.isEmpty
          ? await db.update(table, {'dirty': 0, 'updated_at': 0}, where: 'dirty = 1')
          : await db.update(
              table,
              {'dirty': 0, 'updated_at': 0},
              where: 'dirty = 1 and not (${_idIn(ids)})',
              whereArgs: ids.toList(),
            );
      final deletions = await db.delete('sync_deletions', where: 'table_name = ?', whereArgs: [table]);
      if (dirty > 0 || deletions > 0) await store.write(_key(scope, 'last', '${session.uid}_$table'), null);
    }
  }

  // ------------------------------------------------------------- Envoi

  /// Repère de dernière modification, mis à jour à chaque envoi.
  Map<String, Object?> _metaWrite(String scope, String uid) => {
    'update': {
      'name': config.documentName('$scope/meta/sync'),
      'fields': encodeFields({'lastChangeBy': uid}),
    },
    'updateMask': {
      'fieldPaths': ['lastChangeBy'],
    },
    'updateTransforms': [
      {'fieldPath': 'lastChange', 'setToServerValue': 'REQUEST_TIME'},
    ],
  };

  /// Condition SQL « id dans la liste » (une valeur `?` par id).
  static String _idIn(Set<String> ids) => 'id in (${List.filled(ids.length, '?').join(', ')})';

  Future<int> _push(
    String scope,
    AuthSession session,
    Set<String> allowed,
    AuditActor? actor,
    Map<String, Set<String>> writableRows,
  ) async {
    final db = await openDatabase();
    final describe = _Describer(db);
    var count = 0;
    for (final table in LocalDatabase.dataTables) {
      final rowIds = allowed.contains(table) ? const <String>{} : (writableRows[table] ?? const <String>{});
      if (!allowed.contains(table) && rowIds.isEmpty) continue;
      // Boucle par lots ; garde-fou contre une boucle infinie si une ligne
      // est modifiée en continu pendant l'envoi.
      for (var guard = 0; guard < 200; guard++) {
        final rows = rowIds.isEmpty
            ? await db.query(table, where: 'dirty = 1', limit: _pushBatch)
            : await db.query(table, where: 'dirty = 1 and ${_idIn(rowIds)}', whereArgs: rowIds.toList(), limit: _pushBatch);
        if (rows.isEmpty) break;
        final writes = <Map<String, Object?>>[];
        final previous = actor == null ? const <String, Map<String, Object?>?>{} : await _previousDocs(scope, session, table, rows);
        for (final row in rows) {
          writes.add(_upsertWrite(scope, table, row));
          if (actor != null) {
            final id = row['id'] as String;
            final before = previous[id];
            final known = previous.containsKey(id);
            final created = known && (before == null || before['deleted'] == true);
            writes.add(
              auditWrite(
                config,
                scope,
                actor,
                action: 'save',
                table: table,
                docId: row['id'] as String,
                label: await describe(table, row),
                changedAt: (row['updated_at'] as num?)?.toInt(),
                op: !known ? '' : (created ? 'create' : 'update'),
                refId: _refIdOf(table, row) ?? '',
                changes: known && !created ? AuditChange.encode(_diff(before!, row)) : '',
              ),
            );
          }
        }
        await firestore.commit(session.idToken, [...writes, _metaWrite(scope, session.uid)]);
        for (final row in rows) {
          // Seulement si la ligne n'a pas changé entre-temps (sinon elle
          // reste à envoyer au prochain passage).
          await db.update(
            table,
            {'dirty': 0},
            where: 'id = ? and updated_at = ?',
            whereArgs: [row['id'], row['updated_at']],
          );
        }
        count += rows.length;
      }
    }

    final tables = allowed.where(LocalDatabase.dataTables.contains).toList();
    if (tables.isEmpty) return count;
    final inTables = 'table_name in (${List.filled(tables.length, '?').join(', ')})';
    for (var guard = 0; guard < 200; guard++) {
      final deletions = await db.query('sync_deletions', where: inTables, whereArgs: tables, limit: _pushBatch);
      if (deletions.isEmpty) break;
      final writes = <Map<String, Object?>>[];
      for (final d in deletions) {
        final table = d['table_name'] as String;
        final id = d['row_id'] as String;
        writes.add(_write(scope, table, id, {'deleted': true, 'updated_at': d['deleted_at']}));
        if (actor != null) {
          writes.add(
            auditWrite(
              config,
              scope,
              actor,
              action: 'delete',
              table: table,
              docId: id,
              label: (d['label'] as String?) ?? id,
              changedAt: (d['deleted_at'] as num?)?.toInt(),
            ),
          );
        }
      }
      await firestore.commit(session.idToken, [...writes, _metaWrite(scope, session.uid)]);
      for (final d in deletions) {
        await db.delete(
          'sync_deletions',
          where: 'table_name = ? and row_id = ? and deleted_at = ?',
          whereArgs: [d['table_name'], d['row_id'], d['deleted_at']],
        );
      }
      count += deletions.length;
    }
    return count;
  }

  /// Version actuelle de chaque ligne sur le serveur (pour le « avant →
  /// après » du journal d'audit). Absent de la table = inconnu ; `null` = la
  /// ligne n'existe pas encore. Ignoré au-delà de 60 lignes (coût de lecture).
  Future<Map<String, Map<String, Object?>?>> _previousDocs(
    String scope,
    AuthSession session,
    String table,
    List<Map<String, Object?>> rows,
  ) async {
    final out = <String, Map<String, Object?>?>{};
    if (rows.length > 60) return out;
    for (var i = 0; i < rows.length; i += 10) {
      await Future.wait(
        rows.skip(i).take(10).map((row) async {
          final id = row['id'] as String;
          try {
            final doc = await firestore.getDocument(session.idToken, '$scope/$table/$id');
            out[id] = doc == null ? null : decodeFields(doc['fields'] as Map<String, Object?>?);
          } catch (_) {}
        }),
      );
    }
    return out;
  }

  static const _auditIgnored = {'id', 'dirty', 'updated_at', 'syncedAt', 'deleted', 'changedAt', 'photo', 'params_json'};

  static String _norm(Object? v) {
    if (v == null) return '';
    if (v is bool) return v ? '1' : '0';
    if (v is num) {
      final d = v.toDouble();
      return d == d.roundToDouble() ? d.toInt().toString() : d.toString();
    }
    return '$v';
  }

  /// Image (base64 / data URI) : on ne la recopie jamais dans le journal.
  static bool _isImage(String v) =>
      v.startsWith('data:image') || (v.length > 200 && RegExp(r'^[A-Za-z0-9+/=\s]+$').hasMatch(v));

  static Map<String, Object?>? _jsonMap(String v) {
    if (v.isEmpty) return const {};
    if (!v.startsWith('{')) return null;
    try {
      final d = jsonDecode(v);
      return d is Map ? {for (final e in d.entries) '${e.key}': e.value is Map || e.value is List ? jsonEncode(e.value) : e.value} : null;
    } catch (_) {
      return null;
    }
  }

  static String _short(String v) => _isImage(v) ? '[image]' : (v.length > 60 ? '${v.substring(0, 57)}…' : v);

  /// Champs qui diffèrent entre la version du serveur et la ligne locale.
  static List<AuditChange> _diff(Map<String, Object?> before, Map<String, Object?> after) {
    final out = <AuditChange>[];
    for (final key in after.keys) {
      if (_auditIgnored.contains(key)) continue;
      final a = _norm(before[key]);
      final b = _norm(after[key]);
      if (a == b) continue;
      final ma = _jsonMap(a), mb = _jsonMap(b);
      if (ma != null && mb != null) {
        // Valeurs JSON (ex: relevés d'une tournée) : un changement par champ.
        for (final k in {...ma.keys, ...mb.keys}) {
          final x = _norm(ma[k]), y = _norm(mb[k]);
          if (x != y) out.add(AuditChange(k, _short(x), _short(y)));
        }
        continue;
      }
      out.add(AuditChange(key, _short(a), _short(b)));
    }
    return out;
  }

  /// Élément vers lequel mène une entrée du journal (puits, point, article).
  static String? _refIdOf(String table, Map<String, Object?> row) => switch (table) {
    'wells' || 'sample_points' || 'stock_items' => row['id'] as String?,
    'analysis_records' || 'interventions' || 'well_rounds' => row['well_id'] as String?,
    'plant_analyses' || 'plant_thresholds' => row['point_id'] as String?,
    'stock_movements' => row['item_id'] as String?,
    _ => null,
  };

  Map<String, Object?> _upsertWrite(String scope, String table, Map<String, Object?> row) {
    final data = Map<String, Object?>.from(row)..remove('dirty');
    // Firestore refuse une propriété de plus de ~1 Mo : une pièce jointe trop
    // lourde reste sur cet appareil mais ne bloque plus toute la synchronisation.
    limitSyncedFiles(data);
    data['deleted'] = false;
    return _write(scope, table, row['id'] as String, data);
  }

  /// Remplace entièrement le document et lui donne l'heure du serveur dans
  /// `syncedAt` (base de la lecture incrémentale des autres appareils).
  Map<String, Object?> _write(String scope, String table, String id, Map<String, Object?> data) => {
    'update': {'name': config.documentName('$scope/$table/$id'), 'fields': encodeFields(data)},
    'updateTransforms': [
      {'fieldPath': 'syncedAt', 'setToServerValue': 'REQUEST_TIME'},
    ],
  };

  // ------------------------------------------------------------- Lecture

  Future<int> _pull(String scope, AuthSession session) async {
    final db = await openDatabase();
    // Rien de nouveau depuis la dernière lecture complète : une seule lecture
    // (le repère) au lieu d'une requête par table.
    final metaKey = _key(scope, 'meta', session.uid);
    var complete = true;
    for (final table in LocalDatabase.dataTables) {
      if (await store.read(_key(scope, 'last', '${session.uid}_$table')) == null) complete = false;
    }
    final meta = await firestore.getDocument(session.idToken, '$scope/meta/sync');
    final lastChange = meta == null ? null : decodeFields(meta['fields'] as Map<String, Object?>?)['lastChange'] as String?;
    final seen = await store.read(metaKey);
    if (complete && (lastChange == null || (seen != null && !DateTime.parse(lastChange).isAfter(DateTime.parse(seen))))) {
      return 0;
    }
    var applied = 0;
    for (final table in LocalDatabase.dataTables) {
      final key = _key(scope, 'last', '${session.uid}_$table');
      final last = await store.read(key) ?? _epoch;
      final since = DateTime.parse(last).subtract(_pullOverlap).toUtc().toIso8601String();
      var newest = last;
      Map<String, Object?>? cursor;
      for (var guard = 0; guard < 1000; guard++) {
        final docs = await firestore.runQuery(session.idToken, scope, {
          'from': [
            {'collectionId': table},
          ],
          'where': {
            'fieldFilter': {
              'field': {'fieldPath': 'syncedAt'},
              'op': 'GREATER_THAN',
              'value': {'timestampValue': since},
            },
          },
          'orderBy': [
            {
              'field': {'fieldPath': 'syncedAt'},
              'direction': 'ASCENDING',
            },
            {
              'field': {'fieldPath': '__name__'},
              'direction': 'ASCENDING',
            },
          ],
          'startAt': ?cursor,
          'limit': _pullPage,
        });
        for (final doc in docs) {
          if (await _apply(db, table, doc)) applied++;
          final syncedAt = decodeFields(doc['fields'] as Map<String, Object?>?)['syncedAt'] as String?;
          if (syncedAt != null && DateTime.parse(syncedAt).isAfter(DateTime.parse(newest))) newest = syncedAt;
        }
        if (docs.length < _pullPage) break;
        final lastDoc = docs.last;
        cursor = {
          'values': [
            (lastDoc['fields'] as Map<String, Object?>)['syncedAt'],
            {'referenceValue': lastDoc['name']},
          ],
          'before': false,
        };
      }
      await store.write(key, newest);
    }
    if (lastChange != null) await store.write(metaKey, lastChange);
    return applied;
  }

  /// Fusionne un document distant dans la base locale. Retourne `true` si
  /// la base locale a changé.
  Future<bool> _apply(Database db, String table, Map<String, Object?> doc) async {
    final id = (doc['name'] as String).split('/').last;
    final data = decodeFields(doc['fields'] as Map<String, Object?>?);
    final deleted = data.remove('deleted') == true;
    data.remove('syncedAt');
    final remoteUpdated = (data['updated_at'] as num?)?.toInt() ?? 0;

    final local = (await db.query(table, where: 'id = ?', whereArgs: [id], limit: 1)).firstOrNull;
    final localWins =
        local != null && local['dirty'] == 1 && ((local['updated_at'] as num?)?.toInt() ?? 0) > remoteUpdated;
    if (localWins) return false;

    if (deleted) {
      if (local == null) return false;
      await db.delete(table, where: 'id = ?', whereArgs: [id]);
      return true;
    }

    // Supprimée ici plus récemment que la version distante : la suppression
    // locale (encore à envoyer) l'emporte.
    final pendingDeletion = (await db.query(
      'sync_deletions',
      where: 'table_name = ? and row_id = ?',
      whereArgs: [table, id],
      limit: 1,
    )).firstOrNull;
    if (pendingDeletion != null && ((pendingDeletion['deleted_at'] as num?)?.toInt() ?? 0) > remoteUpdated) {
      return false;
    }

    // Déjà à jour (ex: document renvoyé par le recouvrement de lecture).
    if (local != null && local['dirty'] == 0 && ((local['updated_at'] as num?)?.toInt() ?? 0) == remoteUpdated) {
      return false;
    }

    final columns = await _tableColumns(db, table);
    final row = <String, Object?>{
      for (final entry in data.entries)
        if (columns.contains(entry.key)) entry.key: entry.value,
      'id': id,
      'updated_at': remoteUpdated,
      'dirty': 0,
    };
    await db.insert(table, row, conflictAlgorithm: ConflictAlgorithm.replace);
    return true;
  }

  Future<Set<String>> _tableColumns(Database db, String table) async {
    return _columns[table] ??= (await db.rawQuery('pragma table_info($table)')).map((c) => c['name'] as String).toSet();
  }
}

/// Description lisible d'une ligne pour le journal d'audit (ex:
/// "PN-01 · BSW = 0.8 %").
class _Describer {
  final Database db;
  _Describer(this.db);

  Map<String, Map<String, Object?>>? _wells;
  Map<String, Map<String, Object?>>? _types;
  Map<String, Map<String, Object?>>? _points;

  Future<Map<String, Map<String, Object?>>> _index(String table) async => {
    for (final row in await db.query(table)) row['id'] as String: row,
  };

  Future<String> call(String table, Map<String, Object?> row) async {
    String v(String key) => '${row[key] ?? ''}';
    switch (table) {
      case 'wells':
        return '${v('code')} — ${v('name')}';
      case 'analysis_types':
        return '${v('label')} (${v('unit')})';
      case 'analysis_records':
        final wells = _wells ??= await _index('wells');
        final types = _types ??= await _index('analysis_types');
        final type = types[row['type_id']];
        return '${wells[row['well_id']]?['code'] ?? v('well_id')} · ${type?['label'] ?? v('type_id')} = '
                '${v('value')} ${type?['unit'] ?? ''}'
            .trim();
      case 'interventions':
        final wells = _wells ??= await _index('wells');
        final date = v('intervention_date');
        return '${wells[row['well_id']]?['code'] ?? v('well_id')} · ${date.length >= 10 ? date.substring(0, 10) : date}';
      case 'sample_points':
        return '${v('code')} — ${v('name')}';
      case 'plant_analyses':
        final points = _points ??= await _index('sample_points');
        return '${points[row['point_id']]?['code'] ?? v('point_id')} · ${v('analysis_date')}';
      case 'plant_thresholds':
        final points = _points ??= await _index('sample_points');
        return '${points[row['point_id']]?['code'] ?? v('point_id')} · ${v('param_key')} : '
            '${row['min_value'] ?? '—'} – ${row['max_value'] ?? '—'}';
      case 'app_config':
        final value = v('value');
        return '${v('id')} = ${v('id').endsWith('_b64') || SyncEngine._isImage(value) ? '[image]' : value}';
      default:
        return v('id');
    }
  }
}
