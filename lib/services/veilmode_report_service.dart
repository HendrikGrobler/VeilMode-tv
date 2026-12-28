import 'dart:convert';

import 'package:http/http.dart' as http;

import '../utils/app_logger.dart';
import 'famvid_filter_service.dart';
import 'veilmode_scene_service.dart';

/// Fuzzy lookback period selected in the TV Report Issue sheet (no remote timestamp hunting).
enum VeilModeReportTimeWindow {
  last30s('last_30s', 'Last 30s'),
  last60s('last_60s', 'Last 60s'),
  last3m('last_3m', 'Last 3m'),
  earlier('earlier', 'Earlier / Not sure');

  final String wireValue;
  final String label;

  const VeilModeReportTimeWindow(this.wireValue, this.label);
}

/// 1-click issue category shown in the VeilMode in-player report sheet.
enum VeilModeReportCategory {
  missedScene(
    wireValue: 'missed_scene',
    label: 'Missed scene',
    description: 'Explicit content or nudity was not skipped',
    isScene: true,
    isAudio: false,
  ),
  falseSkip(
    wireValue: 'false_skip',
    label: 'False skip',
    description: 'Skipped a clean or non-explicit scene',
    isScene: true,
    isAudio: false,
  ),
  skipTiming(
    wireValue: 'skip_timing',
    label: 'Skip timing off',
    description: 'Cut in too late or ended too early',
    isScene: true,
    isAudio: false,
  ),
  badRecap(
    wireValue: 'bad_recap',
    label: 'Bad recap',
    description: 'Summary was inaccurate or unhelpful',
    isScene: true,
    isAudio: false,
  ),
  missedProfanity(
    wireValue: 'missed_profanity',
    label: 'Missed profanity',
    description: 'Profanity or blasphemy was not muted',
    isScene: false,
    isAudio: true,
  ),
  falseMute(
    wireValue: 'false_mute',
    label: 'False mute',
    description: 'Muted a clean word',
    isScene: false,
    isAudio: true,
  ),
  muteTiming(
    wireValue: 'mute_timing',
    label: 'Mute timing / sync off',
    description: 'Mute happened too early or too late',
    isScene: false,
    isAudio: true,
  ),
  playbackOther(
    wireValue: 'playback_other',
    label: 'Other / playback issue',
    description: 'Wrong subtitles, stuck overlay, or error',
    isScene: false,
    isAudio: false,
  );

  final String wireValue;
  final String label;
  final String description;
  final bool isScene;
  final bool isAudio;

  const VeilModeReportCategory({
    required this.wireValue,
    required this.label,
    required this.description,
    required this.isScene,
    required this.isAudio,
  });
}

class VeilModeReportResult {
  final bool ok;
  final String? reportId;
  final String? errorMessage;

  const VeilModeReportResult({
    required this.ok,
    this.reportId,
    this.errorMessage,
  });
}

/// Submits lightweight in-player issue reports to the VeilMode sidecar, which
/// enriches each report with server-side scene and audio diagnostics.
class VeilModeReportService {
  const VeilModeReportService._();

  static Future<VeilModeReportResult> submitReport({
    required VeilModeReportCategory category,
    required VeilModeReportTimeWindow timeWindow,
    required int positionMs,
    String? ratingKey,
    String? title,
    String? note,
    VeilModeSceneController? sceneController,
    FamvidFilterController? filterController,
    http.Client? httpClient,
  }) async {
    final baseUrl = (sceneController?.sidecarBaseUrl.isNotEmpty == true
            ? sceneController!.sidecarBaseUrl
            : filterController?.sidecarBaseUrl)
        ?.trim()
        .replaceAll(RegExp(r'/+$'), '');
    final plexToken = (sceneController?.plexToken.isNotEmpty == true
            ? sceneController!.plexToken
            : filterController?.plexToken)
        ?.trim();
    final plexAccountToken = (sceneController?.plexAccountToken?.isNotEmpty == true
            ? sceneController!.plexAccountToken
            : filterController?.plexAccountToken)
        ?.trim();

    if (baseUrl == null || baseUrl.isEmpty || plexToken == null || plexToken.isEmpty) {
      return const VeilModeReportResult(
        ok: false,
        errorMessage: 'VeilMode sidecar is not configured.',
      );
    }

    final resolvedRatingKey = (ratingKey != null && ratingKey.isNotEmpty)
        ? ratingKey
        : (sceneController?.ratingKey ?? filterController?.ratingKey);
    final lastSkipped = sceneController?.lastSkippedRange;

    final clientContext = <String, Object?>{
      if (sceneController != null)
        'scene': {
          'enabled': sceneController.isEnabled,
          'gateSkipped': sceneController.gateSkipped,
          'autoSkipEnabled': sceneController.autoSkipEnabled,
          'pauseForRecap': sceneController.pauseForRecap,
          'skipSex': sceneController.skipSex,
          'nudityMode': sceneController.nudityMode,
          'paddingSec': sceneController.paddingSec,
          'bridgeGapSec': sceneController.bridgeGapSec,
          'includeConnectedK': sceneController.includeConnectedK,
          'leadWarningSec': sceneController.leadWarningSec,
          'audioStreamIndex': sceneController.audioStreamIndex,
          'subtitleStreamId': sceneController.subtitleStreamId,
          'rangesCount': sceneController.ranges.length,
          if (lastSkipped != null)
            'lastSkippedRange': {
              'rangeId': lastSkipped.rangeId,
              'category': lastSkipped.category,
              'startMs': lastSkipped.startMs,
              'endMs': lastSkipped.endMs,
              'recap': lastSkipped.recap,
            },
        },
      if (filterController != null)
        'filter': {
          'profileId': filterController.profileId,
          'filterLevel': filterController.filterLevel,
          'padMs': filterController.padMs,
          'centerChannelOnly': filterController.centerChannelOnly,
          'subtitleMaskMode': filterController.subtitleMaskMode,
        },
    };

    final body = <String, Object?>{
      'category': category.wireValue,
      'timeWindow': timeWindow.wireValue,
      'positionMs': positionMs < 0 ? 0 : positionMs,
      if (resolvedRatingKey != null && resolvedRatingKey.isNotEmpty) 'ratingKey': resolvedRatingKey,
      if (title != null && title.trim().isNotEmpty) 'title': title.trim(),
      if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      if (sceneController?.sessionId != null) 'sceneSessionId': sceneController!.sessionId,
      if (filterController?.sessionId != null) 'filterSessionId': filterController!.sessionId,
      'clientContext': clientContext,
    };

    final headers = <String, String>{
      'Content-Type': 'application/json',
      'X-Plex-Token': plexToken,
      if (plexAccountToken != null && plexAccountToken.isNotEmpty)
        'X-Plex-Account-Token': plexAccountToken,
    };

    final client = httpClient ?? http.Client();
    final ownsClient = httpClient == null;
    try {
      final res = await client
          .post(
            Uri.parse('$baseUrl/v1/reports'),
            headers: headers,
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 8));
      Map<String, dynamic>? decoded;
      try {
        final raw = jsonDecode(res.body);
        if (raw is Map<String, dynamic>) decoded = raw;
      } catch (_) {}

      if (res.statusCode >= 200 && res.statusCode < 300) {
        return VeilModeReportResult(
          ok: true,
          reportId: decoded?['id'] as String?,
        );
      }

      final msg = decoded?['message'] as String?;
      return VeilModeReportResult(
        ok: false,
        errorMessage: (msg != null && msg.isNotEmpty)
            ? msg
            : 'Could not send report (${res.statusCode}).',
      );
    } catch (e) {
      appLogger.w('[VeilModeReport] Failed to submit report: $e');
      return const VeilModeReportResult(
        ok: false,
        errorMessage: 'Could not reach VeilMode sidecar to send report.',
      );
    } finally {
      if (ownsClient) {
        client.close();
      }
    }
  }
}
