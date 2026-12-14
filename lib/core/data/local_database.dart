import '../machines/machine_history.dart';
import 'dart:async';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import '../plant/plant_catalog.dart';
import '../platform/app_platform.dart';

/// Base locale SQLite (sqflite) : source de données de l'app sur chaque
/// appareil. Quand un compte de synchronisation est connecté (Réglages ›
/// Synchronisation), elle est recopiée dans Firestore et fusionnée avec les
/// autres appareils (voir `lib/core/sync/`).
///
/// Chaque ligne porte `updated_at` (ms depuis l'époque, 0 = donnée de
/// démarrage jamais modifiée) et `dirty` (1 = modification locale pas encore
/// envoyée) ; les suppressions sont notées dans `sync_deletions` pour être
/// propagées aux autres appareils.
class LocalDatabase {
  LocalDatabase._();
  static final LocalDatabase instance = LocalDatabase._();

  /// Version du schéma (voir `onUpgrade`), enregistrée dans les sauvegardes.
  static const schemaVersion = 41;

  /// Tables sauvegardées / restaurées / synchronisées.
  static const dataTables = [
    'wells',
    'analysis_types',
    'analysis_records',
    'interventions',
    // Module Usine CPF (v7).
    'sample_points',
    'plant_analyses',
    'plant_thresholds',
    // Paramètres partagés (heure limite des analyses...), v8.
    'app_config',
    // Circuits configurables (remplace l'énumération fixe), v9.
    'plant_circuits',
    // Schémas de l'usine (dessin intégré, image importée ou fond vierge), v11.
    'plant_schemas',
    // Paramètres personnalisés et modèles de paramètres modifiables, v12.
    'plant_params',
    'plant_profiles',
    // Gestion de stock (articles + mouvements), v13.
    'stock_items',
    'stock_movements',
    // Tournées des opérateurs de puits (relevés par puits et du site), v23.
    'well_rounds',
    // Bouteilles de gaz pressurisées du laboratoire, v29.
    'gas_bottles',
    // Échantillons envoyés au labo, par jour (page "Scope of Work"), v30.
    'sample_manifest',
    // Procédures d'analyse (SOP, PDF joints), v36.
    'sops',
    // Opérations de pigging des flowlines (runs, type de pig, analyse des dépôts), v39.
    'pigging_runs',
  ];

  /// Tables qui ont reçu les colonnes de synchronisation par migration (v6) ;
  /// les suivantes sont créées directement avec.
  static const _v6Tables = ['wells', 'analysis_types', 'analysis_records', 'interventions'];

  Database? _db;

  Future<Database> get database async => _db ??= await _open();

  final _changes = StreamController<void>.broadcast();

  /// Émis après chaque modification locale (saisie, correction, suppression)
  /// : la synchronisation s'en sert pour envoyer les changements.
  Stream<void> get changes => _changes.stream;

  void notifyChange() => _changes.add(null);

  /// Colonnes de suivi à ajouter à une ligne écrite localement.
  static Map<String, Object?> stamp(Map<String, Object?> row) => {
    ...row,
    'updated_at': DateTime.now().millisecondsSinceEpoch,
    'dirty': 1,
  };

  /// Efface toutes les données de cet appareil et remet les données de
  /// démarrage : utilisé quand l'appareil passe à une autre entreprise, pour
  /// que les données d'une entreprise ne partent jamais dans une autre.
  Future<void> resetToSeed() async {
    final db = await database;
    await db.transaction((txn) async {
      for (final table in dataTables) {
        await txn.delete(table);
      }
      await txn.delete('sync_deletions');
    });
    await _seed(db);
    notifyChange();
  }

  /// Note la suppression d'une ligne pour la propager aux autres appareils.
  /// [label] : description lisible de la ligne supprimée (ex: "PN-01 · BSW =
  /// 0.8 %"), pour le journal d'audit — la ligne elle-même n'existe déjà
  /// plus au moment où elle est envoyée au serveur.
  static Future<void> recordDeletion(DatabaseExecutor db, String table, String id, {String? label}) =>
      db.insert('sync_deletions', {
        'table_name': table,
        'row_id': id,
        'deleted_at': DateTime.now().millisecondsSinceEpoch,
        'label': label,
      }, conflictAlgorithm: ConflictAlgorithm.replace);

  /// Chemin du fichier de base (affiché dans Réglages › Données). Sur PC, dans
  /// AppData (dossier de l'app) plutôt que dans "Documents", visible et
  /// modifiable par l'utilisateur.
  Future<String> get path async {
    // Navigateur : simple nom de base (stockée dans IndexedDB).
    if (isWeb) return 'suivi_puits.db';
    final dir = isAndroid || isIOS ? await getApplicationDocumentsDirectory() : await getApplicationSupportDirectory();
    return p.join(dir.path, 'suivi_puits.db');
  }

  Future<Database> _open() async => openAt(await path);

  /// Ouvre (ou crée) une base au schéma de l'app à [dbPath] — utilisé par
  /// l'app, et par les tests de synchronisation pour simuler plusieurs
  /// appareils.
  static Future<Database> openAt(String dbPath, {DatabaseFactory? factory}) async {
    return (factory ?? databaseFactory).openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: schemaVersion,
        onCreate: (db, version) async {
          await db.execute('''
          create table wells (
            id text primary key,
            code text not null,
            name text not null,
            active integer not null default 1,
            group_name text not null default '',
            reservoir_pressure real
          )
        ''');
          await db.execute('''
          create table analysis_types (
            id text primary key,
            label text not null,
            unit text not null,
            min_value real not null,
            max_value real not null,
            frequency text not null,
            group_label text not null default ''
          )
        ''');
          await db.execute('''
          create table analysis_records (
            id text primary key,
            well_id text not null,
            type_id text not null,
            value real not null,
            service_key text not null,
            operator_name text not null,
            operator_id text,
            comment text,
            recorded_at text not null,
            start_time text,
            end_time text
          )
        ''');
          await _createInterventionsTable(db);
          await _addSyncColumns(db);
          await _createPlantTables(db);
          await _migrateV8(db);
          await _createPlantCircuitsTable(db);
          await _createPlantSchemasTable(db);
          await _createPlantParamTables(db);
          await _createStockTables(db);
          await _createRoundsTable(db);
          await _createGasBottlesTable(db);
          await _createSampleManifestTable(db);
          await _createSopsTable(db);
          await _createPiggingTable(db);
          await createMachineTables(db);
          await _seed(db);
        },
        onUpgrade: (db, oldVersion, newVersion) async {
          if (oldVersion < 2) {
            await db.execute("alter table wells add column group_name text not null default ''");
          }
          if (oldVersion < 3) {
            for (final type in _productionFlowTypes) {
              await db.insert('analysis_types', type, conflictAlgorithm: ConflictAlgorithm.ignore);
            }
          }
          if (oldVersion < 4) {
            // Renomme les puits de démo "Nawara ..." vers des noms génériques —
            // seulement s'ils n'ont pas déjà été renommés par l'utilisateur
            // (on ne touche qu'aux id/nom encore identiques au seed d'origine).
            for (final rename in _wellRenames) {
              await db.update(
                'wells',
                {'code': rename['newCode'], 'name': rename['newName']},
                where: 'id = ? and name = ?',
                whereArgs: [rename['id'], rename['oldName']],
              );
            }
          }
          if (oldVersion < 5) {
            // Journal des interventions + pression de gisement (Pr) par puits
            // + type "Pression de fond (Pwf)" : de quoi calculer le PI.
            await db.execute('alter table wells add column reservoir_pressure real');
            await _createInterventionsTable(db);
            await db.insert('analysis_types', _bottomHolePressureType, conflictAlgorithm: ConflictAlgorithm.ignore);
          }
          if (oldVersion < 6) {
            // Synchronisation entre appareils : date de modification + marqueur
            // "à envoyer" + journal des suppressions. Les données déjà saisies
            // reçoivent une date de modification (> 0) ; les puits et types de
            // démarrage jamais modifiés restent à 0, pour ne jamais écraser une
            // version modifiée sur un autre appareil.
            await _addSyncColumns(db);
            final now = DateTime.now().millisecondsSinceEpoch;
            await db.update('analysis_records', {'updated_at': now});
            await db.update('interventions', {'updated_at': now});
            await _stampModifiedSeeds(db, 'wells', _seedWells, now);
            await _stampModifiedSeeds(db, 'analysis_types', _seedTypes, now);
          }
          if (oldVersion < 7) {
            // Module Usine CPF : points de prélèvement, analyses, seuils.
            await _createPlantTables(db);
            await _seedPlantPoints(db);
          }
          if (oldVersion < 8) {
            // Administration : type, statut et coordonnées des puits,
            // paramètres choisis par point, alerte activable par seuil,
            // paramètres partagés.
            await _migrateV8(db);
          }
          if (oldVersion < 9) {
            // Circuits configurables par l'administrateur (Administration >
            // Circuits), remplace l'énumération fixe condensat/eau/gaz/amine.
            await _createPlantCircuitsTable(db);
            await _seedPlantCircuits(db);
          }
          if (oldVersion < 10) {
            // Circuit "Traitement eau" (puits, chloration, stockage, osmose
            // inverse) ajouté aux données de démarrage.
            await _seedPlantCircuits(db);
            await _seedPlantPoints(db);
          }
          if (oldVersion < 11) {
            // Schémas configurables : plusieurs schémas, points placés par
            // l'administrateur (Usine › Schéma › Configurer).
            await _createPlantSchemasTable(db);
            await _seedPlantSchemas(db);
          }
          if (oldVersion < 12) {
            // Paramètres personnalisés et modèles modifiables
            // (Administration > Paramètres et modèles).
            await _createPlantParamTables(db);
          }
          if (oldVersion < 13) {
            // Gestion de stock : articles (chimie, pièces, consommables...)
            // et mouvements (entrées/sorties), avec alerte de seuil bas.
            await _createStockTables(db);
          }
          if (oldVersion < 14) {
            // Plusieurs analyses possibles pour un même point le même jour
            // (plusieurs prélèvements) : l'unicité point + jour n'est plus
            // imposée en base, seule la saisie manuelle en décide.
            await db.execute('drop index if exists plant_analyses_point_date');
          }
          if (oldVersion >= 7 && oldVersion < 15) {
            // Heure de début et de fin du prélèvement/essai (facultatives),
            // en plus de la date. Seulement si la table existait déjà avant
            // cette mise à niveau : sinon elle vient d'être créée avec ces
            // colonnes par `_createPlantTables` (ci-dessus, oldVersion < 7).
            await db.execute('alter table plant_analyses add column start_time text');
            await db.execute('alter table plant_analyses add column end_time text');
          }
          if (oldVersion >= 12 && oldVersion < 16) {
            // Masquage d'un paramètre intégré (retiré du catalogue sans
            // toucher au code) : même mécanisme qu'une surcharge de
            // paramètre personnalisé, avec ce drapeau en plus.
            await db.execute('alter table plant_params add column hidden integer not null default 0');
          }
          if (oldVersion >= 7 && oldVersion < 17) {
            // Photo jointe à une analyse (ex: aspect visuel, étiquette
            // d'échantillon), facultative.
            await db.execute('alter table plant_analyses add column photo text');
          }
          if (oldVersion >= 6 && oldVersion < 18) {
            // Description lisible d'une ligne supprimée, pour le journal
            // d'audit (la ligne elle-même n'existe déjà plus à l'envoi).
            await db.execute('alter table sync_deletions add column label text');
          }
          if (oldVersion >= 13 && oldVersion < 19) {
            // Suivi annuel du stock : référence, MMN, consommation de
            // l'année précédente (vide = nouveau produit) et commande en
            // attente de livraison.
            await db.execute("alter table stock_items add column reference text not null default ''");
            await db.execute("alter table stock_items add column mmn text not null default ''");
            await db.execute('alter table stock_items add column prev_consumption real');
            await db.execute('alter table stock_items add column pending_order real not null default 0');
          }
          if (oldVersion < 20) {
            // Test de puits (choke, tête de puits, injection chimique,
            // séparateur de test) : nouveaux types d'analyse "à la demande",
            // modifiables ensuite comme n'importe quel type (Administration
            // › Types d'analyses).
            for (final type in _wellTestTypes) {
              await db.insert('analysis_types', type, conflictAlgorithm: ConflictAlgorithm.ignore);
            }
          }
          if (oldVersion < 21) {
            // Regroupement visuel des types d'analyse (ex: "Tête de puits",
            // "Séparateur de test") : saisie et résultat affichés par
            // section plutôt qu'en liste plate. Appliqué après l'ajout de la
            // colonne, quel que soit l'état précédent (fonctionne aussi bien
            // si les types "test de puits" viennent d'être insérés ci-dessus
            // dans ce même passage, que s'ils existaient déjà depuis la v20).
            await db.execute("alter table analysis_types add column group_label text not null default ''");
            await _applyWellTestGroups(db);
          }
          if (oldVersion < 23) {
            await _createRoundsTable(db);
          }
          if (oldVersion == 23) {
            // Photo jointe à une tournée.
            await db.execute('alter table well_rounds add column photo text');
          }
          if (oldVersion < 22) {
            // Heure de début / fin du test de puits (facultatives), comme
            // pour un prélèvement Usine (v15).
            await db.execute('alter table analysis_records add column start_time text');
            await db.execute('alter table analysis_records add column end_time text');
          }
          if (oldVersion >= 7 && oldVersion < 25) {
            // Commentaire par paramètre hors seuil (justification de la
            // valeur), en plus du commentaire général de l'analyse. Comme
            // pour `photo` ci-dessus : sans la borne basse, une mise à jour
            // depuis une version antérieure à la création de `plant_analyses`
            // (oldVersion < 7, qui la crée déjà avec cette colonne via
            // `_createPlantTables`) tenterait de l'ajouter une seconde fois.
            await db.execute('alter table plant_analyses add column param_comments_json text');
          }
          // Les 3 blocs suivants portent tous sur `stock_items` : bornés par
          // `>= 13` (comme `photo` et `param_comments_json` ci-dessus), car
          // `_createStockTables` (appelée pour `oldVersion < 13`) crée déjà
          // cette table avec toutes ses colonnes actuelles, y compris
          // celles-ci — sans la borne basse, une mise à jour depuis une
          // version antérieure à v13 tenterait de les ajouter une seconde
          // fois.
          if (oldVersion >= 13 && oldVersion < 26) {
            // Pièce jointe d'un article de stock (certificat, fiche de
            // données de sécurité...), PDF ou image.
            await db.execute('alter table stock_items add column attachment text');
            await db.execute('alter table stock_items add column attachment_name text');
          }
          if (oldVersion >= 13 && oldVersion < 27) {
            // Consommation de l'année en cours saisie à la main (relevé
            // connu), au lieu du calcul automatique depuis les sorties.
            await db.execute('alter table stock_items add column consumption_override real');
          }
          if (oldVersion >= 13 && oldVersion < 28) {
            // Zone/affectation (Chimique, ARO, Wells, CPF, Laboratoire...) :
            // le suivi annuel s'affiche en un tableau par zone.
            await db.execute("alter table stock_items add column zone text not null default ''");
          }
          if (oldVersion < 29) {
            // Bouteilles de gaz pressurisées du laboratoire, pour le relevé
            // ajouté en fin de rapport usine.
            await _createGasBottlesTable(db);
          }
          if (oldVersion < 30) {
            // Échantillons envoyés au labo, par jour, pour la page "Scope of
            // Work" du rapport usine.
            await _createSampleManifestTable(db);
          }
          if (oldVersion >= 13 && oldVersion < 31) {
            // Date d'expiration d'un article de stock (ISO yyyy-MM-dd).
            await db.execute('alter table stock_items add column expiry_date text');
          }
          if (oldVersion >= 7 && oldVersion < 33) {
            // Titre (légende) de la photo jointe à une analyse.
            await db.execute('alter table plant_analyses add column photo_title text');
          }
          if (oldVersion < 37) {
            // Procédures d'analyse (SOP).
            await _createSopsTable(db);
          }
          if (oldVersion < 39) {
            await _createPiggingTable(db);
          }
          if (oldVersion >= 12 && oldVersion < 38) {
            // Méthode d'analyse d'un paramètre (colonne « Méthode » du rapport).
            await db.execute("alter table plant_params add column method text not null default ''");
          }
          if (oldVersion >= 13 && oldVersion < 35) {
            // Certificat d'analyse (COA) joint à un article de stock.
            await db.execute('alter table stock_items add column coa text');
            await db.execute('alter table stock_items add column coa_name text');
          }
          if (oldVersion >= 29 && oldVersion < 34) {
            // Seuil de pression basse par bouteille de gaz.
            await db.execute('alter table gas_bottles add column min_pressure real not null default 20');
          }
          if (oldVersion >= 30 && oldVersion < 34) {
            // Statut d'un échantillon (préparé / envoyé / reçu).
            await db.execute("alter table sample_manifest add column status text not null default ''");
          }
          if (oldVersion >= 30 && oldVersion < 32) {
            // Heure de prélèvement de chaque échantillon (« HH:mm »).
            await db.execute("alter table sample_manifest add column sampling_time text not null default ''");
          }
          if (oldVersion >= 13 && oldVersion < 36) {
            // Conditionnement d'un article de stock (ex: "5L", "100 bag"),
            // distinct de l'unité (L, bag...) — classeur de suivi mensuel.
            await db.execute("alter table stock_items add column packaging text not null default ''");
          }
        },
        // Auto-réparation : une base déjà en version 36 (ouverte par une autre
        // version de l'app) peut ne pas avoir la table des SOP. `if not exists`
        // rend l'appel sans effet quand elle est là.
        onOpen: (db) async {
          await _createSopsTable(db);
          await _createPiggingTable(db);
          // Une version intermédiaire de l'app utilisait déjà « 36 » sans la
          // colonne de conditionnement : on la rajoute si elle manque.
          final paramCols = await db.rawQuery('pragma table_info(plant_params)');
          if (paramCols.isNotEmpty && !paramCols.any((c) => c['name'] == 'method')) {
            await db.execute("alter table plant_params add column method text not null default ''");
          }
          // Photo d'un run de pigging (v40) : ajoutée si la table existe sans elle.
          final pigCols = await db.rawQuery('pragma table_info(pigging_runs)');
          if (pigCols.isNotEmpty && !pigCols.any((c) => c['name'] == 'photo')) {
            await db.execute('alter table pigging_runs add column photo text');
          }
          // Condensat et eau recueillis au séparateur de test pendant le pigging (v41).
          for (final col in ['condensate_m3', 'water_m3']) {
            if (pigCols.isNotEmpty && !pigCols.any((c) => c['name'] == col)) {
              await db.execute('alter table pigging_runs add column $col real');
            }
          }
          final cols = await db.rawQuery('pragma table_info(stock_items)');
          if (cols.isNotEmpty && !cols.any((c) => c['name'] == 'packaging')) {
            await db.execute("alter table stock_items add column packaging text not null default ''");
          }
        },
      ),
    );
  }

  static Future<void> _migrateV8(Database db) async {
    await db.execute("alter table wells add column well_type text not null default ''");
    await db.execute("alter table wells add column status text not null default ''");
    await db.execute('alter table wells add column latitude real');
    await db.execute('alter table wells add column longitude real');
    await db.execute('alter table sample_points add column params_json text');
    await db.execute('alter table plant_thresholds add column alert_enabled integer not null default 1');
    await db.execute('''
      create table if not exists app_config (
        id text primary key,
        value text,
        updated_at integer not null default 0,
        dirty integer not null default 0
      )
    ''');
  }

  static Future<void> _addSyncColumns(Database db) async {
    for (final table in _v6Tables) {
      await db.execute('alter table $table add column updated_at integer not null default 0');
      await db.execute('alter table $table add column dirty integer not null default 0');
    }
    await db.execute('''
      create table if not exists sync_deletions (
        table_name text not null,
        row_id text not null,
        deleted_at integer not null,
        label text,
        primary key (table_name, row_id)
      )
    ''');
  }

  /// Module Usine CPF (voir `lib/core/plant/`). `plant_analyses.values_json`
  /// contient les valeurs mesurées ({"bsw": 0.2, "appearance": "..."}) ;
  /// plusieurs analyses peuvent coexister pour un même point et un même jour
  /// (plusieurs prélèvements) : l'unicité n'est plus imposée en base, voir
  /// `PlantController.saveAnalysis`.
  static Future<void> _createPlantTables(DatabaseExecutor db) async {
    await db.execute('''
      create table if not exists sample_points (
        id text primary key,
        code text not null,
        circuit text not null,
        name text not null,
        equipment text not null default '',
        profile text not null,
        sort_order integer not null default 0,
        active integer not null default 1,
        updated_at integer not null default 0,
        dirty integer not null default 0
      )
    ''');
    await db.execute('''
      create table if not exists plant_analyses (
        id text primary key,
        point_id text not null,
        analysis_date text not null,
        values_json text not null,
        source text not null,
        operator_name text not null default '',
        comment text,
        recorded_at text not null,
        start_time text,
        end_time text,
        photo text,
        photo_title text,
        param_comments_json text,
        updated_at integer not null default 0,
        dirty integer not null default 0
      )
    ''');
    await db.execute('''
      create table if not exists plant_thresholds (
        id text primary key,
        point_id text not null,
        param_key text not null,
        min_value real,
        max_value real,
        updated_at integer not null default 0,
        dirty integer not null default 0
      )
    ''');
  }

  static Future<void> _seedPlantPoints(DatabaseExecutor db) async {
    for (final point in plantSeedPoints) {
      await db.insert('sample_points', point, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
  }

  /// Circuits de l'usine (Administration > Circuits) : regroupent les points
  /// de prélèvement, remplacent l'ancienne énumération fixe condensat/eau/
  /// gaz/amine, désormais éditables (nom, couleur, icône, profil par défaut).
  static Future<void> _createPlantCircuitsTable(DatabaseExecutor db) async {
    await db.execute('''
      create table if not exists plant_circuits (
        id text primary key,
        label_key text not null,
        color integer not null,
        icon text not null default 'science',
        default_profile text not null default 'condensate',
        sort_order integer not null default 0,
        updated_at integer not null default 0,
        dirty integer not null default 0
      )
    ''');
  }

  /// Schémas de l'usine : `kind` = `pfd` (dessin intégré), `image` (photo ou
  /// scan importé, JPEG en base64 dans `image`) ou `blank` (fond quadrillé).
  /// `positions_json` : {pointId: [x, y]} en fractions de la largeur et de la
  /// hauteur (0 à 1), ou {pointId: null} pour retirer un point du schéma.
  static Future<void> _createPlantSchemasTable(DatabaseExecutor db) async {
    await db.execute('''
      create table if not exists plant_schemas (
        id text primary key,
        name text not null,
        kind text not null default 'blank',
        image text,
        image_width integer,
        image_height integer,
        positions_json text,
        sort_order integer not null default 0,
        updated_at integer not null default 0,
        dirty integer not null default 0
      )
    ''');
  }

  /// Paramètres personnalisés (`plant_params` : libellé et unité libres,
  /// `kind` = `number` ou `choice`, choix en JSON) et modèles de paramètres
  /// (`plant_profiles` : nouveaux modèles, ou modèles intégrés modifiés sous
  /// le même id ; `params_json` = liste ordonnée des clés). Aucune donnée de
  /// démarrage : les modèles intégrés restent dans `plant_catalog.dart`.
  static Future<void> _createPlantParamTables(DatabaseExecutor db) async {
    await db.execute('''
      create table if not exists plant_params (
        id text primary key,
        label text not null,
        unit text not null default '',
        kind text not null default 'number',
        choices_json text,
        ok_choices_json text,
        sort_order integer not null default 0,
        hidden integer not null default 0,
        method text not null default '',
        updated_at integer not null default 0,
        dirty integer not null default 0
      )
    ''');
    await db.execute('''
      create table if not exists plant_profiles (
        id text primary key,
        label text not null,
        params_json text not null default '[]',
        sort_order integer not null default 0,
        updated_at integer not null default 0,
        dirty integer not null default 0
      )
    ''');
  }

  /// Stock : `stock_items` (quantité dénormalisée pour un affichage
  /// instantané, voir `StockItem`) et `stock_movements` (historique des
  /// entrées/sorties, chacune pouvant être liée à un puits consommateur).
  /// Aucune donnée de démarrage : les articles sont propres à chaque
  /// installation.
  static Future<void> _createStockTables(DatabaseExecutor db) async {
    await db.execute('''
      create table if not exists stock_items (
        id text primary key,
        name text not null,
        unit text not null default '',
        quantity real not null default 0,
        threshold real not null default 0,
        category text not null default '',
        notes text,
        reference text not null default '',
        mmn text not null default '',
        prev_consumption real,
        pending_order real not null default 0,
        attachment text,
        attachment_name text,
        coa text,
        coa_name text,
        consumption_override real,
        expiry_date text,
        zone text not null default '',
        packaging text not null default '',
        updated_at integer not null default 0,
        dirty integer not null default 0
      )
    ''');
    await db.execute('''
      create table if not exists stock_movements (
        id text primary key,
        item_id text not null,
        delta real not null,
        reason text,
        well_id text,
        operator_name text not null default '',
        recorded_at text not null,
        updated_at integer not null default 0,
        dirty integer not null default 0
      )
    ''');
  }

  /// Tournées des opérateurs de puits : une ligne par puits (ou par relevé du
  /// site, `well_id` vide), les valeurs relevées en JSON.
  static Future<void> _createRoundsTable(DatabaseExecutor db) async {
    await db.execute('''
      create table if not exists well_rounds (
        id text primary key,
        well_id text not null default '',
        round_date text not null,
        round_time text not null default '',
        values_json text not null default '{}',
        operator_name text not null default '',
        comment text,
        photo text,
        recorded_at text not null,
        updated_at integer not null default 0,
        dirty integer not null default 0
      )
    ''');
  }

  /// Échantillons envoyés au labo pour un jour donné (page "Scope of Work"
  /// du rapport usine) : un jour peut avoir plusieurs lignes, chacune un
  /// échantillon (type, conditionnement, label, code OMV CPF).
  static Future<void> _createSampleManifestTable(DatabaseExecutor db) async {
    await db.execute('''
      create table if not exists sample_manifest (
        id text primary key,
        date text not null,
        test_item text not null default '',
        conditioning text not null default '',
        quantity integer not null default 1,
        label text not null default '',
        cpf_code text not null default '',
        sampling_time text not null default '',
        status text not null default '',
        sort_order integer not null default 0,
        updated_at integer not null default 0,
        dirty integer not null default 0
      )
    ''');
  }

  /// Bouteilles de gaz pressurisées du laboratoire (relevé quotidien manuel :
  /// pression et statut mis à jour directement, pas d'historique de
  /// mouvements comme le Stock).
  static Future<void> _createGasBottlesTable(DatabaseExecutor db) async {
    await db.execute('''
      create table if not exists gas_bottles (
        id text primary key,
        name text not null,
        status text not null default '',
        pressure real not null default 0,
        min_pressure real not null default 20,
        location text not null default '',
        sort_order integer not null default 0,
        updated_at integer not null default 0,
        dirty integer not null default 0
      )
    ''');
  }

  /// Opérations de pigging d'une flowline : un run par ligne (type de pig,
  /// date, analyse des dépôts récupérés : sel / fer / sable en %, boue en kg).
  static Future<void> _createPiggingTable(DatabaseExecutor db) async {
    await db.execute('''
      create table if not exists pigging_runs (
        id text primary key,
        flowline text not null default '',
        run_label text not null default '',
        pig_type text not null default '',
        run_date text not null,
        salt real,
        iron real,
        sand real,
        sludge_kg real,
        condensate_m3 real,
        water_m3 real,
        comment text,
        photo text,
        operator_name text not null default '',
        sort_order integer not null default 0,
        updated_at integer not null default 0,
        dirty integer not null default 0
      )
    ''');
  }

  /// Procédures d'analyse (SOP) : PDF en base64 + titre + catégorie.
  static Future<void> _createSopsTable(DatabaseExecutor db) async {
    await db.execute('''
      create table if not exists sops (
        id text primary key,
        title text not null,
        category text not null default '',
        file_name text not null default '',
        file text,
        updated_at integer not null default 0,
        dirty integer not null default 0
      )
    ''');
  }

  static Future<void> _seedPlantSchemas(DatabaseExecutor db) async {
    await db.insert('plant_schemas', {
      'id': 'pfd',
      'name': 'plantSchemaPfd',
      'kind': 'pfd',
      'sort_order': 1,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  static Future<void> _seedPlantCircuits(DatabaseExecutor db) async {
    for (final circuit in plantSeedCircuits) {
      await db.insert('plant_circuits', circuit, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
  }

  /// Date de modification pour les lignes ajoutées ou modifiées par
  /// l'utilisateur ; les lignes identiques aux données de démarrage restent
  /// à 0.
  static Future<void> _stampModifiedSeeds(Database db, String table, List<Map<String, Object?>> seeds, int now) async {
    final byId = {for (final seed in seeds) seed['id']: seed};
    for (final row in await db.query(table)) {
      final seed = byId[row['id']];
      final unchanged = seed != null && seed.entries.every((e) => _sameValue(row[e.key], e.value));
      if (!unchanged) {
        await db.update(table, {'updated_at': now}, where: 'id = ?', whereArgs: [row['id']]);
      }
    }
  }

  static bool _sameValue(Object? a, Object? b) {
    if (a is num && b is num) return a.toDouble() == b.toDouble();
    return a == b;
  }

  /// Réajoute les types d'analyse intégrés apparus après la version
  /// [fromVersion] du schéma (débits en v3, Pwf en v5, test de puits en
  /// v20) — utilisé après la restauration d'une sauvegarde créée par une
  /// version plus ancienne.
  static Future<void> addBuiltInTypesSince(DatabaseExecutor db, int fromVersion) async {
    if (fromVersion < 3) {
      for (final type in _productionFlowTypes) {
        await db.insert('analysis_types', type, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    }
    if (fromVersion < 5) {
      await db.insert('analysis_types', _bottomHolePressureType, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    if (fromVersion < 7) {
      await _seedPlantPoints(db);
    }
    if (fromVersion < 9) {
      await _createPlantCircuitsTable(db);
      await _seedPlantCircuits(db);
    }
    if (fromVersion < 10) {
      await _seedPlantCircuits(db);
      await _seedPlantPoints(db);
    }
    if (fromVersion < 11) {
      await _createPlantSchemasTable(db);
      await _seedPlantSchemas(db);
    }
    if (fromVersion < 12) {
      await _createPlantParamTables(db);
    }
    if (fromVersion < 13) {
      await _createStockTables(db);
    }
    if (fromVersion < 23) {
      await _createRoundsTable(db);
    }
    if (fromVersion < 29) {
      await _createGasBottlesTable(db);
    }
    if (fromVersion < 30) {
      await _createSampleManifestTable(db);
    }
    if (fromVersion < 37) {
      await _createSopsTable(db);
    }
    if (fromVersion < 39) {
      await _createPiggingTable(db);
    }
    if (fromVersion < 20) {
      for (final type in _wellTestTypes) {
        await db.insert('analysis_types', type, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    }
    if (fromVersion < 21) {
      await _applyWellTestGroups(db);
    }
  }

  /// Puits et types d'analyse de démarrage, pour ne pas ouvrir l'app sur un
  /// écran totalement vide. Aucun enregistrement d'analyse n'est pré-rempli :
  /// l'historique reflète uniquement les vraies saisies.
  static Future<void> _seed(Database db) async {
    for (final well in _seedWells) {
      await db.insert('wells', well);
    }

    for (final type in _seedTypes) {
      await db.insert('analysis_types', type);
    }
    await _applyWellTestGroups(db);
    await _seedPlantCircuits(db);
    await _seedPlantPoints(db);
    await _seedPlantSchemas(db);
  }
}

/// Puits de démarrage (aussi utilisés pour reconnaître, à la migration v6,
/// ceux que l'utilisateur n'a jamais modifiés).
const _seedWells = [
  {
    'id': 'w1',
    'code': 'PN-01',
    'name': 'Puits Nord 1',
    'active': 1,
    'group_name': 'Zone Nord',
    'reservoir_pressure': null,
  },
  {
    'id': 'w2',
    'code': 'PN-02',
    'name': 'Puits Nord 2',
    'active': 1,
    'group_name': 'Zone Nord',
    'reservoir_pressure': null,
  },
  {
    'id': 'w3',
    'code': 'PS-01',
    'name': 'Puits Sud 1',
    'active': 1,
    'group_name': 'Zone Sud',
    'reservoir_pressure': null,
  },
  {
    'id': 'w4',
    'code': 'PS-02',
    'name': 'Puits Sud 2',
    'active': 0,
    'group_name': 'Zone Sud',
    'reservoir_pressure': null,
  },
  {
    'id': 'w5',
    'code': 'PS-03',
    'name': 'Puits Sud 3',
    'active': 1,
    'group_name': 'Zone Sud',
    'reservoir_pressure': null,
  },
];

/// Types d'analyse de démarrage.
const _seedTypes = [
  {'id': 't_bsw', 'label': 'BSW', 'unit': '%', 'min_value': 0.0, 'max_value': 2.0, 'frequency': 'daily'},
  {
    'id': 't_salinity',
    'label': 'Salinité',
    'unit': 'mg/L',
    'min_value': 0.0,
    'max_value': 5000.0,
    'frequency': 'daily',
  },
  {
    'id': 't_density',
    'label': 'Densité',
    'unit': 'kg/m³',
    'min_value': 780.0,
    'max_value': 860.0,
    'frequency': 'weekly',
  },
  {'id': 't_h2s', 'label': 'H2S', 'unit': 'ppm', 'min_value': 0.0, 'max_value': 10.0, 'frequency': 'daily'},
  {'id': 't_pressure', 'label': 'Pression', 'unit': 'bar', 'min_value': 20.0, 'max_value': 120.0, 'frequency': 'daily'},
  {
    'id': 't_temperature',
    'label': 'Température',
    'unit': '°C',
    'min_value': 15.0,
    'max_value': 90.0,
    'frequency': 'daily',
  },
  ..._productionFlowTypes,
  _bottomHolePressureType,
  ..._wellTestTypes,
];

Future<void> _createInterventionsTable(Database db) async {
  await db.execute('''
    create table if not exists interventions (
      id text primary key,
      well_id text not null,
      intervention_date text not null,
      type_key text not null,
      cost real,
      currency text not null default 'TND',
      result_key text not null,
      description text,
      operator_name text not null,
      created_at text not null
    )
  ''');
}

/// Pression de fond dynamique (Pwf) : mesure ponctuelle ("à la demande"),
/// jamais attendue un jour donné — elle n'ajoute donc aucune tâche "à faire"
/// ni alerte de retard. Plage très large : pas de vrai seuil de conformité.
const _bottomHolePressureType = {
  'id': 't_pwf',
  'label': 'Pression de fond (Pwf)',
  'unit': 'bar',
  'min_value': 0.0,
  'max_value': 1000.0,
  'frequency': 'on_demand',
};

/// Test de puits (relevé ponctuel choke/tête de puits/injection
/// chimique/séparateur de test, comme sur une fiche de test papier) :
/// mesures "à la demande", jamais attendues un jour donné. Plages larges
/// (pas de vrai seuil tant que l'admin ne les a pas resserrées pour son
/// puits dans Administration › Types d'analyses) — noms et unités
/// également modifiables là.
const _wellTestTypes = [
  {'id': 't_choke', 'label': 'Choke', 'unit': 'X/64', 'min_value': 0.0, 'max_value': 100.0, 'frequency': 'on_demand'},
  {
    'id': 't_choke_ds_pressure',
    'label': 'Pression aval choke',
    'unit': 'bar',
    'min_value': 0.0,
    'max_value': 300.0,
    'frequency': 'on_demand',
  },
  {
    'id': 't_choke_ds_temp',
    'label': 'Température aval choke',
    'unit': '°C',
    'min_value': -20.0,
    'max_value': 200.0,
    'frequency': 'on_demand',
  },
  {
    'id': 't_annulus_pressure',
    'label': 'Pression annulaire',
    'unit': 'bar',
    'min_value': 0.0,
    'max_value': 300.0,
    'frequency': 'on_demand',
  },
  {
    'id': 't_wellhead_pressure',
    'label': 'Pression tête de puits',
    'unit': 'bar',
    'min_value': 0.0,
    'max_value': 300.0,
    'frequency': 'on_demand',
  },
  {
    'id': 't_wellhead_temp',
    'label': 'Température tête de puits',
    'unit': '°C',
    'min_value': -20.0,
    'max_value': 200.0,
    'frequency': 'on_demand',
  },
  {
    'id': 't_methanol_rate',
    'label': 'Injection méthanol',
    'unit': 'L/h',
    'min_value': 0.0,
    'max_value': 500.0,
    'frequency': 'on_demand',
  },
  {
    'id': 't_corr_inh_rate',
    'label': 'Injection inhibiteur de corrosion',
    'unit': 'L/h',
    'min_value': 0.0,
    'max_value': 500.0,
    'frequency': 'on_demand',
  },
  {
    'id': 't_test_sep_pressure',
    'label': 'Pression séparateur de test',
    'unit': 'bar',
    'min_value': 0.0,
    'max_value': 300.0,
    'frequency': 'on_demand',
  },
  {
    'id': 't_test_gas_rate',
    'label': 'Débit gaz (test séparateur)',
    'unit': 'Sm³/j',
    'min_value': 0.0,
    'max_value': 1000000.0,
    'frequency': 'on_demand',
  },
  {
    'id': 't_test_condensate_rate',
    'label': 'Débit condensat (test séparateur)',
    'unit': 'm³/j',
    'min_value': 0.0,
    'max_value': 100000.0,
    'frequency': 'on_demand',
  },
  {
    'id': 't_test_water_rate',
    'label': 'Débit eau (test séparateur)',
    'unit': 'm³/j',
    'min_value': 0.0,
    'max_value': 100000.0,
    'frequency': 'on_demand',
  },
];

/// Regroupement visuel des types "test de puits" (saisie et résultat
/// affichés par section, comme sur une fiche de test papier) — appliqué par
/// une mise à jour séparée de l'insertion des types (v21), pour ne jamais
/// dépendre de l'ordre des migrations : la colonne `group_label` peut être
/// ajoutée avant ou après que les lignes existent déjà.
const _wellTestTypeGroups = {
  't_choke': 'Choke',
  't_choke_ds_pressure': 'Aval choke',
  't_choke_ds_temp': 'Aval choke',
  't_annulus_pressure': 'Annulaire',
  't_wellhead_pressure': 'Tête de puits',
  't_wellhead_temp': 'Tête de puits',
  't_methanol_rate': 'Injection chimique',
  't_corr_inh_rate': 'Injection chimique',
  't_test_sep_pressure': 'Séparateur de test',
  't_test_gas_rate': 'Séparateur de test',
  't_test_condensate_rate': 'Séparateur de test',
  't_test_water_rate': 'Séparateur de test',
};

Future<void> _applyWellTestGroups(DatabaseExecutor db) async {
  for (final entry in _wellTestTypeGroups.entries) {
    await db.update('analysis_types', {'group_label': entry.value}, where: 'id = ?', whereArgs: [entry.key]);
  }
}

/// Correspondance ancien → nouveau nom des 5 puits de démo, utilisée par la
/// migration v4 (voir `onUpgrade`) pour les installations déjà existantes.
const _wellRenames = [
  {'id': 'w1', 'oldName': 'Nawara 12', 'newCode': 'PN-01', 'newName': 'Puits Nord 1'},
  {'id': 'w2', 'oldName': 'Nawara 07', 'newCode': 'PN-02', 'newName': 'Puits Nord 2'},
  {'id': 'w3', 'oldName': 'Nawara 21', 'newCode': 'PS-01', 'newName': 'Puits Sud 1'},
  {'id': 'w4', 'oldName': 'Nawara 04', 'newCode': 'PS-02', 'newName': 'Puits Sud 2'},
  {'id': 'w5', 'oldName': 'Nawara 15', 'newCode': 'PS-03', 'newName': 'Puits Sud 3'},
];

/// Débits de production (huile/gaz/eau), suivis quotidiennement puits par
/// puits — voir la carte "Production" sur la fiche puits. Pas de vrai seuil
/// de non-conformité pour ces valeurs (production normale très variable
/// selon le puits) : la plage est volontairement large pour ne jamais
/// déclencher d'alerte "hors seuil".
const _productionFlowTypes = [
  {
    'id': 't_oil_flow',
    'label': 'Débit huile',
    'unit': 'm³/j',
    'min_value': 0.0,
    'max_value': 100000.0,
    'frequency': 'daily',
  },
  {
    'id': 't_gas_flow',
    'label': 'Débit gaz',
    'unit': 'Sm³/j',
    'min_value': 0.0,
    'max_value': 1000000.0,
    'frequency': 'daily',
  },
  {
    'id': 't_water_flow',
    'label': 'Débit eau',
    'unit': 'm³/j',
    'min_value': 0.0,
    'max_value': 100000.0,
    'frequency': 'daily',
  },
];
