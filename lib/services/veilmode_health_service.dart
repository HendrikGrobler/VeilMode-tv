import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// Outcome of probing a VeilMode sidecar's `/health` endpoint.
class VeilModeHealthCheckResult {
  final bool ok;
  final String title;
  final String detail;
  final int? latencyMs;

  const VeilModeHealthCheckResult({
    required this.ok,
    required this.title,
    required this.detail,
    this.latencyMs,
  });
}

/// Probes `$rawUrl/health` and returns a concise, user-facing connection result.
/// Supports both full LAN `/health` responses and minimal invite-mode `{ "ok": true }`.
Future<VeilModeHealthCheckResult> testVeilModeSidecarConnection(
  String rawUrl, {
  http.Client? httpClient,
  Duration timeout = const Duration(seconds: 5),
}) async {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) {
    return const VeilModeHealthCheckResult(
      ok: false,
      title: 'No URL configured',
      detail: 'Enter a Sidecar Service URL first.',
    );
  }

  final baseUrl = trimmed.replaceAll(RegExp(r'/+$'), '');
  final uri = Uri.tryParse(baseUrl);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) {
    return const VeilModeHealthCheckResult(
      ok: false,
      title: 'Invalid URL',
      detail: 'Use http:// or https:// with a valid host or IP.',
    );
  }

  final healthUri = Uri.parse('$baseUrl/health');
  final ownsClient = httpClient == null;
  final client = httpClient ?? http.Client();
  final sw = Stopwatch()..start();

  try {
    final res = await client
        .get(healthUri, headers: const {'Accept': 'application/json'})
        .timeout(timeout);
    sw.stop();
    final latencyMs = sw.elapsedMilliseconds;

    if (res.statusCode < 200 || res.statusCode >= 300) {
      return VeilModeHealthCheckResult(
        ok: false,
        title: 'HTTP ${res.statusCode}',
        detail: 'Sidecar returned status ${res.statusCode}.',
        latencyMs: latencyMs,
      );
    }

    Map<String, dynamic>? decoded;
    try {
      final raw = jsonDecode(res.body);
      if (raw is Map<String, dynamic>) decoded = raw;
    } catch (_) {
      decoded = null;
    }

    if (decoded == null || decoded['ok'] != true) {
      return VeilModeHealthCheckResult(
        ok: false,
        title: 'Unexpected response',
        detail: 'Server responded, but is not a VeilMode sidecar.',
        latencyMs: latencyMs,
      );
    }

    final parts = <String>[];
    final buildSha = decoded['buildSha'];
    if (buildSha is String && buildSha.trim().isNotEmpty) {
      final sha = buildSha.trim();
      parts.add('Build ${sha.length > 7 ? sha.substring(0, 7) : sha}');
    }
    if (decoded['sceneDetectionEnabled'] == true) {
      parts.add('Scene detection on');
    } else if (decoded['sceneDetectionEnabled'] == false) {
      parts.add('Scene detection off');
    }
    if (decoded['ffmpegAvailable'] == false) {
      parts.add('FFmpeg missing!');
    }

    final detail = parts.isEmpty ? 'VeilMode sidecar is reachable' : parts.join(' · ');
    return VeilModeHealthCheckResult(
      ok: true,
      title: 'Connected ($latencyMs ms)',
      detail: detail,
      latencyMs: latencyMs,
    );
  } on TimeoutException {
    return VeilModeHealthCheckResult(
      ok: false,
      title: 'Timed out',
      detail: 'No response within ${timeout.inSeconds}s. Check URL and network.',
    );
  } catch (e) {
    final msg = e.toString().replaceFirst(RegExp(r'^Exception:\s*'), '').trim();
    final shortMsg = msg.length > 90 ? '${msg.substring(0, 87)}…' : msg;
    return VeilModeHealthCheckResult(
      ok: false,
      title: 'Connection failed',
      detail: shortMsg.isEmpty ? 'Could not reach the sidecar.' : shortMsg,
    );
  } finally {
    if (ownsClient) {
      client.close();
    }
  }
}
