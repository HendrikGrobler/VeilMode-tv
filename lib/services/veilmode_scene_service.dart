import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../mpv/player/player.dart';
import '../utils/app_logger.dart';

/// A confirmed scene range returned by the VeilMode sidecar.
/// All timestamps are episode-relative half-open intervals [startMs, endMs).
class VeilModeSceneRange {
  final String rangeId;
  final String category;
  final int startMs;
  final int endMs;
  final int rawStartMs;
  final int rawEndMs;
  final String? recap;
  final int sceneCount;
  final List<String> categories;
  final bool hasLeadIn;
  final bool hasAftermath;

  const VeilModeSceneRange({
    required this.rangeId,
    required this.category,
    required this.startMs,
    required this.endMs,
    required this.rawStartMs,
    required this.rawEndMs,
    this.recap,
    this.sceneCount = 1,
    this.categories = const [],
    this.hasLeadIn = false,
    this.hasAftermath = false,
  });

  factory VeilModeSceneRange.fromJson(Map<String, dynamic> json, {int offsetMs = 0}) {
    final rawRecap = json['recap'];
    final recap = rawRecap is String && rawRecap.trim().isNotEmpty ? rawRecap.trim() : null;
    final startMs = (json['startMs'] as num).toInt() + offsetMs;
    final endMs = (json['endMs'] as num).toInt() + offsetMs;
    final rawCats = json['categories'];
    final categories = rawCats is List
        ? rawCats.whereType<String>().where((c) => c.isNotEmpty).toList(growable: false)
        : const <String>[];
    final rawCount = (json['sceneCount'] as num?)?.toInt();
    return VeilModeSceneRange(
      rangeId: (json['rangeId'] as String?) ?? '$startMs:$endMs',
      category: (json['category'] as String?) ?? 'sexual_activity',
      startMs: startMs,
      endMs: endMs,
      rawStartMs: ((json['rawStartMs'] as num?)?.toInt() ?? (json['startMs'] as num).toInt()) + offsetMs,
      rawEndMs: ((json['rawEndMs'] as num?)?.toInt() ?? (json['endMs'] as num).toInt()) + offsetMs,
      recap: recap,
      sceneCount: (rawCount != null && rawCount > 0) ? rawCount : 1,
      categories: categories,
      hasLeadIn: json['hasLeadIn'] == true,
      hasAftermath: json['hasAftermath'] == true,
    );
  }
}

enum VeilModeSceneBannerKind {
  initializing,
  gateStatus,
  skipIncoming,
  skipStart,
  inScene,
  skipEnd,
  skippedToast,
  recapPause,
  skipFailedPause,
  unscannedPause,
  unscannedWarning,
  reconnecting,
  degraded,
}

class VeilModeCoverageSpan {
  final int startMs;
  final int endMs;

  const VeilModeCoverageSpan({
    required this.startMs,
    required this.endMs,
  });

  factory VeilModeCoverageSpan.fromJson(Map<String, dynamic> json, {int offsetMs = 0}) {
    return VeilModeCoverageSpan(
      startMs: ((json['startMs'] as num?)?.toInt() ?? 0) + offsetMs,
      endMs: ((json['endMs'] as num?)?.toInt() ?? 0) + offsetMs,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VeilModeCoverageSpan &&
          runtimeType == other.runtimeType &&
          startMs == other.startMs &&
          endMs == other.endMs;

  @override
  int get hashCode => Object.hash(startMs, endMs);
}

class VeilModeGateInfo {
  final String sexRisk;
  final String nudityRisk;
  final String confidence;
  final bool scanSex;
  final bool scanNudity;
  final String? reason;

  const VeilModeGateInfo({
    required this.sexRisk,
    required this.nudityRisk,
    required this.confidence,
    required this.scanSex,
    required this.scanNudity,
    this.reason,
  });

  factory VeilModeGateInfo.fromJson(Map<String, dynamic> json) {
    final rawReason = json['reason'];
    final reason = rawReason is String && rawReason.trim().isNotEmpty ? rawReason.trim() : null;
    return VeilModeGateInfo(
      sexRisk: (json['sexRisk'] as String?) ?? 'unknown',
      nudityRisk: (json['nudityRisk'] as String?) ?? 'unknown',
      confidence: (json['confidence'] as String?) ?? 'unknown',
      scanSex: json['scanSex'] == true,
      scanNudity: json['scanNudity'] == true,
      reason: reason,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VeilModeGateInfo &&
          runtimeType == other.runtimeType &&
          sexRisk == other.sexRisk &&
          nudityRisk == other.nudityRisk &&
          confidence == other.confidence &&
          scanSex == other.scanSex &&
          scanNudity == other.scanNudity &&
          reason == other.reason;

  @override
  int get hashCode => Object.hash(sexRisk, nudityRisk, confidence, scanSex, scanNudity, reason);
}

enum VeilModeCoverageStatus {
  covered,
  unscannedPending,
  unscannedFailed,
}

String normalizeSeekPauseDelayPreset(String preset) => switch (preset) {
      'quick' => 'quick',
      'relaxed' => 'relaxed',
      _ => 'standard',
    };

int computeSeekSettleDelayMs(String preset) => switch (normalizeSeekPauseDelayPreset(preset)) {
      'quick' => 600,
      'relaxed' => 2000,
      _ => 1200,
    };

/// Evaluates whether playback at [posMs] is covered by completed scene detection.
/// Returns [VeilModeCoverageStatus.covered] when [gateSkipped] is true or when the
/// sidecar has not reported coverage telemetry yet (legacy sidecar compatibility).
VeilModeCoverageStatus evaluateCoverageAtPosition({
  required int posMs,
  required int durationMs,
  required List<VeilModeCoverageSpan> coveredRanges,
  required List<VeilModeCoverageSpan> failedRanges,
  required bool gateSkipped,
  required bool hasCoverageTelemetry,
  required bool isUnscannedPaused,
  bool checkSteadyLead = false,
  int resumeBufferMs = 15000,
  int steadyLeadMs = 1000,
}) {
  if (gateSkipped || !hasCoverageTelemetry) {
    return VeilModeCoverageStatus.covered;
  }
  if (durationMs > 0 && posMs >= durationMs - 500) {
    return VeilModeCoverageStatus.covered;
  }

  final safePos = posMs < 0 ? 0 : posMs;

  bool isPosInFailed(int p) {
    for (final f in failedRanges) {
      if (p >= f.startMs && p < f.endMs) return true;
    }
    return false;
  }

  bool isCoveredSpan(int start, int end) {
    final effEnd = durationMs > 0 ? math.min(end, durationMs) : end;
    if (effEnd <= start) return true;
    // Allow minor tail rounding near the very end of the file.
    final clampedEnd = (durationMs > 0 && effEnd >= durationMs - 250)
        ? math.max(start + 1, durationMs - 250)
        : effEnd;
    for (final span in coveredRanges) {
      if (span.startMs <= start && span.endMs >= clampedEnd) return true;
    }
    return false;
  }

  if (isPosInFailed(safePos)) {
    return VeilModeCoverageStatus.unscannedFailed;
  }

  if (isUnscannedPaused) {
    var targetEnd = durationMs > 0
        ? math.min(durationMs, safePos + resumeBufferMs)
        : safePos + resumeBufferMs;
    // Clamp resume target before any future failed window so a failed chunk never stalls playback forever.
    for (final f in failedRanges) {
      if (f.startMs > safePos && f.startMs < targetEnd) {
        targetEnd = f.startMs;
      }
    }
    if (targetEnd <= safePos) {
      return isCoveredSpan(safePos, safePos + 1)
          ? VeilModeCoverageStatus.covered
          : VeilModeCoverageStatus.unscannedPending;
    }
    return isCoveredSpan(safePos, targetEnd)
        ? VeilModeCoverageStatus.covered
        : VeilModeCoverageStatus.unscannedPending;
  }

  if (!isCoveredSpan(safePos, safePos + 1)) {
    return VeilModeCoverageStatus.unscannedPending;
  }

  if (checkSteadyLead) {
    final leadEnd = durationMs > 0
        ? math.min(durationMs, safePos + steadyLeadMs)
        : safePos + steadyLeadMs;
    final overlapsFailed = failedRanges.any(
      (f) => f.endMs > safePos && f.startMs < leadEnd,
    );
    if (!overlapsFailed && !isCoveredSpan(safePos, leadEnd)) {
      return VeilModeCoverageStatus.unscannedPending;
    }
  }

  return VeilModeCoverageStatus.covered;
}

enum VeilModeSceneTickActionKind {
  none,
  enterRange,
  warnUpcoming,
}

class VeilModeSceneTickEvaluation {
  final VeilModeSceneTickActionKind kind;
  final VeilModeSceneRange? range;
  final int? warningRemainingSec;
  final int? warningTotalSec;

  const VeilModeSceneTickEvaluation.none()
      : kind = VeilModeSceneTickActionKind.none,
        range = null,
        warningRemainingSec = null,
        warningTotalSec = null;

  const VeilModeSceneTickEvaluation.enterRange(this.range)
      : kind = VeilModeSceneTickActionKind.enterRange,
        warningRemainingSec = null,
        warningTotalSec = null;

  const VeilModeSceneTickEvaluation.warnUpcoming(
    this.range, {
    required this.warningRemainingSec,
    required this.warningTotalSec,
  }) : kind = VeilModeSceneTickActionKind.warnUpcoming;
}

/// Ensures every skip presents a plain, non-graphic bridge line even when the
/// reviewer returned no plot-loss summary.
String resolveSceneRecapText(String? recap, String category) {
  final trimmed = recap?.trim() ?? '';
  if (trimmed.isNotEmpty) return trimmed;
  return category == 'nudity' ? 'Brief nudity skipped.' : 'Intimate scene skipped.';
}

/// Formats a skipped duration in friendly human terms (e.g. `42s`, `3 min`, `2m 15s`, `1h 5m`).
String formatSceneDuration(int durationMs) {
  final totalSec = (durationMs / 1000).round().clamp(1, 36000);
  if (totalSec < 60) {
    return '${totalSec}s';
  }
  if (totalSec < 3600) {
    final m = totalSec ~/ 60;
    final s = totalSec % 60;
    return s == 0 ? '$m min' : '${m}m ${s}s';
  }
  final h = totalSec ~/ 3600;
  final m = (totalSec % 3600) ~/ 60;
  return m == 0 ? '${h}h' : '${h}h ${m}m';
}

/// Formats the user-facing category chip label for a single or mixed skip range.
String formatSceneCategoryLabel(VeilModeSceneRange range) {
  final cats = range.categories.isNotEmpty ? range.categories : [range.category];
  final hasSex = cats.contains('sexual_activity');
  final hasNudity = cats.contains('nudity');
  if (hasSex && hasNudity) return 'Sexual Activity & Nudity';
  if (hasSex) return 'Sexual Activity';
  if (hasNudity) return 'Nudity';
  return range.category;
}

/// Builds a subtle user-friendly composition line for skip summaries without exposing internal K/X codes.
String formatSkipDetailLine(VeilModeSceneRange range) {
  final parts = <String>['Skipped ${formatSceneDuration(range.endMs - range.startMs)}'];
  if (range.sceneCount > 1) {
    parts.add('${range.sceneCount} merged scenes');
  }
  if (range.hasLeadIn && range.hasAftermath) {
    parts.add('includes lead-in & aftermath');
  } else if (range.hasLeadIn) {
    parts.add('includes lead-in');
  } else if (range.hasAftermath) {
    parts.add('includes aftermath');
  }
  return parts.join(' · ');
}

/// Returns the ceiling countdown seconds until [targetMs] from [posMs],
/// shared by the incoming skip warning and the Debug HUD so both always match.
int computeSceneCountdownSec(int targetMs, int posMs) {
  final remainingMs = targetMs - posMs;
  if (remainingMs <= 0) return 0;
  return ((remainingMs + 999) ~/ 1000).clamp(1, 36000);
}

/// Default pre-skip fade lead time (ms) so the visual/audio fade completes at
/// the skip boundary instead of exposing the beginning of a flagged scene.
const int kAutoSkipPreFadeLeadMs = 500;

/// Normalizes a player playback rate to a safe positive multiplier.
double normalizeScenePlaybackRate(double rate) =>
    (rate.isFinite && rate > 0) ? rate : 1.0;

/// Converts a wall-clock steady-lead coverage buffer into media milliseconds at [playbackRate].
int computeSteadyCoverageLeadMs(
  double playbackRate, {
  int baseWallLeadMs = 1000,
}) {
  return (baseWallLeadMs * normalizeScenePlaybackRate(playbackRate))
      .round()
      .clamp(500, 4000);
}

/// Converts the wall-clock pre-skip lead window into media milliseconds at [playbackRate].
int computePreSkipLeadMediaMs(
  double playbackRate, {
  int baseWallLeadMs = kAutoSkipPreFadeLeadMs,
}) {
  return (baseWallLeadMs * normalizeScenePlaybackRate(playbackRate))
      .round()
      .clamp(100, 4000);
}

/// Converts remaining media time before a skip boundary into real wall-clock fade duration.
int computeAutoSkipFadeWallMs({
  required int remainingMediaMs,
  required double playbackRate,
  int maxWallFadeMs = 420,
}) {
  if (remainingMediaMs <= 0) return 0;
  return (remainingMediaMs / normalizeScenePlaybackRate(playbackRate))
      .round()
      .clamp(0, maxWallFadeMs);
}

/// Pure, deterministic timing evaluator shared by playback ticks and unit tests.
/// Handles:
/// - Suppressing upcoming warnings while paused on a recap card
/// - Ignoring already-skipped ranges when auto-skip is enabled
/// - Starting auto-skip transitions early when [preSkipLeadMs] > 0
/// - Clamping opening-scene warnings (e.g. scene at 0:02 with 3s lead -> 2s/2s)
/// - Live range expansion backward (warning -> immediate enter) or forward/removal (warning -> none)
VeilModeSceneTickEvaluation evaluateScenePosition({
  required List<VeilModeSceneRange> ranges,
  required int posMs,
  required int leadWarningSec,
  required bool autoSkipEnabled,
  required Set<String> skippedRangeIds,
  required bool recapPauseActive,
  int preSkipLeadMs = 0,
}) {
  if (recapPauseActive) return const VeilModeSceneTickEvaluation.none();

  for (final r in ranges) {
    if (posMs >= r.startMs && posMs < r.endMs) {
      if (autoSkipEnabled && skippedRangeIds.contains(r.rangeId)) {
        continue;
      }
      return VeilModeSceneTickEvaluation.enterRange(r);
    }
  }

  if (autoSkipEnabled && preSkipLeadMs > 0) {
    VeilModeSceneRange? impending;
    for (final r in ranges) {
      if (posMs >= r.startMs) continue;
      if (skippedRangeIds.contains(r.rangeId)) continue;
      if (r.startMs - posMs <= preSkipLeadMs) {
        if (impending == null || r.startMs < impending.startMs) {
          impending = r;
        }
      }
    }
    if (impending != null) {
      return VeilModeSceneTickEvaluation.enterRange(impending);
    }
  }

  if (leadWarningSec > 0) {
    final leadMs = leadWarningSec * 1000;
    VeilModeSceneRange? nearest;
    for (final r in ranges) {
      if (posMs >= r.startMs) continue;
      if (autoSkipEnabled && skippedRangeIds.contains(r.rangeId)) continue;
      if (r.startMs - posMs <= leadMs) {
        if (nearest == null || r.startMs < nearest.startMs) {
          nearest = r;
        }
      }
    }
    if (nearest != null) {
      final remainingSec = computeSceneCountdownSec(nearest.startMs, posMs).clamp(1, leadWarningSec);
      final totalSec = nearest.startMs < leadMs
          ? computeSceneCountdownSec(nearest.startMs, 0).clamp(1, leadWarningSec)
          : leadWarningSec;
      return VeilModeSceneTickEvaluation.warnUpcoming(
        nearest,
        warningRemainingSec: remainingSec,
        warningTotalSec: totalSec,
      );
    }
  }

  return const VeilModeSceneTickEvaluation.none();
}

class VeilModeSceneBannerState {
  final VeilModeSceneBannerKind kind;
  final String title;
  final String? summary;
  final String? detailLabel;
  final String? timeSpanLabel;
  final String? categoryLabel;
  final int? countdownRemainingSec;
  final int? countdownTotalSec;

  const VeilModeSceneBannerState({
    required this.kind,
    required this.title,
    this.summary,
    this.detailLabel,
    this.timeSpanLabel,
    this.categoryLabel,
    this.countdownRemainingSec,
    this.countdownTotalSec,
  });
}

class VeilModeSceneDebugReview {
  final int startMs;
  final int endMs;
  final String status;
  final String sexualActivity;
  final String nudity;
  final bool escalated;
  final bool fromCache;
  final int? durationMs;
  final String? error;

  const VeilModeSceneDebugReview({
    required this.startMs,
    required this.endMs,
    required this.status,
    required this.sexualActivity,
    required this.nudity,
    required this.escalated,
    required this.fromCache,
    this.durationMs,
    this.error,
  });

  factory VeilModeSceneDebugReview.fromJson(Map<String, dynamic> json) {
    return VeilModeSceneDebugReview(
      startMs: (json['startMs'] as num?)?.toInt() ?? 0,
      endMs: (json['endMs'] as num?)?.toInt() ?? 0,
      status: (json['status'] as String?) ?? 'unknown',
      sexualActivity: (json['sexualActivity'] as String?) ?? 'uncertain',
      nudity: (json['nudity'] as String?) ?? 'uncertain',
      escalated: json['escalated'] == true,
      fromCache: json['fromCache'] == true,
      durationMs: (json['durationMs'] as num?)?.toInt(),
      error: json['error'] as String?,
    );
  }
}

class VeilModeSceneDebugState {
  final int generation;
  final bool bypassCache;
  final bool bypassGate;
  final bool gateSkipped;
  final String? gateReason;
  final String gateRiskSummary;
  final bool gateFromCache;
  final bool openingGateReady;
  final bool degraded;
  final List<int> screenedMinutes;
  final List<int> inFlightMinutes;
  final int inFlightReviewsCount;
  final int queuedReviews;
  final int subtitleCluesCount;
  final int cachedMinuteHits;
  final int cachedReviewHits;
  final List<VeilModeSceneDebugReview> reviews;
  final List<String> recentEvents;

  const VeilModeSceneDebugState({
    required this.generation,
    required this.bypassCache,
    required this.bypassGate,
    required this.gateSkipped,
    this.gateReason,
    required this.gateRiskSummary,
    required this.gateFromCache,
    required this.openingGateReady,
    required this.degraded,
    required this.screenedMinutes,
    required this.inFlightMinutes,
    required this.inFlightReviewsCount,
    required this.queuedReviews,
    required this.subtitleCluesCount,
    required this.cachedMinuteHits,
    required this.cachedReviewHits,
    required this.reviews,
    required this.recentEvents,
  });

  factory VeilModeSceneDebugState.fromJson(Map<String, dynamic> json) {
    final gate = json['gate'];
    final bypassGate = json['bypassGate'] == true;
    final gateSkipped = json['gateSkipped'] == true;
    String riskSummary = 'none';
    if (bypassGate) {
      riskSummary = 'bypassed';
    } else if (gate is Map<String, dynamic>) {
      final sexRisk = (gate['sexRisk'] as String?) ?? '?';
      final nudRisk = (gate['nudityRisk'] as String?) ?? '?';
      final conf = (gate['confidence'] as String?) ?? '?';
      riskSummary = gateSkipped
          ? 'skip (sex:$sexRisk nud:$nudRisk $conf)'
          : 'scan (sex:$sexRisk nud:$nudRisk $conf)';
    } else if (gateSkipped) {
      riskSummary = 'skip';
    }

    final cacheHits = json['cacheHits'] is Map<String, dynamic>
        ? json['cacheHits'] as Map<String, dynamic>
        : const <String, dynamic>{};

    final rawScreened = json['screenedMinutes'];
    final screenedMinutes = rawScreened is List
        ? rawScreened.whereType<num>().map((n) => n.toInt()).toList(growable: false)
        : const <int>[];

    final rawInFlightMins = json['inFlightMinutes'];
    final inFlightMinutes = rawInFlightMins is List
        ? rawInFlightMins.whereType<num>().map((n) => n.toInt()).toList(growable: false)
        : const <int>[];

    final rawInFlightRevs = json['inFlightReviews'];
    final inFlightReviewsCount = rawInFlightRevs is List ? rawInFlightRevs.length : 0;

    final rawReviews = json['reviews'];
    final reviews = rawReviews is List
        ? rawReviews
            .whereType<Map<String, dynamic>>()
            .map(VeilModeSceneDebugReview.fromJson)
            .toList(growable: false)
        : const <VeilModeSceneDebugReview>[];

    final rawEvents = json['recentEvents'];
    final recentEvents = rawEvents is List
        ? rawEvents
            .whereType<Map<String, dynamic>>()
            .map((e) => '${e['kind']}: ${e['detail']}')
            .toList(growable: false)
        : const <String>[];

    return VeilModeSceneDebugState(
      generation: (json['generation'] as num?)?.toInt() ?? 0,
      bypassCache: json['bypassCache'] == true,
      bypassGate: bypassGate,
      gateSkipped: gateSkipped,
      gateReason: json['gateReason'] as String?,
      gateRiskSummary: riskSummary,
      gateFromCache: cacheHits['gate'] == true,
      openingGateReady: json['openingGateReady'] == true,
      degraded: json['degraded'] == true,
      screenedMinutes: screenedMinutes,
      inFlightMinutes: inFlightMinutes,
      inFlightReviewsCount: inFlightReviewsCount,
      queuedReviews: (json['queuedReviews'] as num?)?.toInt() ?? 0,
      subtitleCluesCount: (json['subtitleCluesCount'] as num?)?.toInt() ?? 0,
      cachedMinuteHits: (cacheHits['minutes'] as num?)?.toInt() ?? 0,
      cachedReviewHits: (cacheHits['reviews'] as num?)?.toInt() ?? 0,
      reviews: reviews,
      recentEvents: recentEvents,
    );
  }
}

/// Manages one playback item's connection to the VeilMode sidecar scene-detection
/// endpoints (`/v1/scene/session`) and drives visual shadow-mode preview indicators
/// without seeking playback.
class VeilModeSceneController extends ChangeNotifier {
  static const int _maxReconnectAttempts = 5;
  static const int _maxAutoSkipRetries = 3;
  final Duration autoSkipRetryDelay;
  final Duration skipFailureResumeDebounce;
  final Duration gateStatusDuration;
  final Duration unscannedPauseTimeout;
  final Duration scrubSettleDelay;
  final int? seekSettleDelayMsOverride;
  final http.Client Function() _sseClientFactory;

  final String sidecarBaseUrl;
  final String plexToken;
  final String? plexAccountToken;
  final String ratingKey;
  final String? mediaId;
  final String? partId;
  final Duration partOffset;
  final Duration? partDuration;
  final Player player;
  final bool _initiallyEnabled;
  final void Function(String message)? onError;

  final http.Client _httpClient;
  http.Client? _sseClient;
  StreamSubscription<String>? _sseSubscription;
  StreamSubscription<Duration>? _positionSubscription;
  StreamSubscription<bool>? _playingSubscription;
  Timer? _progressTimer;
  Timer? _seekDebounceTimer;
  Timer? _seekSettleTimer;
  Timer? _initTimeoutTimer;
  Timer? _unscannedPauseTimeoutTimer;
  Timer? _startToInSceneTimer;
  Timer? _endToastTimer;
  Timer? _degradedToastTimer;
  Timer? _gateStatusTimer;
  Timer? _reconnectTimer;
  Timer? _recapPauseTimer;
  Completer<void>? _openingGateCompleter;

  int _audioStreamIndex;
  String? _subtitleStreamId;

  bool _autoSkipEnabled;
  bool _pauseForRecap;
  final String _recapDuration;
  int _bridgeGapSec;
  bool _includeConnectedK;
  final int _leadWarningSec;
  final bool _showGateStatus;
  bool _pauseOnUnscanned;
  final String _seekPauseDelay;
  List<VeilModeCoverageSpan> _coveredRanges = const [];
  List<VeilModeCoverageSpan> _failedRanges = const [];
  bool _hasCoverageTelemetry = false;
  bool _isScrubbing = false;
  bool _resumeAfterScrub = false;
  bool _seekSettlePending = false;
  bool _unscannedPauseActive = false;
  bool _unscannedPauseSawPaused = false;
  bool _unscannedPauseWasPlaying = false;
  DateTime? _unscannedPauseStartedAt;
  bool _unscannedOverrideActive = false;
  bool _skipInProgress = false;
  int? _activeSkipToken;
  bool _skipFailurePaused = false;
  bool _skipFailureSawPaused = false;
  DateTime? _skipFailurePausedAt;
  VeilModeSceneRange? _skipFailureRange;
  VeilModeSceneRange? _lastSkippedRange;
  bool _recapPauseActive = false;
  int _recapPauseRemainingSec = 0;
  int _recapPauseTotalSec = 0;
  VeilModeSceneRange? _recapPauseRange;
  DateTime? _recapPauseStartedAt;
  double _transitionScrimOpacity = 0.0;
  Duration _transitionScrimDuration = Duration.zero;
  double? _preFadeVolume;
  int _transitionToken = 0;
  final Set<String> _skippedRangeIds = <String>{};

  final bool _devModeEnabled;
  bool _debugHudEnabled;
  bool _bypassGate;
  bool _activeBypassGate = false;
  bool _activeBypassCache = false;
  int _lastHudTickSec = -1;
  int _paddingSec;
  bool _skipSex;
  String _nudityMode;
  int? _lastTickPosMs;
  VeilModeSceneDebugState? _debugState;

  bool _enabled;
  bool _isInitializing = false;
  bool _pausedForInit = false;
  bool _holdControlledExternally = false;
  bool _gateSkipped = false;
  bool _gatePending = false;
  VeilModeGateInfo? _gateInfo;
  String? _gateReason;
  bool _reconnecting = false;
  bool _disposed = false;
  int _reconnectAttempts = 0;
  int _requestGeneration = 0;
  String? _sessionId;

  List<VeilModeSceneRange> _ranges = const [];
  String? _activeRangeId;
  VeilModeSceneRange? _activeRange;
  VeilModeSceneBannerState? _bannerState;

  VeilModeSceneController({
    required String sidecarUrl,
    required this.plexToken,
    this.plexAccountToken,
    required this.ratingKey,
    this.mediaId,
    this.partId,
    this.partOffset = Duration.zero,
    this.partDuration,
    required this.player,
    required bool initiallyEnabled,
    int audioStreamIndex = 0,
    String? subtitleStreamId,
    bool initialAutoSkipEnabled = true,
    bool initialPauseForRecap = true,
    String initialRecapDuration = 'standard',
    int initialBridgeGapSec = 10,
    bool initialIncludeConnectedK = true,
    int initialLeadWarningSec = 3,
    bool initialShowGateStatus = true,
    bool initialPauseOnUnscanned = true,
    String initialSeekPauseDelay = 'standard',
    int initialPaddingSec = 2,
    bool initialSkipSex = true,
    String initialNudityMode = 'all',
    bool devModeEnabled = false,
    bool initialDebugHudEnabled = false,
    bool initialBypassGate = false,
    this.onError,
    http.Client? httpClient,
    http.Client Function()? sseClientFactory,
    this.autoSkipRetryDelay = const Duration(milliseconds: 250),
    this.skipFailureResumeDebounce = const Duration(milliseconds: 500),
    this.gateStatusDuration = const Duration(milliseconds: 3500),
    this.unscannedPauseTimeout = const Duration(seconds: 25),
    this.scrubSettleDelay = const Duration(milliseconds: 300),
    this.seekSettleDelayMsOverride,
  })  : sidecarBaseUrl = sidecarUrl.trim().replaceAll(RegExp(r'/+$'), ''),
        _initiallyEnabled = initiallyEnabled,
        _enabled = initiallyEnabled,
        _audioStreamIndex = audioStreamIndex < 0 ? 0 : audioStreamIndex,
        _subtitleStreamId = subtitleStreamId,
        _autoSkipEnabled = initialAutoSkipEnabled,
        _pauseForRecap = initialPauseForRecap,
        _recapDuration = _normalizeRecapDuration(initialRecapDuration),
        _bridgeGapSec = initialBridgeGapSec < 0 ? 0 : initialBridgeGapSec,
        _includeConnectedK = initialIncludeConnectedK,
        _leadWarningSec = initialLeadWarningSec < 0 ? 0 : initialLeadWarningSec,
        _showGateStatus = initialShowGateStatus,
        _pauseOnUnscanned = initialPauseOnUnscanned,
        _seekPauseDelay = normalizeSeekPauseDelayPreset(initialSeekPauseDelay),
        _paddingSec = initialPaddingSec.clamp(0, 30),
        _skipSex = initialSkipSex,
        _nudityMode = _normalizeNudityMode(initialNudityMode),
        _devModeEnabled = devModeEnabled,
        _debugHudEnabled = devModeEnabled && initialDebugHudEnabled,
        _bypassGate = devModeEnabled && initialBypassGate,
        _httpClient = httpClient ?? http.Client(),
        _sseClientFactory = sseClientFactory ?? http.Client.new;

  bool get isEnabled => _enabled;
  String? get sessionId => _sessionId;
  bool get gateSkipped => _gateSkipped;
  bool get gatePending => _gatePending;
  VeilModeGateInfo? get gateInfo => _gateInfo;
  String? get gateReason => _gateReason;

  String get gateDecisionLabel {
    if (_isInitializing || _gatePending) return 'Checking…';
    if (_activeBypassGate) return 'Bypassed';
    if (_gateSkipped) return 'Clean (Skipped)';
    return 'Scanning';
  }

  String get gateLevelsSubtitle {
    final info = _gateInfo;
    final reason = (info?.reason ?? _gateReason)?.trim();
    if (info != null) {
      final levels =
          'Sexual: ${_titleCaseGateToken(info.sexRisk)} · Nudity: ${_titleCaseGateToken(info.nudityRisk)} · ${_titleCaseGateToken(info.confidence)} conf.';
      return (reason != null && reason.isNotEmpty) ? '$levels\n$reason' : levels;
    }
    if (reason != null && reason.isNotEmpty) {
      return reason;
    }
    if (_activeBypassGate) return 'Risk gate bypassed for this playback';
    if (_isInitializing || _gatePending) return 'Evaluating metadata risk levels…';
    return 'Gate risk levels unavailable';
  }
  int get audioStreamIndex => _audioStreamIndex;
  String? get subtitleStreamId => _subtitleStreamId;
  VeilModeSceneRange? get lastSkippedRange => _lastSkippedRange;
  bool get isInitializing => _isInitializing;
  bool get isReconnecting => _reconnecting;
  bool get skipFailurePaused => _skipFailurePaused;
  bool get autoSkipEnabled => _autoSkipEnabled;
  bool get pauseForRecap => _pauseForRecap;
  String get recapDuration => _recapDuration;
  int get bridgeGapSec => _bridgeGapSec;
  bool get includeConnectedK => _includeConnectedK;
  int get leadWarningSec => _leadWarningSec;
  bool get pauseOnUnscanned => _pauseOnUnscanned;
  String get seekPauseDelay => _seekPauseDelay;
  bool get unscannedPauseActive => _unscannedPauseActive;
  bool get hasCoverageTelemetry => _hasCoverageTelemetry;
  List<VeilModeCoverageSpan> get coveredRanges =>
      List<VeilModeCoverageSpan>.unmodifiable(_coveredRanges);
  List<VeilModeCoverageSpan> get failedRanges =>
      List<VeilModeCoverageSpan>.unmodifiable(_failedRanges);
  int get paddingSec => _paddingSec;
  bool get skipSex => _skipSex;
  String get nudityMode => _nudityMode;

  static String _normalizeNudityMode(String mode) => switch (mode) {
        'intimate_only' => 'intimate_only',
        'off' => 'off',
        _ => 'all',
      };

  static String _normalizeRecapDuration(String mode) => switch (mode) {
        'brief' => 'brief',
        'extended' => 'extended',
        _ => 'standard',
      };

  List<String> _enabledCategoriesList() => [
        if (_skipSex) 'sexual_activity',
        if (_nudityMode != 'off') 'nudity',
      ];
  bool get devModeEnabled => _devModeEnabled;
  bool get debugHudEnabled => _debugHudEnabled;
  bool get bypassGate => _bypassGate;
  bool get activeBypassGate => _activeBypassGate;
  bool get activeBypassCache => _activeBypassCache;
  VeilModeSceneDebugState? get debugState => _debugState;
  int get currentPositionMs => _lastTickPosMs ?? player.currentPosition.inMilliseconds;
  bool get hasOverride => _enabled != _initiallyEnabled;
  VeilModeSceneBannerState? get bannerState => _bannerState;
  double get transitionScrimOpacity => _transitionScrimOpacity;
  Duration get transitionScrimDuration => _transitionScrimDuration;
  List<VeilModeSceneRange> get ranges => List<VeilModeSceneRange>.unmodifiable(_ranges);

  /// Computes how long (in seconds) a skip recap stays on screen before dismissing.
  static int computeRecapPauseSeconds(String summary, {String durationMode = 'standard'}) {
    final words = summary.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    return switch (_normalizeRecapDuration(durationMode)) {
      'brief' => (1.0 + words / 4.5).round().clamp(2, 6),
      'extended' => (2.0 + words / 2.8).round().clamp(5, 12),
      _ => (1.4 + words / 3.8).round().clamp(3, 8),
    };
  }

  void setPauseForRecap(bool enabled) {
    if (_disposed || _pauseForRecap == enabled) return;
    _pauseForRecap = enabled;
    notifyListeners();
  }

  void setPauseOnUnscanned(bool enabled) {
    if (_disposed || _pauseOnUnscanned == enabled) return;
    _pauseOnUnscanned = enabled;
    if (!enabled) {
      if (_unscannedPauseActive) {
        final shouldResume = _unscannedPauseWasPlaying;
        _exitUnscannedPause(resumePlayback: shouldResume, setOverride: false);
      }
      _updateUnscannedWarningOnly(player.currentPosition.inMilliseconds);
    } else if (_enabled && !_isInitializing) {
      _evaluateCoverageAt(player.currentPosition, isSteadyPlayback: false);
    }
    notifyListeners();
  }

  /// Tracks timeline seek-bar scrubbing so playback is never paused mid-scrub.
  void setScrubbing(bool scrubbing) {
    if (_disposed || !_enabled || _isScrubbing == scrubbing) return;
    _isScrubbing = scrubbing;
    _seekSettleTimer?.cancel();
    _seekSettleTimer = null;
    if (scrubbing) {
      _seekSettlePending = true;
      if (_unscannedPauseActive) {
        _resumeAfterScrub = _unscannedPauseWasPlaying;
        _exitUnscannedPause(resumePlayback: false, setOverride: false);
      }
    } else {
      _seekSettlePending = true;
      _seekSettleTimer = Timer(scrubSettleDelay, () {
        _seekSettleTimer = null;
        if (_disposed || !_enabled || _isScrubbing) return;
        _seekSettlePending = false;
        final resumeAfterScrub = _resumeAfterScrub;
        _resumeAfterScrub = false;
        final pos = player.currentPosition;
        if (resumeAfterScrub) {
          final status = evaluateCoverageAtPosition(
            posMs: pos.inMilliseconds,
            durationMs: _effectiveCoverageDurationMs,
            coveredRanges: _coveredRanges,
            failedRanges: _failedRanges,
            gateSkipped: _gateSkipped,
            hasCoverageTelemetry: _hasCoverageTelemetry,
            isUnscannedPaused: false,
            steadyLeadMs: computeSteadyCoverageLeadMs(player.state.rate),
          );
          if (status == VeilModeCoverageStatus.unscannedPending && _pauseOnUnscanned) {
            _enterUnscannedPause(pos);
            return;
          }
          final eval = evaluateScenePosition(
            ranges: _ranges,
            posMs: pos.inMilliseconds,
            leadWarningSec: _leadWarningSec,
            autoSkipEnabled: _autoSkipEnabled,
            skippedRangeIds: _skippedRangeIds,
            recapPauseActive: _recapPauseActive,
            preSkipLeadMs: _autoSkipEnabled
                ? computePreSkipLeadMediaMs(player.state.rate)
                : 0,
          );
          if (_autoSkipEnabled && eval.kind == VeilModeSceneTickActionKind.enterRange) {
            unawaited(_executeAutoSkip(eval.range!, overrideWasPlaying: true));
            return;
          }
          if (!_disposed) {
            unawaited(player.play().catchError((Object e) {
              appLogger.d('[VeilModeScene] Resume after scrub failed: $e');
            }));
          }
        }
        _evaluateCoverageAt(pos, isSteadyPlayback: false);
      });
    }
  }

  Future<void> setSkipSex(bool enabled) async {
    if (_disposed || _skipSex == enabled) return;
    final prev = _skipSex;
    _skipSex = enabled;
    _skippedRangeIds.clear();
    notifyListeners();
    final id = _sessionId;
    final gen = _requestGeneration;
    if (id != null && _enabled) {
      final ok = await _patchSettings(id, gen, {
        'enabledCategories': _enabledCategoriesList(),
      });
      if (!ok && !_disposed && gen == _requestGeneration) {
        _skipSex = prev;
        notifyListeners();
      }
    }
  }

  Future<void> setNudityMode(String mode) async {
    final normalized = _normalizeNudityMode(mode);
    if (_disposed || _nudityMode == normalized) return;
    final prev = _nudityMode;
    _nudityMode = normalized;
    _skippedRangeIds.clear();
    notifyListeners();
    final id = _sessionId;
    final gen = _requestGeneration;
    if (id != null && _enabled) {
      final ok = await _patchSettings(id, gen, {
        'enabledCategories': _enabledCategoriesList(),
        'nudityMode': normalized,
      });
      if (!ok && !_disposed && gen == _requestGeneration) {
        _nudityMode = prev;
        notifyListeners();
      }
    }
  }

  Future<void> setPaddingSec(int seconds) async {
    final clamped = seconds.clamp(0, 30);
    if (_disposed || _paddingSec == clamped) return;
    final prev = _paddingSec;
    _paddingSec = clamped;
    _skippedRangeIds.clear();
    notifyListeners();
    final id = _sessionId;
    final gen = _requestGeneration;
    if (id != null && _enabled) {
      final ok = await _patchSettings(id, gen, {'paddingSec': clamped});
      if (!ok && !_disposed && gen == _requestGeneration) {
        _paddingSec = prev;
        notifyListeners();
      }
    }
  }

  Future<void> setBridgeGapSec(int seconds) async {
    final clamped = seconds.clamp(0, 60);
    if (_disposed || _bridgeGapSec == clamped) return;
    final prev = _bridgeGapSec;
    _bridgeGapSec = clamped;
    _skippedRangeIds.clear();
    _lastTickPosMs = null;
    notifyListeners();
    final id = _sessionId;
    final gen = _requestGeneration;
    if (id != null && _enabled) {
      final ok = await _patchSettings(id, gen, {'bridgeGapSec': clamped});
      if (!ok && !_disposed && gen == _requestGeneration) {
        _bridgeGapSec = prev;
        notifyListeners();
      }
    }
  }

  Future<void> setIncludeConnectedK(bool enabled) async {
    if (_disposed || _includeConnectedK == enabled) return;
    final prev = _includeConnectedK;
    _includeConnectedK = enabled;
    _skippedRangeIds.clear();
    _lastTickPosMs = null;
    notifyListeners();
    final id = _sessionId;
    final gen = _requestGeneration;
    if (id != null && _enabled) {
      final ok = await _patchSettings(id, gen, {'includeConnectedK': enabled});
      if (!ok && !_disposed && gen == _requestGeneration) {
        _includeConnectedK = prev;
        notifyListeners();
      }
    }
  }

  int get _partOffsetMs => partOffset.inMilliseconds > 0 ? partOffset.inMilliseconds : 0;

  int _toPartRelativeSec(Duration position) =>
      math.max(0, (position.inMilliseconds - _partOffsetMs) ~/ 1000);

  int get _effectiveCoverageDurationMs {
    final pDur = partDuration?.inMilliseconds ?? 0;
    if (pDur > 0) return _partOffsetMs + pDur;
    return player.state.duration.inMilliseconds;
  }

  Map<String, String> _authHeaders({bool json = false}) {
    final headers = <String, String>{'X-Plex-Token': plexToken};
    final account = plexAccountToken?.trim();
    if (account != null && account.isNotEmpty) {
      headers['X-Plex-Account-Token'] = account;
    }
    if (json) {
      headers['Content-Type'] = 'application/json';
    }
    return headers;
  }

  Future<bool> _patchSettings(String sessionId, int generation, Map<String, Object?> patch) async {
    try {
      final body = <String, Object?>{
        ...patch,
        'positionSec': _toPartRelativeSec(player.currentPosition),
      };
      final res = await _httpClient
          .patch(
            Uri.parse('$sidecarBaseUrl/v1/scene/session/$sessionId/settings'),
            headers: _authHeaders(json: true),
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 5));
      if (_disposed || generation != _requestGeneration) return true;
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final decoded = _tryDecodeMap(res.body);
        if (decoded != null) {
          var shouldNotify = false;
          if (decoded.containsKey('ranges')) {
            _ranges = _parseRanges(decoded['ranges']);
            shouldNotify = true;
          }
          if (_applyCoveragePayload(decoded)) {
            shouldNotify = true;
          }
          if (_applyGatePayload(decoded)) {
            shouldNotify = true;
          }
          if (decoded.containsKey('gateSkipped') || decoded.containsKey('gatePending')) {
            final nextGatePending = decoded['gatePending'] == true;
            final nextGateSkipped = decoded['gateSkipped'] == true && !nextGatePending;
            _gatePending = nextGatePending;
            _gateSkipped = nextGateSkipped;
            shouldNotify = true;
            if (!nextGateSkipped) {
              _ensureLiveSubscriptions(sessionId, generation);
            } else {
              _stopLiveSubscriptions();
            }
          }
          if (shouldNotify) {
            if (!_isInitializing) {
              _onPositionTick(player.currentPosition);
            }
            notifyListeners();
          }
        }
        return true;
      }
      final decoded = _tryDecodeMap(res.body);
      final msg = decoded?['message'] as String?;
      appLogger.w('[VeilModeScene] Settings patch rejected: ${res.statusCode} ${msg ?? res.body}');
      onError?.call(
        msg != null && msg.isNotEmpty
            ? 'Could not update scene settings: $msg'
            : 'Could not update scene settings on sidecar (${res.statusCode}).',
      );
      return false;
    } catch (e) {
      if (_disposed || generation != _requestGeneration) return true;
      appLogger.w('[VeilModeScene] Settings patch failed: $e');
      onError?.call('Could not update scene settings on sidecar.');
      return false;
    }
  }

  /// Shows or hides the live Debug HUD overlay for the current video.
  void setDebugHudEnabled(bool enabled) {
    if (_disposed || _debugHudEnabled == enabled) return;
    _debugHudEnabled = enabled;
    notifyListeners();
    if (enabled && _sessionId != null) {
      unawaited(_fetchDebugSnapshot(_sessionId!, _requestGeneration));
    }
  }

  /// Toggles whether the next session start/re-run bypasses the risk gate.
  void setBypassGate(bool enabled) {
    if (_disposed || _bypassGate == enabled) return;
    _bypassGate = enabled;
    notifyListeners();
  }

  /// Restarts scene detection from the current playhead bypassing all cached
  /// gate, screening, and review results for this video only.
  Future<void> rerunBypassingCache() async {
    if (_disposed) return;
    if (sidecarBaseUrl.isEmpty) {
      onError?.call('Configure VeilMode Sidecar URL in Settings first');
      return;
    }
    _holdControlledExternally = false;
    _enabled = true;
    _reconnectAttempts = 0;
    notifyListeners();
    await _startSession(
      startPosition: player.currentPosition,
      pauseDuringInit: _pauseOnUnscanned,
      showInitBanner: _pauseOnUnscanned,
      bypassCache: true,
    );
  }

  String get statusLabel {
    if (_isInitializing) return 'Initializing…';
    if (_reconnecting) return 'Reconnecting…';
    return _enabled ? 'On' : 'Off';
  }

  /// Updates the active audio/subtitle tracks used if a session is created or recreated.
  void updateTracks({int? audioStreamIndex, String? subtitleStreamId}) {
    if (audioStreamIndex != null) {
      _audioStreamIndex = audioStreamIndex < 0 ? 0 : audioStreamIndex;
    }
    if (subtitleStreamId != null) {
      _subtitleStreamId = subtitleStreamId.isEmpty ? null : subtitleStreamId;
    }
  }

  /// Waits for the opening gate to complete or time out (used when playback-open
  /// holds playback start externally before autoplay begins).
  Future<void> waitForOpeningGate() {
    final c = _openingGateCompleter;
    if (c == null) return Future<void>.value();
    return c.future;
  }

  /// Starts scene detection immediately if the global setting was enabled at open time.
  /// When [holdControlledExternally] is true, the caller owns holding and resuming playback
  /// via [waitForOpeningGate] so this controller does not race with autoplay.
  Future<void> initializeIfEnabled({
    required Duration startPosition,
    bool holdControlledExternally = false,
  }) async {
    if (!_initiallyEnabled || _disposed) return;
    _holdControlledExternally = holdControlledExternally;
    if (holdControlledExternally) {
      _openingGateCompleter ??= Completer<void>();
    }
    if (sidecarBaseUrl.isEmpty) {
      _enabled = false;
      _completeOpeningGate();
      notifyListeners();
      onError?.call('Configure VeilMode Sidecar URL in Settings to enable Scene Detection');
      return;
    }
    await _startSession(
      startPosition: startPosition,
      pauseDuringInit: _pauseOnUnscanned && !holdControlledExternally,
      showInitBanner: _pauseOnUnscanned,
    );
  }

  /// Toggles Scene Detection for the current playback item.
  /// Turning ON pauses playback while running full initialization at the current playhead.
  Future<void> setEnabled(bool enabled) async {
    if (_disposed || enabled == _enabled) return;

    if (enabled) {
      if (sidecarBaseUrl.isEmpty) {
        onError?.call('Configure VeilMode Sidecar URL in Settings first');
        return;
      }
      _holdControlledExternally = false;
      _enabled = true;
      _reconnectAttempts = 0;
      notifyListeners();
      await _startSession(
        startPosition: player.currentPosition,
        pauseDuringInit: _pauseOnUnscanned,
        showInitBanner: _pauseOnUnscanned,
      );
    } else {
      await _stopSession(resumeIfPausedForInit: true);
      _enabled = false;
      notifyListeners();
    }
  }

  Future<void> _startSession({
    required Duration startPosition,
    required bool pauseDuringInit,
    required bool showInitBanner,
    bool inheritPausedForInit = false,
    bool bypassCache = false,
    bool? bypassGateOverride,
  }) async {
    final gen = ++_requestGeneration;
    await _teardownActiveSession();
    if (_disposed || gen != _requestGeneration) {
      _completeOpeningGate();
      return;
    }

    if (inheritPausedForInit) {
      _pausedForInit = true;
    } else if (pauseDuringInit && player.state.playing) {
      _pausedForInit = true;
      try {
        await player.pause();
      } catch (e) {
        appLogger.d('[VeilModeScene] Pause for init failed: $e');
      }
      if (_disposed || gen != _requestGeneration) {
        _completeOpeningGate();
        return;
      }
    }

    final effectiveBypassGate = bypassGateOverride ?? _bypassGate;
    _activeBypassCache = bypassCache;
    _activeBypassGate = effectiveBypassGate;
    _debugState = null;
    _reconnecting = false;
    _gateSkipped = false;
    _gatePending = false;
    _gateInfo = null;
    _gateReason = null;
    _ranges = const [];
    _activeRangeId = null;
    _activeRange = null;

    if (showInitBanner) {
      _isInitializing = true;
      _bannerState = VeilModeSceneBannerState(
        kind: VeilModeSceneBannerKind.initializing,
        title: 'Initializing scene detection…',
        timeSpanLabel: formatSceneMs(startPosition.inMilliseconds),
      );
      notifyListeners();

      _initTimeoutTimer?.cancel();
      _initTimeoutTimer = Timer(const Duration(seconds: 45), () {
        if (_disposed || gen != _requestGeneration || !_isInitializing) return;
        appLogger.w('[VeilModeScene] Opening gate timed out; resuming playback');
        _finishInit(gen, resumePlayback: true, timedOut: true);
      });
    } else if (!_pauseOnUnscanned) {
      _isInitializing = false;
      _completeOpeningGate();
      _showUnscannedWarningPill('Unscanned · Scanning ahead…');
    }

    try {
      final body = <String, Object?>{
        'ratingKey': ratingKey,
        if (mediaId != null && mediaId!.isNotEmpty) 'mediaId': mediaId,
        if (partId != null && partId!.isNotEmpty) 'partId': partId,
        'audioStreamIndex': _audioStreamIndex,
        'playbackPosSec': _toPartRelativeSec(startPosition),
        'paddingSec': _paddingSec,
        'enabledCategories': _enabledCategoriesList(),
        'nudityMode': _nudityMode,
        'includeRecap': true,
        'bridgeGapSec': _bridgeGapSec,
        'includeConnectedK': _includeConnectedK,
        'bypassCache': bypassCache,
        'bypassGate': effectiveBypassGate,
        'debug': _devModeEnabled || _debugHudEnabled,
      };
      if (_subtitleStreamId != null && _subtitleStreamId!.isNotEmpty) {
        body['subtitleStreamId'] = _subtitleStreamId;
      }

      final res = await _httpClient
          .post(
            Uri.parse('$sidecarBaseUrl/v1/scene/session'),
            headers: _authHeaders(json: true),
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 25));

      if (_disposed || gen != _requestGeneration) {
        // Prevent orphaned sidecar session created after dispose/disable (#8)
        final maybePayload = _tryDecodeMap(res.body);
        final orphanId = maybePayload?['sessionId'] as String?;
        if (orphanId != null && orphanId.isNotEmpty) {
          unawaited(_sendDeleteSession(orphanId));
        }
        _completeOpeningGate();
        return;
      }

      if (res.statusCode < 200 || res.statusCode >= 300) {
        final decoded = _tryDecodeMap(res.body);
        final msg = decoded?['message'] as String? ?? 'Scene detection error (${res.statusCode})';
        appLogger.w('[VeilModeScene] Session start failed: ${res.statusCode} $msg');
        await _stopSession(resumeIfPausedForInit: true);
        _enabled = false;
        notifyListeners();
        onError?.call(msg);
        return;
      }

      final payload = _tryDecodeMap(res.body);
      final sessionId = payload?['sessionId'] as String?;
      if (payload == null || sessionId == null || sessionId.isEmpty) {
        await _stopSession(resumeIfPausedForInit: true);
        _enabled = false;
        notifyListeners();
        onError?.call('VeilMode sidecar returned no scene sessionId');
        return;
      }

      _sessionId = sessionId;
      _ranges = _parseRanges(payload['ranges']);
      _applyCoveragePayload(payload);
      _applyGatePayload(payload);
      final openingGateReady = payload['openingGateReady'] == true;
      final gateSkipped = payload['gateSkipped'] == true;
      final degraded = payload['degraded'] == true;
      _gateSkipped = gateSkipped;
      _gatePending = false;
      _reconnectAttempts = 0;

      _skippedRangeIds.clear();
      _lastTickPosMs = null;
      unawaited(_positionSubscription?.cancel());
      _positionSubscription = player.streams.position.listen(_onPositionTick);
      unawaited(_playingSubscription?.cancel());
      _playingSubscription = player.streams.playing.listen(_onPlayingChanged);

      if (openingGateReady) {
        _finishInit(gen, resumePlayback: true, degraded: degraded);
        if (!_hasCoverageTelemetry &&
            _bannerState?.kind == VeilModeSceneBannerKind.unscannedWarning) {
          _bannerState = null;
          notifyListeners();
        }
      } else if (!showInitBanner) {
        if (_hasCoverageTelemetry) {
          _evaluateCoverageAt(player.currentPosition, isSteadyPlayback: false);
        } else if (_bannerState?.kind == VeilModeSceneBannerKind.unscannedWarning) {
          _bannerState = null;
          notifyListeners();
        }
      }

      if (_debugHudEnabled) {
        unawaited(_fetchDebugSnapshot(sessionId, gen));
      }

      if (!gateSkipped) {
        _ensureLiveSubscriptions(sessionId, gen);
      }
    } catch (e) {
      if (_disposed || gen != _requestGeneration) {
        _completeOpeningGate();
        return;
      }
      appLogger.w('[VeilModeScene] Failed to start session: $e');
      await _stopSession(resumeIfPausedForInit: true);
      _enabled = false;
      notifyListeners();
      onError?.call('Could not reach VeilMode sidecar for scene detection');
    }
  }

  void _completeOpeningGate() {
    final c = _openingGateCompleter;
    if (c != null && !c.isCompleted) {
      c.complete();
    }
  }

  void _finishInit(
    int generation, {
    required bool resumePlayback,
    bool timedOut = false,
    bool degraded = false,
  }) {
    if (_disposed || generation != _requestGeneration) return;
    _initTimeoutTimer?.cancel();
    _initTimeoutTimer = null;

    final wasInit = _isInitializing;
    _isInitializing = false;
    if (_bannerState?.kind == VeilModeSceneBannerKind.initializing) {
      _bannerState = null;
    }

    _completeOpeningGate();

    if (degraded || timedOut) {
      _showDegradedBanner(
        title: timedOut
            ? 'Scene detection timed out'
            : 'Scene detection partially unavailable',
        summary: timedOut
            ? 'Continuing playback while detection catches up.'
            : 'One or more opening segments could not be reviewed.',
      );
    } else if (wasInit) {
      notifyListeners();
    }

    if (resumePlayback && !_holdControlledExternally && _pausedForInit) {
      _pausedForInit = false;
      unawaited(player.play().catchError((Object e) {
        appLogger.d('[VeilModeScene] Resume after init failed: $e');
      }));
    }

    if (!degraded && !timedOut) {
      _onPositionTick(player.currentPosition);
      if (wasInit) {
        _showGateStatusPill();
      } else if (_gateSkipped &&
          _bannerState?.kind == VeilModeSceneBannerKind.unscannedWarning) {
        _bannerState = null;
        notifyListeners();
      }
    }
  }

  void _showGateStatusPill() {
    if (_disposed ||
        !_enabled ||
        !_showGateStatus ||
        _skipInProgress ||
        _recapPauseActive ||
        _skipFailurePaused ||
        _unscannedPauseActive ||
        _bannerState != null) {
      return;
    }
    if (_gateSkipped && _enabledCategoriesList().isEmpty) {
      return;
    }
    _gateStatusTimer?.cancel();
    _bannerState = VeilModeSceneBannerState(
      kind: VeilModeSceneBannerKind.gateStatus,
      title: _gateSkipped
          ? 'VeilMode: No flagged content expected'
          : 'VeilMode: Scene detection active',
    );
    notifyListeners();
    _gateStatusTimer = Timer(gateStatusDuration, () {
      if (_disposed) return;
      if (_bannerState?.kind == VeilModeSceneBannerKind.gateStatus) {
        _bannerState = null;
        notifyListeners();
      }
    });
  }

  void _showDegradedBanner({required String title, String? summary}) {
    _gateStatusTimer?.cancel();
    _gateStatusTimer = null;
    _degradedToastTimer?.cancel();
    _bannerState = VeilModeSceneBannerState(
      kind: VeilModeSceneBannerKind.degraded,
      title: title,
      summary: summary,
    );
    notifyListeners();
    _degradedToastTimer = Timer(const Duration(seconds: 6), () {
      if (_disposed) return;
      if (_bannerState?.kind == VeilModeSceneBannerKind.degraded) {
        _bannerState = null;
        notifyListeners();
        _onPositionTick(player.currentPosition);
      }
    });
  }

  void _ensureLiveSubscriptions(String sessionId, int generation) {
    if (_disposed || !_enabled || _gateSkipped || generation != _requestGeneration) return;
    if (_progressTimer == null) {
      _progressTimer = Timer.periodic(const Duration(seconds: 15), (_) {
        final id = _sessionId;
        if (_disposed || !_enabled || _gateSkipped || id == null || generation != _requestGeneration) return;
        unawaited(_sendProgress(id, player.currentPosition));
      });
    }
    if (_sseSubscription == null &&
        _sseClient == null &&
        !(_reconnectTimer?.isActive ?? false)) {
      _openSseStream(sessionId, generation);
    }
  }

  void _stopLiveSubscriptions() {
    _progressTimer?.cancel();
    _progressTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final sseSub = _sseSubscription;
    _sseSubscription = null;
    if (sseSub != null) unawaited(sseSub.cancel());
    _sseClient?.close();
    _sseClient = null;
    _reconnecting = false;
  }

  void _clearSkipFailurePause({required bool restoreTransition}) {
    _skipFailurePaused = false;
    _skipFailureSawPaused = false;
    _skipFailurePausedAt = null;
    _skipFailureRange = null;
    if (_bannerState?.kind == VeilModeSceneBannerKind.skipFailedPause) {
      _bannerState = null;
    }
    if (restoreTransition) {
      _restoreTransitionImmediate();
    }
  }

  /// Explicitly clears a failed auto-skip pause, marks the scene skipped for this
  /// session so playback does not re-trap immediately, restores audio/video, and
  /// optionally resumes playback.
  void continueAfterSkipFailure({bool resumePlayback = true}) {
    if (_disposed || !_skipFailurePaused) return;
    final failedRange = _skipFailureRange;
    if (failedRange != null) {
      _skippedRangeIds.add(failedRange.rangeId);
    }
    _clearSkipFailurePause(restoreTransition: true);
    notifyListeners();
    if (resumePlayback && !_disposed) {
      unawaited(player.play().catchError((Object e) {
        appLogger.d('[VeilModeScene] Resume after skip failure failed: $e');
      }));
    }
  }

  void _onPlayingChanged(bool isPlaying) {
    if (_disposed) return;
    if (_skipFailurePaused) {
      if (!isPlaying) {
        _skipFailureSawPaused = true;
        return;
      }
      final started = _skipFailurePausedAt;
      if (!_skipFailureSawPaused &&
          started != null &&
          DateTime.now().difference(started) < skipFailureResumeDebounce) {
        return;
      }
      continueAfterSkipFailure(resumePlayback: false);
      return;
    }
    if (_unscannedPauseActive) {
      if (!isPlaying) {
        _unscannedPauseSawPaused = true;
        return;
      }
      final started = _unscannedPauseStartedAt;
      if (!_unscannedPauseSawPaused &&
          started != null &&
          DateTime.now().difference(started) < skipFailureResumeDebounce) {
        return;
      }
      // User pressed Play while waiting for scan — override for this contiguous unscanned stretch.
      _exitUnscannedPause(resumePlayback: false, setOverride: true);
      _showUnscannedWarningPill('Unscanned · Scanning ahead…');
      return;
    }
    if (!isPlaying || !_recapPauseActive) return;
    final started = _recapPauseStartedAt;
    if (started != null && DateTime.now().difference(started) < const Duration(milliseconds: 500)) {
      return;
    }
    // User pressed Play/OK during the recap pause — dismiss card and let playback continue.
    _cancelRecapPause(resumePlayback: false);
  }

  void _setScrim(double opacity, Duration duration) {
    if (_disposed) return;
    _transitionScrimOpacity = opacity.clamp(0.0, 1.0);
    _transitionScrimDuration = duration;
    notifyListeners();
  }

  Future<void> _rampAudioVolume({
    required double from,
    required double to,
    required Duration duration,
    required int token,
  }) async {
    const steps = 6;
    final stepMs = math.max(10, duration.inMilliseconds ~/ steps);
    for (var i = 1; i <= steps; i++) {
      if (_disposed || token != _transitionToken) return;
      final t = i / steps;
      final v = (from + (to - from) * t).clamp(0.0, 100.0);
      try {
        await player.setVolume(v);
      } catch (e) {
        appLogger.d('[VeilModeScene] Volume fade failed: $e');
        return;
      }
      if (i < steps) {
        await Future<void>.delayed(Duration(milliseconds: stepMs));
      }
    }
  }

  void _restoreTransitionImmediate({bool notify = true}) {
    _transitionToken += 1;
    final scrimChanged =
        _transitionScrimOpacity != 0.0 || _transitionScrimDuration != Duration.zero;
    _transitionScrimOpacity = 0.0;
    _transitionScrimDuration = Duration.zero;
    final saved = _preFadeVolume;
    _preFadeVolume = null;
    if (saved != null) {
      unawaited(player.setVolume(saved).catchError((Object e) {
        appLogger.d('[VeilModeScene] Immediate volume restore failed: $e');
      }));
    }
    if (notify && !_disposed && scrimChanged) {
      notifyListeners();
    }
  }

  Future<void> _fadeOutFromRecap(int token) async {
    final targetVol = _preFadeVolume;
    _setScrim(0.0, const Duration(milliseconds: 420));
    final futures = <Future<void>>[
      Future<void>.delayed(const Duration(milliseconds: 420)),
      if (targetVol != null)
        _rampAudioVolume(
          from: 0.0,
          to: targetVol,
          duration: const Duration(milliseconds: 400),
          token: token,
        ),
    ];
    await Future.wait(futures);
    if (!_disposed && token == _transitionToken) {
      _preFadeVolume = null;
    }
  }

  void _cancelRecapPause({required bool resumePlayback}) {
    _recapPauseTimer?.cancel();
    _recapPauseTimer = null;
    final wasActive = _recapPauseActive;
    _recapPauseActive = false;
    _recapPauseRange = null;
    _recapPauseStartedAt = null;
    _recapPauseRemainingSec = 0;
    _recapPauseTotalSec = 0;
    if (wasActive) {
      if (_bannerState?.kind == VeilModeSceneBannerKind.recapPause) {
        _bannerState = null;
      }
      notifyListeners();
      if (resumePlayback && !_disposed) {
        unawaited(player.play().catchError((Object e) {
          appLogger.d('[VeilModeScene] Resume after recap pause failed: $e');
        }));
      }
      if (!_disposed && _transitionScrimOpacity > 0.0) {
        unawaited(_fadeOutFromRecap(++_transitionToken));
      } else if (!_disposed && _preFadeVolume != null) {
        _restoreTransitionImmediate();
      }
      if (!_disposed && _enabled) {
        _onPositionTick(player.currentPosition);
      }
    }
  }

  void _showUnscannedWarningPill(String title) {
    if (_disposed) return;
    final cur = _bannerState;
    if (cur != null &&
        cur.kind != VeilModeSceneBannerKind.unscannedWarning &&
        cur.kind != VeilModeSceneBannerKind.gateStatus) {
      return;
    }
    if (cur?.kind == VeilModeSceneBannerKind.gateStatus) {
      _gateStatusTimer?.cancel();
      _gateStatusTimer = null;
    }
    if (cur?.kind == VeilModeSceneBannerKind.unscannedWarning && cur?.title == title) {
      return;
    }
    _bannerState = VeilModeSceneBannerState(
      kind: VeilModeSceneBannerKind.unscannedWarning,
      title: title,
    );
    notifyListeners();
  }

  void _updateUnscannedWarningOnly(int posMs) {
    if (_disposed || !_enabled || !_hasCoverageTelemetry) return;
    final status = evaluateCoverageAtPosition(
      posMs: posMs,
      durationMs: _effectiveCoverageDurationMs,
      coveredRanges: _coveredRanges,
      failedRanges: _failedRanges,
      gateSkipped: _gateSkipped,
      hasCoverageTelemetry: _hasCoverageTelemetry,
      isUnscannedPaused: false,
    );
    if (status == VeilModeCoverageStatus.covered) {
      if (_bannerState?.kind == VeilModeSceneBannerKind.unscannedWarning) {
        _bannerState = null;
        notifyListeners();
      }
    } else if (status == VeilModeCoverageStatus.unscannedFailed) {
      _showUnscannedWarningPill('Unscanned · Detection unavailable here');
    } else {
      _showUnscannedWarningPill('Unscanned · Scanning ahead…');
    }
  }

  void _enterUnscannedPause(Duration position) {
    if (_disposed || _unscannedPauseActive) return;
    _gateStatusTimer?.cancel();
    _gateStatusTimer = null;
    _endToastTimer?.cancel();
    _endToastTimer = null;
    _unscannedPauseActive = true;
    _unscannedPauseSawPaused = false;
    _unscannedPauseWasPlaying = true;
    _unscannedPauseStartedAt = DateTime.now();

    _bannerState = VeilModeSceneBannerState(
      kind: VeilModeSceneBannerKind.unscannedPause,
      title: 'Scanning ahead…',
      summary: 'Waiting for scene detection · Press Play to continue anyway',
      timeSpanLabel: formatSceneMs(position.inMilliseconds),
    );
    notifyListeners();

    unawaited(player.pause().catchError((Object e) {
      appLogger.d('[VeilModeScene] Pause for unscanned video failed: $e');
    }));

    _unscannedPauseTimeoutTimer?.cancel();
    _unscannedPauseTimeoutTimer = Timer(unscannedPauseTimeout, () {
      _unscannedPauseTimeoutTimer = null;
      if (_disposed || !_enabled || !_unscannedPauseActive) return;
      appLogger.w('[VeilModeScene] Unscanned pause timed out; resuming with warning');
      final shouldResume = _unscannedPauseWasPlaying;
      _exitUnscannedPause(resumePlayback: shouldResume, setOverride: true);
      _showUnscannedWarningPill('Unscanned · Detection unavailable here');
    });
  }

  void _exitUnscannedPause({required bool resumePlayback, required bool setOverride}) {
    _unscannedPauseTimeoutTimer?.cancel();
    _unscannedPauseTimeoutTimer = null;
    final wasActive = _unscannedPauseActive;
    _unscannedPauseActive = false;
    _unscannedPauseSawPaused = false;
    _unscannedPauseWasPlaying = false;
    _unscannedPauseStartedAt = null;
    if (setOverride) {
      _unscannedOverrideActive = true;
    }
    if (wasActive && _bannerState?.kind == VeilModeSceneBannerKind.unscannedPause) {
      _bannerState = null;
      notifyListeners();
    }
    if (resumePlayback && !_disposed) {
      unawaited(player.play().catchError((Object e) {
        appLogger.d('[VeilModeScene] Resume after unscanned pause failed: $e');
      }));
    }
  }

  void _evaluateCoverageAt(Duration position, {required bool isSteadyPlayback}) {
    if (_disposed ||
        !_enabled ||
        _isInitializing ||
        _skipInProgress ||
        _recapPauseActive ||
        _skipFailurePaused) {
      return;
    }
    if (!_hasCoverageTelemetry) return;

    final steadyLeadMs = computeSteadyCoverageLeadMs(player.state.rate);
    final status = evaluateCoverageAtPosition(
      posMs: position.inMilliseconds,
      durationMs: _effectiveCoverageDurationMs,
      coveredRanges: _coveredRanges,
      failedRanges: _failedRanges,
      gateSkipped: _gateSkipped,
      hasCoverageTelemetry: _hasCoverageTelemetry,
      isUnscannedPaused: _unscannedPauseActive,
      steadyLeadMs: steadyLeadMs,
      checkSteadyLead: isSteadyPlayback &&
          !_seekSettlePending &&
          !_isScrubbing &&
          player.state.playing &&
          _pauseOnUnscanned &&
          !_unscannedOverrideActive,
    );

    switch (status) {
      case VeilModeCoverageStatus.covered:
        if (_unscannedOverrideActive) {
          // Only clear override and re-arm once forward steady-lead headroom is also covered.
          final forwardStatus = evaluateCoverageAtPosition(
            posMs: position.inMilliseconds,
            durationMs: _effectiveCoverageDurationMs,
            coveredRanges: _coveredRanges,
            failedRanges: _failedRanges,
            gateSkipped: _gateSkipped,
            hasCoverageTelemetry: _hasCoverageTelemetry,
            isUnscannedPaused: false,
            steadyLeadMs: steadyLeadMs,
            checkSteadyLead: true,
          );
          if (forwardStatus != VeilModeCoverageStatus.covered) {
            _showUnscannedWarningPill('Unscanned · Scanning ahead…');
            return;
          }
          if (!_isScrubbing) {
      _resumeAfterScrub = false;
    }
    _unscannedOverrideActive = false;
        }
        if (_unscannedPauseActive) {
          final wasPlaying = _unscannedPauseWasPlaying;
          _exitUnscannedPause(resumePlayback: false, setOverride: false);
          final eval = evaluateScenePosition(
            ranges: _ranges,
            posMs: player.currentPosition.inMilliseconds,
            leadWarningSec: _leadWarningSec,
            autoSkipEnabled: _autoSkipEnabled,
            skippedRangeIds: _skippedRangeIds,
            recapPauseActive: _recapPauseActive,
            preSkipLeadMs: (_autoSkipEnabled && wasPlaying)
                ? computePreSkipLeadMediaMs(player.state.rate)
                : 0,
          );
          if (_autoSkipEnabled && eval.kind == VeilModeSceneTickActionKind.enterRange) {
            unawaited(_executeAutoSkip(eval.range!, overrideWasPlaying: wasPlaying));
            return;
          }
          if (wasPlaying && !_disposed) {
            unawaited(player.play().catchError((Object e) {
              appLogger.d('[VeilModeScene] Resume after coverage ready failed: $e');
            }));
          }
          _onPositionTick(player.currentPosition);
        } else if (_bannerState?.kind == VeilModeSceneBannerKind.unscannedWarning) {
          _bannerState = null;
          notifyListeners();
        }
      case VeilModeCoverageStatus.unscannedFailed:
        if (_unscannedPauseActive) {
          _exitUnscannedPause(resumePlayback: _unscannedPauseWasPlaying, setOverride: true);
        }
        _showUnscannedWarningPill('Unscanned · Detection unavailable here');
      case VeilModeCoverageStatus.unscannedPending:
        if (_unscannedPauseActive) {
          return;
        }
        if (_pauseOnUnscanned &&
            !_unscannedOverrideActive &&
            !_seekSettlePending &&
            !_isScrubbing &&
            player.state.playing) {
          _enterUnscannedPause(position);
        } else {
          _showUnscannedWarningPill('Unscanned · Scanning ahead…');
        }
    }
  }

  /// Debounced seek notification so the sidecar cancels obsolete jobs and prioritizes the new playhead.
  void notifySeek(Duration position) {
    if (_disposed || !_enabled || _sessionId == null) return;

    final wasUnscannedPaused = _unscannedPauseActive;
    final resumeFromUnscannedPause = _unscannedPauseWasPlaying;
    if (wasUnscannedPaused) {
      _exitUnscannedPause(resumePlayback: resumeFromUnscannedPause, setOverride: false);
    }

    if (!_isScrubbing) {
      _resumeAfterScrub = false;
    }
    _unscannedOverrideActive = false;
    _lastTickPosMs = null;
    _skipInProgress = false;
    _activeSkipToken = null;
    _clearSkipFailurePause(restoreTransition: false);
    _restoreTransitionImmediate();
    _cancelRecapPause(resumePlayback: false);
    _skippedRangeIds.clear();
    _activeRangeId = null;
    _activeRange = null;
    _startToInSceneTimer?.cancel();
    _startToInSceneTimer = null;
    _endToastTimer?.cancel();
    _endToastTimer = null;
    _gateStatusTimer?.cancel();
    _gateStatusTimer = null;
    if (_bannerState != null &&
        _bannerState!.kind != VeilModeSceneBannerKind.initializing &&
        _bannerState!.kind != VeilModeSceneBannerKind.reconnecting &&
        _bannerState!.kind != VeilModeSceneBannerKind.unscannedWarning) {
      _bannerState = null;
      notifyListeners();
    }

    _seekSettlePending = true;
    _seekSettleTimer?.cancel();
    _seekSettleTimer = null;
    if (!_isScrubbing) {
      final settleMs = seekSettleDelayMsOverride ?? computeSeekSettleDelayMs(_seekPauseDelay);
      _seekSettleTimer = Timer(Duration(milliseconds: settleMs), () {
        _seekSettleTimer = null;
        if (_disposed || !_enabled || _isScrubbing) return;
        _seekSettlePending = false;
        _evaluateCoverageAt(player.currentPosition, isSteadyPlayback: false);
      });
    }
    _updateUnscannedWarningOnly(position.inMilliseconds);

    _seekDebounceTimer?.cancel();
    _seekDebounceTimer = Timer(const Duration(milliseconds: 350), () {
      final id = _sessionId;
      if (_disposed || !_enabled || id == null) return;
      unawaited(_sendSeek(id, position));
    });
  }

  Future<void> _executeAutoSkip(VeilModeSceneRange match, {bool? overrideWasPlaying}) async {
    if (_disposed || !_enabled || _skipInProgress) return;
    _skipInProgress = true;
    _activeRangeId = null;
    _activeRange = null;
    _startToInSceneTimer?.cancel();
    _startToInSceneTimer = null;
    _endToastTimer?.cancel();
    _endToastTimer = null;
    _degradedToastTimer?.cancel();
    _degradedToastTimer = null;
    _gateStatusTimer?.cancel();
    _gateStatusTimer = null;

    final token = ++_transitionToken;
    _activeSkipToken = token;
    final wasPlaying = overrideWasPlaying ?? player.state.playing;
    final curPosMs = player.currentPosition.inMilliseconds;
    final alreadyInside = curPosMs >= match.startMs;
    final durMs = _effectiveCoverageDurationMs;
    final targetMs = durMs > 0
        ? (match.endMs + 250).clamp(0, durMs)
        : match.endMs + 250;
    final spanLabel = '${formatSceneMs(match.startMs)} → ${formatSceneMs(match.endMs)}';
    final catLabel = formatSceneCategoryLabel(match);
    final detailLabel = formatSkipDetailLine(match);
    final effectiveRecap = resolveSceneRecapText(match.recap, match.category);

    if (_bannerState?.kind == VeilModeSceneBannerKind.skipIncoming) {
      _bannerState = null;
    }

    var enteredRecapPause = false;
    var seekSucceeded = false;
    try {
      // Phase 1: Obscure & mute immediately if already inside the scene (#1);
      // otherwise time the fade in wall-clock time relative to playback rate (#4).
      final origVol = _preFadeVolume ?? player.state.volume;
      _preFadeVolume = origVol;

      if (alreadyInside) {
        _setScrim(1.0, Duration.zero);
        try {
          await player.setVolume(0.0);
        } catch (e) {
          appLogger.d('[VeilModeScene] Immediate mute failed: $e');
        }
      } else if (wasPlaying) {
        final leadMs = computeAutoSkipFadeWallMs(
          remainingMediaMs: match.startMs - curPosMs,
          playbackRate: player.state.rate,
        );
        if (leadMs < 120) {
          _setScrim(1.0, Duration.zero);
          try {
            await player.setVolume(0.0);
          } catch (e) {
            appLogger.d('[VeilModeScene] Immediate mute failed: $e');
          }
        } else {
          _setScrim(1.0, Duration(milliseconds: leadMs));
          await Future.wait([
            Future<void>.delayed(Duration(milliseconds: leadMs)),
            _rampAudioVolume(
              from: origVol,
              to: 0.0,
              duration: Duration(milliseconds: math.max(50, leadMs - 30)),
              token: token,
            ),
          ]);
        }
      } else {
        _setScrim(1.0, Duration.zero);
      }
      if (_disposed || !_enabled || token != _transitionToken) {
        if (token == _transitionToken) _restoreTransitionImmediate();
        return;
      }

      // Phase 2: Retry seek while staying obscured & muted (#3); mark skipped only after success.
      for (var attempt = 1; attempt <= _maxAutoSkipRetries; attempt++) {
        if (_disposed || !_enabled || token != _transitionToken) {
          if (token == _transitionToken) _restoreTransitionImmediate();
          return;
        }
        try {
          await player.seek(Duration(milliseconds: targetMs));
          seekSucceeded = true;
          break;
        } catch (e) {
          appLogger.w('[VeilModeScene] Auto-skip seek attempt $attempt/$_maxAutoSkipRetries failed: $e');
          if (attempt < _maxAutoSkipRetries) {
            await Future<void>.delayed(autoSkipRetryDelay);
          }
        }
      }

      if (!seekSucceeded) {
        if (_disposed || !_enabled || token != _transitionToken) {
          if (token == _transitionToken) _restoreTransitionImmediate();
          return;
        }
        try {
          await player.pause();
        } catch (e) {
          appLogger.d('[VeilModeScene] Pause after skip failure failed: $e');
        }
        if (_disposed || !_enabled || token != _transitionToken) {
          if (token == _transitionToken) _restoreTransitionImmediate();
          return;
        }
        _setScrim(1.0, Duration.zero);
        _skipFailurePaused = true;
        _skipFailureSawPaused = !player.state.playing;
        _skipFailurePausedAt = DateTime.now();
        _skipFailureRange = match;
        _bannerState = VeilModeSceneBannerState(
          kind: VeilModeSceneBannerKind.skipFailedPause,
          title: 'Auto-skip failed',
          summary: 'Could not skip past the flagged scene. Press Play to continue playback, or seek past this scene.',
          timeSpanLabel: spanLabel,
          categoryLabel: catLabel,
        );
        onError?.call('Auto-skip failed — could not seek past flagged scene.');
        notifyListeners();
        return;
      }

      _skippedRangeIds.add(match.rangeId);
      _lastSkippedRange = match;
      if (_disposed || !_enabled || token != _transitionToken) {
        if (token == _transitionToken) _restoreTransitionImmediate();
        return;
      }

      _lastTickPosMs = targetMs;
      final sid = _sessionId;
      if (sid != null) {
        unawaited(_sendProgress(sid, Duration(milliseconds: targetMs)));
      }
      await Future<void>.delayed(const Duration(milliseconds: 80));
      if (_disposed || !_enabled || token != _transitionToken) {
        if (token == _transitionToken) _restoreTransitionImmediate();
        return;
      }

      // Phase 3A: Pause on a dark backdrop with a guaranteed plain bridge recap.
      if (wasPlaying && _pauseForRecap) {
        final totalSec = computeRecapPauseSeconds(effectiveRecap, durationMode: _recapDuration);
        _recapPauseActive = true;
        _recapPauseRange = match;
        _recapPauseTotalSec = totalSec;
        _recapPauseRemainingSec = totalSec;
        _recapPauseStartedAt = DateTime.now();

        try {
          await player.pause();
        } catch (e) {
          appLogger.d('[VeilModeScene] Pause for recap failed: $e');
        }
        if (_disposed || !_enabled || !_recapPauseActive || token != _transitionToken) {
          if (token == _transitionToken) _restoreTransitionImmediate();
          return;
        }

        enteredRecapPause = true;
        _setScrim(0.86, const Duration(milliseconds: 240));
        _bannerState = VeilModeSceneBannerState(
          kind: VeilModeSceneBannerKind.recapPause,
          title: 'Scene skipped',
          summary: effectiveRecap,
          detailLabel: detailLabel,
          timeSpanLabel: spanLabel,
          categoryLabel: catLabel,
          countdownRemainingSec: _recapPauseRemainingSec,
          countdownTotalSec: _recapPauseTotalSec,
        );
        notifyListeners();

        _recapPauseTimer?.cancel();
        _recapPauseTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
          if (_disposed || !_enabled || !_recapPauseActive) {
            timer.cancel();
            return;
          }
          _recapPauseRemainingSec -= 1;
          if (_recapPauseRemainingSec <= 0) {
            timer.cancel();
            _cancelRecapPause(resumePlayback: true);
            return;
          }
          final r = _recapPauseRange ?? match;
          _bannerState = VeilModeSceneBannerState(
            kind: VeilModeSceneBannerKind.recapPause,
            title: 'Scene skipped',
            summary: resolveSceneRecapText(r.recap, match.category),
            detailLabel: formatSkipDetailLine(r),
            timeSpanLabel: spanLabel,
            categoryLabel: formatSceneCategoryLabel(r),
            countdownRemainingSec: _recapPauseRemainingSec,
            countdownTotalSec: _recapPauseTotalSec,
          );
          notifyListeners();
        });
      } else {
        // Phase 3B: No recap pause — fade smoothly back in with a brief toast.
        final toastSec = computeRecapPauseSeconds(effectiveRecap, durationMode: _recapDuration);
        _bannerState = VeilModeSceneBannerState(
          kind: VeilModeSceneBannerKind.skippedToast,
          title: 'Scene skipped',
          summary: effectiveRecap,
          detailLabel: detailLabel,
          timeSpanLabel: spanLabel,
          categoryLabel: catLabel,
        );
        notifyListeners();
        await _fadeOutFromRecap(token);

        _endToastTimer?.cancel();
        _endToastTimer = Timer(Duration(seconds: toastSec), () {
          if (_disposed) return;
          if (_bannerState?.kind == VeilModeSceneBannerKind.skippedToast) {
            _bannerState = null;
            notifyListeners();
          }
        });
      }
    } catch (e) {
      appLogger.w('[VeilModeScene] Auto-skip failed: $e');
      if (!enteredRecapPause && !_skipFailurePaused && token == _transitionToken) {
        _restoreTransitionImmediate();
      }
    } finally {
      if (_activeSkipToken == token) {
        _skipInProgress = false;
        _activeSkipToken = null;
      }
    }
  }

  void _onPositionTick(Duration position) {
    if (_disposed) return;
    _lastTickPosMs = position.inMilliseconds;
    if (_debugHudEnabled) {
      final sec = position.inSeconds;
      if (sec != _lastHudTickSec) {
        _lastHudTickSec = sec;
        notifyListeners();
      }
    }
    if (!_enabled || _isInitializing || _skipFailurePaused) return;

    if (_unscannedPauseActive) {
      _evaluateCoverageAt(position, isSteadyPlayback: false);
      return;
    }

    // Refresh recap text live if SSE updated the range we're paused on.
    if (_recapPauseActive && _recapPauseRange != null) {
      for (final r in _ranges) {
        if (r.rangeId == _recapPauseRange!.rangeId && r.recap != _recapPauseRange!.recap) {
          _recapPauseRange = r;
          final cur = _bannerState;
          final updated = r.recap?.trim() ?? '';
          if (cur != null && cur.kind == VeilModeSceneBannerKind.recapPause && updated.isNotEmpty) {
            _bannerState = VeilModeSceneBannerState(
              kind: cur.kind,
              title: cur.title,
              summary: updated,
              detailLabel: formatSkipDetailLine(r),
              timeSpanLabel: cur.timeSpanLabel,
              categoryLabel: formatSceneCategoryLabel(r),
              countdownRemainingSec: cur.countdownRemainingSec,
              countdownTotalSec: cur.countdownTotalSec,
            );
            notifyListeners();
          }
          break;
        }
      }
      return;
    }

    final eval = evaluateScenePosition(
      ranges: _ranges,
      posMs: position.inMilliseconds,
      leadWarningSec: _leadWarningSec,
      autoSkipEnabled: _autoSkipEnabled,
      skippedRangeIds: _skippedRangeIds,
      recapPauseActive: _recapPauseActive,
      preSkipLeadMs: (_autoSkipEnabled && player.state.playing)
          ? computePreSkipLeadMediaMs(player.state.rate)
          : 0,
    );

    if (_autoSkipEnabled && eval.kind == VeilModeSceneTickActionKind.enterRange) {
      final match = eval.range;
      if (match != null && !_skipInProgress) {
        if (_bannerState?.kind == VeilModeSceneBannerKind.skipIncoming) {
          _bannerState = null;
        }
        unawaited(_executeAutoSkip(match));
      }
      return;
    }

    if (eval.kind == VeilModeSceneTickActionKind.warnUpcoming) {
      // Check coverage before showing an upcoming countdown so Pause on Unscanned Video isn't bypassed.
      _evaluateCoverageAt(position, isSteadyPlayback: true);
      if (_unscannedPauseActive) {
        return;
      }
      final r = eval.range!;
      final remaining = eval.warningRemainingSec!;
      final total = eval.warningTotalSec!;
      _endToastTimer?.cancel();
      _endToastTimer = null;
      _degradedToastTimer?.cancel();
      _degradedToastTimer = null;
      _gateStatusTimer?.cancel();
      _gateStatusTimer = null;

      final nextTitle = _autoSkipEnabled
          ? 'Skipping in ${remaining}s'
          : 'Flagged scene in ${remaining}s';
      final nextSpan = '${formatSceneMs(r.startMs)} → ${formatSceneMs(r.endMs)}';
      final nextCat = _categoryLabel(r.category);
      final cur = _bannerState;
      final unchanged = cur != null &&
          cur.kind == VeilModeSceneBannerKind.skipIncoming &&
          cur.title == nextTitle &&
          cur.timeSpanLabel == nextSpan &&
          cur.categoryLabel == nextCat &&
          cur.countdownRemainingSec == remaining &&
          cur.countdownTotalSec == total;
      if (!unchanged) {
        _bannerState = VeilModeSceneBannerState(
          kind: VeilModeSceneBannerKind.skipIncoming,
          title: nextTitle,
          timeSpanLabel: nextSpan,
          categoryLabel: nextCat,
          countdownRemainingSec: remaining,
          countdownTotalSec: total,
        );
        notifyListeners();
      }
      return;
    }

    if (eval.kind == VeilModeSceneTickActionKind.none &&
        _bannerState?.kind == VeilModeSceneBannerKind.skipIncoming) {
      _bannerState = null;
      notifyListeners();
    }

    final match = eval.kind == VeilModeSceneTickActionKind.enterRange ? eval.range : null;

    if (_autoSkipEnabled) {
      if (match != null && !_skipInProgress) {
        if (_bannerState?.kind == VeilModeSceneBannerKind.skipIncoming) {
          _bannerState = null;
        }
        unawaited(_executeAutoSkip(match));
        return;
      }
      if (eval.kind == VeilModeSceneTickActionKind.none) {
        _evaluateCoverageAt(position, isSteadyPlayback: true);
      }
      return;
    }

    if (match != null) {
      if (_activeRangeId != match.rangeId) {
        _activeRangeId = match.rangeId;
        _activeRange = match;
        _endToastTimer?.cancel();
        _endToastTimer = null;
        _degradedToastTimer?.cancel();
        _degradedToastTimer = null;
        _gateStatusTimer?.cancel();
        _gateStatusTimer = null;
        _startToInSceneTimer?.cancel();

        _bannerState = VeilModeSceneBannerState(
          kind: VeilModeSceneBannerKind.skipStart,
          title: 'Scene skip would start',
          summary: match.recap,
          timeSpanLabel: '${formatSceneMs(match.startMs)} → ${formatSceneMs(match.endMs)}',
          categoryLabel: _categoryLabel(match.category),
        );
        notifyListeners();

        final enteredId = match.rangeId;
        _startToInSceneTimer = Timer(const Duration(seconds: 4), () {
          if (_disposed || !_enabled || _activeRangeId != enteredId) return;
          final current = _activeRange;
          if (current == null) return;
          _bannerState = VeilModeSceneBannerState(
            kind: VeilModeSceneBannerKind.inScene,
            title: 'Inside flagged scene',
            summary: current.recap,
            timeSpanLabel: '${formatSceneMs(current.startMs)} → ${formatSceneMs(current.endMs)}',
            categoryLabel: _categoryLabel(current.category),
          );
          notifyListeners();
        });
      } else {
        final prevRecap = _activeRange?.recap;
        final prevEnd = _activeRange?.endMs;
        final prevStart = _activeRange?.startMs;
        _activeRange = match;
        if (prevRecap != match.recap || prevStart != match.startMs || prevEnd != match.endMs) {
          final currentKind = _bannerState?.kind ?? VeilModeSceneBannerKind.inScene;
          _bannerState = VeilModeSceneBannerState(
            kind: currentKind,
            title: currentKind == VeilModeSceneBannerKind.skipStart
                ? 'Scene skip would start'
                : 'Inside flagged scene',
            summary: match.recap,
            timeSpanLabel: '${formatSceneMs(match.startMs)} → ${formatSceneMs(match.endMs)}',
            categoryLabel: _categoryLabel(match.category),
          );
          notifyListeners();
        }
      }
      return;
    }

    if (_activeRangeId != null) {
      final ended = _activeRange;
      _activeRangeId = null;
      _activeRange = null;
      _startToInSceneTimer?.cancel();
      _startToInSceneTimer = null;

      if (ended != null && position.inMilliseconds >= ended.endMs && position.inMilliseconds <= ended.endMs + 5000) {
        _bannerState = VeilModeSceneBannerState(
          kind: VeilModeSceneBannerKind.skipEnd,
          title: 'Scene skip would end',
          summary: ended.recap,
          timeSpanLabel: 'Ended at ${formatSceneMs(ended.endMs)}',
          categoryLabel: _categoryLabel(ended.category),
        );
        notifyListeners();

        _endToastTimer?.cancel();
        _endToastTimer = Timer(const Duration(milliseconds: 4500), () {
          if (_disposed) return;
          if (_bannerState?.kind == VeilModeSceneBannerKind.skipEnd) {
            _bannerState = null;
            notifyListeners();
          }
        });
      } else if (_bannerState != null &&
          _bannerState!.kind != VeilModeSceneBannerKind.initializing &&
          _bannerState!.kind != VeilModeSceneBannerKind.reconnecting &&
          _bannerState!.kind != VeilModeSceneBannerKind.degraded &&
          _bannerState!.kind != VeilModeSceneBannerKind.unscannedWarning &&
          _bannerState!.kind != VeilModeSceneBannerKind.unscannedPause) {
        _bannerState = null;
        notifyListeners();
      }
    }

    if (eval.kind == VeilModeSceneTickActionKind.none && _activeRangeId == null) {
      _evaluateCoverageAt(position, isSteadyPlayback: true);
    }
  }

  bool get _hasOwnedAutoPause =>
      _pausedForInit ||
      (_unscannedPauseActive && _unscannedPauseWasPlaying) ||
      _recapPauseActive ||
      _resumeAfterScrub;

  void _recreateSessionAfter404(Duration startPosition) {
    final ownedPause = _hasOwnedAutoPause;
    final showBanner = _isInitializing || ownedPause;
    if (_openingGateCompleter == null || _openingGateCompleter!.isCompleted) {
      _holdControlledExternally = false;
    }
    unawaited(_startSession(
      startPosition: startPosition,
      pauseDuringInit: false,
      showInitBanner: showBanner,
      inheritPausedForInit: ownedPause,
      bypassCache: _activeBypassCache,
      bypassGateOverride: _activeBypassGate,
    ));
  }

  Future<void> _sendProgress(String sessionId, Duration position) async {
    try {
      final res = await _httpClient
          .post(
            Uri.parse('$sidecarBaseUrl/v1/scene/session/$sessionId/progress'),
            headers: _authHeaders(json: true),
            body: jsonEncode({'positionSec': _toPartRelativeSec(position)}),
          )
          .timeout(const Duration(seconds: 5));
      if (res.statusCode == 404 && !_disposed && _enabled && _sessionId == sessionId) {
        appLogger.w('[VeilModeScene] Session expired on sidecar (404); recreating');
        _recreateSessionAfter404(player.currentPosition);
      }
    } catch (e) {
      appLogger.d('[VeilModeScene] Progress update failed: $e');
    }
  }

  Future<void> _sendSeek(String sessionId, Duration position) async {
    try {
      final res = await _httpClient
          .post(
            Uri.parse('$sidecarBaseUrl/v1/scene/session/$sessionId/seek'),
            headers: _authHeaders(json: true),
            body: jsonEncode({'positionSec': _toPartRelativeSec(position)}),
          )
          .timeout(const Duration(seconds: 5));
      if (res.statusCode == 404 && !_disposed && _enabled && _sessionId == sessionId) {
        _recreateSessionAfter404(position);
      }
    } catch (e) {
      appLogger.d('[VeilModeScene] Seek notification failed: $e');
    }
  }

  void _openSseStream(String sessionId, int generation) {
    if (_disposed || !_enabled || generation != _requestGeneration) return;
    _sseSubscription?.cancel();
    _sseSubscription = null;
    _sseClient?.close();

    final sseClient = _sseClientFactory();
    _sseClient = sseClient;

    final request = http.Request(
      'GET',
      Uri.parse('$sidecarBaseUrl/v1/scene/session/$sessionId/stream'),
    );
    request.headers['Accept'] = 'text/event-stream';
    request.headers.addAll(_authHeaders());

    unawaited(() async {
      void releaseSseClient() {
        if (identical(_sseClient, sseClient)) {
          _sseClient = null;
          _sseSubscription = null;
        }
        sseClient.close();
      }

      try {
        final streamed = await sseClient.send(request);
        if (_disposed || !_enabled || generation != _requestGeneration) {
          releaseSseClient();
          return;
        }
        if (streamed.statusCode == 404) {
          releaseSseClient();
          appLogger.w('[VeilModeScene] SSE returned 404; recreating session');
          _recreateSessionAfter404(player.currentPosition);
          return;
        }
        if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
          releaseSseClient();
          appLogger.w('[VeilModeScene] SSE stream error ${streamed.statusCode}');
          _scheduleReconnect(sessionId, generation);
          return;
        }

        String? currentEvent;
        final dataBuffer = StringBuffer();
        final lines = streamed.stream.transform(utf8.decoder).transform(const LineSplitter());
        _sseSubscription = lines.listen(
          (line) {
            if (_disposed || !_enabled || generation != _requestGeneration) return;
            if (line.isEmpty) {
              if (dataBuffer.isNotEmpty) {
                final payload = dataBuffer.toString().trim();
                final eventName = currentEvent ?? 'message';
                dataBuffer.clear();
                currentEvent = null;
                _handleSseEvent(eventName, payload, generation);
              }
              return;
            }
            if (line.startsWith('event:')) {
              currentEvent = line.substring(6).trim();
            } else if (line.startsWith('data:')) {
              if (dataBuffer.isNotEmpty) dataBuffer.write('\n');
              dataBuffer.write(line.substring(5).trim());
            }
          },
          onError: (Object err) {
            releaseSseClient();
            if (!_disposed && _enabled && generation == _requestGeneration) {
              appLogger.w('[VeilModeScene] SSE stream error: $err');
              _scheduleReconnect(sessionId, generation);
            }
          },
          onDone: () {
            releaseSseClient();
            appLogger.d('[VeilModeScene] SSE stream closed for session $sessionId');
            if (!_disposed && _enabled && !_gateSkipped && generation == _requestGeneration) {
              _scheduleReconnect(sessionId, generation);
            }
          },
          cancelOnError: true,
        );
      } catch (e) {
        releaseSseClient();
        if (!_disposed && _enabled && generation == _requestGeneration) {
          appLogger.w('[VeilModeScene] SSE connection failed: $e');
          _scheduleReconnect(sessionId, generation);
        }
      }
    }());
  }

  void _scheduleReconnect(String sessionId, int generation) {
    if (_disposed || !_enabled || _gateSkipped || generation != _requestGeneration) {
      return;
    }
    if (_reconnectTimer?.isActive ?? false) return;

    if (_reconnectAttempts >= _maxReconnectAttempts) {
      _reconnecting = false;
      if (_isInitializing) {
        _finishInit(generation, resumePlayback: true, degraded: true);
      } else {
        if (_unscannedPauseActive) {
          _exitUnscannedPause(resumePlayback: _unscannedPauseWasPlaying, setOverride: true);
        }
        _showDegradedBanner(
          title: 'Scene detection unavailable',
          summary: 'Lost connection to the VeilMode sidecar.',
        );
      }
      return;
    }

    final attempt = _reconnectAttempts++;
    final delaySec = 1 << attempt; // 1s, 2s, 4s, 8s, 16s
    if (!_isInitializing) {
      _reconnecting = true;
      final curKind = _bannerState?.kind;
      if (curKind == null ||
          curKind == VeilModeSceneBannerKind.reconnecting ||
          curKind == VeilModeSceneBannerKind.gateStatus ||
          curKind == VeilModeSceneBannerKind.unscannedWarning) {
        _bannerState = VeilModeSceneBannerState(
          kind: VeilModeSceneBannerKind.reconnecting,
          title: 'Scene detection reconnecting…',
          summary: 'Retrying in ${delaySec}s',
        );
      }
      notifyListeners();
    }

    _reconnectTimer = Timer(Duration(seconds: delaySec), () {
      _reconnectTimer = null;
      if (_disposed || !_enabled || _gateSkipped || generation != _requestGeneration) {
        return;
      }
      _openSseStream(sessionId, generation);
    });
  }

  void _handleSseEvent(String eventName, String rawData, int generation) {
    if (_disposed || generation != _requestGeneration) return;
    if (eventName == 'ping') return;
    final payload = _tryDecodeMap(rawData);
    if (payload == null) return;

    var reconnectedSnapshot = false;
    if (eventName == 'snapshot') {
      _reconnectAttempts = 0;
      if (_reconnecting) {
        _reconnecting = false;
        reconnectedSnapshot = true;
        if (_bannerState?.kind == VeilModeSceneBannerKind.reconnecting) {
          _bannerState = null;
        }
      }
    }

    if (eventName == 'debug_update') {
      final rawDebug = payload['debug'];
      if (rawDebug is Map<String, dynamic>) {
        _debugState = VeilModeSceneDebugState.fromJson(rawDebug);
        notifyListeners();
      }
      return;
    }

    if (eventName == 'error') {
      final msg = payload['message'] as String? ?? 'Scene detection error';
      appLogger.w('[VeilModeScene] Sidecar error event: $msg');
      onError?.call(msg);
      return;
    }

    if (eventName == 'stopped') {
      if (_isInitializing) {
        _finishInit(generation, resumePlayback: true);
      } else if (_unscannedPauseActive) {
        _exitUnscannedPause(resumePlayback: _unscannedPauseWasPlaying, setOverride: true);
        _showUnscannedWarningPill('Unscanned · Detection unavailable here');
      }
      return;
    }

    if (eventName == 'coverage_update') {
      if (_applyCoveragePayload(payload)) {
        if (!_isInitializing) {
          _evaluateCoverageAt(player.currentPosition, isSteadyPlayback: false);
        }
        notifyListeners();
      }
      return;
    }

    final rangesUpdated = payload.containsKey('ranges');
    if (rangesUpdated) {
      _ranges = _parseRanges(payload['ranges']);
    }
    final coverageUpdated = _applyCoveragePayload(payload);
    final gateUpdated = _applyGatePayload(payload);
    if ((rangesUpdated || coverageUpdated || reconnectedSnapshot) &&
        !_isInitializing) {
      _onPositionTick(player.currentPosition);
    }
    if (rangesUpdated || coverageUpdated || gateUpdated || reconnectedSnapshot) {
      notifyListeners();
    }

    final degraded = payload['degraded'] == true;
    if (eventName == 'opening_gate_ready' ||
        (eventName == 'snapshot' && payload['openingGateReady'] == true)) {
      _gatePending = false;
      if (payload['gateSkipped'] == true) {
        _gateSkipped = true;
        _stopLiveSubscriptions();
      }
      _finishInit(generation, resumePlayback: true, degraded: degraded);
    }
  }

  bool _applyGatePayload(Map<String, dynamic> payload) {
    var updated = false;
    if (payload.containsKey('gate')) {
      final rawGate = payload['gate'];
      final nextGate = rawGate is Map<String, dynamic> ? VeilModeGateInfo.fromJson(rawGate) : null;
      if (_gateInfo != nextGate) {
        _gateInfo = nextGate;
        updated = true;
      }
    }
    if (payload.containsKey('gateReason')) {
      final rawReason = payload['gateReason'];
      final nextReason = rawReason is String && rawReason.trim().isNotEmpty ? rawReason.trim() : null;
      if (_gateReason != nextReason) {
        _gateReason = nextReason;
        updated = true;
      }
    }
    return updated;
  }

  static String _titleCaseGateToken(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 'Unknown';
    return trimmed[0].toUpperCase() + trimmed.substring(1).toLowerCase();
  }

  bool _applyCoveragePayload(Map<String, dynamic> payload) {
    var updated = false;
    if (payload.containsKey('coveredRanges')) {
      final nextCovered = _parseCoverageSpans(payload['coveredRanges']);
      if (!_hasCoverageTelemetry || !listEquals(_coveredRanges, nextCovered)) {
        _hasCoverageTelemetry = true;
        _coveredRanges = nextCovered;
        updated = true;
      }
    }
    if (payload.containsKey('failedRanges')) {
      final nextFailed = _parseCoverageSpans(payload['failedRanges']);
      if (!listEquals(_failedRanges, nextFailed)) {
        _failedRanges = nextFailed;
        updated = true;
      }
    }
    return updated;
  }

  Future<void> _stopSession({required bool resumeIfPausedForInit}) async {
    ++_requestGeneration;
    final openingGateCompleted =
        _openingGateCompleter == null || _openingGateCompleter!.isCompleted;
    final canResumeOwnedPause = !_holdControlledExternally || openingGateCompleted;
    final shouldResume =
        resumeIfPausedForInit && canResumeOwnedPause && _hasOwnedAutoPause;
    _pausedForInit = false;
    _isInitializing = false;
    _reconnecting = false;
    _gateSkipped = false;
    _gatePending = false;
    _gateInfo = null;
    _gateReason = null;
    _activeBypassCache = false;
    _activeBypassGate = false;
    _debugState = null;
    _reconnectAttempts = 0;
    _ranges = const [];
    _activeRangeId = null;
    _activeRange = null;
    _lastSkippedRange = null;
    _bannerState = null;

    _completeOpeningGate();
    await _teardownActiveSession();

    if (shouldResume && !_disposed) {
      unawaited(player.play().catchError((Object e) {
        appLogger.d('[VeilModeScene] Resume after stop failed: $e');
      }));
    }
  }

  Future<void> _teardownActiveSession() async {
    _initTimeoutTimer?.cancel();
    _initTimeoutTimer = null;
    _progressTimer?.cancel();
    _progressTimer = null;
    _seekDebounceTimer?.cancel();
    _seekDebounceTimer = null;
    _seekSettleTimer?.cancel();
    _seekSettleTimer = null;
    _unscannedPauseTimeoutTimer?.cancel();
    _unscannedPauseTimeoutTimer = null;
    _seekSettlePending = false;
    _isScrubbing = false;
    _resumeAfterScrub = false;
    _unscannedPauseActive = false;
    _unscannedPauseSawPaused = false;
    _unscannedPauseWasPlaying = false;
    _unscannedPauseStartedAt = null;
    _unscannedOverrideActive = false;
    _coveredRanges = const [];
    _failedRanges = const [];
    _hasCoverageTelemetry = false;
    _startToInSceneTimer?.cancel();
    _startToInSceneTimer = null;
    _endToastTimer?.cancel();
    _endToastTimer = null;
    _degradedToastTimer?.cancel();
    _degradedToastTimer = null;
    _gateStatusTimer?.cancel();
    _gateStatusTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _recapPauseTimer?.cancel();
    _recapPauseTimer = null;
    _recapPauseActive = false;
    _recapPauseRange = null;
    _recapPauseStartedAt = null;
    _skipInProgress = false;
    _activeSkipToken = null;
    _clearSkipFailurePause(restoreTransition: false);
    _skippedRangeIds.clear();
    _lastSkippedRange = null;
    _lastTickPosMs = null;
    _restoreTransitionImmediate();

    final posSub = _positionSubscription;
    _positionSubscription = null;
    if (posSub != null) unawaited(posSub.cancel());

    final playSub = _playingSubscription;
    _playingSubscription = null;
    if (playSub != null) unawaited(playSub.cancel());

    _stopLiveSubscriptions();

    final id = _sessionId;
    _sessionId = null;
    if (id != null && sidecarBaseUrl.isNotEmpty) {
      unawaited(_sendDeleteSession(id));
    }
  }

  Future<void> _fetchDebugSnapshot(String sessionId, int generation) async {
    try {
      final res = await _httpClient
          .get(
            Uri.parse('$sidecarBaseUrl/v1/scene/session/$sessionId/debug'),
            headers: _authHeaders(),
          )
          .timeout(const Duration(seconds: 5));
      if (_disposed || generation != _requestGeneration || res.statusCode != 200) return;
      final decoded = _tryDecodeMap(res.body);
      if (decoded != null) {
        _debugState = VeilModeSceneDebugState.fromJson(decoded);
        notifyListeners();
      }
    } catch (e) {
      appLogger.d('[VeilModeScene] Debug snapshot fetch failed: $e');
    }
  }

  /// Uses a dedicated short-lived HTTP client so disposing the controller and
  /// closing `_httpClient` never aborts the outgoing DELETE cleanup request (#8).
  Future<void> _sendDeleteSession(String sessionId) async {
    final deleteClient = http.Client();
    try {
      await deleteClient
          .delete(
            Uri.parse('$sidecarBaseUrl/v1/scene/session/$sessionId'),
            headers: _authHeaders(),
          )
          .timeout(const Duration(seconds: 5));
    } catch (e) {
      appLogger.d('[VeilModeScene] Delete session failed: $e');
    } finally {
      deleteClient.close();
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _restoreTransitionImmediate(notify: false);
    _disposed = true;
    ++_requestGeneration;
    _pausedForInit = false;
    _completeOpeningGate();
    unawaited(_teardownActiveSession());
    _httpClient.close();
    super.dispose();
  }

  static Map<String, dynamic>? _tryDecodeMap(String raw) {
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  List<VeilModeSceneRange> _parseRanges(Object? raw) {
    if (raw is! List) return const [];
    final offsetMs = _partOffsetMs;
    final out = <VeilModeSceneRange>[];
    for (final item in raw) {
      if (item is Map<String, dynamic>) {
        out.add(VeilModeSceneRange.fromJson(item, offsetMs: offsetMs));
      }
    }
    return out;
  }

  List<VeilModeCoverageSpan> _parseCoverageSpans(Object? raw) {
    if (raw is! List) return const [];
    final offsetMs = _partOffsetMs;
    final out = <VeilModeCoverageSpan>[];
    for (final item in raw) {
      if (item is Map<String, dynamic>) {
        out.add(VeilModeCoverageSpan.fromJson(item, offsetMs: offsetMs));
      }
    }
    return out;
  }

  static String _categoryLabel(String category) {
    return switch (category) {
      'nudity' => 'Nudity',
      'sexual_activity' => 'Sexual Content',
      _ => category,
    };
  }
}

String formatSceneMs(int ms) {
  final totalSeconds = (ms < 0 ? 0 : ms) ~/ 1000;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final mm = minutes.toString().padLeft(hours > 0 ? 2 : 1, '0');
  final ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:$mm:$ss';
  }
  return '$mm:$ss';
}
