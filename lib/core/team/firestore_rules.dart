// Généré par tool/gen_rules_dart.py à partir de firestore.rules — ne pas
// modifier à la main (test/admin_test.dart vérifie que les deux sont
// identiques).

/// Règles de sécurité Firestore à publier dans la console Firebase.
const firestoreRules = r"""rules_version = '2';

// PuitsTrack — plusieurs entreprises clientes dans un même projet Firebase.
// Chaque entreprise a ses données sous companies/{cid}/… ; un compte
// appartient à une seule entreprise (accounts/{uid}.companyId) avec un rôle
// (companies/{cid}/members/{uid}.role) :
//   admin     : tout, y compris les utilisateurs et le paramétrage ;
//   ingenieur : analyses (puits + usine) et interventions ;
//   operateur : analyses (puits + usine), stock, tournées, gaz, échantillons ;
//   analyste  : analyses (puits + usine) uniquement ;
//   lecteur   : lecture seule.
// Un membre inactif (actif == false) n'a accès à rien.
// Publication : tool\deploy.ps1 (ou console Firebase › Firestore › Règles).
service cloud.firestore {
  match /databases/{database}/documents {
    function signedIn() {
      return request.auth != null;
    }
    function companyPath(cid) {
      return /databases/$(database)/documents/companies/$(cid);
    }
    function memberPath(cid, uid) {
      return /databases/$(database)/documents/companies/$(cid)/members/$(uid);
    }
    function invitePath(cid, code) {
      return /databases/$(database)/documents/companies/$(cid)/invites/$(code);
    }
    function accountPath(uid) {
      return /databases/$(database)/documents/accounts/$(uid);
    }
    function activationPath(code) {
      return /databases/$(database)/documents/activationCodes/$(code);
    }
    // Propriétaire de PuitsTrack (vend les codes d'activation) : son
    // adresse, vérifiée par e-mail. Voir platformOwnerEmail (app_info.dart).
    function isOwner() {
      return signedIn() && request.auth.token.email == 'chokribenmahjoub@gmail.com'
        && request.auth.token.email_verified == true;
    }
    // Code d'activation valide pour créer l'entreprise cid : non utilisé,
    // marqué utilisé par ce compte pour cette entreprise dans la même
    // écriture groupée.
    function validActivation(cid) {
      let code = request.resource.data.get('activation', '');
      return code is string && code != ''
        && get(activationPath(code)).data.used == false
        && getAfter(activationPath(code)).data.usedBy == request.auth.uid
        && getAfter(activationPath(code)).data.companyId == cid;
    }
    function me(cid) {
      return get(memberPath(cid, request.auth.uid)).data;
    }
    function isMember(cid) {
      return signedIn() && exists(memberPath(cid, request.auth.uid));
    }
    function active(cid) {
      return isMember(cid) && me(cid).actif == true;
    }
    function hasRole(cid, roles) {
      return active(cid) && me(cid).role in roles;
    }
    function isAdmin(cid) {
      return hasRole(cid, ['admin']);
    }
    function roles() {
      return ['admin', 'ingenieur', 'operateur', 'analyste', 'lecteur'];
    }
    function dataTables() {
      return ['wells', 'analysis_types', 'analysis_records', 'interventions', 'sample_points',
              'plant_analyses', 'plant_thresholds', 'app_config', 'plant_circuits',
              'plant_schemas', 'plant_params', 'plant_profiles', 'stock_items', 'stock_movements', 'well_rounds',
              'gas_bottles', 'sample_manifest', 'sops', 'pigging_runs'];
    }
    function writableBy(cid, table) {
      return isAdmin(cid)
        || (hasRole(cid, ['ingenieur']) && table in
            ['analysis_records', 'plant_analyses', 'interventions', 'stock_movements', 'well_rounds', 'gas_bottles', 'sample_manifest', 'sops', 'pigging_runs'])
        || (hasRole(cid, ['operateur']) && table in
            ['analysis_records', 'plant_analyses', 'stock_movements', 'well_rounds', 'gas_bottles', 'sample_manifest', 'sops', 'pigging_runs'])
        || (hasRole(cid, ['analyste']) && table in
            ['analysis_records', 'plant_analyses']);
    }
    // Invitation valide pour l'adhésion écrite (code non utilisé, non expiré,
    // même rôle, e-mail imposé respecté), marquée utilisée dans la même
    // écriture groupée.
    function validInvite(cid, uid) {
      let code = request.resource.data.invite;
      let invite = get(invitePath(cid, code)).data;
      return invite.used == false
        && invite.expiresAt > request.time.toMillis()
        && invite.role == request.resource.data.role
        && (invite.email == '' || invite.email == request.auth.token.email)
        && request.resource.data.actif == true
        && getAfter(invitePath(cid, code)).data.usedBy == uid;
    }

    // Sonde de version des règles (document jamais créé).
    match /config/rules_v4 {
      allow get: if signedIn();
    }

    // Compte -> entreprise (une seule entreprise par compte).
    match /accounts/{uid} {
      allow get: if signedIn() && request.auth.uid == uid;
      allow create: if signedIn() && request.resource.data.companyId is string && (
        // le compte lui-même, avec son adhésion active créée dans la même écriture
        (request.auth.uid == uid
          && getAfter(memberPath(request.resource.data.companyId, uid)).data.actif == true)
        // un administrateur, pour un compte qu'il vient de créer
        || isAdmin(request.resource.data.companyId));
      allow delete: if signedIn() && (request.auth.uid == uid || isAdmin(resource.data.companyId));
    }

    // Code d'invitation -> entreprise (aperçu avant de créer son compte).
    match /inviteCodes/{code} {
      allow get: if true;
      allow create: if signedIn() && isAdmin(request.resource.data.companyId)
        && existsAfter(invitePath(request.resource.data.companyId, code));
      allow delete: if signedIn() && isAdmin(resource.data.companyId);
    }

    // Codes d'activation : créés par le propriétaire pour chaque client ;
    // nécessaires pour créer une entreprise (usage unique).
    match /activationCodes/{code} {
      // Connaître le code suffit à le lire (il est secret).
      allow get: if true;
      allow list, delete: if isOwner();
      allow create: if isOwner() && request.resource.data.used == false;
      // Utilisation par le client, dans l'écriture qui crée son entreprise.
      allow update: if signedIn() && resource.data.used == false
        && request.resource.data.diff(resource.data).affectedKeys().hasOnly(['used', 'usedBy', 'usedAt', 'companyId'])
        && request.resource.data.used == true
        && request.resource.data.usedBy == request.auth.uid
        && getAfter(companyPath(request.resource.data.companyId)).data.activation == code;
    }

    match /companies/{cid} {
      allow get: if isMember(cid) || isOwner();
      allow list: if isOwner();
      // Création par son fondateur, qui en devient l'administrateur, avec
      // un code d'activation (sauf le propriétaire).
      allow create: if signedIn()
        && request.resource.data.ownerUid == request.auth.uid
        && !exists(accountPath(request.auth.uid))
        && getAfter(memberPath(cid, request.auth.uid)).data.role == 'admin'
        && (isOwner() || validActivation(cid));
      allow update: if isAdmin(cid) && request.resource.data.ownerUid == resource.data.ownerUid;

      match /members/{uid} {
        allow get: if signedIn() && (request.auth.uid == uid || isAdmin(cid));
        allow list: if isAdmin(cid);
        allow create: if signedIn() && request.resource.data.role in roles() && (
          isAdmin(cid)
          // fondateur : même écriture groupée que la création de l'entreprise
          || (request.auth.uid == uid
            && !exists(companyPath(cid))
            && getAfter(companyPath(cid)).data.ownerUid == uid
            && request.resource.data.role == 'admin'
            && request.resource.data.actif == true)
          // code d'invitation
          || (request.auth.uid == uid && validInvite(cid, uid)));
        allow update: if isAdmin(cid)
          || (active(cid) && request.auth.uid == uid
            && request.resource.data.diff(resource.data).affectedKeys().hasOnly(['nom', 'updatedAt', 'photo', 'photoAt'])
            && (request.resource.data.get('photo', null) == null || request.resource.data.photo.size() < 150000));
        allow delete: if isAdmin(cid);
      }

      match /invites/{code} {
        // Connaître le code suffit à le lire (il est secret).
        allow get: if signedIn();
        allow list: if isAdmin(cid);
        allow create: if isAdmin(cid) && request.resource.data.used == false
          && request.resource.data.role in roles();
        allow delete: if isAdmin(cid);
        // Utilisation par le nouveau membre (une seule fois).
        allow update: if signedIn() && resource.data.used == false
          && request.resource.data.diff(resource.data).affectedKeys().hasOnly(['used', 'usedBy', 'usedAt'])
          && request.resource.data.used == true
          && request.resource.data.usedBy == request.auth.uid
          && getAfter(memberPath(cid, request.auth.uid)).data.invite == code;
      }

      // Données (une collection par table de la base locale de l'app).
      match /{table}/{id} {
        allow read: if active(cid) && table in dataTables();
        allow write: if table in dataTables() && (writableBy(cid, table)
          // Date et heure du relevé des bouteilles de gaz : réglables par
          // l'opérateur et l'ingénieur (seules lignes de app_config ouvertes).
          || (table == 'app_config'
              && id in ['gas_bottles_reading_date', 'gas_bottles_reading_time']
              && hasRole(cid, ['ingenieur', 'operateur'])));
      }

      // Repère de la dernière modification : évite de relire toutes les
      // tables quand rien n'a changé.
      match /meta/sync {
        allow get: if active(cid);
        allow write: if hasRole(cid, ['admin', 'ingenieur', 'operateur', 'analyste']);
      }

      // Journal d'audit : ajout seulement, lu par les administrateurs.
      match /audit/{id} {
        allow create: if signedIn()
          && request.resource.data.uid == request.auth.uid
          && getAfter(memberPath(cid, request.auth.uid)).data.actif == true;
        allow read: if isAdmin(cid);
      }
    }
  }
}
""";
