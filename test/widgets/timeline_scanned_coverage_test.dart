import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:plezy/media/media_source_info.dart';
import 'package:plezy/mpv/models.dart';
import 'package:plezy/services/veilmode_scene_service.dart';
import 'package:plezy/widgets/video_controls/painters/buffer_range_painter.dart';
import 'package:plezy/widgets/video_controls/widgets/timeline_slider.dart';
import 'package:plezy/widgets/video_controls/widgets/video_timeline_bar.dart';

import '../test_helpers/watch_together_fakes.dart';

void _emitSse(StreamController<List<int>> ctrl, String event, Map<String, dynamic> data) {
  ctrl.add(utf8.encode('event: $event\ndata: ${jsonEncode(data)}\n\n'));
}

void main() {
  group('BufferRangePainter scanned and failed coverage', () {
    test('shouldRepaint reacts to scannedRanges and failedRanges changes', () {
      const dur = Duration(minutes: 10);
      const buf = [BufferRange(start: Duration.zero, end: Duration(minutes: 2))];
      const scanA = [BufferRange(start: Duration.zero, end: Duration(minutes: 3))];
      const scanB = [BufferRange(start: Duration.zero, end: Duration(minutes: 4))];
      const failA = [BufferRange(start: Duration(minutes: 5), end: Duration(minutes: 6))];

      final base = BufferRangePainter(ranges: buf, scannedRanges: scanA, failedRanges: failA, duration: dur);
      final same = BufferRangePainter(ranges: buf, scannedRanges: scanA, failedRanges: failA, duration: dur);
      final scanChanged = BufferRangePainter(ranges: buf, scannedRanges: scanB, failedRanges: failA, duration: dur);
      final failChanged = BufferRangePainter(ranges: buf, scannedRanges: scanA, failedRanges: const [], duration: dur);

      expect(base.shouldRepaint(same), isFalse);
      expect(scanChanged.shouldRepaint(base), isTrue);
      expect(failChanged.shouldRepaint(base), isTrue);
    });

    test('paint handles chapters, overlapping ranges, and zero duration without throwing', () {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final painter = BufferRangePainter(
        ranges: const [BufferRange(start: Duration.zero, end: Duration(minutes: 4))],
        scannedRanges: const [
          BufferRange(start: Duration.zero, end: Duration(minutes: 3)),
          BufferRange(start: Duration(minutes: 6), end: Duration(minutes: 8)),
        ],
        failedRanges: const [BufferRange(start: Duration(minutes: 4), end: Duration(minutes: 5))],
        duration: const Duration(minutes: 10),
        chapters: [
          MediaChapter(id: 1, title: 'Ch 1', startTimeOffset: 0, endTimeOffset: 300000),
          MediaChapter(id: 2, title: 'Ch 2', startTimeOffset: 300000, endTimeOffset: 600000),
        ],
      );
      painter.paint(canvas, const Size(400, 24));
      recorder.endRecording().dispose();

      final zeroRecorder = ui.PictureRecorder();
      final zeroCanvas = Canvas(zeroRecorder);
      BufferRangePainter(
        ranges: const [],
        scannedRanges: const [BufferRange(start: Duration.zero, end: Duration(seconds: 30))],
        duration: Duration.zero,
      ).paint(zeroCanvas, const Size(400, 24));
      zeroRecorder.endRecording().dispose();
    });
  });

  group('SkipRangePainter', () {
    test('shouldRepaint reacts to skipRanges changes', () {
      const dur = Duration(hours: 2);
      const skipsA = [BufferRange(start: Duration(minutes: 10), end: Duration(minutes: 10, seconds: 5))];
      const skipsB = [BufferRange(start: Duration(minutes: 10), end: Duration(minutes: 11))];

      final base = SkipRangePainter(skipRanges: skipsA, duration: dur);
      final same = SkipRangePainter(skipRanges: skipsA, duration: dur);
      final changed = SkipRangePainter(skipRanges: skipsB, duration: dur);

      expect(base.shouldRepaint(same), isFalse);
      expect(changed.shouldRepaint(base), isTrue);
    });

    test('paint handles short 5s range in 2h movie, chapter splits, and zero duration', () {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      SkipRangePainter(
        skipRanges: const [
          BufferRange(start: Duration(minutes: 10), end: Duration(minutes: 10, seconds: 5)),
          BufferRange(start: Duration(minutes: 59, seconds: 50), end: Duration(minutes: 60, seconds: 10)),
        ],
        duration: const Duration(hours: 2),
        chapters: [
          MediaChapter(id: 1, title: 'Ch 1', startTimeOffset: 0, endTimeOffset: 3_600_000),
          MediaChapter(id: 2, title: 'Ch 2', startTimeOffset: 3_600_000, endTimeOffset: 7_200_000),
        ],
      ).paint(canvas, const Size(400, 24));
      recorder.endRecording().dispose();

      final zeroRecorder = ui.PictureRecorder();
      final zeroCanvas = Canvas(zeroRecorder);
      SkipRangePainter(
        skipRanges: const [BufferRange(start: Duration.zero, end: Duration(seconds: 5))],
        duration: Duration.zero,
      ).paint(zeroCanvas, const Size(400, 24));
      zeroRecorder.endRecording().dispose();
    });
  });

  group('VideoTimelineBar VeilMode coverage integration', () {
    Future<(VeilModeSceneController, StreamController<List<int>>, FakeSyncPlayer)> createSession(
      WidgetTester tester, {
      bool enabled = true,
      bool gateSkipped = false,
      bool includeCoverage = true,
      List<Map<String, dynamic>> initialRanges = const [],
    }) async {
      final player = FakeSyncPlayer(position: const Duration(seconds: 10), duration: const Duration(minutes: 10));
      final sse = StreamController<List<int>>.broadcast();
      final ctrl = VeilModeSceneController(
        sidecarUrl: 'https://scene.example.com',
        plexToken: 'tok',
        ratingKey: '42',
        player: player,
        initiallyEnabled: enabled,
        initialShowGateStatus: false,
        httpClient: MockClient((req) async {
          if (req.url.path == '/v1/scene/session') {
            return http.Response(
              jsonEncode({
                'sessionId': 's-bar',
                'openingGateReady': true,
                'gateSkipped': gateSkipped,
                'ranges': initialRanges,
                if (includeCoverage) ...{
                  'coveredRanges': [
                    {'startMs': 0, 'endMs': 60_000},
                  ],
                  'failedRanges': [],
                },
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
      if (enabled) {
        await tester.runAsync(() async {
          await ctrl.initializeIfEnabled(startPosition: Duration.zero);
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
      }
      return (ctrl, sse, player);
    }

    testWidgets('updates TimelineSlider scannedRanges and failedRanges live on coverage_update', (tester) async {
      final (ctrl, sse, player) = await createSession(tester);
      addTearDown(() async {
        ctrl.dispose();
        await sse.close();
        player.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              child: VideoTimelineBar(
                player: player,
                chapters: const [],
                chaptersLoaded: true,
                veilModeScene: ctrl,
                onSeek: (_) {},
                onSeekEnd: (_) {},
              ),
            ),
          ),
        ),
      );

      var slider = tester.widget<TimelineSlider>(find.byType(TimelineSlider));
      expect(slider.scannedRanges, const [BufferRange(start: Duration.zero, end: Duration(seconds: 60))]);
      expect(slider.failedRanges, isEmpty);

      await tester.runAsync(() async {
        _emitSse(sse, 'coverage_update', {
          'sessionId': 's-bar',
          'coveredRanges': [
            {'startMs': 0, 'endMs': 120_000},
          ],
          'failedRanges': [
            {'startMs': 120_000, 'endMs': 180_000},
          ],
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();

      slider = tester.widget<TimelineSlider>(find.byType(TimelineSlider));
      expect(slider.scannedRanges, const [BufferRange(start: Duration.zero, end: Duration(seconds: 120))]);
      expect(
        slider.failedRanges,
        const [BufferRange(start: Duration(seconds: 120), end: Duration(seconds: 180))],
      );
    });

    testWidgets('shows cached and live scene_update skipRanges even when coverage is unchanged', (tester) async {
      final (ctrl, sse, player) = await createSession(
        tester,
        initialRanges: [
          {
            'rangeId': 'cached-1',
            'category': 'sexual_activity',
            'startMs': 30_000,
            'endMs': 45_000,
            'rawStartMs': 30_000,
            'rawEndMs': 45_000,
          },
        ],
      );
      addTearDown(() async {
        ctrl.dispose();
        await sse.close();
        player.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              child: VideoTimelineBar(
                player: player,
                chapters: const [],
                chaptersLoaded: true,
                veilModeScene: ctrl,
                onSeek: (_) {},
                onSeekEnd: (_) {},
              ),
            ),
          ),
        ),
      );

      var slider = tester.widget<TimelineSlider>(find.byType(TimelineSlider));
      expect(
        slider.skipRanges,
        const [BufferRange(start: Duration(seconds: 30), end: Duration(seconds: 45))],
      );

      // Emit scene_update with NO coverage change -> must still notify and paint new skip range
      await tester.runAsync(() async {
        _emitSse(sse, 'scene_update', {
          'sessionId': 's-bar',
          'ranges': [
            {
              'rangeId': 'cached-1',
              'category': 'sexual_activity',
              'startMs': 30_000,
              'endMs': 45_000,
              'rawStartMs': 30_000,
              'rawEndMs': 45_000,
            },
            {
              'rangeId': 'live-2',
              'category': 'nudity',
              'startMs': 180_000,
              'endMs': 195_000,
              'rawStartMs': 180_000,
              'rawEndMs': 195_000,
            },
          ],
          'coveredRanges': [
            {'startMs': 0, 'endMs': 60_000},
          ],
          'failedRanges': [],
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();

      slider = tester.widget<TimelineSlider>(find.byType(TimelineSlider));
      expect(
        slider.skipRanges,
        const [
          BufferRange(start: Duration(seconds: 30), end: Duration(seconds: 45)),
          BufferRange(start: Duration(seconds: 180), end: Duration(seconds: 195)),
        ],
      );
    });

    testWidgets('passes empty coverage lists when disabled, gateSkipped, or no telemetry', (tester) async {
      for (final mode in ['disabled', 'gateSkipped', 'noTelemetry']) {
        final (ctrl, sse, player) = await createSession(
          tester,
          enabled: mode != 'disabled',
          gateSkipped: mode == 'gateSkipped',
          includeCoverage: mode != 'noTelemetry',
          initialRanges: [
            {
              'rangeId': 'r1',
              'category': 'sexual_activity',
              'startMs': 60_000,
              'endMs': 90_000,
              'rawStartMs': 60_000,
              'rawEndMs': 90_000,
            },
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 400,
                child: VideoTimelineBar(
                  key: ValueKey(mode),
                  player: player,
                  chapters: const [],
                  chaptersLoaded: true,
                  veilModeScene: ctrl,
                  onSeek: (_) {},
                  onSeekEnd: (_) {},
                ),
              ),
            ),
          ),
        );

        final slider = tester.widget<TimelineSlider>(find.byType(TimelineSlider));
        expect(slider.scannedRanges, isEmpty, reason: 'mode=$mode');
        expect(slider.failedRanges, isEmpty, reason: 'mode=$mode');
        if (mode == 'noTelemetry') {
          expect(
            slider.skipRanges,
            const [BufferRange(start: Duration(seconds: 60), end: Duration(seconds: 90))],
            reason: 'cached/detected skips should show even without coverage telemetry',
          );
        } else {
          expect(slider.skipRanges, isEmpty, reason: 'mode=$mode');
        }

        await tester.runAsync(() async {
          ctrl.dispose();
          await sse.close();
          player.dispose();
        });
      }
    });
  });
}
