import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../../../media/media_source_info.dart';
import '../../../mpv/models.dart';

const double _kTimelineTrackHeight = 8.0;
const double _kTimelineGapWidth = 4.0;
const double _kTimelineSkipMinWidthPx = 4.0;

List<(double, double)> _computeChapterSegments(double width, double durationMs, List<MediaChapter> chapters) {
  final splits = <double>[];
  if (durationMs > 0) {
    for (final chapter in chapters) {
      final ms = chapter.startTimeOffset ?? 0;
      if (ms <= 0) continue;
      final f = (ms / durationMs).clamp(0.0, 1.0);
      if (f > 0 && f < 1) splits.add(f);
    }
  }

  final segmentEdges = <double>[0, ...splits, 1];
  final segments = <(double, double)>[];
  for (int i = 0; i < segmentEdges.length - 1; i++) {
    final left = segmentEdges[i] * width + (i > 0 ? _kTimelineGapWidth / 2 : 0);
    final right = segmentEdges[i + 1] * width - (i < segmentEdges.length - 2 ? _kTimelineGapWidth / 2 : 0);
    if (right > left) segments.add((left, right));
  }
  return segments;
}

bool _chapterSplitsEqual(List<MediaChapter> previous, List<MediaChapter> current) {
  if (identical(previous, current)) return true;
  if (previous.length != current.length) return false;
  for (var i = 0; i < previous.length; i++) {
    if (previous[i].startTimeOffset != current[i].startTimeOffset) return false;
  }
  return true;
}

/// Custom painter that draws a segmented background track (split at chapter
/// boundaries), buffered range bars, and optional VeilMode scanned/failed
/// coverage segments on the video timeline slider.
class BufferRangePainter extends CustomPainter {
  final List<BufferRange> ranges;
  final List<BufferRange> scannedRanges;
  final List<BufferRange> failedRanges;
  final Duration duration;
  final List<MediaChapter> chapters;

  BufferRangePainter({
    required this.ranges,
    this.scannedRanges = const [],
    this.failedRanges = const [],
    required this.duration,
    this.chapters = const [],
  });

  @override
  void paint(Canvas canvas, Size size) {
    final radius = _kTimelineTrackHeight / 2;
    final y = (size.height - _kTimelineTrackHeight) / 2;

    final bgPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.3)
      ..style = PaintingStyle.fill;

    final durationMs = duration.inMilliseconds.toDouble();
    final segments = _computeChapterSegments(size.width, durationMs, chapters);

    for (final (left, right) in segments) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(left, y, right - left, _kTimelineTrackHeight), Radius.circular(radius)),
        bgPaint,
      );
    }

    if (durationMs <= 0) return;

    final bufPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.5)
      ..style = PaintingStyle.fill;

    _paintRanges(canvas, size, segments, durationMs, y, _kTimelineTrackHeight, radius, ranges, bufPaint);

    if (scannedRanges.isNotEmpty) {
      final scannedPaint = Paint()
        ..color = Colors.tealAccent.withValues(alpha: 0.52)
        ..style = PaintingStyle.fill;
      _paintRanges(canvas, size, segments, durationMs, y, _kTimelineTrackHeight, radius, scannedRanges, scannedPaint);
    }

    if (failedRanges.isNotEmpty) {
      final failedPaint = Paint()
        ..color = Colors.orangeAccent.withValues(alpha: 0.68)
        ..style = PaintingStyle.fill;
      _paintRanges(canvas, size, segments, durationMs, y, _kTimelineTrackHeight, radius, failedRanges, failedPaint);
    }
  }

  void _paintRanges(
    Canvas canvas,
    Size size,
    List<(double, double)> segments,
    double durationMs,
    double y,
    double trackHeight,
    double radius,
    List<BufferRange> targetRanges,
    Paint paint,
  ) {
    for (final range in targetRanges) {
      final rangeLeft = (range.start.inMilliseconds / durationMs).clamp(0.0, 1.0) * size.width;
      final rangeRight = (range.end.inMilliseconds / durationMs).clamp(0.0, 1.0) * size.width;
      if (rangeRight <= rangeLeft) continue;

      // Clip range to each segment it overlaps
      for (final (segLeft, segRight) in segments) {
        final clippedLeft = rangeLeft.clamp(segLeft, segRight);
        final clippedRight = rangeRight.clamp(segLeft, segRight);
        if (clippedRight <= clippedLeft) continue;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(clippedLeft, y, clippedRight - clippedLeft, trackHeight),
            Radius.circular(radius),
          ),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(BufferRangePainter oldDelegate) {
    return oldDelegate.duration != duration ||
        !listEquals(oldDelegate.ranges, ranges) ||
        !listEquals(oldDelegate.scannedRanges, scannedRanges) ||
        !listEquals(oldDelegate.failedRanges, failedRanges) ||
        !_chapterSplitsEqual(oldDelegate.chapters, chapters);
  }
}

/// Overlay painter that draws detected VeilMode skip ranges above the active
/// playback bar so both already-passed and upcoming skips remain visible.
class SkipRangePainter extends CustomPainter {
  final List<BufferRange> skipRanges;
  final Duration duration;
  final List<MediaChapter> chapters;

  SkipRangePainter({
    required this.skipRanges,
    required this.duration,
    this.chapters = const [],
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (skipRanges.isEmpty) return;
    final durationMs = duration.inMilliseconds.toDouble();
    if (durationMs <= 0 || size.width <= 0) return;

    final radius = _kTimelineTrackHeight / 2;
    final y = (size.height - _kTimelineTrackHeight) / 2;
    final segments = _computeChapterSegments(size.width, durationMs, chapters);
    final paint = Paint()
      ..color = Colors.redAccent.withValues(alpha: 0.85)
      ..style = PaintingStyle.fill;

    for (final range in skipRanges) {
      final rangeLeft = (range.start.inMilliseconds / durationMs).clamp(0.0, 1.0) * size.width;
      final rangeRight = (range.end.inMilliseconds / durationMs).clamp(0.0, 1.0) * size.width;
      if (rangeRight <= rangeLeft) continue;

      for (final (segLeft, segRight) in segments) {
        var clippedLeft = rangeLeft.clamp(segLeft, segRight);
        var clippedRight = rangeRight.clamp(segLeft, segRight);
        if (clippedRight <= clippedLeft) continue;

        final segWidth = segRight - segLeft;
        final width = clippedRight - clippedLeft;
        if (width < _kTimelineSkipMinWidthPx) {
          final targetWidth = segWidth < _kTimelineSkipMinWidthPx ? segWidth : _kTimelineSkipMinWidthPx;
          final mid = (clippedLeft + clippedRight) / 2;
          clippedLeft = (mid - targetWidth / 2).clamp(segLeft, segRight - targetWidth);
          clippedRight = clippedLeft + targetWidth;
        }

        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(clippedLeft, y, clippedRight - clippedLeft, _kTimelineTrackHeight),
            Radius.circular(radius),
          ),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(SkipRangePainter oldDelegate) {
    return oldDelegate.duration != duration ||
        !listEquals(oldDelegate.skipRanges, skipRanges) ||
        !_chapterSplitsEqual(oldDelegate.chapters, chapters);
  }
}
