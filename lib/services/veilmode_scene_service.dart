import 'dart:async';
import 'dart:convert';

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

  const VeilModeSceneRange({
    required this.rangeId,
    required this.category,
    required this.startMs,
    required this.endMs,
    required this.rawStartMs,
    required this.rawEndMs,
    this.recap,
  });

  factory VeilModeSceneRange.fromJson(Map<String, dynamic> json) {
    final rawRecap = json['recap'];
    final recap = rawRecap is String && rawRecap.trim().isNotEmpty ? rawRecap.trim() : null;
    final startMs = (json['startMs'] as num).toInt();
    final endMs = (json['endMs'] as num).toInt();
    return VeilModeSceneRange(
      rangeId: (json['rangeId'] as String?) ?? '$startMs:$endMs',
      category: (json['category'] as String?) ?? 'sexual_activity',
      startMs: startMs,
      endMs: endMs,
      rawStartMs: (json['rawStartMs'] as num?)?.toInt() ?? startMs,
      rawEndMs: (json['rawEndMs'] as num?)?.toInt() ?? endMs,
      recap: recap,
    );
  }
}

enum VeilModeSceneBannerKind { initializing, skipStart, inScene, skipEnd }

class VeilModeSceneBannerState {
  final VeilModeSceneBannerKind kind;
  final String title;
  final String? summary;
  final String? timeSpanLabel;
  final String? categoryLabel;

  const VeilModeSceneBannerState({
    required this.kind,
    required this.title,
    this.summary,
    this.timeSpanLabel,
    this.categoryLabel,
  });
}

/// Manages one playback item's connection to the VeilMode sidecar scene-detection
/// endpoints (`/v1/scene/session`) and drives visual shadow-mode preview indicators
/// without seeking playback.
class VeilModeSceneController extends ChangeNotifier {
  final String sidecarBaseUrl;
  final String plexToken;
  final String ratingKey;
  final Player player;
  final bool _initiallyEnabled;
  final void Function(String message)? onError;

  final http.Client _httpClient;
  http.Client? _sseClient;
  StreamSubscription<String>? _sseSubscription;
  StreamSubscription<Duration>? _positionSubscription;
  Timer? _progressTimer;
  Timer? _seekDebounceTimer;
  Timer? _initTimeoutTimer;
  Timer? _startToInSceneTimer;
  Timer? _endToastTimer;

  bool _enabled;
  bool _isInitializing = false;
  bool _pausedForInit = false;
  bool _disposed = false;
  int _requestGeneration = 0;
  String? _sessionId;

  List<VeilModeSceneRange> _ranges = const [];
  String? _activeRangeId;
  VeilModeSceneRange? _activeRange;
  VeilModeSceneBannerState? _bannerState;

  VeilModeSceneController({
    required String sidecarUrl,
    required this.plexToken,
    required this.ratingKey,
    required this.player,
    required bool initiallyEnabled,
    this.onError,
    http.Client? httpClient,
  })  : sidecarBaseUrl = sidecarUrl.trim().replaceAll(RegExp(r'/+$'), ''),
        _initiallyEnabled = initiallyEnabled,
        _enabled = initiallyEnabled,
        _httpClient = httpClient ?? http.Client();

  bool get isEnabled => _enabled;
  bool get isInitializing => _isInitializing;
  bool get hasOverride => _enabled != _initiallyEnabled;
  VeilModeSceneBannerState? get bannerState => _bannerState;
  List<VeilModeSceneRange> get ranges => List<VeilModeSceneRange>.unmodifiable(_ranges);

  String get statusLabel {
    if (_isInitializing) return 'Initializing…';
    return _enabled ? 'On' : 'Off';
  }

  /// Starts scene detection immediately if the global setting was enabled at open time.
  Future<void> initializeIfEnabled({required Duration startPosition}) async {
    if (!_initiallyEnabled || _disposed) return;
    if (sidecarBaseUrl.isEmpty) {
      _enabled = false;
      notifyListeners();
      onError?.call('Configure VeilMode Sidecar URL in Settings to enable Scene Detection');
      return;
    }
    await _startSession(startPosition: startPosition, pauseDuringInit: true);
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
      _enabled = true;
      notifyListeners();
      await _startSession(startPosition: player.currentPosition, pauseDuringInit: true);
    } else {
      await _stopSession(resumeIfPausedForInit: true);
      _enabled = false;
      notifyListeners();
    }
  }

  Future<void> _startSession({
    required Duration startPosition,
    required bool pauseDuringInit,
  }) async {
    final gen = ++_requestGeneration;
    await _teardownActiveSession();
    if (_disposed || gen != _requestGeneration) return;

    if (pauseDuringInit && player.state.playing) {
      _pausedForInit = true;
      try {
        await player.pause();
      } catch (e) {
        appLogger.d('[VeilModeScene] Pause for init failed: $e');
      }
      if (_disposed || gen != _requestGeneration) return;
    }

    _isInitializing = true;
    _ranges = const [];
    _activeRangeId = null;
    _activeRange = null;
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

    try {
      final res = await _httpClient
          .post(
            Uri.parse('$sidecarBaseUrl/v1/scene/session'),
            headers: {
              'Content-Type': 'application/json',
              'X-Plex-Token': plexToken,
            },
            body: jsonEncode({
              'ratingKey': ratingKey,
              'playbackPosSec': startPosition.inSeconds < 0 ? 0 : startPosition.inSeconds,
              'paddingSec': 0,
              'enabledCategories': ['sexual_activity', 'nudity'],
              'includeRecap': true,
            }),
          )
          .timeout(const Duration(seconds: 25));

      if (_disposed || gen != _requestGeneration) return;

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
      if (payload == null) {
        await _stopSession(resumeIfPausedForInit: true);
        _enabled = false;
        notifyListeners();
        onError?.call('Invalid response from VeilMode sidecar');
        return;
      }

      final sessionId = payload['sessionId'] as String?;
      if (sessionId == null || sessionId.isEmpty) {
        await _stopSession(resumeIfPausedForInit: true);
        _enabled = false;
        notifyListeners();
        onError?.call('VeilMode sidecar returned no scene sessionId');
        return;
      }

      _sessionId = sessionId;
      _ranges = _parseRanges(payload['ranges']);
      final openingGateReady = payload['openingGateReady'] == true;
      final gateSkipped = payload['gateSkipped'] == true;

      _positionSubscription?.cancel();
      _positionSubscription = player.streams.position.listen(_onPositionTick);

      _progressTimer?.cancel();
      if (!gateSkipped) {
        _progressTimer = Timer.periodic(const Duration(seconds: 15), (_) {
          final id = _sessionId;
          if (_disposed || !_enabled || id == null || gen != _requestGeneration) return;
          unawaited(_sendProgress(id, player.currentPosition.inSeconds));
        });
      }

      if (openingGateReady) {
        _finishInit(gen, resumePlayback: true);
      }

      if (!gateSkipped) {
        _openSseStream(sessionId, gen);
      }
    } catch (e) {
      if (_disposed || gen != _requestGeneration) return;
      appLogger.w('[VeilModeScene] Failed to start session: $e');
      await _stopSession(resumeIfPausedForInit: true);
      _enabled = false;
      notifyListeners();
      onError?.call('Could not reach VeilMode sidecar for scene detection');
    }
  }

  void _finishInit(int generation, {required bool resumePlayback, bool timedOut = false}) {
    if (_disposed || generation != _requestGeneration) return;
    _initTimeoutTimer?.cancel();
    _initTimeoutTimer = null;

    final wasInit = _isInitializing;
    _isInitializing = false;
    if (_bannerState?.kind == VeilModeSceneBannerKind.initializing) {
      _bannerState = null;
    }

    if (wasInit || timedOut) {
      notifyListeners();
    }

    if (resumePlayback && _pausedForInit) {
      _pausedForInit = false;
      unawaited(player.play().catchError((Object e) {
        appLogger.d('[VeilModeScene] Resume after init failed: $e');
      }));
    }

    // Evaluate immediately against current position so already-inside scenes appear right away.
    _onPositionTick(player.currentPosition);
  }

  /// Debounced seek notification so the sidecar cancels obsolete jobs and prioritizes the new playhead.
  void notifySeek(Duration position) {
    if (_disposed || !_enabled || _sessionId == null) return;

    _activeRangeId = null;
    _activeRange = null;
    _startToInSceneTimer?.cancel();
    _startToInSceneTimer = null;
    _endToastTimer?.cancel();
    _endToastTimer = null;
    if (_bannerState != null && _bannerState!.kind != VeilModeSceneBannerKind.initializing) {
      _bannerState = null;
      notifyListeners();
    }

    _seekDebounceTimer?.cancel();
    _seekDebounceTimer = Timer(const Duration(milliseconds: 350), () {
      final id = _sessionId;
      if (_disposed || !_enabled || id == null) return;
      unawaited(_sendSeek(id, position.inSeconds));
    });
  }

  void _onPositionTick(Duration position) {
    if (_disposed || !_enabled || _isInitializing) return;

    final posMs = position.inMilliseconds;
    VeilModeSceneRange? match;
    for (final r in _ranges) {
      if (posMs >= r.startMs && posMs < r.endMs) {
        match = r;
        break;
      }
    }

    if (match != null) {
      if (_activeRangeId != match.rangeId) {
        _activeRangeId = match.rangeId;
        _activeRange = match;
        _endToastTimer?.cancel();
        _endToastTimer = null;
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

      if (ended != null && posMs >= ended.endMs && posMs <= ended.endMs + 5000) {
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
      } else if (_bannerState != null && _bannerState!.kind != VeilModeSceneBannerKind.initializing) {
        _bannerState = null;
        notifyListeners();
      }
    }
  }

  Future<void> _sendProgress(String sessionId, int positionSec) async {
    try {
      await _httpClient
          .post(
            Uri.parse('$sidecarBaseUrl/v1/scene/session/$sessionId/progress'),
            headers: {
              'Content-Type': 'application/json',
              'X-Plex-Token': plexToken,
            },
            body: jsonEncode({'positionSec': positionSec < 0 ? 0 : positionSec}),
          )
          .timeout(const Duration(seconds: 5));
    } catch (e) {
      appLogger.d('[VeilModeScene] Progress update failed: $e');
    }
  }

  Future<void> _sendSeek(String sessionId, int positionSec) async {
    try {
      await _httpClient
          .post(
            Uri.parse('$sidecarBaseUrl/v1/scene/session/$sessionId/seek'),
            headers: {
              'Content-Type': 'application/json',
              'X-Plex-Token': plexToken,
            },
            body: jsonEncode({'positionSec': positionSec < 0 ? 0 : positionSec}),
          )
          .timeout(const Duration(seconds: 5));
    } catch (e) {
      appLogger.d('[VeilModeScene] Seek notification failed: $e');
    }
  }

  void _openSseStream(String sessionId, int generation) {
    if (_disposed || generation != _requestGeneration) return;
    final sseClient = http.Client();
    _sseClient = sseClient;

    final request = http.Request(
      'GET',
      Uri.parse('$sidecarBaseUrl/v1/scene/session/$sessionId/stream'),
    );
    request.headers['Accept'] = 'text/event-stream';
    request.headers['X-Plex-Token'] = plexToken;

    unawaited(() async {
      try {
        final streamed = await sseClient.send(request);
        if (_disposed || generation != _requestGeneration) {
          sseClient.close();
          return;
        }
        if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
          appLogger.w('[VeilModeScene] SSE stream error ${streamed.statusCode}');
          if (_isInitializing) {
            _finishInit(generation, resumePlayback: true);
          }
          return;
        }

        String? currentEvent;
        final dataBuffer = StringBuffer();
        final lines = streamed.stream.transform(utf8.decoder).transform(const LineSplitter());
        _sseSubscription = lines.listen(
          (line) {
            if (_disposed || generation != _requestGeneration) return;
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
            if (!_disposed && generation == _requestGeneration) {
              appLogger.w('[VeilModeScene] SSE stream error: $err');
            }
          },
          onDone: () {
            appLogger.d('[VeilModeScene] SSE stream closed for session $sessionId');
          },
          cancelOnError: true,
        );
      } catch (e) {
        if (!_disposed && generation == _requestGeneration) {
          appLogger.w('[VeilModeScene] SSE connection failed: $e');
          if (_isInitializing) {
            _finishInit(generation, resumePlayback: true);
          }
        }
      }
    }());
  }

  void _handleSseEvent(String eventName, String rawData, int generation) {
    if (_disposed || generation != _requestGeneration) return;
    if (eventName == 'ping') return;
    final payload = _tryDecodeMap(rawData);
    if (payload == null) return;

    if (eventName == 'error') {
      final msg = payload['message'] as String? ?? 'Scene detection error';
      appLogger.w('[VeilModeScene] Sidecar error event: $msg');
      onError?.call(msg);
      return;
    }

    if (eventName == 'stopped') {
      if (_isInitializing) {
        _finishInit(generation, resumePlayback: true);
      }
      return;
    }

    if (payload.containsKey('ranges')) {
      _ranges = _parseRanges(payload['ranges']);
      if (!_isInitializing) {
        _onPositionTick(player.currentPosition);
      }
    }

    if (eventName == 'opening_gate_ready' ||
        (eventName == 'snapshot' && payload['openingGateReady'] == true)) {
      _finishInit(generation, resumePlayback: true);
    }
  }

  Future<void> _stopSession({required bool resumeIfPausedForInit}) async {
    ++_requestGeneration;
    final shouldResume = resumeIfPausedForInit && _pausedForInit;
    _pausedForInit = false;
    _isInitializing = false;
    _ranges = const [];
    _activeRangeId = null;
    _activeRange = null;
    _bannerState = null;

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
    _startToInSceneTimer?.cancel();
    _startToInSceneTimer = null;
    _endToastTimer?.cancel();
    _endToastTimer = null;

    final posSub = _positionSubscription;
    _positionSubscription = null;
    if (posSub != null) unawaited(posSub.cancel());

    final sseSub = _sseSubscription;
    _sseSubscription = null;
    if (sseSub != null) unawaited(sseSub.cancel());

    _sseClient?.close();
    _sseClient = null;

    final id = _sessionId;
    _sessionId = null;
    if (id != null && sidecarBaseUrl.isNotEmpty) {
      unawaited(_sendDeleteSession(id));
    }
  }

  Future<void> _sendDeleteSession(String sessionId) async {
    try {
      await _httpClient
          .delete(
            Uri.parse('$sidecarBaseUrl/v1/scene/session/$sessionId'),
            headers: {'X-Plex-Token': plexToken},
          )
          .timeout(const Duration(seconds: 5));
    } catch (e) {
      appLogger.d('[VeilModeScene] Delete session failed: $e');
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    ++_requestGeneration;
    _pausedForInit = false;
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

  static List<VeilModeSceneRange> _parseRanges(Object? raw) {
    if (raw is! List) return const [];
    final out = <VeilModeSceneRange>[];
    for (final item in raw) {
      if (item is Map<String, dynamic>) {
        out.add(VeilModeSceneRange.fromJson(item));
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
