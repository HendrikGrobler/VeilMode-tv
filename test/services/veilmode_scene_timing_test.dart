import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/services/veilmode_scene_service.dart';

VeilModeSceneRange _range(
  String id,
  int startMs,
  int endMs, {
  String category = 'sexual_activity',
  String? recap,
}) {
  return VeilModeSceneRange(
    rangeId: id,
    category: category,
    startMs: startMs,
    endMs: endMs,
    rawStartMs: startMs,
    rawEndMs: endMs,
    recap: recap,
  );
}

void main() {
  group('evaluateScenePosition timing edge cases', () {
    test('default 3s countdown boundary ticks', () {
      final ranges = [_range('r1', 60_000, 90_000)];

      expect(
        evaluateScenePosition(
          ranges: ranges,
          posMs: 56_999,
          leadWarningSec: 3,
          autoSkipEnabled: true,
          skippedRangeIds: const {},
          recapPauseActive: false,
        ).kind,
        VeilModeSceneTickActionKind.none,
      );

      final at3000 = evaluateScenePosition(
        ranges: ranges,
        posMs: 57_000,
        leadWarningSec: 3,
        autoSkipEnabled: true,
        skippedRangeIds: const {},
        recapPauseActive: false,
      );
      expect(at3000.kind, VeilModeSceneTickActionKind.warnUpcoming);
      expect(at3000.warningRemainingSec, 3);
      expect(at3000.warningTotalSec, 3);

      final at2001 = evaluateScenePosition(
        ranges: ranges,
        posMs: 57_999,
        leadWarningSec: 3,
        autoSkipEnabled: true,
        skippedRangeIds: const {},
        recapPauseActive: false,
      );
      expect(at2001.warningRemainingSec, 3);

      final at2000 = evaluateScenePosition(
        ranges: ranges,
        posMs: 58_000,
        leadWarningSec: 3,
        autoSkipEnabled: true,
        skippedRangeIds: const {},
        recapPauseActive: false,
      );
      expect(at2000.warningRemainingSec, 2);

      final at100 = evaluateScenePosition(
        ranges: ranges,
        posMs: 59_900,
        leadWarningSec: 3,
        autoSkipEnabled: true,
        skippedRangeIds: const {},
        recapPauseActive: false,
      );
      expect(at100.warningRemainingSec, 1);

      final atEnter = evaluateScenePosition(
        ranges: ranges,
        posMs: 60_000,
        leadWarningSec: 3,
        autoSkipEnabled: true,
        skippedRangeIds: const {},
        recapPauseActive: false,
      );
      expect(atEnter.kind, VeilModeSceneTickActionKind.enterRange);
      expect(atEnter.range?.rangeId, 'r1');
    });

    test('leadWarningSec = 0 disables incoming warnings completely', () {
      final ranges = [_range('r1', 60_000, 90_000)];
      final res = evaluateScenePosition(
        ranges: ranges,
        posMs: 59_500,
        leadWarningSec: 0,
        autoSkipEnabled: true,
        skippedRangeIds: const {},
        recapPauseActive: false,
      );
      expect(res.kind, VeilModeSceneTickActionKind.none);
    });

    test('opening-scene warning clamps totalSec to available lead time', () {
      final ranges = [_range('open', 2_000, 15_000)];
      final atStart = evaluateScenePosition(
        ranges: ranges,
        posMs: 0,
        leadWarningSec: 3,
        autoSkipEnabled: true,
        skippedRangeIds: const {},
        recapPauseActive: false,
      );
      expect(atStart.kind, VeilModeSceneTickActionKind.warnUpcoming);
      expect(atStart.warningRemainingSec, 2);
      expect(atStart.warningTotalSec, 2);

      final atEnter = evaluateScenePosition(
        ranges: ranges,
        posMs: 2_000,
        leadWarningSec: 3,
        autoSkipEnabled: true,
        skippedRangeIds: const {},
        recapPauseActive: false,
      );
      expect(atEnter.kind, VeilModeSceneTickActionKind.enterRange);
    });

    test('back-to-back unbridged scenes suppress warning during recap pause then warn on resume', () {
      final ranges = [
        _range('first', 600_000, 620_000, recap: 'First summary.'),
        _range('second', 622_000, 640_000),
      ];

      final whilePaused = evaluateScenePosition(
        ranges: ranges,
        posMs: 620_250,
        leadWarningSec: 3,
        autoSkipEnabled: true,
        skippedRangeIds: const {'first'},
        recapPauseActive: true,
      );
      expect(whilePaused.kind, VeilModeSceneTickActionKind.none);

      final afterResume = evaluateScenePosition(
        ranges: ranges,
        posMs: 620_250,
        leadWarningSec: 3,
        autoSkipEnabled: true,
        skippedRangeIds: const {'first'},
        recapPauseActive: false,
      );
      expect(afterResume.kind, VeilModeSceneTickActionKind.warnUpcoming);
      expect(afterResume.range?.rangeId, 'second');
      expect(afterResume.warningRemainingSec, 2);
      expect(afterResume.warningTotalSec, 3);
    });

    test('live range expansion backward transitions warning directly to enterRange', () {
      final beforeMerge = [_range('x', 18 * 60_000, 18 * 60_000 + 9_000)];
      final warn = evaluateScenePosition(
        ranges: beforeMerge,
        posMs: 17 * 60_000 + 58_000,
        leadWarningSec: 3,
        autoSkipEnabled: true,
        skippedRangeIds: const {},
        recapPauseActive: false,
      );
      expect(warn.kind, VeilModeSceneTickActionKind.warnUpcoming);

      // Connected K or padding moved start backward past playhead
      final afterMerge = [_range('kx', 17 * 60_000 + 27_000, 18 * 60_000 + 9_000)];
      final enter = evaluateScenePosition(
        ranges: afterMerge,
        posMs: 17 * 60_000 + 58_000,
        leadWarningSec: 3,
        autoSkipEnabled: true,
        skippedRangeIds: const {},
        recapPauseActive: false,
      );
      expect(enter.kind, VeilModeSceneTickActionKind.enterRange);
      expect(enter.range?.rangeId, 'kx');
    });

    test('live range shift forward or removal clears warning immediately', () {
      final shifted = [_range('x', 18 * 60_000 + 10_000, 18 * 60_000 + 20_000)];
      expect(
        evaluateScenePosition(
          ranges: shifted,
          posMs: 17 * 60_000 + 58_000,
          leadWarningSec: 3,
          autoSkipEnabled: true,
          skippedRangeIds: const {},
          recapPauseActive: false,
        ).kind,
        VeilModeSceneTickActionKind.none,
      );

      expect(
        evaluateScenePosition(
          ranges: const [],
          posMs: 17 * 60_000 + 58_000,
          leadWarningSec: 3,
          autoSkipEnabled: true,
          skippedRangeIds: const {},
          recapPauseActive: false,
        ).kind,
        VeilModeSceneTickActionKind.none,
      );
    });

    test('already-skipped range is ignored in auto-skip mode but still enters in preview mode', () {
      final ranges = [_range('r1', 60_000, 90_000)];

      expect(
        evaluateScenePosition(
          ranges: ranges,
          posMs: 58_000,
          leadWarningSec: 3,
          autoSkipEnabled: true,
          skippedRangeIds: const {'r1'},
          recapPauseActive: false,
        ).kind,
        VeilModeSceneTickActionKind.none,
      );

      expect(
        evaluateScenePosition(
          ranges: ranges,
          posMs: 65_000,
          leadWarningSec: 3,
          autoSkipEnabled: true,
          skippedRangeIds: const {'r1'},
          recapPauseActive: false,
        ).kind,
        VeilModeSceneTickActionKind.none,
      );

      expect(
        evaluateScenePosition(
          ranges: ranges,
          posMs: 65_000,
          leadWarningSec: 3,
          autoSkipEnabled: false,
          skippedRangeIds: const {'r1'},
          recapPauseActive: false,
        ).kind,
        VeilModeSceneTickActionKind.enterRange,
      );
    });

    test('computeRecapPauseSeconds scales by word count and duration mode', () {
      const medium =
          'Reacher and Roscoe talk about the case and decide to investigate the warehouse.';
      final long = List<String>.filled(40, 'word').join(' ');

      expect(VeilModeSceneController.computeRecapPauseSeconds('Short.', durationMode: 'brief'), 2);
      expect(VeilModeSceneController.computeRecapPauseSeconds(medium, durationMode: 'brief'), 4);
      expect(VeilModeSceneController.computeRecapPauseSeconds(long, durationMode: 'brief'), 6);

      expect(VeilModeSceneController.computeRecapPauseSeconds('Short.'), 3);
      expect(VeilModeSceneController.computeRecapPauseSeconds(medium), 5);
      expect(VeilModeSceneController.computeRecapPauseSeconds(long), 8);

      expect(VeilModeSceneController.computeRecapPauseSeconds('Short.', durationMode: 'extended'), 5);
      expect(VeilModeSceneController.computeRecapPauseSeconds(medium, durationMode: 'extended'), 7);
      expect(VeilModeSceneController.computeRecapPauseSeconds(long, durationMode: 'extended'), 12);

      // Unknown mode falls back to standard
      expect(VeilModeSceneController.computeRecapPauseSeconds(medium, durationMode: 'unknown'), 5);
    });

    test('computeSceneCountdownSec matches warning countdown across boundaries', () {
      final ranges = [_range('r1', 60_000, 90_000)];
      for (final posMs in [57_000, 57_001, 57_999, 58_000, 58_500, 59_900]) {
        final eval = evaluateScenePosition(
          ranges: ranges,
          posMs: posMs,
          leadWarningSec: 3,
          autoSkipEnabled: true,
          skippedRangeIds: const {},
          recapPauseActive: false,
        );
        expect(eval.kind, VeilModeSceneTickActionKind.warnUpcoming);
        expect(computeSceneCountdownSec(ranges.first.startMs, posMs), eval.warningRemainingSec);
      }
      expect(computeSceneCountdownSec(60_000, 60_000), 0);
    });

    test('padded range warns and enters relative to padded startMs', () {
      // Raw scene [17:27, 18:09] padded by 2s -> [17:25, 18:11]
      const m = 60_000;
      final ranges = [
        VeilModeSceneRange(
          rangeId: 'reacher-pad',
          category: 'sexual_activity',
          startMs: 17 * m + 25_000,
          endMs: 18 * m + 11_000,
          rawStartMs: 17 * m + 27_000,
          rawEndMs: 18 * m + 9_000,
        ),
      ];

      expect(
        evaluateScenePosition(
          ranges: ranges,
          posMs: 17 * m + 21_999,
          leadWarningSec: 3,
          autoSkipEnabled: true,
          skippedRangeIds: const {},
          recapPauseActive: false,
        ).kind,
        VeilModeSceneTickActionKind.none,
      );

      final at1722 = evaluateScenePosition(
        ranges: ranges,
        posMs: 17 * m + 22_000,
        leadWarningSec: 3,
        autoSkipEnabled: true,
        skippedRangeIds: const {},
        recapPauseActive: false,
      );
      expect(at1722.kind, VeilModeSceneTickActionKind.warnUpcoming);
      expect(at1722.warningRemainingSec, 3);

      final at1723 = evaluateScenePosition(
        ranges: ranges,
        posMs: 17 * m + 23_000,
        leadWarningSec: 3,
        autoSkipEnabled: true,
        skippedRangeIds: const {},
        recapPauseActive: false,
      );
      expect(at1723.warningRemainingSec, 2);

      final at1724 = evaluateScenePosition(
        ranges: ranges,
        posMs: 17 * m + 24_000,
        leadWarningSec: 3,
        autoSkipEnabled: true,
        skippedRangeIds: const {},
        recapPauseActive: false,
      );
      expect(at1724.warningRemainingSec, 1);

      final at1725 = evaluateScenePosition(
        ranges: ranges,
        posMs: 17 * m + 25_000,
        leadWarningSec: 3,
        autoSkipEnabled: true,
        skippedRangeIds: const {},
        recapPauseActive: false,
      );
      expect(at1725.kind, VeilModeSceneTickActionKind.enterRange);
      expect(at1725.range?.rangeId, 'reacher-pad');
    });

    test('resolveSceneRecapText always returns a plain bridge line when empty', () {
      expect(resolveSceneRecapText('Akemi and Takayoshi are intimate.', 'sexual_activity'),
          'Akemi and Takayoshi are intimate.');
      expect(resolveSceneRecapText('  ', 'sexual_activity'), 'Intimate scene skipped.');
      expect(resolveSceneRecapText(null, 'sexual_activity'), 'Intimate scene skipped.');
      expect(resolveSceneRecapText('', 'nudity'), 'Brief nudity skipped.');
      expect(resolveSceneRecapText(null, 'nudity'), 'Brief nudity skipped.');
    });

    test('preSkipLeadMs starts auto-skip transition early before startMs, not in preview mode', () {
      final ranges = [_range('r1', 60_000, 90_000)];

      final at59499 = evaluateScenePosition(
        ranges: ranges,
        posMs: 59_499,
        leadWarningSec: 3,
        autoSkipEnabled: true,
        skippedRangeIds: const {},
        recapPauseActive: false,
        preSkipLeadMs: 500,
      );
      expect(at59499.kind, VeilModeSceneTickActionKind.warnUpcoming);

      final at59500 = evaluateScenePosition(
        ranges: ranges,
        posMs: 59_500,
        leadWarningSec: 3,
        autoSkipEnabled: true,
        skippedRangeIds: const {},
        recapPauseActive: false,
        preSkipLeadMs: 500,
      );
      expect(at59500.kind, VeilModeSceneTickActionKind.enterRange);
      expect(at59500.range?.rangeId, 'r1');

      final previewAt59700 = evaluateScenePosition(
        ranges: ranges,
        posMs: 59_700,
        leadWarningSec: 3,
        autoSkipEnabled: false,
        skippedRangeIds: const {},
        recapPauseActive: false,
        preSkipLeadMs: 500,
      );
      expect(previewAt59700.kind, VeilModeSceneTickActionKind.warnUpcoming);
    });

    test('playback-rate helpers scale pre-skip lead and fade wall duration', () {
      expect(computePreSkipLeadMediaMs(0.5), 250);
      expect(computePreSkipLeadMediaMs(1.0), 500);
      expect(computePreSkipLeadMediaMs(1.5), 750);
      expect(computePreSkipLeadMediaMs(2.0), 1000);
      expect(computePreSkipLeadMediaMs(0.0), 500);
      expect(computePreSkipLeadMediaMs(double.nan), 500);

      expect(computeAutoSkipFadeWallMs(remainingMediaMs: 400, playbackRate: 1.0), 400);
      expect(computeAutoSkipFadeWallMs(remainingMediaMs: 400, playbackRate: 2.0), 200);
      expect(computeAutoSkipFadeWallMs(remainingMediaMs: 900, playbackRate: 2.0), 420);
      expect(computeAutoSkipFadeWallMs(remainingMediaMs: 200, playbackRate: 0.5), 400);
      expect(computeAutoSkipFadeWallMs(remainingMediaMs: 0, playbackRate: 2.0), 0);
    });

    test('formatSceneDuration, category labels, and skip detail lines stay friendly and avoid internal codes', () {
      expect(formatSceneDuration(42_000), '42s');
      expect(formatSceneDuration(60_000), '1 min');
      expect(formatSceneDuration(180_000), '3 min');
      expect(formatSceneDuration(135_000), '2m 15s');
      expect(formatSceneDuration(3_900_000), '1h 5m');

      final legacy = VeilModeSceneRange.fromJson({
        'rangeId': 'leg-1',
        'category': 'sexual_activity',
        'startMs': 0,
        'endMs': 42_000,
      });
      expect(legacy.sceneCount, 1);
      expect(legacy.hasLeadIn, isFalse);
      expect(legacy.hasAftermath, isFalse);
      expect(formatSceneCategoryLabel(legacy), 'Sexual Activity');
      expect(formatSkipDetailLine(legacy), 'Skipped 42s');

      final merged = VeilModeSceneRange.fromJson({
        'rangeId': 'm-1',
        'category': 'sexual_activity',
        'categories': ['sexual_activity', 'nudity'],
        'startMs': 60_000,
        'endMs': 240_000,
        'sceneCount': 2,
        'hasLeadIn': true,
        'hasAftermath': true,
      });
      expect(formatSceneCategoryLabel(merged), 'Sexual Activity & Nudity');
      final line = formatSkipDetailLine(merged);
      expect(line, 'Skipped 3 min · 2 merged scenes · includes lead-in & aftermath');
      expect(line.contains(' K'), isFalse);
      expect(line.contains('(K)'), isFalse);

      expect(
        formatSkipDetailLine(
          const VeilModeSceneRange(
            rangeId: 'li',
            category: 'sexual_activity',
            startMs: 0,
            endMs: 60_000,
            rawStartMs: 0,
            rawEndMs: 60_000,
            hasLeadIn: true,
          ),
        ),
        'Skipped 1 min · includes lead-in',
      );
      expect(
        formatSkipDetailLine(
          const VeilModeSceneRange(
            rangeId: 'af',
            category: 'nudity',
            startMs: 0,
            endMs: 135_000,
            rawStartMs: 0,
            rawEndMs: 135_000,
            hasAftermath: true,
          ),
        ),
        'Skipped 2m 15s · includes aftermath',
      );
    });

    test('computeSeekSettleDelayMs maps quick, standard, relaxed, and unknown fallback', () {
      expect(computeSeekSettleDelayMs('quick'), 600);
      expect(computeSeekSettleDelayMs('standard'), 1200);
      expect(computeSeekSettleDelayMs('relaxed'), 2000);
      expect(computeSeekSettleDelayMs('unknown'), 1200);
    });

    test('computeSteadyCoverageLeadMs scales by playback rate and clamps to [500, 4000]', () {
      expect(computeSteadyCoverageLeadMs(1.0), 1000);
      expect(computeSteadyCoverageLeadMs(2.0), 2000);
      expect(computeSteadyCoverageLeadMs(0.5), 500);
      expect(computeSteadyCoverageLeadMs(0.25), 500);
      expect(computeSteadyCoverageLeadMs(5.0), 4000);
      expect(computeSteadyCoverageLeadMs(double.nan), 1000);
    });

    test('evaluateCoverageAtPosition handles telemetry, steady lead, resume hysteresis, and failures', () {
      const covered = [VeilModeCoverageSpan(startMs: 0, endMs: 60_000)];
      const failed = [VeilModeCoverageSpan(startMs: 60_000, endMs: 120_000)];

      // Legacy sidecar without coverage telemetry always reports covered
      expect(
        evaluateCoverageAtPosition(
          posMs: 5000,
          durationMs: 300_000,
          coveredRanges: const [],
          failedRanges: const [],
          gateSkipped: false,
          hasCoverageTelemetry: false,
          isUnscannedPaused: false,
        ),
        VeilModeCoverageStatus.covered,
      );

      // Gate-skipped session always reports covered
      expect(
        evaluateCoverageAtPosition(
          posMs: 250_000,
          durationMs: 300_000,
          coveredRanges: const [],
          failedRanges: const [],
          gateSkipped: true,
          hasCoverageTelemetry: true,
          isUnscannedPaused: false,
        ),
        VeilModeCoverageStatus.covered,
      );

      // Inside covered range without steady lead
      expect(
        evaluateCoverageAtPosition(
          posMs: 59_500,
          durationMs: 300_000,
          coveredRanges: covered,
          failedRanges: const [],
          gateSkipped: false,
          hasCoverageTelemetry: true,
          isUnscannedPaused: false,
        ),
        VeilModeCoverageStatus.covered,
      );

      // Steady 1s lead catches uncovered boundary
      expect(
        evaluateCoverageAtPosition(
          posMs: 59_500,
          durationMs: 300_000,
          coveredRanges: covered,
          failedRanges: const [],
          gateSkipped: false,
          hasCoverageTelemetry: true,
          isUnscannedPaused: false,
          checkSteadyLead: true,
        ),
        VeilModeCoverageStatus.unscannedPending,
      );

      // Steady lead does NOT prematurely pause before a known failed window
      expect(
        evaluateCoverageAtPosition(
          posMs: 59_500,
          durationMs: 300_000,
          coveredRanges: covered,
          failedRanges: failed,
          gateSkipped: false,
          hasCoverageTelemetry: true,
          isUnscannedPaused: false,
          checkSteadyLead: true,
        ),
        VeilModeCoverageStatus.covered,
      );

      // Inside failed window reports unscannedFailed
      expect(
        evaluateCoverageAtPosition(
          posMs: 65_000,
          durationMs: 300_000,
          coveredRanges: covered,
          failedRanges: failed,
          gateSkipped: false,
          hasCoverageTelemetry: true,
          isUnscannedPaused: false,
        ),
        VeilModeCoverageStatus.unscannedFailed,
      );

      // Paused resume hysteresis requires 15s runway ahead
      expect(
        evaluateCoverageAtPosition(
          posMs: 50_000,
          durationMs: 300_000,
          coveredRanges: covered,
          failedRanges: const [],
          gateSkipped: false,
          hasCoverageTelemetry: true,
          isUnscannedPaused: true,
        ),
        VeilModeCoverageStatus.unscannedPending,
      );
      expect(
        evaluateCoverageAtPosition(
          posMs: 45_000,
          durationMs: 300_000,
          coveredRanges: covered,
          failedRanges: const [],
          gateSkipped: false,
          hasCoverageTelemetry: true,
          isUnscannedPaused: true,
        ),
        VeilModeCoverageStatus.covered,
      );

      // Future failed window clamps resume target so playback does not stall forever
      expect(
        evaluateCoverageAtPosition(
          posMs: 50_000,
          durationMs: 300_000,
          coveredRanges: covered,
          failedRanges: failed,
          gateSkipped: false,
          hasCoverageTelemetry: true,
          isUnscannedPaused: true,
        ),
        VeilModeCoverageStatus.covered,
      );

      // End-of-video tolerance
      expect(
        evaluateCoverageAtPosition(
          posMs: 299_600,
          durationMs: 300_000,
          coveredRanges: covered,
          failedRanges: const [],
          gateSkipped: false,
          hasCoverageTelemetry: true,
          isUnscannedPaused: true,
        ),
        VeilModeCoverageStatus.covered,
      );
    });
  });
}
