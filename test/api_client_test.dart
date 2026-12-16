import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zonik/core/api_client.dart';

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status,
        headers: {'content-type': 'application/json'});

void main() {
  test('chaque verbe HTTP part tel quel, avec son corps JSON', () async {
    final seen = <String>[];
    final bodies = <String>[];
    final api = ApiClient(
      tokenReader: () async => 'token',
      client: MockClient((r) async {
        seen.add('${r.method} ${r.url.path}');
        bodies.add(r.body);
        return _json({'ok': true});
      }),
    );

    await api.send('GET', '/api/sites');
    await api.send('POST', '/api/sites', body: {'name': 'A'});
    await api.send('PATCH', '/api/sites/1', body: {'radiusM': 80});
    await api.send('PUT', '/api/sites/1', body: {'name': 'B'});
    await api.send('DELETE', '/api/sites/1');

    expect(seen, [
      'GET /api/sites',
      'POST /api/sites',
      'PATCH /api/sites/1',
      'PUT /api/sites/1',
      'DELETE /api/sites/1',
    ]);
    // Le PATCH porte bien son corps (avant la 1.5.0 il partait en POST).
    expect(jsonDecode(bodies[2]), {'radiusM': 80});
  });

  test('un verbe inconnu est refusé au lieu de partir en POST', () async {
    final api = ApiClient(
      tokenReader: () async => 'token',
      client: MockClient((r) async => _json({'ok': true})),
    );
    expect(() => api.send('TRACE', '/api/sites'), throwsArgumentError);
  });
}
