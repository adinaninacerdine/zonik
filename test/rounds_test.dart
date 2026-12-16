import 'package:flutter_test/flutter_test.dart';
import 'package:zonik/features/rounds/round_models.dart';

void main() {
  test('QR de point de contrôle : préfixe accepté, autres QR refusés', () {
    const code = 'a1d26b48cb242e5dad6c3848';
    expect(parseCheckpointQr('ZONIK-CP:$code'), code);
    expect(parseCheckpointQr(' ZONIK-CP:${code.toUpperCase()} '), code);
    expect(parseCheckpointQr(code), code);
    expect(parseCheckpointQr('https://exemple.com/menu'), isNull);
    expect(parseCheckpointQr(null), isNull);
  });

  test('empreinte SHA-256 : celle que le serveur envoie', () {
    // sha256("abc")
    expect(
      codeHash('abc'),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
  });

  test('créneau en cours : 24 h sur 24 toutes les 2 h', () {
    const plan = RoundPlan(everyMin: 120);
    final slot = currentSlot(plan, DateTime(2026, 11, 29, 15, 40))!;
    expect(slot.start, DateTime(2026, 11, 29, 14));
    expect(slot.end, DateTime(2026, 11, 29, 16));
  });

  test('plage de nuit 18:00 → 06:00 : à cheval sur minuit, rien en journée', () {
    const plan = RoundPlan(everyMin: 120, windowStartMin: 1080, windowEndMin: 360);
    final night = currentSlot(plan, DateTime(2026, 11, 29, 2, 30))!;
    expect(night.start, DateTime(2026, 11, 29, 2));
    expect(night.end, DateTime(2026, 11, 29, 4));
    expect(currentSlot(plan, DateTime(2026, 11, 29, 12)), isNull);
    final evening = currentSlot(plan, DateTime(2026, 11, 29, 18, 5))!;
    expect(evening.start, DateTime(2026, 11, 29, 18));
  });

  test('contexte mobile : un QR scanné retrouve son point', () {
    const code = 'ac6af809296336d6619d48d3';
    final context = RoundsContext.fromJson({
      'sites': [
        {
          'siteId': 's1',
          'siteName': 'Dépôt',
          'lat': '-11.7046',
          'lng': 43.2465,
          'radiusM': 120,
          'plan': {'everyMin': 180, 'windowStart': '18:00', 'windowEnd': '06:00', 'ordered': true},
          'checkpoints': [
            {'id': 'c1', 'name': 'Guérite', 'position': 1, 'codeHash': codeHash(code)},
          ],
        },
      ],
    });
    final match = context.match(code);
    expect(match?.checkpoint.name, 'Guérite');
    expect(match?.site.plan?.summary, 'toutes les 3 h · 18:00 → 06:00 · ordre imposé');
    expect(match?.site.lat, -11.7046);
    expect(context.match('00' * 12), isNull);
  });
}
