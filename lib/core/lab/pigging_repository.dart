import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../data/local_database.dart';
import '../plant/plant_repository.dart' show plantDateKey;

/// Types de pig suggérés (texte libre, pas de liste fermée).
const piggingPigTypeSuggestions = ['Foam pig', 'Bi-di brush pig', 'Bi-di seal pig'];

/// Flowlines proposées d'office à la saisie (d'autres peuvent être tapées).
const piggingFlowlineSuggestions = ['Ritma#1', 'Ahlem#1', 'Ahlem#2', 'Shalbia#1', 'Nawara#1', 'Nawara#2', 'Folla#1'];

/// Un run de pigging d'une flowline (table `pigging_runs`), comme une ligne de
/// la feuille « <Flowline> Flowline Pigging Operation » : run, type de pig,
/// date, analyse des dépôts récupérés (sel / fer / sable en % massique) et
/// quantité de boue collectée (kg).
class PiggingRun {
  final String id;

  /// Flowline concernée (ex : « Ritma-1 »).
  final String flowline;

  /// Libellé du run (ex : « Run-3 »).
  final String runLabel;
  final String pigType;

  /// Jour du run, au format [plantDateKey].
  final String date;
  final double? salt;
  final double? iron;
  final double? sand;
  final double? sludgeKg;

  /// Condensat / eau estimés recueillis au séparateur de test pendant le pigging (m³).
  final double? condensateM3;
  final double? waterM3;
  final String comment;

  /// Photo jointe (JPEG en base64), facultative.
  final String? photo;
  final String operatorName;
  final int sortOrder;

  const PiggingRun({
    required this.id,
    required this.flowline,
    required this.runLabel,
    this.pigType = '',
    required this.date,
    this.salt,
    this.iron,
    this.sand,
    this.sludgeKg,
    this.condensateM3,
    this.waterM3,
    this.comment = '',
    this.photo,
    this.operatorName = '',
    this.sortOrder = 0,
  });

  DateTime get day {
    final p = date.split('-');
    if (p.length != 3) return DateTime.now();
    return DateTime(int.tryParse(p[0]) ?? 2000, int.tryParse(p[1]) ?? 1, int.tryParse(p[2]) ?? 1);
  }

  /// Au moins un résultat d'analyse saisi.
  bool get hasAnalysis => salt != null || iron != null || sand != null;

  Map<String, Object?> toRow() => {
    'flowline': flowline,
    'run_label': runLabel,
    'pig_type': pigType,
    'run_date': date,
    'salt': salt,
    'iron': iron,
    'sand': sand,
    'sludge_kg': sludgeKg,
    'condensate_m3': condensateM3,
    'water_m3': waterM3,
    'comment': comment.isEmpty ? null : comment,
    'photo': photo,
    'operator_name': operatorName,
  };

  static PiggingRun fromRow(Map<String, Object?> row) => PiggingRun(
    id: row['id'] as String,
    flowline: row['flowline'] as String? ?? '',
    runLabel: row['run_label'] as String? ?? '',
    pigType: row['pig_type'] as String? ?? '',
    date: row['run_date'] as String? ?? '',
    salt: (row['salt'] as num?)?.toDouble(),
    iron: (row['iron'] as num?)?.toDouble(),
    sand: (row['sand'] as num?)?.toDouble(),
    sludgeKg: (row['sludge_kg'] as num?)?.toDouble(),
    condensateM3: (row['condensate_m3'] as num?)?.toDouble(),
    waterM3: (row['water_m3'] as num?)?.toDouble(),
    comment: row['comment'] as String? ?? '',
    photo: row['photo'] as String?,
    operatorName: row['operator_name'] as String? ?? '',
    sortOrder: (row['sort_order'] as num?)?.toInt() ?? 0,
  );
}

/// Valeur numérique à afficher (sans « .0 » inutile), vide si non renseignée.
String piggingNumber(double? v) {
  if (v == null) return '';
  return v == v.roundToDouble() ? v.toInt().toString() : v.toString();
}

/// Runs d'un jour, groupés par flowline (ordre alphabétique) puis par ordre de
/// saisie — pour les rapports PDF.
Map<String, List<PiggingRun>> groupPiggingByFlowline(Iterable<PiggingRun> runs) {
  final byLine = <String, List<PiggingRun>>{};
  for (final r in runs) {
    byLine.putIfAbsent(r.flowline, () => []).add(r);
  }
  final keys = byLine.keys.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  return {
    for (final k in keys) k: byLine[k]!..sort((a, b) {
      final byDate = a.date.compareTo(b.date);
      return byDate != 0 ? byDate : a.sortOrder.compareTo(b.sortOrder);
    }),
  };
}

/// Tous les runs de pigging, du plus récent au plus ancien : l'écran filtre
/// ensuite par flowline.
final piggingControllerProvider = StateNotifierProvider<PiggingController, List<PiggingRun>>((ref) => PiggingController());

class PiggingController extends StateNotifier<List<PiggingRun>> {
  PiggingController() : super(const []) {
    reload();
  }

  final _uuid = const Uuid();

  Future<void> reload() async {
    state = await loadPiggingRuns();
  }

  /// Flowlines déjà connues (pour les suggestions de saisie).
  List<String> get flowlines => ({for (final r in state) r.flowline}.where((f) => f.isNotEmpty).toList()..sort());

  /// Flowlines à proposer dans le formulaire : celles de la liste d'office,
  /// puis celles déjà saisies qui n'y figurent pas.
  List<String> get flowlineChoices {
    final out = [...piggingFlowlineSuggestions];
    for (final f in flowlines) {
      if (!out.any((o) => o.toLowerCase() == f.toLowerCase())) out.add(f);
    }
    return out;
  }

  /// Libellé du prochain run d'une flowline : « Run-N ».
  String nextRunLabel(String flowline) {
    final n = state.where((r) => r.flowline.toLowerCase() == flowline.trim().toLowerCase()).length + 1;
    return 'Run-$n';
  }

  Future<void> save({
    String? id,
    required String flowline,
    required String runLabel,
    required String pigType,
    required DateTime day,
    double? salt,
    double? iron,
    double? sand,
    double? sludgeKg,
    double? condensateM3,
    double? waterM3,
    String comment = '',
    String? photo,
    String operatorName = '',
  }) async {
    final db = await LocalDatabase.instance.database;
    final run = PiggingRun(
      id: id ?? 'pg_${_uuid.v4()}',
      flowline: flowline.trim(),
      runLabel: runLabel.trim(),
      pigType: pigType.trim(),
      date: plantDateKey(day),
      salt: salt,
      iron: iron,
      sand: sand,
      sludgeKg: sludgeKg,
      condensateM3: condensateM3,
      waterM3: waterM3,
      comment: comment.trim(),
      photo: photo,
      operatorName: operatorName,
    );
    if (id == null) {
      final sort = state.isEmpty ? 0 : state.map((e) => e.sortOrder).reduce((a, b) => a > b ? a : b) + 1;
      await db.insert('pigging_runs', LocalDatabase.stamp({'id': run.id, ...run.toRow(), 'sort_order': sort}));
    } else {
      await db.update('pigging_runs', LocalDatabase.stamp(run.toRow()), where: 'id = ?', whereArgs: [id]);
    }
    await reload();
    LocalDatabase.instance.notifyChange();
  }

  Future<void> delete(String id) async {
    final db = await LocalDatabase.instance.database;
    final run = state.where((e) => e.id == id).firstOrNull;
    final label = run == null ? id : '${run.flowline} ${run.runLabel}'.trim();
    await LocalDatabase.recordDeletion(db, 'pigging_runs', id, label: label);
    await db.delete('pigging_runs', where: 'id = ?', whereArgs: [id]);
    await reload();
    LocalDatabase.instance.notifyChange();
  }
}

/// Tous les runs, triés par date puis ordre de saisie (lecture directe de la
/// base, pour les rapports PDF — fonction pure, sans contexte Riverpod).
Future<List<PiggingRun>> loadPiggingRuns({DateTime? day}) async {
  final db = await LocalDatabase.instance.database;
  final rows = await db.query(
    'pigging_runs',
    where: day == null ? null : 'run_date = ?',
    whereArgs: day == null ? null : [plantDateKey(day)],
    orderBy: 'run_date, sort_order',
  );
  return rows.map(PiggingRun.fromRow).toList();
}

String _normLine(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

/// Runs de pigging rattachés à un puits : la flowline porte le nom ou le code
/// du puits (« Ritma#1 », « Ritma-1 » et « RITMA 1 » sont la même).
Future<List<PiggingRun>> loadPiggingRunsForWell({required String name, required String code}) async {
  final keys = {_normLine(name), _normLine(code)}..remove('');
  if (keys.isEmpty) return const [];
  return [
    for (final r in await loadPiggingRuns())
      if (keys.contains(_normLine(r.flowline))) r,
  ];
}
