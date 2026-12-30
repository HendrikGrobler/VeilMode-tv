import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:plezy/media/media_source_info.dart';
import 'package:plezy/models/famvid_filter_rules.dart';
import 'package:plezy/mpv/mpv.dart';
import 'package:plezy/services/famvid_filter_service.dart';
import 'package:plezy/services/playback_initialization_types.dart';
import 'package:plezy/services/veilmode_scene_service.dart';

class _FakePlayerStreams implements PlayerStreams {
  final StreamController<Duration> positionCtrl = StreamController<Duration>.broadcast();
  final StreamController<bool> playingCtrl = StreamController<bool>.broadcast();

  @override
  Stream<Duration> get position => positionCtrl.stream;

  @override
  Stream<bool> get playing => playingCtrl.stream;

  void close() {
    positionCtrl.close();
    playingCtrl.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayer implements Player {
  final List<List<AudioMuteWindow>> receivedWindows = [];
  final List<({bool enabled, bool centerChannelOnly, String subtitleMaskMode})> receivedConfigs = [];
  final List<double> volumeCalls = [];
  final List<Duration> seekCalls = [];
  final _FakePlayerStreams fakeStreams = _FakePlayerStreams();
  bool playingState = false;
  double volumeState = 100.0;
  double rateState = 1.0;
  Duration posState = const Duration(seconds: 42);
  Duration durationState = const Duration(minutes: 10);
  bool throwOnSeek = false;
  void Function()? onBeforeSeek;

  @override
  String get playerType => 'exoplayer';

  @override
  PlayerState get state => PlayerState(
        playing: playingState,
        volume: volumeState,
        rate: rateState,
        position: posState,
        duration: durationState,
      );

  @override
  PlayerStreams get streams => fakeStreams;

  void emitPosition(Duration position) {
    posState = position;
    fakeStreams.positionCtrl.add(position);
  }

  void emitPlaying(bool playing) {
    playingState = playing;
    fakeStreams.playingCtrl.add(playing);
  }

  @override
  Duration get currentPosition => posState;

  @override
  Future<void> pause() async {
    playingState = false;
  }

  @override
  Future<void> play() async {
    playingState = true;
  }

  @override
  Future<void> setVolume(double volume) async {
    volumeState = volume;
    volumeCalls.add(volume);
  }

  @override
  Future<void> seek(Duration position) async {
    onBeforeSeek?.call();
    if (throwOnSeek) {
      throw StateError('seek failed');
    }
    posState = position;
    seekCalls.add(position);
  }

  @override
  Future<void> setAudioFilterConfig({
    required bool enabled,
    bool centerChannelOnly = false,
    String subtitleMaskMode = 'fixed',
  }) async {
    receivedConfigs.add((
      enabled: enabled,
      centerChannelOnly: centerChannelOnly,
      subtitleMaskMode: subtitleMaskMode,
    ));
  }

  @override
  Future<void> setMuteWindows(List<AudioMuteWindow> windows) async {
    receivedWindows.add(windows);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('FamvidFilterController pushes cached mute windows immediately', () async {
    final fakePlayer = _FakePlayer();
    String? infoMsg;
    String? errMsg;

    final mockClient = MockClient((request) async {
      expect(request.url.toString(), 'https://filter.example.com/v1/filter/session');
      expect(request.headers['X-Plex-Token'], 'plex-secret');
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['ratingKey'], '12345');
      expect(body['profileId'], 'family_default');
      expect(body['padBeforeMs'], 250);
      expect(body['padAfterMs'], 250);
      expect((body['filterRules'] as Map)['categories']['profanity'], 'moderate');
      return http.Response(
        jsonEncode({
          'sessionId': 'sess-1',
          'cached': true,
          'status': 'complete',
          'muteWindows': [
            {
              'startMs': 10200,
              'endMs': 10600,
              'cueStartMs': 9500,
              'cueEndMs': 11800,
              'words': ['fuck'],
              'source': 'word',
              'cueIndex': 3,
            },
            {
              'startMs': 41000,
              'endMs': 41500,
              'cueStartMs': 40000,
              'cueEndMs': 42500,
              'words': ['asshole'],
              'source': 'word',
              'cueIndex': 12,
            },
          ],
        }),
        200,
      );
    });

    final ctrl = FamvidFilterController(
      sidecarUrl: 'https://filter.example.com/',
      plexToken: 'plex-secret',
      ratingKey: '12345',
      profileId: 'family_default',
      filterRules: FamvidFilterRules.familyDefault.toSidecarJson(),
      padBeforeMs: 250,
      padAfterMs: 250,
      player: fakePlayer,
      httpClient: mockClient,
      onInfo: (m) => infoMsg = m,
      onError: (m) => errMsg = m,
    );

    await ctrl.start(startPosition: const Duration(seconds: 15));

    expect(errMsg, isNull);
    expect(infoMsg, contains('2 mute ranges'));
    expect(fakePlayer.receivedWindows, hasLength(1));
    expect(
      fakePlayer.receivedWindows.first
          .map((w) => {
                'startMs': w.startMs,
                'endMs': w.endMs,
                'cueStartMs': w.cueStartMs,
                'cueEndMs': w.cueEndMs,
                'words': w.words,
              })
          .toList(),
      [
        {'startMs': 10200, 'endMs': 10600, 'cueStartMs': 9500, 'cueEndMs': 11800, 'words': ['fuck']},
        {'startMs': 41000, 'endMs': 41500, 'cueStartMs': 40000, 'cueEndMs': 42500, 'words': ['asshole']},
      ],
    );

    ctrl.dispose();
    // Dispose clears mute windows on the player
    await Future<void>.delayed(Duration.zero);
    expect(fakePlayer.receivedWindows.last, isEmpty);
  });

  test('FamvidFilterController surfaces NO_EXTERNAL_SRT 422 error cleanly', () async {
    final fakePlayer = _FakePlayer();
    String? errMsg;

    final mockClient = MockClient((_) async {
      return http.Response(
        jsonEncode({'error': 'NO_EXTERNAL_SRT', 'message': 'No external .srt found'}),
        422,
      );
    });

    final ctrl = FamvidFilterController(
      sidecarUrl: 'http://192.168.1.50:8787',
      plexToken: 'tok',
      ratingKey: '999',
      profileId: 'strict_kids',
      player: fakePlayer,
      httpClient: mockClient,
      onError: (m) => errMsg = m,
    );

    await ctrl.start(startPosition: Duration.zero);
    expect(errMsg, 'No external .srt found');
    expect(fakePlayer.receivedWindows, isEmpty);
    ctrl.dispose();
  });

  test('FamvidFilterRules catalog has 42 words and supports category + per-word overrides', () {
    expect(famvidWordCatalog, hasLength(42));
    final damn = famvidWordCatalog.firstWhere(
      (w) => w.category == FamvidCategory.profanity && w.wordId == 'damn',
    );
    final shit = famvidWordCatalog.firstWhere(
      (w) => w.category == FamvidCategory.profanity && w.wordId == 'shit',
    );

    var rules = FamvidFilterRules.familyDefault;
    expect(rules.matchingPresetId(), 'family_default');
    expect(rules.isWordMuted(damn), isFalse);
    expect(rules.isWordMuted(shit), isTrue);

    // Override individual words
    rules = rules.withWordMuted(damn, true).withWordMuted(shit, false);
    expect(rules.matchingPresetId(), 'custom');
    expect(rules.isWordMuted(damn), isTrue);
    expect(rules.isWordMuted(shit), isFalse);
    expect(rules.overrideCountForCategory(FamvidCategory.profanity), 2);

    // Round-trip JSON encoding
    final decoded = FamvidFilterRules.decodeJson(rules.encodeJson());
    expect(decoded.isWordMuted(damn), isTrue);
    expect(decoded.isWordMuted(shit), isFalse);

    // Toggling back to category default removes override
    final restored = decoded.withWordMuted(damn, false).withWordMuted(shit, true);
    expect(restored.wordOverrides, isEmpty);
    expect(restored.matchingPresetId(), 'family_default');
  });

  test('findPreferredExternalSrtSidecar prefers non-forced English external SRT', () {
    final forcedAss = PlaybackSubtitleSidecar(
      sourceStreamId: 101,
      track: SubtitleTrack.uri(
        'https://plex.local/library/streams/101',
        title: 'Signs',
        language: 'eng',
        codec: 'ass',
        isForced: true,
      ),
    );
    final spanishSrt = PlaybackSubtitleSidecar(
      sourceStreamId: 102,
      track: SubtitleTrack.uri(
        'https://plex.local/library/streams/102.srt',
        title: 'Spanish',
        language: 'spa',
        codec: 'srt',
      ),
    );
    final forcedEnglishSrt = PlaybackSubtitleSidecar(
      sourceStreamId: 103,
      track: SubtitleTrack.uri(
        'https://plex.local/library/streams/103.srt',
        title: 'English Forced',
        language: 'eng',
        codec: 'srt',
        isForced: true,
      ),
    );
    final fullEnglishSrt = PlaybackSubtitleSidecar(
      sourceStreamId: 104,
      track: SubtitleTrack.uri(
        'https://plex.local/library/streams/104?X-Plex-Token=tok',
        title: 'English (External SRT)',
        language: 'en',
        codec: 'subrip',
      ),
    );

    final mediaTracks = [
      MediaSubtitleTrack(id: 101, codec: 'ass', languageCode: 'eng', selected: false, forced: true, external: true),
      MediaSubtitleTrack(id: 102, codec: 'srt', languageCode: 'spa', selected: false, forced: false, external: true),
      MediaSubtitleTrack(id: 103, codec: 'srt', languageCode: 'eng', selected: false, forced: true, external: true),
      MediaSubtitleTrack(id: 104, codec: 'srt', languageCode: 'eng', selected: false, forced: false, external: true),
    ];

    expect(
      findPreferredExternalSrtSidecar([forcedAss, spanishSrt, forcedEnglishSrt, fullEnglishSrt], mediaTracks),
      same(fullEnglishSrt),
    );
    expect(
      findPreferredExternalSrtSidecar([forcedAss, spanishSrt], mediaTracks),
      same(spanishSrt),
    );
    expect(
      findPreferredExternalSrtSidecar([forcedAss], mediaTracks),
      isNull,
    );
  });

  test('FamvidFilterController supports temporary per-video overrides and reset', () async {
    final fakePlayer = _FakePlayer();
    final requests = <Map<String, dynamic>>[];

    final mockClient = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      requests.add(body);
      final pad = (body['padBeforeMs'] as num?)?.toInt() ?? 200;
      return http.Response(
        jsonEncode({
          'sessionId': 'sess-${requests.length}',
          'cached': true,
          'status': 'complete',
          'muteWindows': [
            {'startMs': 10_000 - pad, 'endMs': 10_200 + pad, 'source': 'word', 'cueIndex': 1},
          ],
        }),
        200,
      );
    });

    final ctrl = FamvidFilterController(
      sidecarUrl: 'https://filter.example.com',
      plexToken: 'tok',
      ratingKey: '42',
      profileId: 'family_default',
      padBeforeMs: 200,
      padAfterMs: 200,
      centerChannelOnly: false,
      subtitleMaskMode: 'fixed',
      player: fakePlayer,
      httpClient: mockClient,
    );

    await ctrl.start(startPosition: Duration.zero);
    expect(ctrl.hasOverrides, isFalse);
    expect(requests, hasLength(1));

    // Change padding -> re-queries sidecar at player.currentPosition
    await ctrl.applyVideoOverrides(padMs: 300);
    expect(ctrl.hasOverrides, isTrue);
    expect(requests, hasLength(2));
    expect(requests.last['padBeforeMs'], 300);
    expect(requests.last['playbackPosSec'], 42);

    // Change native channel & mask settings -> pushes config directly without extra HTTP call
    await ctrl.applyVideoOverrides(centerChannelOnly: true, subtitleMaskMode: 'full');
    expect(requests, hasLength(2));
    expect(fakePlayer.receivedConfigs.last, (
      enabled: true,
      centerChannelOnly: true,
      subtitleMaskMode: 'full',
    ));

    // Turn off for this video -> clears mute windows without HTTP call
    await ctrl.applyVideoOverrides(filterLevel: 'off');
    expect(requests, hasLength(2));
    expect(fakePlayer.receivedWindows.last, isEmpty);

    // Reset -> restores initial defaults and re-fetches
    await ctrl.resetOverrides();
    expect(ctrl.hasOverrides, isFalse);
    expect(ctrl.padMs, 200);
    expect(ctrl.filterLevel, 'global');
    expect(requests, hasLength(3));
    expect(requests.last['padBeforeMs'], 200);
    expect(fakePlayer.receivedConfigs.last, (
      enabled: true,
      centerChannelOnly: false,
      subtitleMaskMode: 'fixed',
    ));

    ctrl.dispose();
  });

  test('FamvidFilterController sends X-Plex-Account-Token when provided and surfaces 403 message', () async {
    final fakePlayer = _FakePlayer();
    final capturedHeaders = <Map<String, String>>[];
    String? errMsg;

    final mockClient = MockClient((request) async {
      capturedHeaders.add(Map<String, String>.from(request.headers));
      return http.Response(
        jsonEncode({
          'error': 'FORBIDDEN',
          'message': 'This Plex account is not invited to use this VeilMode sidecar.',
        }),
        403,
      );
    });

    final withAccount = FamvidFilterController(
      sidecarUrl: 'https://filter.example.com',
      plexToken: 'server-tok',
      plexAccountToken: 'acct-tok',
      ratingKey: '999',
      profileId: 'family_default',
      player: fakePlayer,
      httpClient: mockClient,
      onError: (m) => errMsg = m,
    );
    await withAccount.start(startPosition: Duration.zero);
    expect(capturedHeaders.last['X-Plex-Token'], 'server-tok');
    expect(capturedHeaders.last['X-Plex-Account-Token'], 'acct-tok');
    expect(errMsg, 'This Plex account is not invited to use this VeilMode sidecar.');
    withAccount.dispose();

    final withoutAccount = FamvidFilterController(
      sidecarUrl: 'https://filter.example.com',
      plexToken: 'server-tok',
      plexAccountToken: '   ',
      ratingKey: '999',
      profileId: 'family_default',
      player: fakePlayer,
      httpClient: mockClient,
    );
    await withoutAccount.start(startPosition: Duration.zero);
    expect(capturedHeaders.last['X-Plex-Token'], 'server-tok');
    expect(capturedHeaders.last.containsKey('X-Plex-Account-Token'), isFalse);
    withoutAccount.dispose();
  });

  test('VeilModeSceneController sends X-Plex-Account-Token when non-empty and omits when empty', () async {
    final fakePlayer = _FakePlayer();
    final capturedHeaders = <Map<String, String>>[];

    final mockClient = MockClient((request) async {
      capturedHeaders.add(Map<String, String>.from(request.headers));
      return http.Response(
        jsonEncode({'error': 'FORBIDDEN', 'message': 'Not invited'}),
        403,
      );
    });

    final withAccount = VeilModeSceneController(
      sidecarUrl: 'https://scene.example.com',
      plexToken: 'server-tok',
      plexAccountToken: 'acct-tok',
      ratingKey: '999',
      player: fakePlayer,
      initiallyEnabled: true,
      httpClient: mockClient,
    );
    await withAccount.initializeIfEnabled(startPosition: Duration.zero);
    expect(capturedHeaders.last['X-Plex-Token'], 'server-tok');
    expect(capturedHeaders.last['X-Plex-Account-Token'], 'acct-tok');
    withAccount.dispose();

    final withoutAccount = VeilModeSceneController(
      sidecarUrl: 'https://scene.example.com',
      plexToken: 'server-tok',
      ratingKey: '999',
      player: fakePlayer,
      initiallyEnabled: true,
      httpClient: mockClient,
    );
    await withoutAccount.initializeIfEnabled(startPosition: Duration.zero);
    expect(capturedHeaders.last['X-Plex-Token'], 'server-tok');
    expect(capturedHeaders.last.containsKey('X-Plex-Account-Token'), isFalse);
    withoutAccount.dispose();
  });

  test('Findings #1 & #2: late auto-skip mutes immediately before seek and interrupted restore recovers volume', () async {
    final fakePlayer = _FakePlayer()
      ..playingState = true
      ..volumeState = 85.0
      ..posState = const Duration(seconds: 60);

    bool mutedBeforeSeek = false;
    Duration? scrimDurationBeforeSeek;
    VeilModeSceneController? ctrlRef;
    fakePlayer.onBeforeSeek = () {
      mutedBeforeSeek = fakePlayer.volumeState == 0.0;
      scrimDurationBeforeSeek = ctrlRef?.transitionScrimDuration;
    };

    final mockClient = MockClient((request) async {
      if (request.url.path == '/v1/scene/session') {
        return http.Response(
          jsonEncode({
            'sessionId': 's-skip',
            'openingGateReady': true,
            'gateSkipped': false,
            'ranges': [
              {
                'rangeId': 'r1',
                'category': 'sexual_activity',
                'startMs': 60000,
                'endMs': 90000,
                'rawStartMs': 60000,
                'rawEndMs': 90000,
                'recap': 'Skipped.',
              }
            ],
          }),
          200,
        );
      }
      if (request.headers['Accept'] == 'text/event-stream') {
        return http.Response('', 200, headers: {'content-type': 'text/event-stream'});
      }
      return http.Response('{"ok":true}', 200);
    });

    final ctrl = VeilModeSceneController(
      sidecarUrl: 'https://scene.example.com',
      plexToken: 'tok',
      ratingKey: '1',
      player: fakePlayer,
      initiallyEnabled: true,
      initialAutoSkipEnabled: true,
      initialPauseForRecap: false,
      httpClient: mockClient,
    );
    ctrlRef = ctrl;

    await ctrl.initializeIfEnabled(startPosition: const Duration(seconds: 60));
    await Future<void>.delayed(const Duration(milliseconds: 120));

    // Late detection (already at 60s) must mute immediately & snap scrim before seeking
    expect(mutedBeforeSeek, isTrue);
    expect(scrimDurationBeforeSeek, Duration.zero);
    expect(fakePlayer.seekCalls, isNotEmpty);

    // Interrupt mid-restore via notifySeek -> volume MUST return to 85.0
    ctrl.notifySeek(const Duration(seconds: 120));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(fakePlayer.volumeState, 85.0);

    ctrl.dispose();
    fakePlayer.fakeStreams.close();
  });

  test('Finding #3: failed seek stays obscured and muted during retries, pauses on exhaustion, and resumes on user action', () async {
    // Serve a quiet local SSE endpoint so _reconnecting stays false while testing retries.
    final sseServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    sseServer.listen((req) async {
      if (req.uri.path.endsWith('/stream')) {
        req.response.headers.contentType = ContentType('text', 'event-stream', charset: 'utf-8');
        req.response.bufferOutput = false;
        req.response.write(': keepalive\n\n');
        await req.response.flush();
      } else {
        req.response.statusCode = 200;
        req.response.write('{"ok":true}');
        await req.response.close();
      }
    });
    addTearDown(() => sseServer.close(force: true));
    final baseUrl = 'http://127.0.0.1:${sseServer.port}';

    final fakePlayer = _FakePlayer()
      ..playingState = true
      ..volumeState = 90.0
      ..posState = const Duration(seconds: 60)
      ..throwOnSeek = true;
    String? errMsg;
    final seekAttemptSnapshots = <({double scrim, double volume})>[];

    final mockClient = MockClient((request) async {
      if (request.url.path == '/v1/scene/session') {
        return http.Response(
          jsonEncode({
            'sessionId': 's-fail',
            'openingGateReady': true,
            'gateSkipped': false,
            'ranges': [
              {
                'rangeId': 'r-fail',
                'category': 'sexual_activity',
                'startMs': 60000,
                'endMs': 90000,
                'rawStartMs': 60000,
                'rawEndMs': 90000,
              }
            ],
          }),
          200,
        );
      }
      return http.Response('{"ok":true}', 200);
    });

    final ctrl = VeilModeSceneController(
      sidecarUrl: baseUrl,
      plexToken: 'tok',
      ratingKey: '1',
      player: fakePlayer,
      initiallyEnabled: true,
      initialAutoSkipEnabled: true,
      initialPauseForRecap: false,
      autoSkipRetryDelay: const Duration(milliseconds: 10),
      httpClient: mockClient,
      onError: (m) => errMsg = m,
    );
    fakePlayer.onBeforeSeek = () {
      seekAttemptSnapshots.add((
        scrim: ctrl.transitionScrimOpacity,
        volume: fakePlayer.volumeState,
      ));
    };

    await ctrl.initializeIfEnabled(startPosition: const Duration(seconds: 60));
    await Future<void>.delayed(const Duration(milliseconds: 120));

    // All 3 retries ran while staying completely obscured & muted (no exposure gap).
    expect(seekAttemptSnapshots.length, 3);
    for (final snap in seekAttemptSnapshots) {
      expect(snap.scrim, 1.0);
      expect(snap.volume, 0.0);
    }

    // After exhaustion: playback paused, scrim still opaque, audio still muted, explicit card shown.
    expect(fakePlayer.playingState, isFalse);
    expect(ctrl.skipFailurePaused, isTrue);
    expect(ctrl.bannerState?.kind, VeilModeSceneBannerKind.skipFailedPause);
    expect(ctrl.transitionScrimOpacity, 1.0);
    expect(fakePlayer.volumeState, 0.0);
    expect(errMsg, contains('Auto-skip failed'));

    // Pressing Play immediately (20ms, inside default 500ms debounce) clears pause,
    // restores audio/scrim, and avoids leaving silent playback behind a black screen (#5).
    await Future<void>.delayed(const Duration(milliseconds: 20));
    fakePlayer.playingState = true;
    fakePlayer.fakeStreams.playingCtrl.add(true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(ctrl.skipFailurePaused, isFalse);
    expect(ctrl.bannerState, isNull);
    expect(ctrl.transitionScrimOpacity, 0.0);
    expect(fakePlayer.volumeState, 90.0);
    expect(fakePlayer.playingState, isTrue);

    fakePlayer.fakeStreams.positionCtrl.add(const Duration(seconds: 61));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(seekAttemptSnapshots.length, 3);

    ctrl.dispose();
    fakePlayer.fakeStreams.close();
  });

  test('Finding #4: pre-skip trigger and fade duration scale with playback rate (2.0x)', () async {
    final sseServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    sseServer.listen((req) async {
      if (req.uri.path.endsWith('/stream')) {
        req.response.headers.contentType = ContentType('text', 'event-stream', charset: 'utf-8');
        req.response.bufferOutput = false;
        req.response.write(': keepalive\n\n');
        await req.response.flush();
      } else {
        req.response.statusCode = 200;
        req.response.write('{"ok":true}');
        await req.response.close();
      }
    });
    addTearDown(() => sseServer.close(force: true));
    final baseUrl = 'http://127.0.0.1:${sseServer.port}';

    final fakePlayer = _FakePlayer()
      ..playingState = true
      ..volumeState = 80.0
      ..rateState = 2.0
      ..posState = const Duration(milliseconds: 59_100);

    final mockClient = MockClient((request) async {
      if (request.url.path == '/v1/scene/session') {
        return http.Response(
          jsonEncode({
            'sessionId': 's-rate',
            'openingGateReady': true,
            'gateSkipped': false,
            'ranges': [
              {
                'rangeId': 'r-rate',
                'category': 'sexual_activity',
                'startMs': 60000,
                'endMs': 90000,
                'rawStartMs': 60000,
                'rawEndMs': 90000,
              }
            ],
          }),
          200,
        );
      }
      return http.Response('{"ok":true}', 200);
    });

    final ctrl = VeilModeSceneController(
      sidecarUrl: baseUrl,
      plexToken: 'tok',
      ratingKey: '1',
      player: fakePlayer,
      initiallyEnabled: true,
      initialAutoSkipEnabled: true,
      initialPauseForRecap: false,
      httpClient: mockClient,
    );

    final sw = Stopwatch()..start();
    await ctrl.initializeIfEnabled(startPosition: const Duration(milliseconds: 59_100));
    // At 2.0x, 900ms media lead = 450ms wall time -> fade is capped at 420ms,
    // triggers at 59,100ms (inside the 1000ms media lead window!).
    // Wait up to 650ms and confirm seek happened.
    for (var i = 0; i < 30 && fakePlayer.seekCalls.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    sw.stop();
    expect(fakePlayer.seekCalls, isNotEmpty);
    expect(fakePlayer.seekCalls.first, const Duration(milliseconds: 90_250));

    // Also test a shorter 500ms media lead at 2.0x finishes in ~250ms wall (< 380ms).
    fakePlayer.seekCalls.clear();
    fakePlayer.posState = const Duration(milliseconds: 119_500);
    final sseRanges = VeilModeSceneController(
      sidecarUrl: baseUrl,
      plexToken: 'tok',
      ratingKey: '1',
      player: fakePlayer,
      initiallyEnabled: true,
      initialAutoSkipEnabled: true,
      initialPauseForRecap: false,
      httpClient: MockClient((request) async {
        if (request.url.path == '/v1/scene/session') {
          return http.Response(
            jsonEncode({
              'sessionId': 's-rate-2',
              'openingGateReady': true,
              'gateSkipped': false,
              'ranges': [
                {
                  'rangeId': 'r-rate-2',
                  'category': 'sexual_activity',
                  'startMs': 120000,
                  'endMs': 150000,
                  'rawStartMs': 120000,
                  'rawEndMs': 150000,
                }
              ],
            }),
            200,
          );
        }
        return http.Response('{"ok":true}', 200);
      }),
    );
    final sw2 = Stopwatch()..start();
    await sseRanges.initializeIfEnabled(startPosition: const Duration(milliseconds: 119_500));
    for (var i = 0; i < 30 && fakePlayer.seekCalls.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    sw2.stop();
    expect(fakePlayer.seekCalls, isNotEmpty);
    expect(sw2.elapsedMilliseconds, lessThan(400));

    ctrl.dispose();
    sseRanges.dispose();
    fakePlayer.fakeStreams.close();
  });

  test('Finding #6: activating a previously skipped gate opens SSE with positionSec and receives live updates', () async {
    final fakePlayer = _FakePlayer()..posState = const Duration(seconds: 720);
    var sseOpens = 0;
    int? patchedPosSec;
    final ssePayload = StreamController<List<int>>();
    addTearDown(() => ssePayload.close());

    final sseClient = MockClient.streaming((request, _) async {
      if (request.url.path.endsWith('/stream')) {
        sseOpens += 1;
        return http.StreamedResponse(ssePayload.stream, 200, headers: {
          'content-type': 'text/event-stream',
        });
      }
      return http.StreamedResponse(const Stream.empty(), 200);
    });

    final mockClient = MockClient((request) async {
      if (request.url.path == '/v1/scene/session') {
        return http.Response(
          jsonEncode({
            'sessionId': 's-lazy',
            'openingGateReady': true,
            'gateSkipped': true,
            'ranges': [],
          }),
          200,
        );
      }
      if (request.url.path.endsWith('/settings')) {
        final decoded = jsonDecode(request.body) as Map<String, dynamic>;
        patchedPosSec = (decoded['positionSec'] as num?)?.toInt();
        return http.Response(
          jsonEncode({
            'ok': true,
            'ranges': [],
            'gateSkipped': false,
            'gatePending': false,
            'openingGateReady': false,
          }),
          200,
        );
      }
      return http.Response('{"ok":true}', 200);
    });

    final ctrl = VeilModeSceneController(
      sidecarUrl: 'https://scene.example.com',
      plexToken: 'tok',
      ratingKey: '1',
      player: fakePlayer,
      initiallyEnabled: true,
      initialSkipSex: true,
      initialNudityMode: 'off',
      httpClient: mockClient,
      sseClientFactory: () => sseClient,
    );

    await ctrl.initializeIfEnabled(startPosition: const Duration(seconds: 720));
    expect(sseOpens, 0);

    await ctrl.setNudityMode('all');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(patchedPosSec, 720);
    expect(sseOpens, 1);

    ssePayload.add(utf8.encode(
      'event: scene_update\n'
      'data: {"ranges":[{"rangeId":"live-1","category":"nudity","startMs":30000,"endMs":45000,"rawStartMs":30000,"rawEndMs":45000}]}\n\n',
    ));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(ctrl.ranges.length, 1);
    expect(ctrl.ranges.first.rangeId, 'live-1');

    ctrl.dispose();
    fakePlayer.fakeStreams.close();
  });

  test('Review #6: stale SSE client reference is cleared on error so settings activation can reconnect', () async {
    final fakePlayer = _FakePlayer()..posState = const Duration(seconds: 10);
    var sseOpens = 0;
    final ssePayload = StreamController<List<int>>();
    addTearDown(() => ssePayload.close());

    final ctrl = VeilModeSceneController(
      sidecarUrl: 'https://scene.example.com',
      plexToken: 'tok',
      ratingKey: '1',
      player: fakePlayer,
      initiallyEnabled: true,
      initialSkipSex: true,
      initialNudityMode: 'off',
      httpClient: MockClient((request) async {
        if (request.url.path == '/v1/scene/session') {
          return http.Response(
            jsonEncode({
              'sessionId': 's-stale-sse',
              'openingGateReady': true,
              'gateSkipped': false,
              'ranges': [],
            }),
            200,
          );
        }
        if (request.url.path.endsWith('/settings')) {
          return http.Response(
            jsonEncode({
              'ok': true,
              'ranges': [],
              'gateSkipped': false,
              'gatePending': false,
              'openingGateReady': true,
            }),
            200,
          );
        }
        return http.Response('{"ok":true}', 200);
      }),
      sseClientFactory: () => MockClient.streaming((request, _) async {
        sseOpens += 1;
        if (sseOpens == 1) {
          return http.StreamedResponse(const Stream.empty(), 500);
        }
        return http.StreamedResponse(ssePayload.stream, 200, headers: {
          'content-type': 'text/event-stream',
        });
      }),
    );

    await ctrl.initializeIfEnabled(startPosition: const Duration(seconds: 10));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(sseOpens, 1);

    // Wait past the 1s backoff; first failed client was released so reconnect opens #2 cleanly.
    for (var i = 0; i < 30 && sseOpens < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(sseOpens, 2);

    ssePayload.add(utf8.encode(
      'event: scene_update\n'
      'data: {"ranges":[{"rangeId":"rec-1","category":"nudity","startMs":20000,"endMs":35000,"rawStartMs":20000,"rawEndMs":35000}]}\n\n',
    ));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(ctrl.ranges.length, 1);
    expect(ctrl.ranges.first.rangeId, 'rec-1');

    ctrl.dispose();
    fakePlayer.fakeStreams.close();
  });

  test('Finding #7: manual seek during fade-out cancels auto-skip and notifies sidecar', () async {
    final sseServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    sseServer.listen((req) async {
      if (req.uri.path.endsWith('/stream')) {
        req.response.headers.contentType = ContentType('text', 'event-stream', charset: 'utf-8');
        req.response.bufferOutput = false;
        req.response.write(': keepalive\n\n');
        await req.response.flush();
      } else {
        req.response.statusCode = 200;
        req.response.write('{"ok":true}');
        await req.response.close();
      }
    });
    addTearDown(() => sseServer.close(force: true));
    final baseUrl = 'http://127.0.0.1:${sseServer.port}';

    final fakePlayer = _FakePlayer()
      ..playingState = true
      ..volumeState = 85.0
      ..posState = const Duration(milliseconds: 59_600);
    final sidecarSeeks = <int>[];

    final mockClient = MockClient((request) async {
      if (request.url.path == '/v1/scene/session') {
        return http.Response(
          jsonEncode({
            'sessionId': 's-cancel-fade',
            'openingGateReady': true,
            'gateSkipped': false,
            'ranges': [
              {
                'rangeId': 'r-cancel',
                'category': 'sexual_activity',
                'startMs': 60000,
                'endMs': 90000,
                'rawStartMs': 60000,
                'rawEndMs': 90000,
              }
            ],
          }),
          200,
        );
      }
      if (request.url.path.endsWith('/seek')) {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        sidecarSeeks.add((body['positionSec'] as num).toInt());
      }
      return http.Response('{"ok":true}', 200);
    });

    final ctrl = VeilModeSceneController(
      sidecarUrl: baseUrl,
      plexToken: 'tok',
      ratingKey: '1',
      player: fakePlayer,
      initiallyEnabled: true,
      initialAutoSkipEnabled: true,
      initialPauseForRecap: false,
      httpClient: mockClient,
    );

    final notifiedScrims = <double>[];
    ctrl.addListener(() {
      notifiedScrims.add(ctrl.transitionScrimOpacity);
    });

    await ctrl.initializeIfEnabled(startPosition: const Duration(milliseconds: 59_600));
    // Wait briefly so Phase 1 fade-out is in progress (400ms media lead before startMs).
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(fakePlayer.seekCalls, isEmpty);
    expect(ctrl.transitionScrimOpacity, 1.0);
    notifiedScrims.clear();

    // User manually seeks away mid-fade! Must emit listener notification with scrim=0.0 (#1).
    ctrl.notifySeek(const Duration(seconds: 120));
    expect(notifiedScrims, contains(0.0));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(ctrl.transitionScrimOpacity, 0.0);
    expect(fakePlayer.volumeState, 85.0);

    // Wait well past fade duration + debounce.
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(fakePlayer.seekCalls, isEmpty);
    expect(sidecarSeeks, contains(120));

    ctrl.dispose();
    fakePlayer.fakeStreams.close();
  });

  test('Finding #8: failed settings PATCH reverts local state and invokes onError', () async {
    final fakePlayer = _FakePlayer();
    String? errMsg;

    final mockClient = MockClient((request) async {
      if (request.url.path == '/v1/scene/session') {
        return http.Response(
          jsonEncode({
            'sessionId': 's-patch',
            'openingGateReady': true,
            'gateSkipped': true,
            'ranges': [],
          }),
          200,
        );
      }
      if (request.url.path.endsWith('/settings')) {
        return http.Response(
          jsonEncode({'error': 'INTERNAL', 'message': 'sidecar down'}),
          500,
        );
      }
      if (request.headers['Accept'] == 'text/event-stream') {
        return http.Response('', 200, headers: {'content-type': 'text/event-stream'});
      }
      return http.Response('{"ok":true}', 200);
    });

    final ctrl = VeilModeSceneController(
      sidecarUrl: 'https://scene.example.com',
      plexToken: 'tok',
      ratingKey: '1',
      player: fakePlayer,
      initiallyEnabled: true,
      initialSkipSex: true,
      initialNudityMode: 'all',
      initialPaddingSec: 2,
      httpClient: mockClient,
      onError: (m) => errMsg = m,
    );

    await ctrl.initializeIfEnabled(startPosition: Duration.zero);
    await ctrl.setSkipSex(false);
    expect(ctrl.skipSex, isTrue);
    expect(errMsg, contains('sidecar down'));

    errMsg = null;
    await ctrl.setNudityMode('off');
    expect(ctrl.nudityMode, 'all');
    expect(errMsg, contains('sidecar down'));

    errMsg = null;
    await ctrl.setPaddingSec(10);
    expect(ctrl.paddingSec, 2);
    expect(errMsg, contains('sidecar down'));

    ctrl.dispose();
    fakePlayer.fakeStreams.close();
  });

  group('Gate check status pill', () {
    Future<VeilModeSceneController> startWithGate({
      required bool gateSkipped,
      required bool showGateStatus,
      bool skipSex = true,
      String nudityMode = 'all',
      Duration pillDuration = const Duration(milliseconds: 50),
    }) async {
      final fakePlayer = _FakePlayer()..posState = Duration.zero;
      final mockClient = MockClient((request) async {
        if (request.url.path == '/v1/scene/session') {
          return http.Response(
            jsonEncode({
              'sessionId': 's-gate-pill',
              'openingGateReady': true,
              'gateSkipped': gateSkipped,
              'ranges': [],
            }),
            200,
          );
        }
        return http.Response('{"ok":true}', 200);
      });
      final sseCtrl = StreamController<List<int>>.broadcast();
      addTearDown(() {
        unawaited(sseCtrl.close());
        fakePlayer.fakeStreams.close();
      });

      final ctrl = VeilModeSceneController(
        sidecarUrl: 'https://scene.example.com',
        plexToken: 'tok',
        ratingKey: '1',
        player: fakePlayer,
        initiallyEnabled: true,
        initialShowGateStatus: showGateStatus,
        initialSkipSex: skipSex,
        initialNudityMode: nudityMode,
        gateStatusDuration: pillDuration,
        httpClient: mockClient,
        sseClientFactory: () => MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            sseCtrl.stream,
            200,
            headers: {'content-type': 'text/event-stream'},
          ),
        ),
      );
      addTearDown(ctrl.dispose);
      await ctrl.initializeIfEnabled(startPosition: Duration.zero);
      return ctrl;
    }

    test('shows skipped pill and auto-dismisses', () async {
      final ctrl = await startWithGate(gateSkipped: true, showGateStatus: true);
      expect(ctrl.bannerState?.kind, VeilModeSceneBannerKind.gateStatus);
      expect(ctrl.bannerState?.title, 'VeilMode: No flagged content expected');

      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(ctrl.bannerState, isNull);
    });

    test('shows active pill when scanning starts', () async {
      final ctrl = await startWithGate(gateSkipped: false, showGateStatus: true);
      expect(ctrl.bannerState?.kind, VeilModeSceneBannerKind.gateStatus);
      expect(ctrl.bannerState?.title, 'VeilMode: Scene detection active');
    });

    test('stays hidden when setting is off', () async {
      final ctrl = await startWithGate(gateSkipped: true, showGateStatus: false);
      expect(ctrl.bannerState, isNull);
    });

    test('stays hidden when both categories are disabled', () async {
      final ctrl = await startWithGate(
        gateSkipped: true,
        showGateStatus: true,
        skipSex: false,
        nudityMode: 'off',
      );
      expect(ctrl.bannerState, isNull);
    });
  });

  group('Pause on unscanned video & seek settle', () {
    Future<(VeilModeSceneController, _FakePlayer, StreamController<List<int>>)>
        startCoverageController({
      required List<Map<String, int>> initialCovered,
      List<Map<String, int>> initialFailed = const [],
      bool includeCoverageKeys = true,
      bool openingGateReady = true,
      bool pauseOnUnscanned = true,
      bool autoSkipEnabled = false,
      int seekSettleDelayMs = 60,
      Duration scrubSettleDelay = const Duration(milliseconds: 40),
      Duration startPos = Duration.zero,
    }) async {
      final fakePlayer = _FakePlayer()
        ..posState = startPos
        ..playingState = true
        ..durationState = const Duration(minutes: 5);

      final sseCtrl = StreamController<List<int>>.broadcast();
      final mockClient = MockClient((request) async {
        if (request.url.path == '/v1/scene/session') {
          final body = <String, dynamic>{
            'sessionId': 's-cov',
            'openingGateReady': openingGateReady,
            'gateSkipped': false,
            'ranges': [],
          };
          if (includeCoverageKeys) {
            body['coveredRanges'] = initialCovered;
            body['failedRanges'] = initialFailed;
          }
          return http.Response(jsonEncode(body), 200);
        }
        return http.Response('{"ok":true}', 200);
      });

      final ctrl = VeilModeSceneController(
        sidecarUrl: 'https://scene.example.com',
        plexToken: 'tok',
        ratingKey: '1',
        player: fakePlayer,
        initiallyEnabled: true,
        initialShowGateStatus: false,
        initialAutoSkipEnabled: autoSkipEnabled,
        initialPauseForRecap: false,
        initialPauseOnUnscanned: pauseOnUnscanned,
        seekSettleDelayMsOverride: seekSettleDelayMs,
        scrubSettleDelay: scrubSettleDelay,
        skipFailureResumeDebounce: const Duration(milliseconds: 20),
        httpClient: mockClient,
        sseClientFactory: () => MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            sseCtrl.stream,
            200,
            headers: {'content-type': 'text/event-stream'},
          ),
        ),
      );
      addTearDown(() {
        ctrl.dispose();
        unawaited(sseCtrl.close());
        fakePlayer.fakeStreams.close();
      });

      await ctrl.initializeIfEnabled(startPosition: startPos);
      // Let the async SSE listener attach before tests emit broadcast events.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      return (ctrl, fakePlayer, sseCtrl);
    }

    void emitSse(StreamController<List<int>> sseCtrl, String event, Map<String, dynamic> data) {
      sseCtrl.add(utf8.encode('event: $event\ndata: ${jsonEncode(data)}\n\n'));
    }

    test('steady playback pauses at uncovered edge and auto-resumes on coverage_update', () async {
      final (ctrl, fakePlayer, sseCtrl) = await startCoverageController(
        initialCovered: [
          {'startMs': 0, 'endMs': 60_000},
        ],
      );
      expect(ctrl.unscannedPauseActive, isFalse);

      fakePlayer.emitPosition(const Duration(milliseconds: 59_500));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(ctrl.unscannedPauseActive, isTrue);
      expect(ctrl.bannerState?.kind, VeilModeSceneBannerKind.unscannedPause);
      expect(fakePlayer.playingState, isFalse);

      // Only 60-65s covered is not enough for 15s resume hysteresis
      emitSse(sseCtrl, 'coverage_update', {
        'coveredRanges': [
          {'startMs': 0, 'endMs': 65_000},
        ],
        'failedRanges': [],
      });
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(ctrl.unscannedPauseActive, isTrue);

      // Extending to 120s satisfies the 15s buffer -> auto-resumes!
      emitSse(sseCtrl, 'coverage_update', {
        'coveredRanges': [
          {'startMs': 0, 'endMs': 120_000},
        ],
        'failedRanges': [],
      });
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(ctrl.unscannedPauseActive, isFalse);
      expect(fakePlayer.playingState, isTrue);
      expect(ctrl.bannerState, isNull);
    });

    test('repeated notifySeek taps debounce pausing while showing warning pill', () async {
      final (ctrl, fakePlayer, _) = await startCoverageController(
        initialCovered: [
          {'startMs': 0, 'endMs': 60_000},
        ],
        seekSettleDelayMs: 90,
      );

      fakePlayer.posState = const Duration(seconds: 90);
      ctrl.notifySeek(const Duration(seconds: 90));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(ctrl.unscannedPauseActive, isFalse);
      expect(ctrl.bannerState?.kind, VeilModeSceneBannerKind.unscannedWarning);

      // Second tap resets settle timer
      fakePlayer.posState = const Duration(seconds: 120);
      ctrl.notifySeek(const Duration(seconds: 120));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(ctrl.unscannedPauseActive, isFalse);

      // After full settle delay without more seeks -> pauses
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(ctrl.unscannedPauseActive, isTrue);
      expect(ctrl.bannerState?.kind, VeilModeSceneBannerKind.unscannedPause);
    });

    test('scrubbing suppresses pause until scrub ends', () async {
      final (ctrl, fakePlayer, _) = await startCoverageController(
        initialCovered: [
          {'startMs': 0, 'endMs': 60_000},
        ],
        scrubSettleDelay: const Duration(milliseconds: 50),
      );

      ctrl.setScrubbing(true);
      fakePlayer.posState = const Duration(seconds: 150);
      ctrl.notifySeek(const Duration(seconds: 150));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(ctrl.unscannedPauseActive, isFalse);
      expect(ctrl.bannerState?.kind, VeilModeSceneBannerKind.unscannedWarning);

      ctrl.setScrubbing(false);
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(ctrl.unscannedPauseActive, isTrue);
    });

    test('manual Play overrides unscannedPause and re-arms once covered', () async {
      final (ctrl, fakePlayer, _) = await startCoverageController(
        initialCovered: [
          {'startMs': 0, 'endMs': 60_000},
        ],
      );

      fakePlayer.emitPosition(const Duration(seconds: 90));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(ctrl.unscannedPauseActive, isTrue);

      // Player emits paused confirmation, then user presses Play
      fakePlayer.emitPlaying(false);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      fakePlayer.emitPlaying(true);
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(ctrl.unscannedPauseActive, isFalse);
      expect(ctrl.bannerState?.kind, VeilModeSceneBannerKind.unscannedWarning);

      // Subsequent ticks in same uncovered region do not re-pause
      fakePlayer.emitPosition(const Duration(seconds: 95));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(ctrl.unscannedPauseActive, isFalse);

      // Entering covered region clears warning and re-arms pause for future uncovered regions
      fakePlayer.emitPosition(const Duration(seconds: 20));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(ctrl.bannerState, isNull);

      fakePlayer.emitPosition(const Duration(seconds: 90));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(ctrl.unscannedPauseActive, isTrue);
    });

    test('pauseOnUnscanned=false skips startup hold and plays with warning badge', () async {
      final (ctrl, fakePlayer, _) = await startCoverageController(
        initialCovered: const [],
        openingGateReady: false,
        pauseOnUnscanned: false,
      );

      expect(ctrl.isInitializing, isFalse);
      expect(ctrl.unscannedPauseActive, isFalse);
      expect(fakePlayer.playingState, isTrue);
      expect(ctrl.bannerState?.kind, VeilModeSceneBannerKind.unscannedWarning);
    });

    test('auto-skip jumps past newly discovered scene before unpausing from unscannedPause', () async {
      final (ctrl, fakePlayer, sseCtrl) = await startCoverageController(
        initialCovered: const [],
        autoSkipEnabled: true,
        startPos: const Duration(seconds: 100),
      );

      fakePlayer.emitPosition(const Duration(seconds: 100));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(ctrl.unscannedPauseActive, isTrue);
      expect(fakePlayer.playingState, isFalse);

      emitSse(sseCtrl, 'scene_update', {
        'ranges': [
          {
            'rangeId': 'r-landed',
            'category': 'sexual_activity',
            'startMs': 95_000,
            'endMs': 130_000,
            'rawStartMs': 95_000,
            'rawEndMs': 130_000,
          },
        ],
        'coveredRanges': [
          {'startMs': 0, 'endMs': 180_000},
        ],
        'failedRanges': [],
      });
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(ctrl.unscannedPauseActive, isFalse);
      expect(fakePlayer.seekCalls, contains(const Duration(milliseconds: 130_250)));
    });

    test('legacy sidecar without coveredRanges never triggers unscanned pause or warning', () async {
      final (ctrl, fakePlayer, _) = await startCoverageController(
        initialCovered: const [],
        includeCoverageKeys: false,
      );

      expect(ctrl.hasCoverageTelemetry, isFalse);
      fakePlayer.emitPosition(const Duration(seconds: 120));
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(ctrl.unscannedPauseActive, isFalse);
      expect(ctrl.bannerState, isNull);
    });

    test('Finding #1: protection stays active during SSE reconnection', () async {
      final (ctrl, fakePlayer, sseCtrl) = await startCoverageController(
        initialCovered: [
          {'startMs': 0, 'endMs': 120_000},
        ],
        autoSkipEnabled: true,
      );

      // Load a known flagged range while connected
      emitSse(sseCtrl, 'scene_update', {
        'ranges': [
          {
            'rangeId': 'r-reconn',
            'category': 'sexual_activity',
            'startMs': 60_000,
            'endMs': 90_000,
            'rawStartMs': 60_000,
            'rawEndMs': 90_000,
          },
        ],
        'coveredRanges': [
          {'startMs': 0, 'endMs': 120_000},
        ],
        'failedRanges': [],
      });
      await Future<void>.delayed(const Duration(milliseconds: 15));

      // Drop SSE stream so controller enters reconnecting backoff
      sseCtrl.addError(Exception('network drop'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ctrl.isReconnecting, isTrue);

      // Auto-skip still triggers for known local range during reconnection
      fakePlayer.emitPosition(const Duration(milliseconds: 60_000));
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(fakePlayer.seekCalls, contains(const Duration(milliseconds: 90_250)));

      // Wait for Phase 3B fade-out to clear _skipInProgress before testing unscanned pause
      await Future<void>.delayed(const Duration(milliseconds: 450));
      fakePlayer.playingState = true;
      fakePlayer.emitPosition(const Duration(milliseconds: 119_500));
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(ctrl.unscannedPauseActive, isTrue);
      expect(ctrl.bannerState?.kind, VeilModeSceneBannerKind.unscannedPause);
    });

    test('Finding #2: warnUpcoming does not bypass Pause on Unscanned Video, while enterRange auto-skip keeps priority', () async {
      final (ctrl, fakePlayer, sseCtrl) = await startCoverageController(
        initialCovered: [
          {'startMs': 0, 'endMs': 55_000},
        ],
        autoSkipEnabled: true,
      );

      emitSse(sseCtrl, 'scene_update', {
        'ranges': [
          {
            'rangeId': 'r-upcoming',
            'category': 'sexual_activity',
            'startMs': 60_000,
            'endMs': 90_000,
            'rawStartMs': 60_000,
            'rawEndMs': 90_000,
          },
        ],
        'coveredRanges': [
          {'startMs': 0, 'endMs': 55_000},
        ],
        'failedRanges': [],
      });
      await Future<void>.delayed(const Duration(milliseconds: 15));

      // At 57.5s, inside 3s warning window AND uncovered -> must pause for scanning
      fakePlayer.emitPosition(const Duration(milliseconds: 57_500));
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(ctrl.unscannedPauseActive, isTrue);
      expect(ctrl.bannerState?.kind, VeilModeSceneBannerKind.unscannedPause);
      expect(fakePlayer.playingState, isFalse);

      // Verify immediate auto-skip (preSkipLeadMs) still takes priority over unscanned pause
      fakePlayer.emitPlaying(false);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      fakePlayer.emitPlaying(true);
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(ctrl.unscannedPauseActive, isFalse);

      fakePlayer.emitPosition(const Duration(milliseconds: 59_700));
      await Future<void>.delayed(const Duration(milliseconds: 450));
      expect(fakePlayer.seekCalls, contains(const Duration(milliseconds: 90_250)));
    });

    test('Finding #3: Play override at the 1s steady-lead boundary stays active until forward headroom is covered', () async {
      final (ctrl, fakePlayer, sseCtrl) = await startCoverageController(
        initialCovered: [
          {'startMs': 0, 'endMs': 60_000},
        ],
      );

      // Pauses at 59.2s via the 1s steady-lead check
      fakePlayer.emitPosition(const Duration(milliseconds: 59_200));
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(ctrl.unscannedPauseActive, isTrue);

      // Player confirms paused, then viewer presses Play to override
      fakePlayer.emitPlaying(false);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      fakePlayer.emitPlaying(true);
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(ctrl.unscannedPauseActive, isFalse);
      expect(ctrl.bannerState?.kind, VeilModeSceneBannerKind.unscannedWarning);

      // Must NOT clear override or re-pause across the 59.2 -> 60 -> 65s boundary
      for (final ms in [59_300, 59_600, 60_200, 65_000]) {
        fakePlayer.emitPosition(Duration(milliseconds: ms));
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(ctrl.unscannedPauseActive, isFalse, reason: 'unexpected re-pause at ${ms}ms');
        expect(ctrl.bannerState?.kind, VeilModeSceneBannerKind.unscannedWarning);
      }

      // Expand coverage ahead of playhead with full headroom -> clears warning and re-arms
      emitSse(sseCtrl, 'coverage_update', {
        'coveredRanges': [
          {'startMs': 0, 'endMs': 120_000},
        ],
        'failedRanges': [],
      });
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(ctrl.bannerState, isNull);

      // Hitting the next uncovered boundary pauses again
      fakePlayer.emitPosition(const Duration(milliseconds: 119_500));
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(ctrl.unscannedPauseActive, isTrue);
    });

    test('stopped event exits unscannedPause, resumes playback, and shows warning', () async {
      final (ctrl, fakePlayer, sseCtrl) = await startCoverageController(
        initialCovered: [
          {'startMs': 0, 'endMs': 60_000},
        ],
      );

      fakePlayer.emitPosition(const Duration(seconds: 90));
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(ctrl.unscannedPauseActive, isTrue);
      expect(fakePlayer.playingState, isFalse);

      emitSse(sseCtrl, 'stopped', {'sessionId': 's-cov'});
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(ctrl.unscannedPauseActive, isFalse);
      expect(fakePlayer.playingState, isTrue);
      expect(ctrl.bannerState?.kind, VeilModeSceneBannerKind.unscannedWarning);
    });

    test('reconnect snapshot applies fresh coverage before ticking playhead', () async {
      final fakePlayer = _FakePlayer()
        ..posState = Duration.zero
        ..playingState = true
        ..durationState = const Duration(minutes: 5);
      final sse1 = StreamController<List<int>>.broadcast();
      final sse2 = StreamController<List<int>>.broadcast();
      var streamIndex = 0;
      final ctrl = VeilModeSceneController(
        sidecarUrl: 'https://scene.example.com',
        plexToken: 'tok',
        ratingKey: '1',
        player: fakePlayer,
        initiallyEnabled: true,
        initialShowGateStatus: false,
        initialPauseOnUnscanned: true,
        httpClient: MockClient((request) async {
          if (request.url.path == '/v1/scene/session') {
            return http.Response(
              jsonEncode({
                'sessionId': 's-cov-reconn',
                'openingGateReady': true,
                'gateSkipped': false,
                'ranges': [],
                'coveredRanges': [
                  {'startMs': 0, 'endMs': 60_000},
                ],
                'failedRanges': [],
              }),
              200,
            );
          }
          return http.Response('{"ok":true}', 200);
        }),
        sseClientFactory: () {
          final current = streamIndex++ == 0 ? sse1 : sse2;
          return MockClient.streaming(
            (_, _) async => http.StreamedResponse(
              current.stream,
              200,
              headers: {'content-type': 'text/event-stream'},
            ),
          );
        },
      );
      addTearDown(() {
        ctrl.dispose();
        unawaited(sse1.close());
        unawaited(sse2.close());
        fakePlayer.fakeStreams.close();
      });

      await ctrl.initializeIfEnabled(startPosition: Duration.zero);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Disconnect stream 1 so controller enters reconnecting state (1s backoff)
      sse1.addError(Exception('transient drop'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ctrl.isReconnecting, isTrue);

      // Move playhead into 70s without emitting a tick yet, wait for stream 2 reconnect,
      // then send fresh snapshot covering [0, 120s)
      fakePlayer.posState = const Duration(seconds: 70);
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      expect(streamIndex, greaterThanOrEqualTo(2));
      emitSse(sse2, 'snapshot', {
        'sessionId': 's-cov-reconn',
        'openingGateReady': true,
        'gateSkipped': false,
        'ranges': [],
        'coveredRanges': [
          {'startMs': 0, 'endMs': 120_000},
        ],
        'failedRanges': [],
      });
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(ctrl.isReconnecting, isFalse);
      expect(ctrl.unscannedPauseActive, isFalse);
      expect(fakePlayer.playingState, isTrue);
      expect(ctrl.bannerState, isNull);
    });

    test('2x playback speed scales steady-lead coverage check to 2000ms', () async {
      final (ctrl, fakePlayer, _) = await startCoverageController(
        initialCovered: [
          {'startMs': 0, 'endMs': 60_000},
        ],
      );

      fakePlayer.rateState = 2.0;
      fakePlayer.emitPosition(const Duration(milliseconds: 58_500));
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(ctrl.unscannedPauseActive, isTrue);
      expect(ctrl.bannerState?.kind, VeilModeSceneBannerKind.unscannedPause);
    });

    test('scrubbing out of unscannedPause resumes in covered section and re-pauses in uncovered section', () async {
      final (ctrl, fakePlayer, _) = await startCoverageController(
        initialCovered: [
          {'startMs': 0, 'endMs': 60_000},
        ],
        scrubSettleDelay: const Duration(milliseconds: 40),
      );

      // Enter unscanned pause at 90s
      fakePlayer.emitPosition(const Duration(seconds: 90));
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(ctrl.unscannedPauseActive, isTrue);
      expect(fakePlayer.playingState, isFalse);

      // Scrub into covered section (20s) and release -> resumes playback!
      ctrl.setScrubbing(true);
      fakePlayer.posState = const Duration(seconds: 20);
      ctrl.notifySeek(const Duration(seconds: 20));
      ctrl.setScrubbing(false);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(ctrl.unscannedPauseActive, isFalse);
      expect(fakePlayer.playingState, isTrue);
      expect(ctrl.bannerState, isNull);

      // Enter unscanned pause again, then scrub into another uncovered section (150s) -> re-enters pause
      fakePlayer.emitPosition(const Duration(seconds: 90));
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(ctrl.unscannedPauseActive, isTrue);

      ctrl.setScrubbing(true);
      fakePlayer.posState = const Duration(seconds: 150);
      ctrl.notifySeek(const Duration(seconds: 150));
      ctrl.setScrubbing(false);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(ctrl.unscannedPauseActive, isTrue);
      expect(fakePlayer.playingState, isFalse);
    });

    test('coverage getters expose live updates, equality works, and identical payloads do not re-notify', () async {
      expect(
        const VeilModeCoverageSpan(startMs: 0, endMs: 60_000),
        equals(const VeilModeCoverageSpan(startMs: 0, endMs: 60_000)),
      );
      expect(
        const VeilModeCoverageSpan(startMs: 0, endMs: 60_000),
        isNot(equals(const VeilModeCoverageSpan(startMs: 0, endMs: 120_000))),
      );

      final (ctrl, fakePlayer, sseCtrl) = await startCoverageController(
        initialCovered: [
          {'startMs': 0, 'endMs': 60_000},
        ],
      );
      // Playback sits well inside already-covered region (10s)
      fakePlayer.posState = const Duration(seconds: 10);

      expect(ctrl.coveredRanges, const [VeilModeCoverageSpan(startMs: 0, endMs: 60_000)]);
      expect(ctrl.failedRanges, isEmpty);

      var notifications = 0;
      ctrl.addListener(() => notifications++);

      // Identical payload must NOT trigger a redundant notifyListeners()
      emitSse(sseCtrl, 'coverage_update', {
        'sessionId': 's-cov',
        'coveredRanges': [
          {'startMs': 0, 'endMs': 60_000},
        ],
        'failedRanges': [],
      });
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(notifications, 0);

      // Growing coveredRanges + adding failedRanges notifies immediately even though playhead is covered
      emitSse(sseCtrl, 'coverage_update', {
        'sessionId': 's-cov',
        'coveredRanges': [
          {'startMs': 0, 'endMs': 120_000},
        ],
        'failedRanges': [
          {'startMs': 120_000, 'endMs': 180_000},
        ],
      });
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(notifications, 1);
      expect(ctrl.coveredRanges, const [VeilModeCoverageSpan(startMs: 0, endMs: 120_000)]);
      expect(ctrl.failedRanges, const [VeilModeCoverageSpan(startMs: 120_000, endMs: 180_000)]);
    });

    test('controllers send mediaId/partId and FamvidFilterController surfaces sidecar 500 message', () async {
      final fakePlayer = _FakePlayer();
      Map<String, dynamic>? capturedFilterBody;
      Map<String, dynamic>? capturedSceneBody;
      String? capturedError;

      final filterCtrl = FamvidFilterController(
        sidecarUrl: 'https://scene.example.com',
        plexToken: 'tok',
        ratingKey: '14689',
        mediaId: '29071',
        partId: '29281',
        profileId: 'family_default',
        player: fakePlayer,
        onError: (msg) => capturedError = msg,
        httpClient: MockClient((req) async {
          capturedFilterBody = jsonDecode(req.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({'error': 'SESSION_ERROR', 'message': 'Part file unreadable'}),
            500,
          );
        }),
      );
      addTearDown(() {
        filterCtrl.dispose();
        fakePlayer.fakeStreams.close();
      });

      await filterCtrl.start(startPosition: Duration.zero);
      expect(capturedFilterBody?['mediaId'], '29071');
      expect(capturedFilterBody?['partId'], '29281');
      expect(capturedError, 'Part file unreadable');

      final sceneCtrl = VeilModeSceneController(
        sidecarUrl: 'https://scene.example.com',
        plexToken: 'tok',
        ratingKey: '14689',
        mediaId: '29071',
        partId: '29281',
        player: fakePlayer,
        initiallyEnabled: true,
        initialShowGateStatus: false,
        httpClient: MockClient((req) async {
          if (req.url.path == '/v1/scene/session') {
            capturedSceneBody = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'sessionId': 's-mv',
                'openingGateReady': true,
                'gateSkipped': true,
                'ranges': [],
              }),
              200,
            );
          }
          return http.Response('{"ok":true}', 200);
        }),
      );
      addTearDown(sceneCtrl.dispose);

      await sceneCtrl.initializeIfEnabled(startPosition: Duration.zero);
      expect(capturedSceneBody?['mediaId'], '29071');
      expect(capturedSceneBody?['partId'], '29281');
    });

    test('stacked multi-part movie translates timestamps between movie time and part time', () async {
      final fakePlayer = _FakePlayer()
        ..posState = const Duration(minutes: 75)
        ..durationState = const Duration(minutes: 120)
        ..playingState = true;
      final filterBodies = <Map<String, dynamic>>[];
      final sceneBodies = <Map<String, dynamic>>[];
      final sseCtrl = StreamController<List<int>>.broadcast();

      final filterCtrl = FamvidFilterController(
        sidecarUrl: 'https://scene.example.com',
        plexToken: 'tok',
        ratingKey: '999',
        mediaId: '2',
        partId: '202',
        partOffset: const Duration(minutes: 60),
        profileId: 'family_default',
        player: fakePlayer,
        httpClient: MockClient((req) async {
          if (req.body.isNotEmpty) {
            filterBodies.add(jsonDecode(req.body) as Map<String, dynamic>);
          }
          return http.Response(
            jsonEncode({
              'sessionId': 'f-part2',
              'cached': true,
              'status': 'complete',
              'muteWindows': [],
            }),
            200,
          );
        }),
      );

      final sceneCtrl = VeilModeSceneController(
        sidecarUrl: 'https://scene.example.com',
        plexToken: 'tok',
        ratingKey: '999',
        mediaId: '2',
        partId: '202',
        partOffset: const Duration(minutes: 60),
        partDuration: const Duration(minutes: 60),
        player: fakePlayer,
        initiallyEnabled: true,
        initialShowGateStatus: false,
        initialPauseOnUnscanned: true,
        initialPauseForRecap: false,
        httpClient: MockClient((req) async {
          if (req.body.isNotEmpty) {
            sceneBodies.add(jsonDecode(req.body) as Map<String, dynamic>);
          }
          if (req.url.path == '/v1/scene/session') {
            return http.Response(
              jsonEncode({
                'sessionId': 's-part2',
                'openingGateReady': true,
                'gateSkipped': false,
                // Part-relative: 0..30 min covered, 15..16 min flagged
                'ranges': [
                  {
                    'rangeId': 'r1',
                    'category': 'sexual_activity',
                    'startMs': 900_000,
                    'endMs': 960_000,
                    'rawStartMs': 902_000,
                    'rawEndMs': 958_000,
                    'recap': 'Skipped scene.',
                  },
                ],
                'coveredRanges': [
                  {'startMs': 0, 'endMs': 1_800_000},
                ],
                'failedRanges': [],
              }),
              200,
            );
          }
          return http.Response('{"ok":true}', 200);
        }),
        sseClientFactory: () => MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            sseCtrl.stream,
            200,
            headers: {'content-type': 'text/event-stream'},
          ),
        ),
      );
      addTearDown(() {
        filterCtrl.dispose();
        sceneCtrl.dispose();
        unawaited(sseCtrl.close());
        fakePlayer.fakeStreams.close();
      });

      await filterCtrl.start(startPosition: const Duration(minutes: 75));
      expect(filterBodies.first['playbackPosSec'], 900);
      filterCtrl.notifySeek(const Duration(minutes: 80));

      await sceneCtrl.initializeIfEnabled(startPosition: const Duration(minutes: 75));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      // Outbound start position is part-relative (75m - 60m = 15m = 900s)
      expect(sceneBodies.first['playbackPosSec'], 900);
      // Inbound ranges and coverage are shifted to movie-relative (+60m = +3,600,000ms)
      expect(sceneCtrl.ranges.single.startMs, 4_500_000);
      expect(sceneCtrl.ranges.single.endMs, 4_560_000);
      expect(sceneCtrl.ranges.single.rawStartMs, 4_502_000);
      expect(sceneCtrl.ranges.single.rawEndMs, 4_558_000);
      expect(sceneCtrl.coveredRanges, const [
        VeilModeCoverageSpan(startMs: 3_600_000, endMs: 5_400_000),
      ]);
      // 75m is inside covered [60m, 90m) so playback must NOT pause for unscanned
      expect(sceneCtrl.unscannedPauseActive, isFalse);

      // Auto-skip seeks to movie-relative endMs + 250ms landing buffer (76:00.250 = 4,560,250ms)
      await Future<void>.delayed(const Duration(milliseconds: 650));
      expect(fakePlayer.seekCalls, contains(const Duration(milliseconds: 4_560_250)));

      // Seek to 80m sends part-relative 1200s on both filter and scene controllers
      sceneCtrl.notifySeek(const Duration(minutes: 80));
      await Future<void>.delayed(const Duration(milliseconds: 450));
      expect(filterBodies.last['positionSec'], 1200);
      expect(sceneBodies.last['positionSec'], 1200);
    });

    test('404 session recreation preserves owned unscanned pause and auto-resumes when ready', () async {
      final fakePlayer = _FakePlayer()
        ..posState = Duration.zero
        ..durationState = const Duration(minutes: 5)
        ..playingState = true;
      var sessionCount = 0;
      var sseAttempt = 0;
      final sse2 = StreamController<List<int>>.broadcast();
      final sse3 = StreamController<List<int>>.broadcast();

      final ctrl = VeilModeSceneController(
        sidecarUrl: 'https://scene.example.com',
        plexToken: 'tok',
        ratingKey: '404-test',
        player: fakePlayer,
        initiallyEnabled: true,
        initialShowGateStatus: false,
        initialPauseOnUnscanned: true,
        httpClient: MockClient((req) async {
          if (req.url.path == '/v1/scene/session') {
            sessionCount += 1;
            if (sessionCount == 1) {
              return http.Response(
                jsonEncode({
                  'sessionId': 's-1',
                  'openingGateReady': true,
                  'gateSkipped': false,
                  'ranges': [],
                  'coveredRanges': [
                    {'startMs': 0, 'endMs': 60_000},
                  ],
                  'failedRanges': [],
                }),
                200,
              );
            }
            // Recreated session after sidecar restart returns full coverage ready
            return http.Response(
              jsonEncode({
                'sessionId': 's-2',
                'openingGateReady': true,
                'gateSkipped': false,
                'ranges': [],
                'coveredRanges': [
                  {'startMs': 0, 'endMs': 300_000},
                ],
                'failedRanges': [],
              }),
              200,
            );
          }
          if (req.url.path.endsWith('/seek')) {
            return http.Response('{"error":"NOT_FOUND"}', 404);
          }
          return http.Response('{"ok":true}', 200);
        }),
        sseClientFactory: () {
          sseAttempt += 1;
          if (sseAttempt == 1) {
            final s1 = StreamController<List<int>>.broadcast();
            return MockClient.streaming((_, _) async {
              unawaited(s1.close());
              return http.StreamedResponse(
                s1.stream,
                200,
                headers: {'content-type': 'text/event-stream'},
              );
            });
          }
          if (sseAttempt == 2) {
            return MockClient.streaming((_, _) async {
              return http.StreamedResponse(
                sse2.stream,
                404,
                headers: {'content-type': 'text/plain'},
              );
            });
          }
          return MockClient.streaming((_, _) async {
            return http.StreamedResponse(
              sse3.stream,
              200,
              headers: {'content-type': 'text/event-stream'},
            );
          });
        },
      );
      addTearDown(() {
        ctrl.dispose();
        unawaited(sse2.close());
        unawaited(sse3.close());
        fakePlayer.fakeStreams.close();
      });

      await ctrl.initializeIfEnabled(
        startPosition: Duration.zero,
        holdControlledExternally: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      fakePlayer.emitPlaying(true);

      // Enter unscanned pause at 90s (scene detection owns the pause)
      fakePlayer.emitPosition(const Duration(seconds: 90));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ctrl.unscannedPauseActive, isTrue);
      expect(fakePlayer.playingState, isFalse);

      // Wait for SSE reconnect (1s backoff) -> hits 404 -> recreates s-2 with coverage -> auto-resumes!
      await Future<void>.delayed(const Duration(milliseconds: 1150));
      expect(sessionCount, 2);
      expect(fakePlayer.playingState, isTrue);
      expect(ctrl.unscannedPauseActive, isFalse);

      // Manual pause followed by 404 seek recreation must NOT auto-resume playback
      fakePlayer.emitPlaying(false);
      ctrl.notifySeek(const Duration(seconds: 95));
      await Future<void>.delayed(const Duration(milliseconds: 450));
      expect(sessionCount, 3);
      expect(fakePlayer.playingState, isFalse);
    });

    test('404 during recap pause resumes playback when recreated session is ready', () async {
      final fakePlayer = _FakePlayer()
        ..posState = const Duration(seconds: 10)
        ..durationState = const Duration(minutes: 5)
        ..playingState = true;
      var sessionCount = 0;
      final sse1 = StreamController<List<int>>.broadcast();
      final sse2 = StreamController<List<int>>.broadcast();
      var sseAttempt = 0;

      final ctrl = VeilModeSceneController(
        sidecarUrl: 'https://scene.example.com',
        plexToken: 'tok',
        ratingKey: '404-recap',
        player: fakePlayer,
        initiallyEnabled: true,
        initialShowGateStatus: false,
        initialPauseForRecap: true,
        initialPauseOnUnscanned: true,
        httpClient: MockClient((req) async {
          if (req.url.path == '/v1/scene/session') {
            sessionCount += 1;
            return http.Response(
              jsonEncode({
                'sessionId': 's-recap-$sessionCount',
                'openingGateReady': true,
                'gateSkipped': false,
                'ranges': sessionCount == 1
                    ? [
                        {
                          'rangeId': 'r-recap',
                          'category': 'sexual_activity',
                          'startMs': 10_000,
                          'endMs': 20_000,
                          'rawStartMs': 10_000,
                          'rawEndMs': 20_000,
                          'recap': 'They talk briefly.',
                        },
                      ]
                    : [],
                'coveredRanges': [
                  {'startMs': 0, 'endMs': 300_000},
                ],
                'failedRanges': [],
              }),
              200,
            );
          }
          if (req.url.path.endsWith('/progress')) {
            return http.Response('{"error":"NOT_FOUND"}', 404);
          }
          return http.Response('{"ok":true}', 200);
        }),
        sseClientFactory: () {
          sseAttempt += 1;
          final s = sseAttempt == 1 ? sse1 : sse2;
          return MockClient.streaming(
            (_, _) async => http.StreamedResponse(
              s.stream,
              200,
              headers: {'content-type': 'text/event-stream'},
            ),
          );
        },
      );
      addTearDown(() {
        ctrl.dispose();
        unawaited(sse1.close());
        unawaited(sse2.close());
        fakePlayer.fakeStreams.close();
      });

      await ctrl.initializeIfEnabled(startPosition: const Duration(seconds: 10));
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(sessionCount, 2);
      expect(fakePlayer.playingState, isTrue);
    });

    test('disabling scene detection during unscanned pause resumes playback and Part 1 skip clamps to partDuration', () async {
      final fakePlayer = _FakePlayer()
        ..posState = Duration.zero
        ..durationState = const Duration(minutes: 120)
        ..playingState = true;
      final sse = StreamController<List<int>>.broadcast();

      final ctrl = VeilModeSceneController(
        sidecarUrl: 'https://scene.example.com',
        plexToken: 'tok',
        ratingKey: 'part1-clamp',
        partOffset: Duration.zero,
        partDuration: const Duration(minutes: 60),
        player: fakePlayer,
        initiallyEnabled: true,
        initialShowGateStatus: false,
        initialPauseOnUnscanned: true,
        initialPauseForRecap: false,
        httpClient: MockClient((req) async {
          if (req.url.path == '/v1/scene/session') {
            return http.Response(
              jsonEncode({
                'sessionId': 's-p1',
                'openingGateReady': true,
                'gateSkipped': false,
                'ranges': [
                  {
                    'rangeId': 'r-end-p1',
                    'category': 'sexual_activity',
                    'startMs': 3_590_000,
                    'endMs': 3_600_000,
                    'rawStartMs': 3_590_000,
                    'rawEndMs': 3_600_000,
                    'recap': 'End of part 1.',
                  },
                ],
                'coveredRanges': [
                  {'startMs': 0, 'endMs': 300_000},
                  {'startMs': 3_540_000, 'endMs': 3_600_000},
                ],
                'failedRanges': [],
              }),
              200,
            );
          }
          return http.Response('{"ok":true}', 200);
        }),
        sseClientFactory: () => MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            sse.stream,
            200,
            headers: {'content-type': 'text/event-stream'},
          ),
        ),
      );
      addTearDown(() {
        ctrl.dispose();
        unawaited(sse.close());
        fakePlayer.fakeStreams.close();
      });

      await ctrl.initializeIfEnabled(
        startPosition: Duration.zero,
        holdControlledExternally: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      fakePlayer.emitPlaying(true);

      // Pause on unscanned region at 10m, then disable scene detection -> must resume playback!
      fakePlayer.emitPosition(const Duration(minutes: 10));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ctrl.unscannedPauseActive, isTrue);
      expect(fakePlayer.playingState, isFalse);

      await ctrl.setEnabled(false);
      expect(fakePlayer.playingState, isTrue);

      // Re-enable and jump to end-of-Part-1 scene -> seek clamps to 60:00 (not 60:00.250)
      await ctrl.setEnabled(true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      fakePlayer.emitPosition(const Duration(milliseconds: 3_592_000));
      await Future<void>.delayed(const Duration(milliseconds: 650));
      expect(fakePlayer.seekCalls, contains(const Duration(milliseconds: 3_600_000)));
      expect(fakePlayer.seekCalls, isNot(contains(const Duration(milliseconds: 3_600_250))));
    });
  });

  group('VeilModeGateInfo exposure', () {
    test('parses gate info from session start, SSE opening_gate_ready, PATCH settings, and resets on stop', () async {
      final sse = StreamController<List<int>>.broadcast();
      final sseOpened = Completer<void>();
      final fakePlayer = _FakePlayer()..posState = Duration.zero;
      final ctrl = VeilModeSceneController(
        sidecarUrl: 'https://scene.example.com',
        plexToken: 'tok',
        ratingKey: '99',
        player: fakePlayer,
        initiallyEnabled: true,
        initialSkipSex: true,
        initialNudityMode: 'off',
        httpClient: MockClient((request) async {
          if (request.url.path == '/v1/scene/session') {
            return http.Response(
              jsonEncode({
                'sessionId': 's-gate-info',
                'openingGateReady': true,
                'gateSkipped': true,
                'gateReason': 'No sexual activity expected',
                'gate': {
                  'sexRisk': 'none',
                  'nudityRisk': 'medium',
                  'confidence': 'high',
                  'scanSex': false,
                  'scanNudity': true,
                  'reason': 'No sexual activity expected',
                },
                'ranges': [],
                'coveredRanges': [
                  {'startMs': 0, 'endMs': 600000},
                ],
                'failedRanges': [],
              }),
              200,
            );
          }
          if (request.url.path.endsWith('/settings')) {
            return http.Response(
              jsonEncode({
                'ok': true,
                'ranges': [],
                'gateSkipped': false,
                'gatePending': false,
                'gateReason': 'Nudity risk requires scanning',
                'gate': {
                  'sexRisk': 'none',
                  'nudityRisk': 'high',
                  'confidence': 'medium',
                  'scanSex': false,
                  'scanNudity': true,
                  'reason': 'Nudity risk requires scanning',
                },
                'coveredRanges': [],
                'failedRanges': [],
              }),
              200,
            );
          }
          return http.Response('{"ok":true}', 200);
        }),
        sseClientFactory: () => MockClient.streaming(
          (_, _) async {
            if (!sseOpened.isCompleted) sseOpened.complete();
            return http.StreamedResponse(
              sse.stream,
              200,
              headers: {'content-type': 'text/event-stream'},
            );
          },
        ),
      );
      addTearDown(() {
        ctrl.dispose();
        unawaited(sse.close());
        fakePlayer.fakeStreams.close();
      });

      await ctrl.initializeIfEnabled(startPosition: Duration.zero);
      expect(ctrl.gateDecisionLabel, 'Clean (Skipped)');
      expect(ctrl.gateInfo?.sexRisk, 'none');
      expect(ctrl.gateInfo?.nudityRisk, 'medium');
      expect(ctrl.gateInfo?.confidence, 'high');
      expect(
        ctrl.gateLevelsSubtitle,
        'Sexual: None · Nudity: Medium · High conf.\nNo sexual activity expected',
      );

      // Enabling nudity via PATCH updates gate info and switches decision to Scanning
      await ctrl.setNudityMode('all');
      expect(ctrl.gateDecisionLabel, 'Scanning');
      expect(ctrl.gateInfo?.nudityRisk, 'high');
      expect(
        ctrl.gateLevelsSubtitle,
        'Sexual: None · Nudity: High · Medium conf.\nNudity risk requires scanning',
      );

      // Wait for SSE stream subscription to attach before pushing opening_gate_ready
      await sseOpened.future;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      sse.add(utf8.encode(
        'event: opening_gate_ready\n'
        'data: {"generation":1,"gateSkipped":false,"gateReason":"Updated via SSE","gate":{"sexRisk":"low","nudityRisk":"high","confidence":"high","scanSex":true,"scanNudity":true,"reason":"Updated via SSE"},"coveredRanges":[],"failedRanges":[]}\n\n',
      ));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(ctrl.gateInfo?.sexRisk, 'low');
      expect(ctrl.gateInfo?.confidence, 'high');
      expect(
        ctrl.gateLevelsSubtitle,
        'Sexual: Low · Nudity: High · High conf.\nUpdated via SSE',
      );

      // Disabling clears cached gate info and reason
      await ctrl.setEnabled(false);
      expect(ctrl.gateInfo, isNull);
      expect(ctrl.gateReason, isNull);
    });

    test('shows Bypassed decision label when bypassGate is active', () async {
      final sse = StreamController<List<int>>.broadcast();
      final fakePlayer = _FakePlayer()..posState = Duration.zero;
      final ctrl = VeilModeSceneController(
        sidecarUrl: 'https://scene.example.com',
        plexToken: 'tok',
        ratingKey: '100',
        player: fakePlayer,
        initiallyEnabled: true,
        devModeEnabled: true,
        initialBypassGate: true,
        httpClient: MockClient((request) async {
          if (request.url.path == '/v1/scene/session') {
            return http.Response(
              jsonEncode({
                'sessionId': 's-bypass',
                'openingGateReady': true,
                'gateSkipped': false,
                'gateReason': 'Bypassed by developer option',
                'ranges': [],
                'coveredRanges': [],
                'failedRanges': [],
              }),
              200,
            );
          }
          return http.Response('{"ok":true}', 200);
        }),
        sseClientFactory: () => MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            sse.stream,
            200,
            headers: {'content-type': 'text/event-stream'},
          ),
        ),
      );
      addTearDown(() {
        ctrl.dispose();
        unawaited(sse.close());
        fakePlayer.fakeStreams.close();
      });

      await ctrl.initializeIfEnabled(startPosition: Duration.zero);
      expect(ctrl.gateDecisionLabel, 'Bypassed');
      expect(ctrl.gateLevelsSubtitle, 'Bypassed by developer option');
    });
  });
}
