import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:plezy/mpv/mpv.dart';
import 'package:plezy/services/famvid_filter_service.dart';
import 'package:plezy/services/veilmode_report_service.dart';
import 'package:plezy/services/veilmode_scene_service.dart';

class _FakePlayerStreams implements PlayerStreams {
  final StreamController<Duration> positionCtrl = StreamController<Duration>.broadcast();
  final StreamController<bool> playingCtrl = StreamController<bool>.broadcast();

  @override
  Stream<Duration> get position => positionCtrl.stream;

  @override
  Stream<bool> get playing => playingCtrl.stream;

  void close() {
    unawaited(positionCtrl.close());
    unawaited(playingCtrl.close());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayer implements Player {
  final _FakePlayerStreams fakeStreams = _FakePlayerStreams();
  bool playingState = true;
  double volumeState = 100.0;
  Duration posState = const Duration(minutes: 3);
  Duration durationState = const Duration(minutes: 30);

  @override
  String get playerType => 'exoplayer';

  @override
  PlayerState get state => PlayerState(
        playing: playingState,
        volume: volumeState,
        position: posState,
        duration: durationState,
      );

  @override
  PlayerStreams get streams => fakeStreams;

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
  }

  @override
  Future<void> seek(Duration position) async {
    posState = position;
  }

  @override
  Future<void> setAudioFilterConfig({
    required bool enabled,
    bool centerChannelOnly = false,
    String subtitleMaskMode = 'fixed',
  }) async {}

  @override
  Future<void> setMuteWindows(List<AudioMuteWindow> windows) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('submitReport posts full scene + filter context and auth headers', () async {
    final player = _FakePlayer();
    final sseCtrl = StreamController<List<int>>.broadcast();
    Map<String, dynamic>? capturedBody;
    Map<String, String>? capturedHeaders;

    final sceneCtrl = VeilModeSceneController(
      sidecarUrl: 'https://sidecar.example.com/',
      plexToken: 'plex-tok',
      plexAccountToken: 'acct-tok',
      ratingKey: '555',
      player: player,
      initiallyEnabled: true,
      initialAutoSkipEnabled: true,
      initialPauseForRecap: false,
      initialPaddingSec: 3,
      httpClient: MockClient((req) async {
        if (req.url.path == '/v1/scene/session') {
          return http.Response(
            jsonEncode({
              'sessionId': 'scene-123',
              'openingGateReady': true,
              'gateSkipped': false,
              'ranges': [
                {
                  'rangeId': 'r1',
                  'category': 'sexual_activity',
                  'startMs': 180000,
                  'endMs': 200000,
                  'rawStartMs': 180000,
                  'rawEndMs': 200000,
                  'recap': 'Skipped scene.',
                },
              ],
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
    await sceneCtrl.initializeIfEnabled(startPosition: const Duration(minutes: 3));
    await Future<void>.delayed(const Duration(milliseconds: 120));

    final filterCtrl = FamvidFilterController(
      sidecarUrl: 'https://sidecar.example.com',
      plexToken: 'plex-tok',
      plexAccountToken: 'acct-tok',
      ratingKey: '555',
      profileId: 'family_default',
      player: player,
      httpClient: MockClient((_) async => http.Response('{"ok":true}', 200)),
    );

    final result = await VeilModeReportService.submitReport(
      category: VeilModeReportCategory.falseSkip,
      timeWindow: VeilModeReportTimeWindow.earlier,
      positionMs: 205000,
      ratingKey: '555',
      title: 'Example Show S01E02',
      sceneController: sceneCtrl,
      filterController: filterCtrl,
      httpClient: MockClient((req) async {
        expect(req.url.toString(), 'https://sidecar.example.com/v1/reports');
        capturedHeaders = req.headers;
        capturedBody = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(jsonEncode({'ok': true, 'id': 'rep-1'}), 201);
      }),
    );

    expect(result.ok, isTrue);
    expect(result.reportId, 'rep-1');
    expect(capturedHeaders?['X-Plex-Token'], 'plex-tok');
    expect(capturedHeaders?['X-Plex-Account-Token'], 'acct-tok');
    expect(capturedBody?['category'], 'false_skip');
    expect(capturedBody?['timeWindow'], 'earlier');
    expect(capturedBody?['positionMs'], 205000);
    expect(capturedBody?['sceneSessionId'], 'scene-123');
    final clientCtx = capturedBody?['clientContext'] as Map<String, dynamic>;
    final sceneCtx = clientCtx['scene'] as Map<String, dynamic>;
    expect(sceneCtx['paddingSec'], 3);
    expect((sceneCtx['lastSkippedRange'] as Map<String, dynamic>)['rangeId'], 'r1');
    final filterCtx = clientCtx['filter'] as Map<String, dynamic>;
    expect(filterCtx['profileId'], 'family_default');

    sceneCtrl.dispose();
    filterCtrl.dispose();
    await sseCtrl.close();
    player.fakeStreams.close();
  });

  test('submitReport works with filterController only and handles server errors', () async {
    final player = _FakePlayer();
    final filterCtrl = FamvidFilterController(
      sidecarUrl: 'https://sidecar.example.com',
      plexToken: 'plex-tok',
      ratingKey: '99',
      profileId: 'strict_kids',
      player: player,
      httpClient: MockClient((_) async => http.Response('{"ok":true}', 200)),
    );

    final failRes = await VeilModeReportService.submitReport(
      category: VeilModeReportCategory.missedProfanity,
      timeWindow: VeilModeReportTimeWindow.last30s,
      positionMs: 42000,
      filterController: filterCtrl,
      httpClient: MockClient((_) async => http.Response(
            jsonEncode({'error': 'FORBIDDEN', 'message': 'Not invited'}),
            403,
          )),
    );
    expect(failRes.ok, isFalse);
    expect(failRes.errorMessage, 'Not invited');

    final errRes = await VeilModeReportService.submitReport(
      category: VeilModeReportCategory.playbackOther,
      timeWindow: VeilModeReportTimeWindow.last60s,
      positionMs: 42000,
      filterController: filterCtrl,
      httpClient: MockClient((_) async => throw Exception('offline')),
    );
    expect(errRes.ok, isFalse);
    expect(errRes.errorMessage, contains('Could not reach'));

    filterCtrl.dispose();
    player.fakeStreams.close();
  });
}
