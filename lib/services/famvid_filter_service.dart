import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import '../media/media_source_info.dart';
import '../models/famvid_filter_rules.dart';
import '../mpv/player/player.dart';
import '../utils/app_logger.dart';
import '../utils/subtitle_forced_semantics.dart';
import 'playback_initialization_types.dart';

/// A single word-level or coarse-segment mute interval returned by the FamVidTV sidecar.
class FamvidMuteWindow {
  final int startMs;
  final int endMs;
  final int? cueStartMs;
  final int? cueEndMs;
  final List<String> words;
  final String source;
  final int cueIndex;

  const FamvidMuteWindow({
    required this.startMs,
    required this.endMs,
    this.cueStartMs,
    this.cueEndMs,
    this.words = const [],
    required this.source,
    required this.cueIndex,
  });

  factory FamvidMuteWindow.fromJson(Map<String, dynamic> json) {
    final rawWords = json['words'];
    final words = rawWords is List
        ? rawWords.whereType<String>().where((w) => w.trim().isNotEmpty).toList(growable: false)
        : const <String>[];
    return FamvidMuteWindow(
      startMs: (json['startMs'] as num).toInt(),
      endMs: (json['endMs'] as num).toInt(),
      cueStartMs: (json['cueStartMs'] as num?)?.toInt(),
      cueEndMs: (json['cueEndMs'] as num?)?.toInt(),
      words: words,
      source: (json['source'] as String?) ?? 'word',
      cueIndex: (json['cueIndex'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Manages one playback item's connection to the self-hosted FamVidTV sidecar:
/// 1. Starts/joins a filter session via `POST /v1/filter/session` (authenticated with X-Plex-Token).
/// 2. Immediately pushes initial mute windows (cached word mutes or coarse segment fallbacks) to ExoPlayer.
/// 3. Streams live SSE updates (`sync_ready`, `classification_ready`, `cue_upgraded`, `complete`)
///    and hot-updates ExoPlayer's `MuteWindowAudioProcessor` with zero audio interruption.
/// 4. Forwards user seeks (`POST /v1/filter/session/:id/seek`) to re-prioritize pending cue alignment.
class FamvidFilterController {
  final String sidecarBaseUrl;
  final String plexToken;
  final String? plexAccountToken;
  final String ratingKey;
  final String? mediaId;
  final String? partId;
  final Duration partOffset;
  final String profileId;
  final Map<String, Object?>? _initialFilterRules;
  final int _initialPadMs;
  final bool _hasExplicitPad;
  final bool _initialCenterChannelOnly;
  final String _initialSubtitleMaskMode;
  final Player player;
  final void Function(String message)? onError;
  final void Function(String message)? onInfo;

  final http.Client _httpClient;
  http.Client? _sseClient;
  StreamSubscription<String>? _sseSubscription;
  Timer? _seekDebounceTimer;

  String _filterLevel = 'global';
  late int _padMs;
  late bool _centerChannelOnly;
  late String _subtitleMaskMode;
  int _requestGeneration = 0;
  int _lastAudioStreamIndex = 0;

  String? _sessionId;
  bool _disposed = false;

  FamvidFilterController({
    required String sidecarUrl,
    required this.plexToken,
    this.plexAccountToken,
    required this.ratingKey,
    this.mediaId,
    this.partId,
    this.partOffset = Duration.zero,
    required this.profileId,
    Map<String, Object?>? filterRules,
    int? padBeforeMs,
    int? padAfterMs,
    bool centerChannelOnly = false,
    String subtitleMaskMode = 'fixed',
    required this.player,
    this.onError,
    this.onInfo,
    http.Client? httpClient,
  })  : sidecarBaseUrl = sidecarUrl.trim().replaceAll(RegExp(r'/+$'), ''),
        _initialFilterRules = filterRules,
        _initialPadMs = padBeforeMs ?? padAfterMs ?? 200,
        _hasExplicitPad = padBeforeMs != null || padAfterMs != null,
        _initialCenterChannelOnly = centerChannelOnly,
        _initialSubtitleMaskMode = subtitleMaskMode,
        _httpClient = httpClient ?? http.Client() {
    _padMs = _initialPadMs;
    _centerChannelOnly = centerChannelOnly;
    _subtitleMaskMode = subtitleMaskMode;
  }

  String? get sessionId => _sessionId;
  bool get disposed => _disposed;
  String get filterLevel => _filterLevel;
  int get padMs => _padMs;
  bool get centerChannelOnly => _centerChannelOnly;
  String get subtitleMaskMode => _subtitleMaskMode;

  bool get hasOverrides =>
      _filterLevel != 'global' ||
      _padMs != _initialPadMs ||
      _centerChannelOnly != _initialCenterChannelOnly ||
      _subtitleMaskMode != _initialSubtitleMaskMode;

  String get filterLevelLabel => switch (_filterLevel) {
    'family_default' => 'Family Default',
    'strict_kids' => 'Strict / Kids',
    'strong_only' => 'Strong Only',
    'off' => 'Off',
    _ => 'Global',
  };

  String get subtitleMaskModeLabel => switch (_subtitleMaskMode) {
    'full' => 'Full (****)',
    'partial' => 'Partial (F***)',
    'none' => 'Off',
    _ => 'Constant (***)',
  };

  String get summaryLabel {
    if (_filterLevel == 'off') return 'Off (this video)';
    return '${_padMs}ms · $filterLevelLabel';
  }

  int _toPartRelativeSec(Duration position) {
    final offsetMs = partOffset.inMilliseconds > 0 ? partOffset.inMilliseconds : 0;
    return math.max(0, (position.inMilliseconds - offsetMs) ~/ 1000);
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

  Future<void> start({required Duration startPosition, int audioStreamIndex = 0}) async {
    if (_disposed) return;
    _lastAudioStreamIndex = audioStreamIndex;
    final gen = ++_requestGeneration;
    _closeSse();

    if (_filterLevel == 'off') {
      await _pushWindows(const [], generation: gen);
      return;
    }

    if (sidecarBaseUrl.isEmpty) {
      onError?.call('FamVidTV filter enabled, but no Sidecar Service URL is configured.');
      return;
    }

    final effectiveRules = _filterLevel == 'global'
        ? _initialFilterRules
        : FamvidFilterRules.fromPresetId(_filterLevel).toSidecarJson();
    final effectiveProfileId = _filterLevel == 'global' ? profileId : _filterLevel;
    final sendPad = _hasExplicitPad || _padMs != _initialPadMs;

    final uri = Uri.parse('$sidecarBaseUrl/v1/filter/session');
    try {
      final response = await _httpClient
          .post(
            uri,
            headers: _authHeaders(json: true),
            body: jsonEncode({
              'ratingKey': ratingKey,
              if (mediaId != null && mediaId!.isNotEmpty) 'mediaId': mediaId,
              if (partId != null && partId!.isNotEmpty) 'partId': partId,
              'audioStreamIndex': audioStreamIndex,
              'profileId': effectiveProfileId,
              if (effectiveRules != null) 'filterRules': effectiveRules,
              if (sendPad) 'padBeforeMs': _padMs,
              if (sendPad) 'padAfterMs': _padMs,
              'playbackPosSec': _toPartRelativeSec(startPosition),
            }),
          )
          .timeout(const Duration(seconds: 12));

      if (_disposed || gen != _requestGeneration) return;

      if (response.statusCode == 401 || response.statusCode == 403) {
        final decoded = _tryDecodeMap(response.body);
        final msg = decoded?['message'] as String?;
        onError?.call(
          msg != null && msg.isNotEmpty
              ? msg
              : 'FamVidTV filter rejected Plex authorization (${response.statusCode}).',
        );
        return;
      }
      if (response.statusCode == 422) {
        final decoded = _tryDecodeMap(response.body);
        final msg = decoded?['message'] as String? ?? 'No external .srt subtitle found for filtering.';
        appLogger.w('[FamVidTV] $msg');
        onError?.call(msg);
        return;
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final decoded = _tryDecodeMap(response.body);
        final msg = decoded?['message'] as String?;
        appLogger.w('[FamVidTV] Sidecar returned ${response.statusCode}: ${msg ?? response.body}');
        onError?.call(
          msg != null && msg.isNotEmpty
              ? msg
              : 'FamVidTV sidecar error (${response.statusCode}).',
        );
        return;
      }

      final payload = _tryDecodeMap(response.body);
      if (payload == null) {
        onError?.call('Invalid JSON response from FamVidTV sidecar.');
        return;
      }

      _sessionId = payload['sessionId'] as String?;
      final cached = payload['cached'] == true;
      final status = payload['status'] as String? ?? 'running';
      final windows = _parseWindows(payload['muteWindows']);

      await _pushWindows(windows, generation: gen);
      if (_disposed || gen != _requestGeneration) return;

      appLogger.i(
        '[FamVidTV] Session $_sessionId started (cached=$cached, status=$status, windows=${windows.length})',
      );

      if (cached) {
        onInfo?.call('Audio filter ready (${windows.length} mute ranges cached)');
      } else if (_sessionId != null && status == 'running') {
        _openSseStream(_sessionId!, gen);
      }
    } catch (e, st) {
      if (_disposed || gen != _requestGeneration) return;
      appLogger.w('[FamVidTV] Failed to reach sidecar at $sidecarBaseUrl', error: e, stackTrace: st);
      onError?.call('Could not connect to FamVidTV sidecar.');
    }
  }

  /// Applies temporary VeilMode adjustments for the current video only without
  /// touching persisted global settings.
  Future<void> applyVideoOverrides({
    String? filterLevel,
    int? padMs,
    bool? centerChannelOnly,
    String? subtitleMaskMode,
  }) async {
    if (_disposed) return;

    final nextLevel = filterLevel ?? _filterLevel;
    final nextPad = padMs ?? _padMs;
    final nextCenter = centerChannelOnly ?? _centerChannelOnly;
    final nextMask = subtitleMaskMode ?? _subtitleMaskMode;

    final nativeChanged = nextCenter != _centerChannelOnly || nextMask != _subtitleMaskMode;
    final sidecarChanged = nextLevel != _filterLevel || nextPad != _padMs;

    _filterLevel = nextLevel;
    _padMs = nextPad;
    _centerChannelOnly = nextCenter;
    _subtitleMaskMode = nextMask;

    if (nativeChanged) {
      await player.setAudioFilterConfig(
        enabled: true,
        centerChannelOnly: _centerChannelOnly,
        subtitleMaskMode: _subtitleMaskMode,
      );
      if (_disposed) return;
    }

    if (sidecarChanged) {
      if (_filterLevel == 'off') {
        final gen = ++_requestGeneration;
        _closeSse();
        await _pushWindows(const [], generation: gen);
      } else {
        await start(
          startPosition: player.currentPosition,
          audioStreamIndex: _lastAudioStreamIndex,
        );
      }
    }
  }

  /// Restores the current video back to the global settings this session started with.
  Future<void> resetOverrides() {
    return applyVideoOverrides(
      filterLevel: 'global',
      padMs: _initialPadMs,
      centerChannelOnly: _initialCenterChannelOnly,
      subtitleMaskMode: _initialSubtitleMaskMode,
    );
  }

  /// Debounced seek notification so scrubbing re-prioritizes pending cues ahead of the playhead.
  void notifySeek(Duration position) {
    if (_disposed || _sessionId == null) return;
    _seekDebounceTimer?.cancel();
    _seekDebounceTimer = Timer(const Duration(milliseconds: 350), () {
      final id = _sessionId;
      if (_disposed || id == null) return;
      unawaited(_sendSeek(id, _toPartRelativeSec(position)));
    });
  }

  Future<void> _sendSeek(String sessionId, int positionSec) async {
    try {
      await _httpClient
          .post(
            Uri.parse('$sidecarBaseUrl/v1/filter/session/$sessionId/seek'),
            headers: _authHeaders(json: true),
            body: jsonEncode({'positionSec': positionSec < 0 ? 0 : positionSec}),
          )
          .timeout(const Duration(seconds: 5));
    } catch (e) {
      appLogger.d('[FamVidTV] Seek priority update failed: $e');
    }
  }

  void _openSseStream(String sessionId, int generation) {
    if (_disposed || generation != _requestGeneration) return;
    final sseClient = http.Client();
    _sseClient = sseClient;

    final request = http.Request(
      'GET',
      Uri.parse('$sidecarBaseUrl/v1/filter/session/$sessionId/stream'),
    );
    request.headers['Accept'] = 'text/event-stream';
    request.headers.addAll(_authHeaders());

    unawaited(() async {
      try {
        final streamed = await sseClient.send(request);
        if (_disposed || generation != _requestGeneration) {
          sseClient.close();
          return;
        }
        if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
          appLogger.w('[FamVidTV] SSE stream error ${streamed.statusCode}');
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
              appLogger.w('[FamVidTV] SSE stream error: $err');
            }
          },
          onDone: () {
            appLogger.d('[FamVidTV] SSE stream closed for session $sessionId');
          },
          cancelOnError: true,
        );
      } catch (e) {
        if (!_disposed && generation == _requestGeneration) {
          appLogger.w('[FamVidTV] SSE connection failed: $e');
        }
      }
    }());
  }

  void _handleSseEvent(String eventName, String rawData, int generation) {
    if (_disposed || generation != _requestGeneration) return;
    final payload = _tryDecodeMap(rawData);
    if (payload == null) return;

    if (eventName == 'error') {
      final msg = payload['message'] as String? ?? 'Audio filter error';
      appLogger.w('[FamVidTV] Sidecar error event: $msg');
      onError?.call(msg);
      return;
    }

    if (payload.containsKey('muteWindows')) {
      final windows = _parseWindows(payload['muteWindows']);
      unawaited(_pushWindows(windows, generation: generation));
    }

    if (eventName == 'complete') {
      final stats = payload['stats'];
      appLogger.i('[FamVidTV] Word-level alignment complete: $stats');
    }
  }

  Future<void> _pushWindows(List<FamvidMuteWindow> windows, {int? generation}) async {
    if (_disposed) return;
    if (generation != null && generation != _requestGeneration) return;
    try {
      await player.setMuteWindows(
        windows
            .map(
              (w) => (
                startMs: w.startMs,
                endMs: w.endMs,
                cueStartMs: w.cueStartMs,
                cueEndMs: w.cueEndMs,
                words: w.words,
              ),
            )
            .toList(growable: false),
      );
    } catch (e) {
      appLogger.w('[FamVidTV] Failed pushing mute windows to player: $e');
    }
  }

  static Map<String, dynamic>? _tryDecodeMap(String raw) {
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  static List<FamvidMuteWindow> _parseWindows(Object? raw) {
    if (raw is! List) return const [];
    final out = <FamvidMuteWindow>[];
    for (final item in raw) {
      if (item is Map<String, dynamic>) {
        out.add(FamvidMuteWindow.fromJson(item));
      }
    }
    return out;
  }

  void _closeSse() {
    unawaited(_sseSubscription?.cancel());
    _sseSubscription = null;
    _sseClient?.close();
    _sseClient = null;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    ++_requestGeneration;
    _seekDebounceTimer?.cancel();
    _seekDebounceTimer = null;
    _closeSse();
    _httpClient.close();
    unawaited(player.setMuteWindows(const []).catchError((_) {}));
  }
}

bool _isSrtSidecar(PlaybackSubtitleSidecar sidecar, MediaSubtitleTrack? sourceTrack) {
  final codec = (sidecar.track.codec ?? sourceTrack?.codec)?.toLowerCase();
  if (codec == 'srt' || codec == 'subrip') return true;
  final uri = sidecar.track.uri?.toLowerCase() ?? '';
  if (uri.contains('.srt')) return true;
  final title = (sidecar.track.title ?? sourceTrack?.title ?? sourceTrack?.displayTitle ?? '').toLowerCase();
  return title.endsWith('.srt');
}

bool _isEnglishCode(String? code) {
  if (code == null) return false;
  final norm = code.trim().toLowerCase();
  return norm == 'en' || norm == 'eng' || norm.startsWith('en-') || norm.startsWith('en_') || norm == 'english';
}

/// Picks the best external `.srt` sidecar subtitle for automatic activation when
/// VeilMode content filtering is enabled, preferring non-forced English `.srt`.
PlaybackSubtitleSidecar? findPreferredExternalSrtSidecar(
  List<PlaybackSubtitleSidecar> sidecars, [
  List<MediaSubtitleTrack>? mediaSubtitleTracks,
]) {
  if (sidecars.isEmpty) return null;

  final sourceById = <int, MediaSubtitleTrack>{
    for (final track in mediaSubtitleTracks ?? const <MediaSubtitleTrack>[]) track.id: track,
  };

  PlaybackSubtitleSidecar? englishNonForced;
  PlaybackSubtitleSidecar? englishAny;
  PlaybackSubtitleSidecar? anyNonForced;
  PlaybackSubtitleSidecar? firstSrt;

  for (final sidecar in sidecars) {
    final sourceTrack = sidecar.sourceStreamId != null ? sourceById[sidecar.sourceStreamId!] : null;
    if (!_isSrtSidecar(sidecar, sourceTrack)) continue;

    final forced = sidecar.track.isForced || (sourceTrack?.effectiveForced ?? false);
    final isEnglish =
        _isEnglishCode(sidecar.track.language) ||
        _isEnglishCode(sourceTrack?.languageCode) ||
        _isEnglishCode(sourceTrack?.language);

    firstSrt ??= sidecar;
    if (!forced) anyNonForced ??= sidecar;
    if (isEnglish) {
      englishAny ??= sidecar;
      if (!forced) {
        englishNonForced ??= sidecar;
        break;
      }
    }
  }

  return englishNonForced ?? englishAny ?? anyNonForced ?? firstSrt;
}
