import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zonik/features/attendance/duty_status.dart';

void main() {
  final now = DateTime(2026, 12, 1, 12, 0);

  group('état de poste', () {
    test('aucun pointage : hors poste', () {
      final d = resolveDuty(lastType: null, lastAt: null, now: now);
      expect(d.state, DutyState.offDuty);
      expect(d.lastOutAt, isNull);
    });

    test('dernière action = arrivée récente : en poste, avec heure et site', () {
      final d = resolveDuty(
        lastType: 'in',
        lastAt: DateTime(2026, 12, 1, 11, 35),
        siteName: 'Agence Volo-Volo',
        now: now,
      );
      expect(d.onDuty, isTrue);
      expect(d.since, DateTime(2026, 12, 1, 11, 35));
      expect(d.siteName, 'Agence Volo-Volo');
    });

    test('dernière action = départ : hors poste, avec l\'heure du départ', () {
      final d = resolveDuty(lastType: 'out', lastAt: DateTime(2026, 12, 1, 11, 36), now: now);
      expect(d.state, DutyState.offDuty);
      expect(d.lastOutAt, DateTime(2026, 12, 1, 11, 36));
    });

    test('vacation de nuit commencée la veille : toujours en poste', () {
      final d = resolveDuty(lastType: 'in', lastAt: DateTime(2026, 11, 30, 22, 0), now: now);
      expect(d.onDuty, isTrue);
    });

    test('arrivée de plus de 16 h sans départ : départ oublié', () {
      final d = resolveDuty(lastType: 'in', lastAt: DateTime(2026, 11, 30, 18, 0), now: now);
      expect(d.state, DutyState.missedOut);
      expect(d.onDuty, isFalse);
    });

    test('site vide traité comme inconnu', () {
      final d = resolveDuty(lastType: 'in', lastAt: DateTime(2026, 12, 1, 11, 0), siteName: '', now: now);
      expect(d.siteName, isNull);
    });
  });

  test('durées et heures lisibles', () {
    expect(formatDuty(const Duration(minutes: 12)), '12 min');
    expect(formatDuty(const Duration(minutes: 65)), '1 h 05');
    expect(formatDuty(const Duration(hours: 11, minutes: 40)), '11 h 40');
    expect(formatDuty(const Duration(minutes: -3)), '0 min');
    expect(formatDutyTime(DateTime(2026, 12, 1, 11, 35), now), '11:35');
    expect(formatDutyTime(DateTime(2026, 11, 30, 22, 4), now), 'hier 22:04');
    expect(formatDutyTime(DateTime(2026, 11, 28, 6, 0), now), '28/11 06:00');
  });

  testWidgets('la carte affiche « En poste » avec la durée, ou « Hors poste »', (tester) async {
    Future<void> show(DutyStatus status) => tester.pumpWidget(MaterialApp(
          home: Scaffold(body: DutyCard(status: status, now: now)),
        ));

    await show(resolveDuty(
      lastType: 'in',
      lastAt: DateTime(2026, 12, 1, 10, 55),
      siteName: 'Siège Moroni',
      now: now,
    ));
    expect(find.text('En poste'), findsOneWidget);
    expect(find.text('Depuis 10:55 · 1 h 05 · Siège Moroni'), findsOneWidget);

    await show(resolveDuty(lastType: 'out', lastAt: DateTime(2026, 12, 1, 11, 36), now: now));
    await tester.pumpAndSettle();
    expect(find.text('Hors poste'), findsOneWidget);
    expect(find.text('Dernier départ : 11:36.'), findsOneWidget);
  });
}
