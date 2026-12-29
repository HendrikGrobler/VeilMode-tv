import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:plezy/services/veilmode_health_service.dart';

void main() {
  group('testVeilModeSidecarConnection', () {
    test('rejects empty URL', () async {
      final res = await testVeilModeSidecarConnection('   ');
      expect(res.ok, isFalse);
      expect(res.title, 'No URL configured');
    });

    test('rejects URL missing http/https scheme', () async {
      final res = await testVeilModeSidecarConnection('192.168.1.64:8787');
      expect(res.ok, isFalse);
      expect(res.title, 'Invalid URL');
    });

    test('parses full LAN /health response and strips trailing slashes', () async {
      Uri? requestedUri;
      final client = MockClient((req) async {
        requestedUri = req.url;
        return http.Response(
          jsonEncode({
            'ok': true,
            'buildSha': '16d1fba987654321',
            'ffmpegAvailable': true,
            'sceneDetectionEnabled': true,
          }),
          200,
        );
      });

      final res = await testVeilModeSidecarConnection(
        'http://192.168.1.64:8787///',
        httpClient: client,
      );
      expect(requestedUri.toString(), 'http://192.168.1.64:8787/health');
      expect(res.ok, isTrue);
      expect(res.title, startsWith('Connected ('));
      expect(res.detail, 'Build 16d1fba · Scene detection on');
      expect(res.latencyMs, isNotNull);
    });

    test('accepts minimal invite-mode /health response', () async {
      final client = MockClient((_) async => http.Response('{"ok":true}', 200));

      final res = await testVeilModeSidecarConnection(
        'https://filter.example.com',
        httpClient: client,
      );
      expect(res.ok, isTrue);
      expect(res.detail, 'VeilMode sidecar is reachable');
    });

    test('flags FFmpeg missing on full health response', () async {
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'ok': true,
            'buildSha': 'abc1234',
            'ffmpegAvailable': false,
            'sceneDetectionEnabled': false,
          }),
          200,
        ),
      );

      final res = await testVeilModeSidecarConnection(
        'http://192.168.1.64:8787',
        httpClient: client,
      );
      expect(res.ok, isTrue);
      expect(res.detail, 'Build abc1234 · Scene detection off · FFmpeg missing!');
    });

    test('reports non-2xx HTTP status', () async {
      final client = MockClient((_) async => http.Response('bad gateway', 502));
      final res = await testVeilModeSidecarConnection(
        'https://filter.example.com',
        httpClient: client,
      );
      expect(res.ok, isFalse);
      expect(res.title, 'HTTP 502');
    });

    test('reports unexpected non-VeilMode 200 response', () async {
      final client = MockClient((_) async => http.Response('<html>Hello</html>', 200));
      final res = await testVeilModeSidecarConnection(
        'https://example.com',
        httpClient: client,
      );
      expect(res.ok, isFalse);
      expect(res.title, 'Unexpected response');
    });

    test('reports timeout cleanly', () async {
      final client = MockClient((_) async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        return http.Response('{"ok":true}', 200);
      });
      final res = await testVeilModeSidecarConnection(
        'http://192.168.1.64:8787',
        httpClient: client,
        timeout: const Duration(milliseconds: 20),
      );
      expect(res.ok, isFalse);
      expect(res.title, 'Timed out');
    });
  });
}
