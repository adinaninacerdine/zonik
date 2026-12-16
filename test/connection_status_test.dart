import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zonik/data/database.dart';
import 'package:zonik/features/attendance/connection_status.dart';
import 'package:zonik/features/attendance/geofence.dart';
import 'package:zonik/features/attendance/punch_flow.dart';

const siege = CachedSite(
  id: 's1',
  tenantSlug: 'demo',
  name: 'Siège Moroni',
  lat: -11.7022,
  lng: 43.2551,
  radiusM: 150,
);

ConnectionLevel level({
  bool network = true,
  bool reauth = false,
  bool running = false,
  bool error = false,
  int pending = 0,
}) =>
    resolveConnection(
      hasNetwork: network,
      needsReauth: reauth,
      syncRunning: running,
      hasSyncError: error,
      pending: pending,
    );

void main() {
  group('état de connexion', () {
    test('réseau présent, rien en erreur : en ligne', () {
      expect(level(), ConnectionLevel.online);
    });

    test('pas de réseau : hors ligne, même avec des pointages en attente', () {
      expect(level(network: false), ConnectionLevel.offline);
      expect(level(network: false, pending: 3, running: true), ConnectionLevel.offline);
    });

    test('session refusée : prime sur tout le reste', () {
      expect(level(reauth: true, network: false), ConnectionLevel.sessionExpired);
      expect(level(reauth: true, error: true), ConnectionLevel.sessionExpired);
    });

    test('envoi en cours seulement s\'il y a quelque chose à envoyer', () {
      expect(level(running: true, pending: 2), ConnectionLevel.sending);
      expect(level(running: true), ConnectionLevel.online);
    });

    test('réseau présent mais dernier échange raté : serveur injoignable', () {
      expect(level(error: true), ConnectionLevel.serverDown);
      expect(level(error: true, pending: 1), ConnectionLevel.serverDown);
    });

    test('chaque état a un libellé et des couleurs distinctes du fond', () {
      for (final l in ConnectionLevel.values) {
        expect(l.label, isNotEmpty);
        expect(l.color, isNot(equals(l.background)));
      }
    });
  });

  group('ligne « Position » de l\'écran de scan', () {
    test('recherche, puis dans la zone avec la distance', () {
      expect(positionLine(const PositionSearching()), 'recherche…');
      final inside = checkZone(sites: const [siege], lat: -11.7023, lng: 43.2552);
      expect(positionLine(PositionFound(inside)), startsWith('dans la zone, à '));
    });

    test('hors zone : la distance est affichée', () {
      final far = checkZone(sites: const [siege], lat: -11.7112, lng: 43.2551);
      expect(positionLine(PositionFound(far)), 'hors zone, à 1.0 km');
    });

    test('aucun site en cache, ou pas de GPS', () {
      expect(positionLine(const PositionFound(ZoneCheck.unknown)), 'relevée');
      expect(positionLine(const PositionFailed('GPS coupé')), 'introuvable');
    });

    test('distances lisibles', () {
      expect(formatDistance(12.4), '12 m');
      expect(formatDistance(412), '412 m');
      expect(formatDistance(1234), '1.2 km');
      expect(formatDistance(null), '?');
    });
  });

  testWidgets('la pastille affiche le libellé de l\'état', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: ConnectionPill(level: ConnectionLevel.offline)),
    ));
    expect(find.text('Hors ligne'), findsOneWidget);
  });
}
