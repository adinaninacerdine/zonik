import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

// Téléphone de site : un appareil partagé par tous les agents d'un site.
// Modèles et calculs purs (sans Flutter), testés dans test/kiosk_test.dart.

/// Ce qui fait de ce téléphone « le téléphone du site ».
class KioskConfig {
  const KioskConfig({
    required this.deviceId,
    required this.deviceName,
    required this.siteName,
    required this.token,
    this.tenantSlug = '',
  });

  final String deviceId;
  final String deviceName;
  final String siteName;

  /// Accès de l'appareil (pas d'un agent ni d'un superviseur).
  final String token;
  final String tenantSlug;

  KioskConfig copyWith({String? deviceName, String? siteName, String? tenantSlug}) =>
      KioskConfig(
        deviceId: deviceId,
        token: token,
        deviceName: deviceName ?? this.deviceName,
        siteName: siteName ?? this.siteName,
        tenantSlug: tenantSlug ?? this.tenantSlug,
      );

  Map<String, dynamic> toJson() => {
        'deviceId': deviceId,
        'deviceName': deviceName,
        'siteName': siteName,
        'token': token,
        'tenantSlug': tenantSlug,
      };

  static KioskConfig? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['deviceId']?.toString();
    final token = json['token']?.toString();
    if (id == null || token == null) return null;
    return KioskConfig(
      deviceId: id,
      token: token,
      deviceName: json['deviceName']?.toString() ?? 'Téléphone du site',
      siteName: json['siteName']?.toString() ?? '',
      tenantSlug: json['tenantSlug']?.toString() ?? '',
    );
  }
}

/// Agent connu du téléphone.
class KioskAgent {
  const KioskAgent({
    required this.id,
    required this.name,
    this.matricule = '',
    this.here = false,
    this.face,
    this.embedding,
  });

  final String id;
  final String name;
  final String matricule;

  /// Rattaché, prévu, ou déjà venu sur ce site : son visage est cherché.
  final bool here;

  /// missing | pending | validated | rejected ; null si l'entreprise n'a pas
  /// la vérification du visage.
  final String? face;

  final Float32List? embedding;

  /// Peut enregistrer son visage sur ce téléphone.
  bool get needsFace => face == 'missing' || face == 'rejected';

  String get initials {
    final words = name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    return words.take(2).map((w) => w[0].toUpperCase()).join();
  }

  KioskAgent withFace(Float32List value) => KioskAgent(
        id: id,
        name: name,
        matricule: matricule,
        here: true,
        face: 'pending',
        embedding: value,
      );

  static KioskAgent? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id']?.toString();
    final name = json['name']?.toString();
    if (id == null || name == null) return null;
    return KioskAgent(
      id: id,
      name: name,
      matricule: json['matricule']?.toString() ?? '',
      here: json['here'] == true,
      face: json['face']?.toString(),
      embedding: decodeEmbedding(json['embedding']),
    );
  }
}

/// Empreinte envoyée par le serveur : des float32 en base64.
Float32List? decodeEmbedding(Object? value) {
  if (value is! String || value.isEmpty) return null;
  try {
    return bytesToEmbedding(base64Decode(value));
  } catch (_) {
    return null;
  }
}

Float32List? bytesToEmbedding(Uint8List bytes) {
  if (bytes.isEmpty || bytes.length % 4 != 0) return null;
  // Copie : une vue sur un tampon décalé ne serait pas alignée sur 4 octets.
  return Uint8List.fromList(bytes).buffer.asFloat32List();
}

/// Dernier pointage d'un agent, où qu'il l'ait fait.
class LastPunch {
  const LastPunch({required this.type, required this.at, this.here = true});

  /// 'in' | 'out'
  final String type;
  final DateTime at;

  /// Fait sur ce site.
  final bool here;
}

/// Ce que le téléphone garde pour travailler sans réseau.
class KioskRoster {
  const KioskRoster({
    required this.siteName,
    required this.faceEnabled,
    required this.agents,
    required this.last,
    this.version = '',
    this.hasRounds = false,
    this.alertPhone,
  });

  static const empty =
      KioskRoster(siteName: '', faceEnabled: false, agents: [], last: {});

  final String siteName;
  final bool faceEnabled;
  final List<KioskAgent> agents;

  /// Dernier pointage par agent (id).
  final Map<String, LastPunch> last;

  /// Version des données, annoncée au serveur pour ne pas les retélécharger.
  final String version;

  /// Le site a des points de contrôle : on propose la ronde.
  final bool hasRounds;

  /// Numéro à appeler depuis l'écran « Signaler », réglé par le bureau.
  final String? alertPhone;

  /// Agents à montrer d'office (les autres se trouvent par leur nom).
  List<KioskAgent> get here => [
        for (final a in agents)
          if (a.here) a,
      ];

  /// Agents en poste sur ce site, du plus ancien au plus récent.
  List<({KioskAgent agent, DateTime since})> onDuty(DateTime now) {
    final out = <({KioskAgent agent, DateTime since})>[];
    for (final a in agents) {
      final l = last[a.id];
      if (l == null || !l.here || l.type != 'in') continue;
      if (now.difference(l.at) > maxKioskDuty) continue;
      out.add((agent: a, since: l.at));
    }
    out.sort((a, b) => a.since.compareTo(b.since));
    return out;
  }

  KioskRoster copyWith({
    List<KioskAgent>? agents,
    Map<String, LastPunch>? last,
  }) =>
      KioskRoster(
        siteName: siteName,
        faceEnabled: faceEnabled,
        agents: agents ?? this.agents,
        last: last ?? this.last,
        version: version,
        hasRounds: hasRounds,
        alertPhone: alertPhone,
      );

  /// Lit la réponse de GET /api/device/context (gardée telle quelle sur le
  /// téléphone).
  static KioskRoster fromJson(Map<String, dynamic> json) {
    final site = json['site'];
    final agents = json['employees'];
    final rounds = json['rounds'];
    return KioskRoster(
      siteName: site is Map ? site['name']?.toString() ?? '' : '',
      faceEnabled: json['faceEnabled'] == true,
      version: json['version']?.toString() ?? '',
      agents: [
        if (agents is List)
          for (final a in agents) ?KioskAgent.fromJson(a),
      ],
      last: parseLast(json['last']),
      hasRounds: rounds is Map &&
          rounds['sites'] is List &&
          (rounds['sites'] as List).isNotEmpty,
      alertPhone: json['alertPhone']?.toString(),
    );
  }
}

Map<String, LastPunch> parseLast(Object? raw) {
  final out = <String, LastPunch>{};
  if (raw is! List) return out;
  for (final l in raw) {
    if (l is! Map) continue;
    final id = l['id']?.toString();
    final at = DateTime.tryParse(l['at']?.toString() ?? '');
    final type = l['type']?.toString();
    if (id == null || at == null || type == null) continue;
    out[id] = LastPunch(type: type, at: at.toLocal(), here: l['here'] == true);
  }
  return out;
}

/// Garde, pour chaque agent, le pointage le plus récent des deux sources
/// (serveur, et ce téléphone qui a pu pointer hors réseau depuis).
Map<String, LastPunch> mergeLast(
  Map<String, LastPunch> a,
  Map<String, LastPunch> b,
) {
  final out = {...a};
  b.forEach((id, l) {
    final known = out[id];
    if (known == null || l.at.isAfter(known.at)) out[id] = l;
  });
  return out;
}

// ---------------------------------------------------------------------------
// Arrivée ou départ ?
// ---------------------------------------------------------------------------

/// Au-delà, le départ a été oublié : on repropose une arrivée.
const maxKioskDuty = Duration(hours: 16);

/// Un deuxième passage aussi rapproché est presque toujours une erreur.
const justPunched = Duration(minutes: 15);

class PunchProposal {
  const PunchProposal({required this.type, this.already});

  /// Pointage à proposer en grand : 'in' | 'out'.
  final String type;

  /// L'agent vient de pointer : on le lui dit au lieu de lui proposer
  /// l'inverse par réflexe.
  final LastPunch? already;
}

PunchProposal proposePunch(LastPunch? last, DateTime now) {
  if (last == null) return const PunchProposal(type: 'in');
  final age = now.difference(last.at);
  final next = last.type == 'in' && age <= maxKioskDuty ? 'out' : 'in';
  return PunchProposal(type: next, already: age < justPunched ? last : null);
}

// ---------------------------------------------------------------------------
// Qui est devant le téléphone ?
// ---------------------------------------------------------------------------

/// Ressemblance minimale pour reconnaître quelqu'un PARMI les agents du site.
/// Plus haut que pour un téléphone personnel (0,55) : ici on cherche dans une
/// liste, et chaque visage en plus est une occasion de se tromper.
const kIdentifyThreshold = 0.60;

/// Écart minimal avec le deuxième : deux agents qui se ressemblent, et le
/// téléphone demande au lieu de deviner.
const kIdentifyMargin = 0.06;

/// Ressemblance minimale quand l'agent a dit qui il est (même seuil que sur un
/// téléphone personnel).
const kClaimThreshold = 0.55;

double cosineSimilarity(Float32List a, Float32List b) {
  if (a.length != b.length) return -1;
  var dot = 0.0;
  for (var i = 0; i < a.length; i++) {
    dot += a[i] * b[i];
  }
  return dot;
}

/// Empreinte moyenne (normalisée) de plusieurs images du même visage : plus
/// stable que la meilleure des trois.
Float32List meanEmbedding(List<Float32List> samples) {
  final out = Float32List(samples.first.length);
  for (final s in samples) {
    for (var i = 0; i < out.length; i++) {
      out[i] += s[i];
    }
  }
  var norm = 0.0;
  for (final v in out) {
    norm += v * v;
  }
  norm = math.sqrt(norm);
  if (norm > 0) {
    for (var i = 0; i < out.length; i++) {
      out[i] /= norm;
    }
  }
  return out;
}

class FaceSearch {
  const FaceSearch({this.agent, this.score, this.near = const []});

  /// Agent reconnu, ou null si le téléphone n'est pas sûr.
  final KioskAgent? agent;
  final double? score;

  /// Les plus ressemblants, proposés en premier quand il faut choisir.
  final List<KioskAgent> near;
}

/// Cherche le visage parmi les agents du site. Ne désigne quelqu'un que s'il
/// ressemble assez ET nettement plus que le deuxième.
FaceSearch searchFace(
  List<Float32List> samples,
  Iterable<KioskAgent> agents, {
  double threshold = kIdentifyThreshold,
  double margin = kIdentifyMargin,
}) {
  if (samples.isEmpty) return const FaceSearch();
  final face = meanEmbedding(samples);
  final scored = [
    for (final a in agents)
      if (a.here && a.embedding != null && a.embedding!.length == face.length)
        (agent: a, score: cosineSimilarity(face, a.embedding!)),
  ]..sort((a, b) => b.score.compareTo(a.score));
  if (scored.isEmpty) return const FaceSearch();
  final best = scored.first;
  final second = scored.length > 1 ? scored[1].score : -1.0;
  final sure = best.score >= threshold && best.score - second >= margin;
  return FaceSearch(
    agent: sure ? best.agent : null,
    score: best.score,
    near: [
      for (final s in scored.take(3))
        if (s.score >= 0.35) s.agent,
    ],
  );
}

/// Une seule image suffit quand il n'y a aucun doute : la file avance plus vite.
bool isObvious(List<Float32List> samples, Iterable<KioskAgent> agents) =>
    searchFace(samples, agents, threshold: 0.70, margin: 0.14).agent != null;

/// Identité retenue pour un pointage ou une ronde.
class KioskIdentity {
  const KioskIdentity({
    required this.agent,
    required this.proven,
    this.score,
    this.match,
    this.photo,
    this.samples = const [],
  });

  final KioskAgent agent;

  /// Son visage le prouve. Sinon il a choisi son nom : c'est gardé, et signalé.
  final bool proven;
  final double? score;

  /// true reconnu, false comparé et différent, null pas de visage à comparer.
  final bool? match;
  final Uint8List? photo;
  final List<Float32List> samples;
}

/// L'agent a touché son nom : on compare quand même son visage au sien.
KioskIdentity claimIdentity(
  KioskAgent agent,
  List<Float32List> samples, {
  Uint8List? photo,
}) {
  final reference = agent.embedding;
  if (samples.isEmpty || reference == null) {
    return KioskIdentity(
        agent: agent, proven: false, photo: photo, samples: samples);
  }
  final score = cosineSimilarity(meanEmbedding(samples), reference);
  final match = score >= kClaimThreshold;
  return KioskIdentity(
    agent: agent,
    proven: match,
    score: score,
    match: match,
    photo: photo,
    samples: samples,
  );
}

/// Recherche par nom ou matricule, sans tenir compte des accents ni de l'ordre.
List<KioskAgent> findAgents(List<KioskAgent> agents, String query) {
  final words = foldText(query).split(' ').where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return const [];
  return [
    for (final a in agents)
      if (words.every(foldText('${a.name} ${a.matricule}').contains)) a,
  ];
}

const _accents = {
  'à': 'a', 'â': 'a', 'ä': 'a', 'á': 'a', 'ç': 'c', 'é': 'e', 'è': 'e',
  'ê': 'e', 'ë': 'e', 'î': 'i', 'ï': 'i', 'í': 'i', 'ô': 'o', 'ö': 'o',
  'ó': 'o', 'ù': 'u', 'û': 'u', 'ü': 'u', 'ú': 'u', 'ñ': 'n',
};

String foldText(String text) => text
    .toLowerCase()
    .split('')
    .map((c) => _accents[c] ?? c)
    .join()
    .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
    .trim();
