/// Rôles de l'équipe (champ `role` des documents `users/{uid}`) :
///
/// - **admin** : tout, y compris l'Administration (utilisateurs, puits,
///   points, seuils, import, projet Firebase, journal d'audit) ;
/// - **ingénieur** : saisie des analyses et des interventions ;
/// - **opérateur** : saisie des analyses, du stock, des tournées, des
///   bouteilles de gaz et des échantillons ;
/// - **analyste** : saisie des analyses (puits et usine) uniquement ;
/// - **lecteur** : consultation uniquement.
///
/// Sans compte d'équipe (mode personnel, données locales), l'utilisateur
/// de l'appareil est administrateur.
enum UserRole { admin, engineer, operator, analyst, reader }

extension UserRoleX on UserRole {
  /// Clé de traduction associée (voir `app_strings.dart`).
  String get labelKey => switch (this) {
    UserRole.admin => 'roleAdmin',
    UserRole.engineer => 'roleEngineer',
    UserRole.operator => 'roleOperator',
    UserRole.analyst => 'roleAnalyst',
    UserRole.reader => 'roleReader',
  };

  String get descriptionKey => switch (this) {
    UserRole.admin => 'roleAdminHint',
    UserRole.engineer => 'roleEngineerHint',
    UserRole.operator => 'roleOperatorHint',
    UserRole.analyst => 'roleAnalystHint',
    UserRole.reader => 'roleReaderHint',
  };

  /// Saisie et correction des analyses (puits et usine).
  bool get canEnterData => this != UserRole.reader;

  /// Stock, tournées des puits, bouteilles de gaz et échantillons du jour
  /// (tout sauf les analyses : l'analyste et le lecteur n'y ont pas accès).
  bool get canManageOps => this == UserRole.admin || this == UserRole.engineer || this == UserRole.operator;

  /// Journal des interventions (coûts, résultats).
  bool get canManageInterventions => this == UserRole.admin || this == UserRole.engineer;

  /// Administration : puits, points, types d'analyse, seuils, utilisateurs.
  bool get canConfigure => this == UserRole.admin;

  /// Tables que ce rôle peut modifier (voir `firestore.rules`).
  Set<String> get writableTables => switch (this) {
    UserRole.admin => const {
      'wells',
      'analysis_types',
      'analysis_records',
      'interventions',
      'sample_points',
      'plant_analyses',
      'plant_thresholds',
      'app_config',
      'plant_circuits',
      'plant_schemas',
      'plant_params',
      'plant_profiles',
      'stock_items',
      'stock_movements',
      'well_rounds',
      'gas_bottles',
      'sample_manifest',
      'sops',
      'pigging_runs',
    },
    UserRole.engineer => const {
      'analysis_records',
      'interventions',
      'plant_analyses',
      'stock_movements',
      'well_rounds',
      'gas_bottles',
      'sample_manifest',
      'sops',
      'pigging_runs',
    },
    UserRole.operator => const {
      'analysis_records',
      'plant_analyses',
      'stock_movements',
      'well_rounds',
      'gas_bottles',
      'sample_manifest',
      'sops',
      'pigging_runs',
    },
    UserRole.analyst => const {'analysis_records', 'plant_analyses'},
    UserRole.reader => const <String>{},
  };

  /// Lignes précises que ce rôle peut modifier dans une table qu'il ne peut
  /// pas modifier en entier (table -> ids). Aujourd'hui : la date et l'heure
  /// du relevé des bouteilles de gaz (table `app_config`), que l'opérateur et
  /// l'ingénieur règlent à la saisie (voir `firestore.rules`).
  Map<String, Set<String>> get writableRows => switch (this) {
    UserRole.engineer || UserRole.operator => const {
      'app_config': {'gas_bottles_reading_date', 'gas_bottles_reading_time'},
    },
    _ => const {},
  };

  /// Valeur stockée dans Firestore (`users/{uid}.role`).
  String get storageKey => switch (this) {
    UserRole.admin => 'admin',
    UserRole.engineer => 'ingenieur',
    UserRole.operator => 'operateur',
    UserRole.analyst => 'analyste',
    UserRole.reader => 'lecteur',
  };

  static UserRole fromStorageKey(String? key) => switch (key) {
    'admin' => UserRole.admin,
    'ingenieur' || 'engineer' => UserRole.engineer,
    'operateur' || 'operator' || 'user' => UserRole.operator,
    'analyste' || 'analyst' => UserRole.analyst,
    _ => UserRole.reader,
  };
}
