import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zonik/features/kiosk/kiosk_models.dart';

/// Visage factice : direction principale [axis], avec un peu de [other].
Float32List face(int axis, {int? other, double mix = 0}) {
  final v = Float32List(16);
  v[axis] = math.sqrt(1 - mix * mix);
  if (other != null) v[other] = mix;
  return v;
}

KioskAgent agent(String id, String name, {Float32List? f, bool here = true}) =>
    KioskAgent(
      id: id,
      name: name,
      matricule: id.toUpperCase(),
      here: here,
      face: f == null ? 'missing' : 'validated',
      embedding: f,
    );

void main() {
  final ali = agent('a1', 'Ali Mohamed', f: face(0));
  final binti = agent('a2', 'Binti Saïd', f: face(1));
  final chadia = agent('a3', 'Chadia', f: face(2), here: false);
  final daoud = agent('a4', 'Daoud');
  final all = [ali, binti, chadia, daoud];

  group('reconnaître un agent parmi ceux du site', () {
    test('visage net : reconnu', () {
      final r = searchFace([face(0, other: 5, mix: 0.3)], all);
      expect(r.agent?.id, 'a1');
      expect(r.score, greaterThan(0.9));
    });

    test('inconnu : personne, et aucun nom soufflé', () {
      final r = searchFace([face(9)], all);
      expect(r.agent, isNull);
      expect(r.near, isEmpty);
    });

    test('entre deux visages : le téléphone demande au lieu de deviner', () {
      // 0,72 avec l'un et 0,69 avec l'autre : trop proche pour trancher.
      final r = searchFace([face(0, other: 1, mix: 0.69)], all);
      expect(r.agent, isNull);
      expect(r.near.map((a) => a.id), ['a1', 'a2']);
    });

    test('un agent d\'un autre site n\'est pas cherché par son visage', () {
      expect(searchFace([face(2)], all).agent, isNull);
    });

    test('aucune image ou aucun visage connu : pas d\'erreur', () {
      expect(searchFace(const [], all).agent, isNull);
      expect(searchFace([face(0)], [daoud]).agent, isNull);
    });

    test('une seule image suffit seulement quand il n\'y a aucun doute', () {
      expect(isObvious([face(0)], all), isTrue);
      expect(isObvious([face(0, other: 5, mix: 0.76)], all), isFalse);
    });
  });

  group('l\'agent a touché son nom', () {
    test('son visage le confirme', () {
      final id = claimIdentity(ali, [face(0, other: 5, mix: 0.7)]);
      expect(id.proven, isTrue);
      expect(id.match, isTrue);
    });

    test('ce n\'est pas son visage : gardé, mais signalé', () {
      final id = claimIdentity(ali, [face(1)]);
      expect(id.proven, isFalse);
      expect(id.match, isFalse);
    });

    test('pas encore de visage : rien à comparer', () {
      final id = claimIdentity(daoud, [face(4)]);
      expect(id.proven, isFalse);
      expect(id.match, isNull);
      expect(daoud.needsFace, isTrue);
    });
  });

  group('arrivée ou départ', () {
    final now = DateTime(2027, 1, 2, 18, 0);
    LastPunch last(String type, Duration ago) =>
        LastPunch(type: type, at: now.subtract(ago));

    test('jamais pointé : arrivée', () {
      expect(proposePunch(null, now).type, 'in');
    });
    test('en poste depuis ce matin : départ', () {
      final p = proposePunch(last('in', const Duration(hours: 12)), now);
      expect(p.type, 'out');
      expect(p.already, isNull);
    });
    test('départ oublié hier : arrivée', () {
      expect(
          proposePunch(last('in', const Duration(hours: 20)), now).type, 'in');
    });
    test('vient de pointer : on le lui dit', () {
      expect(proposePunch(last('in', const Duration(minutes: 3)), now).already,
          isNotNull);
      expect(
          proposePunch(last('out', const Duration(minutes: 3)), now).type, 'in');
    });
    test('le plus récent gagne entre le serveur et le téléphone', () {
      final m = mergeLast(
        {
          'a1': last('in', const Duration(hours: 5)),
          'a2': last('out', const Duration(hours: 1)),
        },
        {
          'a1': last('out', const Duration(hours: 1)),
          'a2': last('in', const Duration(hours: 9)),
        },
      );
      expect(m['a1']!.type, 'out');
      expect(m['a2']!.type, 'out');
    });
  });

  test('en poste : arrivées récentes sur CE site seulement', () {
    final now = DateTime(2027, 1, 2, 18, 0);
    final roster = KioskRoster(
      siteName: 'Portail',
      faceEnabled: true,
      agents: all,
      last: {
        'a1': LastPunch(type: 'in', at: now.subtract(const Duration(hours: 2))),
        'a2': LastPunch(type: 'in', at: now.subtract(const Duration(hours: 5))),
        'a3': LastPunch(
            type: 'in',
            at: now.subtract(const Duration(hours: 1)),
            here: false),
        'a4': LastPunch(type: 'in', at: now.subtract(const Duration(hours: 30))),
      },
    );
    expect(roster.onDuty(now).map((d) => d.agent.id), ['a2', 'a1']);
  });

  test('recherche par nom : accents, ordre et matricule', () {
    expect(findAgents(all, 'said bin').map((a) => a.id), ['a2']);
    expect(findAgents(all, 'A1').map((a) => a.id), ['a1']);
    expect(findAgents(all, '  '), isEmpty);
    expect(ali.initials, 'AM');
  });

  test('lit la réponse du serveur, empreinte comprise', () {
    final r = KioskRoster.fromJson({
      'version': 'v1',
      'site': {'name': 'Portail'},
      'faceEnabled': true,
      'employees': [
        {
          'id': 'a1',
          'name': 'Ali',
          'matricule': 'A001',
          'here': true,
          'face': 'validated',
          'embedding': base64Encode(face(3).buffer.asUint8List()),
        },
        {'id': 'a2', 'name': 'Binti', 'face': 'missing', 'embedding': '!!'},
        {'name': 'sans identifiant'},
      ],
      'last': [
        {'id': 'a1', 'type': 'in', 'at': '2027-01-02T03:00:00.000Z', 'here': true},
        {'id': 'a2'},
      ],
      'rounds': {'sites': <Object>[]},
    });
    expect(r.agents.map((a) => a.id), ['a1', 'a2']);
    expect(r.agents.first.embedding![3], 1);
    expect(r.agents.last.embedding, isNull);
    expect(r.last.keys, ['a1']);
    expect(r.hasRounds, isFalse);
  });
}
