import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'package:zonik/core/device_clock.dart';
import 'package:zonik/features/auth/login_qr.dart';
import 'package:zonik/features/incidents/incident_models.dart';
import 'package:zonik/features/incidents/incident_photo.dart';
import 'package:zonik/features/supervisor/login_qr_models.dart';

void main() {
  group('signalement', () {
    final at = DateTime.utc(2027, 1, 2, 22, 41);
    final sent = ClockSample(wallClock: at.add(const Duration(minutes: 9)));

    test('avec position et photo : tout part', () {
      final json = incidentJson({
        'client_uuid': 'u1',
        'kind': 'intrusion',
        'employee_id': null,
        'reported_at': at.millisecondsSinceEpoch,
        'lat': -11.7,
        'lng': 43.25,
        'accuracy': 8.0,
        'is_mocked': 0,
        'photo': Uint8List.fromList([1, 2, 3]),
        'attempts': 1,
      }, sent);
      expect(json['kind'], 'intrusion');
      expect(json['reportedAt'], '2027-01-02T22:41:00.000Z');
      expect(json.containsKey('employeeId'), isFalse);
      final payload = json['payload'] as Map<String, dynamic>;
      expect(payload['lat'], -11.7);
      expect(payload['photo'], base64Encode([1, 2, 3]));
      expect((payload['device'] as Map)['attempt'], 2);
      expect((payload['gps'] as Map)['isMocked'], false);
    });

    test('sans GPS ni photo : ni demi-position, ni champ vide', () {
      final json = incidentJson({
        'client_uuid': 'u2',
        'kind': 'panne',
        'employee_id': 'e1',
        'reported_at': at.millisecondsSinceEpoch,
        'lat': null,
        'lng': null,
      }, sent);
      final payload = json['payload'] as Map<String, dynamic>;
      expect(json['employeeId'], 'e1');
      expect(payload.containsKey('lat'), isFalse);
      expect(payload.containsKey('photo'), isFalse);
      expect(jsonEncode(json), isNot(contains('null')));
    });

    test('lu par le superviseur : nom, ou téléphone du site à défaut', () {
      final i = Incident.fromJson({
        'id': '1',
        'kind': 'malade',
        'status': 'open',
        'reported_at': '2027-01-02T22:41:00.000Z',
        'site_name': 'Portail',
        'full_name': null,
        'device_name': 'Téléphone Portail',
        'has_photo': true,
      })!;
      expect(i.kind, IncidentKind.sick);
      expect(i.who, 'Téléphone Portail');
      expect(i.isNew, isTrue);
      expect(i.hasPhoto, isTrue);
      expect(Incident.fromJson({'id': '1'}), isNull);
      // Une sorte ajoutée plus tard au serveur ne fait pas planter l'app.
      expect(IncidentKind.of('incendie'), IncidentKind.other);
    });

    test('la photo est réduite à 800 points et reste légère', () {
      final big = img.Image(width: 1200, height: 1600);
      img.fill(big, color: img.ColorRgb8(90, 120, 60));
      final small = shrinkPhoto(
          Uint8List.fromList(img.encodeJpg(big, quality: 95)))!;
      final back = img.decodeJpg(small)!;
      expect([back.width, back.height], [600, 800]);
      expect(small.length, lessThan(120 * 1024));
    });

    test('photo vide, abîmée ou coupée : jamais d\'erreur, on s\'en passe', () {
      expect(shrinkPhoto(Uint8List(0)), isNull);
      expect(shrinkPhoto(Uint8List.fromList([1, 2, 3])), isNull);
      expect(shrinkPhoto(Uint8List(5000)), isNull);
      // Début d'un vrai JPEG, puis plus rien : lisible en partie ou pas, mais
      // l'application ne doit pas planter.
      final jpg = img.encodeJpg(img.Image(width: 300, height: 400));
      for (final n in [2, 20, 200, jpg.length ~/ 2]) {
        expect(() => shrinkPhoto(Uint8List.fromList(jpg.sublist(0, n))),
            returnsNormally);
      }
    });
  });

  group('connexion par QR code', () {
    test('reconnaît le QR de connexion, et lui seul', () {
      const code = 'Ab3_-xYz0123456789AbCdEfGhIjKlMn';
      expect(parseLoginQr('zonik:connexion:$code'), code);
      expect(parseLoginQr('  zonik:connexion:$code\n'), code);
      expect(parseLoginQr('ZONIK-CP:0123456789abcdef0123'), isNull);
      expect(parseLoginQr('https://zonik.info'), isNull);
      expect(parseLoginQr('zonik:connexion:court'), isNull);
      expect(parseLoginQr(null), isNull);
    });

    test('dessin du QR : carré, sinon refusé', () {
      final ok = LoginQr.fromJson({
        'matrix': ['101', '010', '111'],
        'expiresAt': '2027-01-02T22:56:00.000Z',
      });
      expect(ok?.rows.length, 3);
      expect(
        LoginQr.fromJson({
          'matrix': ['101', '01', '111'],
          'expiresAt': '2027-01-02T22:56:00.000Z',
        }),
        isNull,
      );
      expect(LoginQr.fromJson({'matrix': const <Object>[]}), isNull);
    });
  });
}
