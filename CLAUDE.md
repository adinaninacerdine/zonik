# Zonik — app mobile de pointage géolocalisé

## Contexte
App Flutter pour agents de terrain (gardiennage, Afrique francophone).
Backend Node/Express + PostGIS déployé sur VPS : http://31.207.37.178:3001
Repo backend : github.com/adinaninacerdine/pointage-saas

## API (testée, fonctionnelle)
- POST /api/auth/employee/login {tenantSlug, matricule, pin} → {token}
- POST /api/attendance/punch {type: in|out, method: gps, clientUuid, payload:{lat,lng}} (Bearer token)
- POST /api/attendance/sync {punches: [...]} — lot offline, dédup par clientUuid
  (réponse par pointage `results: [{clientUuid, status, reason}]` prise en charge)
- GET /api/mobile/context?from&to → {sites, shifts} (repli sur
  GET /api/scheduling/me/shifts tant qu'il renvoie 404)
- Identifiants de test : slug=demo, matricule=EMP001, PIN=1234
- Site test : Siège Moroni (-11.7022, 43.2551), rayon 150m

## Architecture décidée
- Gestion d'état : Riverpod
- Offline-first : chaque pointage écrit en local (Drift/SQLite) avec client_uuid,
  puis synchronisé via /sync. L'app ne dépend JAMAIS du réseau pour pointer.
- Depuis la 1.2 (voir docs/OFFLINE_SYNC.md) : pointages attachés à l'agent
  (tenant+matricule), moteur SyncEngine (lots, backoff, bisection des 4xx,
  413 → renvoi sans photo, 401 → suspension), horloge monotone native
  (canal com.zonik.pointage/clock dans MainActivity.kt), cache Drift des
  sites et vacations, contrôle de zone local indicatif. Schéma Drift v3 :
  après toute modif de database.dart → dart run build_runner build.
- Tests du moteur de sync : test/sync_engine_test.dart (base en mémoire +
  MockClient) — à garder verts avant chaque release.
- Liveness V1 : ML Kit détection visage + clignement (pas de reconnaissance d'identité)
- Test sur téléphone physique (pas d'émulateur — espace disque limité)

## Espace superviseur (lib/features/supervisor/)
- Accès : bouton « Espace superviseur » sous la connexion agent ; e-mail +
  mot de passe du tableau de bord (POST /api/auth/admin/login), rôles
  tenant_admin et supervisor seulement (superadmin refusé).
- Token sous ses propres clés (supToken, supEmail, supRole) : ne touche
  jamais à la session agent ni aux pointages en attente du téléphone.
- Onglets Carte (flutter_map + tuiles OpenStreetMap, User-Agent
  com.zonik.pointage), Sites (filtre « À traiter »), Agents, Alertes (7 jours).
  Actualisation auto toutes les 30 s (LiveController).
- Administration terrain (comptes tenant_admin) : créer un site et le
  positionner avec le GPS du téléphone (site_placement_screen.dart : meilleur
  fix des 20 dernières secondes, faux GPS refusé, ou appui sur la carte ;
  rayon 20–1000 m). Filtre « Sans GPS » dans l'onglet Sites.
- Onglet Agents (agents_screen.dart) : liste + recherche pour tous ; pour
  tenant_admin, rattacher un agent à un site (PATCH /api/employees/:id
  {siteId}), « Rattacher des agents » depuis le détail d'un site, et
  « Nouvel agent » (POST /api/employees {matricule, fullName, pin, siteId}).
- ApiClient.send envoie GET/POST/PATCH/PUT/DELETE tels quels (avant la
  1.5.0, tout sauf GET partait en POST : repositionner un site donnait 404).
- live_status.dart = portage de src/lib/live-map.ts du dashboard : toute
  règle de statut changée d'un côté doit l'être de l'autre.
  Tests : test/live_status_test.dart (mêmes scénarios que le web).

## Rondes (lib/features/rounds/, depuis la 1.6.0)
- Serveur : pointage-saas/src/modules/rounds (routes /api/rounds). Une ronde =
  scanner les QR des points de contrôle d'un site dans un créneau.
- QR = « ZONIK-CP:<code hex> ». GET /api/rounds/mobile ne renvoie que le
  SHA-256 des codes : l'app reconnaît un QR hors ligne sans pouvoir en forger.
- Agent : bouton « Ronde » sur l'accueil (visible si l'entreprise a des
  points), round_screen.dart, lecteur qr_scan_screen.dart (caméra arrière +
  google_mlkit_barcode_scanning, même conversion NV21 que le liveness).
- Scans écrits d'abord en local : table round_scan_queue créée en SQL direct
  dans AppDatabase (pas de codegen Drift, pas de changement de schemaVersion),
  envoyés par lot à POST /api/rounds/scans/sync (round_repository.dart).
- Superviseur : icône QR de la barre du haut = visite de contrôle (ne valide
  pas la ronde) ; le détail d'un site affiche les rondes du jour.
- currentSlot (round_models.dart) = portage de slots.js du serveur.

## Identité visuelle (piste « Balise », nov. 2026)
- Encre #0A0F1F + lime #C6F432 ; le lime ne sert qu'en aplat ou sur fond
  sombre, jamais en texte sur fond clair. Constantes et thème :
  lib/core/brand.dart (zonikTheme). Logo dessiné : lib/core/zonik_logo.dart.
- Police Sora (assets/fonts, OFL) pour les titres et le mot « zonik » ; le
  texte courant reste dans la police système.
- Icône : fond lime (res/values/colors.xml) + Z encre (ic_launcher_foreground).
  Sources dans assets/icon/ ; `dart run flutter_launcher_icons` les régénère.
- Les couleurs de statut (vert, jaune, bleu, orange, rouge) ne changent pas.

## Contraintes
- Disque C: presque plein (~2-6 Go libres selon pagefile) : rester économe, pas d'émulateur
- RAM 8 Go : gradle.properties limité à -Xmx2G (le -Xmx8G du template gonfle le
  pagefile Windows à ~12 Go et remplit le disque ; il dégonfle au redémarrage)
- Connexion internet instable : téléchargements avec reprise si besoin

## Pièges build Android (résolus, ne pas défaire)
- PAS de NDK possible (~4 Go). Trois protections en place :
  1. drift épinglé ">=2.28.0 <2.32.0" (sqlite3 3.x = native assets = NDK requis)
  2. path_provider_android épinglé "<2.3.0" (2.3+ passe par jni → NDK)
  3. android/app/build.gradle.kts : externalNativeBuild.cmake.path = null
     (annule le forceNdkDownload du plugin Gradle de Flutter 3.44 qui branche
     un CMakeLists factice exprès pour télécharger le NDK)
- ML Kit exige la plateforme android-35 (installée)
- minSdk 23 (flutter_secure_storage v10)
- R8 en release casse ML Kit : les ComponentRegistrar (FaceRegistrar, etc.)
  sont instanciés par réflexion, R8 supprime leurs constructeurs →
  NPE "InputImageConverterError … getClass() on null" sur CHAQUE frame,
  uniquement en release. Correction : android/app/proguard-rules.pro
  (-keep class com.google.mlkit.**) branché dans build.gradle.kts. Ne pas retirer.
- tflite_flutter 0.11 (reconnaissance faciale) : quatre rustines, ne pas défaire.
  1. Kotlin du module forcé en JVM 1.8 (racine build.gradle.kts) : son Java
     compile en 1.8, Kotlin héritait de 17 → "Inconsistent JVM Target"
  2. compileSdk du module remonté à 36 via afterEvaluate (racine)
  3. TFLite forcé à 2.16.1 (app build.gradle.kts) : les AAR 2.11 épinglés
     partagent le namespace org.tensorflow.lite, refusé par AGP 9
  4. proguard-rules.pro : -keep/-dontwarn org.tensorflow.lite.** (le runtime
     référence des classes gpu-api absentes ; inférence CPU de toute façon)
- tflite_flutter run() : buffer de sortie en List<double> NON typé (un
  Float32List fait planter son copyTo à l'exécution) — voir face_service.dart.

## Build de distribution (~27 Mo au lieu de 184)
Sans NDK, Gradle ne peut pas stripper libflutter.so (146 Mo de symboles !).
Procédure complète :
  1. flutter build apk --release --split-per-abi --target-platform android-arm
     (--split-per-abi vire aussi les libs x86_64/arm64 des plugins, ~20 Mo)
  2. python tool/shrink_apk.py build/app/outputs/flutter-apk/app-armeabi-v7a-release.apk \
       build/app/outputs/flutter-apk/zonik-X.Y.Z.apk
     (strip des .so + rezip + zipalign + re-signature apksigner ; lit android/key.properties)
Prérequis : C:\Dev\tools\llvm-strip\llvm-strip.exe — extrait SEUL du zip NDK
(3,5 Mo téléchargés via requêtes HTTP Range, jamais les 780 Mo du zip).
Le keystore android/keystore/zonik-release.jks + android/key.properties sont
DÉFINITIFS et non versionnés : sauvegarde externe obligatoire.

## Test sur le Redmi 9C (MediaTek, MIUI)
- ABI armeabi-v7a (32 bits) → builds téléphone :
  flutter build apk --release --target-platform android-arm
  (l'APK debug fait ~400 Mo/ABI — moteur non strippé — et ne tient ni sur
  le disque PC ni sur le téléphone, qui n'a que quelques centaines de Mo libres)
- La caméra frontale livre du NV21 propre (1 plan, stride = largeur, 320x240) :
  CameraX honore bien imageFormatGroup nv21 sur cet appareil
- MIUI bloque l'injection adb (input tap/keyevent → SecurityException INJECT_EVENTS)
  et peut demander une confirmation à l'écran pour l'installation USB
- Buffer logcat main : 256 Kio, saturé en secondes par MIUI → adb logcat -G 4M
  avant toute session de debug
- Stockage presque plein : adb shell pm trim-caches 4G libère ~1 Go de caches

## Parcours de pointage (depuis la 1.7.0)
- Accueil : pastille de connexion dans la barre du haut (En ligne, Envoi…,
  Hors ligne, Serveur injoignable, Session expirée). Règle dans
  features/attendance/connection_status.dart (resolveConnection, testée dans
  test/connection_status_test.dart) ; réseau = connectivity_plus
  (networkProvider), serveur = état de la sync (connectionProvider).
- Appui sur Arrivée/Départ : la recherche GPS démarre EN MÊME TEMPS que la
  caméra (punch_flow.dart : PositionStatus dans un ValueNotifier). L'écran de
  scan (liveness_screen.dart, paramètre punch) affiche Visage / Position /
  Heure, attend la position, puis appelle PunchPreview.onVerified.
- onVerified (home_screen.dart, _record) écrit le pointage en local, lance
  l'envoi et REMPLACE l'écran de scan par punch_done_screen.dart (pas de
  retour visible par l'accueil). Résultat plein écran : enregistré (lime),
  visage à vérifier (orange), pointage signalé hors zone (rouge) ; suit
  l'envoi de CE pointage en direct ; se ferme seul après 5 s si tout va bien.
- La logique caméra (NV21, MediaTek, empreinte) de liveness_screen.dart n'a
  pas changé : seule l'interface et la fin de parcours ont été refaites.
- 1.7.1 : carte d'état en haut de l'accueil (features/attendance/duty_status.dart,
  resolveDuty testée dans test/duty_status_test.dart) : « En poste » depuis
  l'heure d'arrivée avec la durée, « Hors poste », ou « Départ non pointé »
  après 16 h sans départ. Déduit du dernier pointage non refusé (local, donc
  valable hors ligne). Le bouton attendu est plein, l'autre en contour ; un
  pointage qui contredit l'état demande confirmation.
- 1.8.0 : vacations côté superviseur (features/supervisor/shifts_screen.dart),
  ouvertes par l'icône calendrier de la barre du haut (administrateur et
  superviseur). Liste des vacations d'un jour (aujourd'hui + 3 jours), celles
  à couvrir d'abord ; détail d'une vacation : déclarer un agent absent,
  remplaçants proposés par le serveur (GET /scheduling/shifts/:id/replacements),
  ou choix libre d'un agent de terrain. Toute affectation passe par une
  vérification serveur (assign avec dryRun) : refus expliqué, alertes à
  confirmer. Rôle déduit : remplacant s'il y a un absent, renfort si la
  vacation est déjà couverte, titulaire sinon. En ligne uniquement.
  SupEmployee.category (terrain | administratif) : les administratifs ne sont
  pas proposés pour une vacation.
- 1.8.1 : la version se voit partout et remonte au serveur. core/app_version.dart :
  AppVersion.load() dans main (avant runApp), AppVersionLabel (« v1.8.1 » à côté
  du titre de l'accueil agent ; en tête du sous-titre de l'espace superviseur),
  et l'en-tête X-App-Version (« 1.8.1+11 ») ajouté par ApiClient.send à chaque
  requête. Le serveur la range sur la fiche de l'agent (employees.app_version),
  visible dans l'écran Employés du tableau de bord.
- 1.8.2 : APK allégé, rien d'autre ne change. Mesures sur la 1.8.1 : 84 Mo sans
  --split-per-abi (bibliothèques natives de 3 architectures), 42 Mo avec. Reste
  à ce stade : libapp 8,7 Mo, libflutter 8,1, ML Kit visage 5,1 + modèles 2,7,
  mobilefacenet 5,0, classes.dex 3,5, ML Kit QR 3,1, TFLite 2,1 + GPU 1,2,
  SQLite 1,5. Deux réglages : jniLibs.useLegacyPackaging = true (bibliothèques
  compressées dans l'APK, extraites à l'installation) dans build.gradle.kts, et
  --split-debug-info dans tool/build_apk.sh. Pistes non faites : retirer le
  délégué GPU de TFLite, remplacer le lecteur de QR ML Kit par plus léger.
- 1.8.3 : la validation du visage compte vraiment. features/face/face_repository.dart :
  FaceState (unknown, disabled, missing, pending, validated, rejected), refresh()
  lit GET /api/face/profile et aligne la copie locale (entreprise sans le module :
  rien n'est demandé ; refusé : copie effacée, l'agent recommence), et la copie
  locale appartient à UN agent (clé faceOwner) : un autre agent sur le même
  téléphone ne pointe jamais contre le visage du précédent. Accueil : _checkFace()
  au lancement et à chaque retour dans l'app, bandeau « en attente de validation »
  (l'agent peut pointer en attendant, le serveur note face_pending) ou « refusé ».
  Va avec le serveur : anomalies face_pending / face_not_enrolled (notées) et
  face_rejected (suspect), profil sans empreinte quand il est refusé.
  Aussi en 1.8.3, espace superviseur : le titre rétrécit au lieu d'être coupé
  (FittedBox), icônes de la barre resserrées, sous-titre « version · à jour HH:MM ·
  e-mail » sur une ligne (c'est l'e-mail qui s'abrège), la boîte « Se déconnecter ? »
  rappelle le compte ; écran de connexion agent : « Code entreprise » (plus « slug »).
- 1.8.4 : le superviseur reste connecté. Le token d'accès dure 15 min ; sur un
  401, SupervisorRepository.withToken() en demande un autre
  (POST /api/auth/admin/refresh, jeton de 30 jours glissants) et rejoue la
  requête une fois. Seul un refus du serveur (401) déconnecte, jamais une panne
  réseau. Mot de passe changé ou compte supprimé : session coupée partout.
  Aussi en 1.8.4, première connexion : « Code entreprise » vide au départ (plus
  « demo »), code et matricule acceptés en majuscules ou minuscules, et l'écran
  « Choisissez votre PIN » accepte un PIN reçu de 4 à 8 chiffres.
- 1.8.5 : planifier depuis le téléphone, à la semaine ou au mois (choix retenu).
  features/supervisor/month_screen.dart (écran PlanScreen, bouton « Planifier » de
  l'écran Vacations) et rotation_plan.dart (calculs purs, testés dans
  test/rotation_plan_test.dart). Horaires d'un site, équipe et rythme, préparation,
  publication réservée à l'administrateur. Mêmes routes que le tableau de bord ;
  les équipes ne se placent d'office que sur les jours NON publiés, et publier un
  mois dont une semaine l'est déjà ne publie que le reste (deux périodes ne
  peuvent pas se chevaucher : 409).
- 1.9.0 : téléphone de site (features/kiosk/), un seul appareil partagé par tous
  les agents d'un site, sans compte ni code. Activé une fois par le superviseur
  (Sites → le site → « Utiliser ce téléphone pour le site », POST
  /api/site-devices), ce qui ferme sa session ; l'appareil a son propre jeton
  (routes /api/device seulement, coupé depuis le tableau de bord). main.dart :
  s'il est actif, KioskHomeScreen passe avant tout le reste.
  kiosk_models.dart = calculs purs (reconnaissance parmi les agents du site,
  arrivée ou départ, recherche), testés dans test/kiosk_test.dart. Seuils : 0,60 et
  0,06 d'écart avec le deuxième pour désigner quelqu'un, 0,55 quand l'agent a
  lui-même touché son nom. Dans le doute le téléphone demande, il ne devine pas.
  Pas reconnu : l'agent touche son nom, le pointage est gardé et signalé
  (identity_unverified), et il peut enregistrer son visage (validé au bureau).
  File d'envoi et visages en attente : tables kiosk_* créées en SQL direct dans
  AppDatabase (pas de codegen). Liste des agents et visages dans le stockage
  chiffré. GET /api/device/context?v=… ne renvoie presque rien si rien n'a changé.
  LivenessScreen a un mode identify ; RoundScreen prend un `author` (ronde d'un
  agent sur le téléphone partagé, refermée après 20 min d'inactivité).
  RÈGLE : rien pour l'agent ne dépend d'une connexion permanente. Pas de suivi en
  continu, pas de détection d'immobilité. Quatre gestes au plus sur son écran.
- 1.10.0 : « Signaler » et connexion par QR code.
  Signaler (features/incidents/) : 4 images (intrusion, panne, malade, autre),
  photo facultative réduite à 800 points, rien à écrire. Table incident_queue en
  SQL direct, rangée par auteur (`agent:<entreprise>/<matricule>` ou
  `site:<entreprise>`), un envoi à la fois par auteur, signalement par signalement.
  Part AVANT les pointages (SyncService.kick, KioskRepository.sync). L'écran de fin
  dit la vérité : envoyé, ou gardé faute de réseau avec le bouton d'appel. Numéro
  d'urgence réglé au tableau de bord, reçu dans /api/mobile/context et
  /api/device/context ; PhoneDialer ouvre le clavier d'appel (canal
  com.zonik.pointage/phone, ACTION_DIAL, aucune autorisation). Sur le téléphone de
  site, pas de visage à montrer : les agents en poste sont proposés, sans obligation.
  Chez le superviseur : bandeau sur tous les onglets, vibration, cartes dans
  « Alertes » (photo, appeler, vu, réglé). Pas de notification quand l'app est
  fermée : pour une urgence, c'est l'appel qui compte.
  Connexion par QR : le superviseur ouvre la fiche de l'agent (onglet Agents) →
  « Connecter son téléphone » (login_qr_screen.dart, dessiné depuis `matrix`, sans
  bibliothèque) ; l'agent touche « Scanner mon QR code ». Code à usage unique,
  15 min (POST /api/auth/employee/:id/login-code, puis /api/auth/employee/qr). Le
  PIN devient facultatif. La session d'un agent est prolongée par
  /api/mobile/context (champ `token`) tant que l'app sert.
  QrScanScreen prend `accepts`, `help` et `wrong` (points de contrôle par défaut).
