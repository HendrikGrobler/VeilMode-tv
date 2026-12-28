import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:plezy/widgets/app_icon.dart';

import '../../../services/veilmode_scene_service.dart';

/// Non-blocking visual shadow-mode indicator shown above video playback while
/// VeilMode Scene Detection initializes or when playback enters/stays in/exits
/// a confirmed flagged scene range, plus an optional top-left Debug HUD when
/// Developer Mode -> Show Debug HUD is enabled.
class VeilModeSceneOverlay extends StatelessWidget {
  final VeilModeSceneController? controller;

  const VeilModeSceneOverlay({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final ctrl = controller;
    if (ctrl == null) return const SizedBox.shrink();

    return ListenableBuilder(
      listenable: ctrl,
      builder: (context, _) {
        final state = ctrl.bannerState;
        final showHud = ctrl.debugHudEnabled;
        final scrimOpacity = ctrl.transitionScrimOpacity;
        if (state == null && !showHud && scrimOpacity <= 0.0) {
          return const SizedBox.shrink();
        }

        return IgnorePointer(
          child: Stack(
            fit: StackFit.expand,
            children: [
              AnimatedOpacity(
                opacity: scrimOpacity.clamp(0.0, 1.0),
                duration: ctrl.transitionScrimDuration,
                curve: Curves.easeInOut,
                child: const ColoredBox(color: Colors.black),
              ),
              if (state != null || showHud)
                SafeArea(
                  child: Stack(
                    children: [
                      if (state != null) _buildPreviewBanner(context, state),
                      if (showHud) _buildDebugHud(context, ctrl),
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildPreviewBanner(BuildContext context, VeilModeSceneBannerState state) {
    final accent = switch (state.kind) {
      VeilModeSceneBannerKind.initializing => Colors.amber,
      VeilModeSceneBannerKind.gateStatus => Colors.white70,
      VeilModeSceneBannerKind.skipIncoming => Colors.amberAccent,
      VeilModeSceneBannerKind.reconnecting => Colors.amber,
      VeilModeSceneBannerKind.skipStart => Colors.deepOrangeAccent,
      VeilModeSceneBannerKind.inScene => Colors.amber,
      VeilModeSceneBannerKind.skipEnd => Colors.greenAccent,
      VeilModeSceneBannerKind.skippedToast => Colors.tealAccent,
      VeilModeSceneBannerKind.recapPause => Colors.tealAccent,
      VeilModeSceneBannerKind.skipFailedPause => Colors.orangeAccent,
      VeilModeSceneBannerKind.unscannedPause => Colors.amber,
      VeilModeSceneBannerKind.unscannedWarning => Colors.amberAccent,
      VeilModeSceneBannerKind.degraded => Colors.orangeAccent,
    };

    final icon = switch (state.kind) {
      VeilModeSceneBannerKind.initializing => Symbols.hourglass_top_rounded,
      VeilModeSceneBannerKind.gateStatus => Symbols.info_rounded,
      VeilModeSceneBannerKind.skipIncoming => Symbols.fast_forward_rounded,
      VeilModeSceneBannerKind.reconnecting => Symbols.sync_rounded,
      VeilModeSceneBannerKind.skipStart => Symbols.fast_forward_rounded,
      VeilModeSceneBannerKind.inScene => Symbols.warning_rounded,
      VeilModeSceneBannerKind.skipEnd => Symbols.check_circle_rounded,
      VeilModeSceneBannerKind.skippedToast => Symbols.fast_forward_rounded,
      VeilModeSceneBannerKind.recapPause => Symbols.fast_forward_rounded,
      VeilModeSceneBannerKind.skipFailedPause => Symbols.error_outline_rounded,
      VeilModeSceneBannerKind.unscannedPause => Symbols.hourglass_top_rounded,
      VeilModeSceneBannerKind.unscannedWarning => Symbols.warning_rounded,
      VeilModeSceneBannerKind.degraded => Symbols.error_outline_rounded,
    };

    if (state.kind == VeilModeSceneBannerKind.skipIncoming ||
        state.kind == VeilModeSceneBannerKind.gateStatus) {
      return _buildIncomingWarningPill(context, state);
    }

    if (state.kind == VeilModeSceneBannerKind.unscannedWarning) {
      return _buildUnscannedWarningPill(context, state, accent, icon);
    }

    if (state.kind == VeilModeSceneBannerKind.recapPause) {
      return _buildRecapPauseCard(context, state, accent, icon);
    }

    if (state.kind == VeilModeSceneBannerKind.skipFailedPause) {
      return _buildSkipFailedPauseCard(context, state, accent, icon);
    }

    final maxWidth = math.min(560.0, MediaQuery.sizeOf(context).width * 0.88);
    final summary = state.summary;
    final span = state.timeSpanLabel;

    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.only(top: 18, left: 16, right: 16),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.80),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: accent.withValues(alpha: 0.70), width: 1.2),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (state.kind == VeilModeSceneBannerKind.initializing ||
                          state.kind == VeilModeSceneBannerKind.unscannedPause ||
                          state.kind == VeilModeSceneBannerKind.reconnecting)
                        SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            valueColor: AlwaysStoppedAnimation<Color>(accent),
                          ),
                        )
                      else
                        AppIcon(icon, fill: 1, color: accent, size: 18),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          state.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (span != null && span.isNotEmpty) ...[
                        const SizedBox(width: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            span,
                            style: TextStyle(
                              color: accent,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (summary != null && summary.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      summary,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.85),
                        fontSize: 13,
                        height: 1.3,
                      ),
                    ),
                  ],
                  if (state.detailLabel != null && state.detailLabel!.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      state.detailLabel!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.60),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildIncomingWarningPill(
    BuildContext context,
    VeilModeSceneBannerState state,
  ) {
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.only(top: 16, left: 16, right: 16),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.62),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white.withValues(alpha: 0.14), width: 0.8),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            child: Text(
              state.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.92),
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                letterSpacing: 0.1,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildUnscannedWarningPill(
    BuildContext context,
    VeilModeSceneBannerState state,
    Color accent,
    IconData icon,
  ) {
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.only(top: 16, left: 16, right: 16),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: accent.withValues(alpha: 0.55), width: 1.0),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppIcon(icon, fill: 1, color: accent, size: 14),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    state.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.95),
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.1,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRecapPauseCard(
    BuildContext context,
    VeilModeSceneBannerState state,
    Color accent,
    IconData icon,
  ) {
    final maxWidth = math.min(640.0, MediaQuery.sizeOf(context).width * 0.86);
    final remaining = state.countdownRemainingSec ?? 0;
    final total = math.max(1, state.countdownTotalSec ?? 1);
    final progress = (remaining / total).clamp(0.0, 1.0);
    final span = state.timeSpanLabel;
    final cat = state.categoryLabel;
    final summary = state.summary ?? '';
    final detail = state.detailLabel ?? '';

    return Align(
      alignment: Alignment.center,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.88),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: accent.withValues(alpha: 0.65), width: 1.4),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.5),
                  blurRadius: 24,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      AppIcon(icon, fill: 1, color: accent, size: 24),
                      const SizedBox(width: 10),
                      Text(
                        state.title,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (cat != null && cat.isNotEmpty) ...[
                        const SizedBox(width: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            cat,
                            style: TextStyle(
                              color: accent,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                      const Spacer(),
                      if (span != null && span.isNotEmpty)
                        Text(
                          span,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.72),
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                    ],
                  ),
                  if (summary.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Text(
                      summary,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        height: 1.38,
                        fontWeight: FontWeight.w400,
                      ),
                    ),
                  ],
                  if (detail.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      detail,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.62),
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                  const SizedBox(height: 18),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 4,
                      backgroundColor: Colors.white.withValues(alpha: 0.16),
                      valueColor: AlwaysStoppedAnimation<Color>(accent),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Resuming in ${remaining}s · Press Play to resume now',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.68),
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSkipFailedPauseCard(
    BuildContext context,
    VeilModeSceneBannerState state,
    Color accent,
    IconData icon,
  ) {
    final maxWidth = math.min(640.0, MediaQuery.sizeOf(context).width * 0.86);
    final span = state.timeSpanLabel;
    final cat = state.categoryLabel;
    final summary = state.summary ?? '';

    return Align(
      alignment: Alignment.center,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.90),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: accent.withValues(alpha: 0.78), width: 1.5),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.55),
                  blurRadius: 24,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      AppIcon(icon, fill: 1, color: accent, size: 24),
                      const SizedBox(width: 10),
                      Text(
                        state.title,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (cat != null && cat.isNotEmpty) ...[
                        const SizedBox(width: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            cat,
                            style: TextStyle(
                              color: accent,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                      const Spacer(),
                      if (span != null && span.isNotEmpty)
                        Text(
                          span,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.72),
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                    ],
                  ),
                  if (summary.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Text(
                      summary,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        height: 1.38,
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  Text(
                    'Press Play to continue · Seek manually to skip',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.72),
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDebugHud(BuildContext context, VeilModeSceneController ctrl) {
    final dbg = ctrl.debugState;
    final posMs = ctrl.currentPositionMs;
    final maxWidth = math.min(340.0, MediaQuery.sizeOf(context).width * 0.45);

    final statusColor = !ctrl.isEnabled
        ? Colors.grey
        : ctrl.isInitializing || ctrl.isReconnecting
            ? Colors.amber
            : (dbg?.degraded == true ? Colors.orangeAccent : Colors.cyanAccent);

    final statusBadge = !ctrl.isEnabled
        ? 'OFF'
        : ctrl.isInitializing
            ? 'INIT'
            : ctrl.isReconnecting
                ? 'RECONN'
                : 'ON';

    final flags = <String>[
      if (dbg?.bypassCache ?? ctrl.activeBypassCache) 'NO-CACHE',
      if (dbg?.bypassGate ?? ctrl.activeBypassGate) 'NO-GATE',
    ];

    final nextText = _formatNextRange(ctrl.ranges, posMs);
    final screenedSummary = dbg == null
        ? '—'
        : dbg.screenedMinutes.isEmpty
            ? 'none'
            : dbg.screenedMinutes.map((s) => '${s ~/ 60}m').take(10).join(', ') +
                (dbg.screenedMinutes.length > 10 ? ' +${dbg.screenedMinutes.length - 10}' : '');

    final nearestReviews = dbg == null
        ? const <VeilModeSceneDebugReview>[]
        : _selectNearestReviews(dbg.reviews, posMs, limit: 4);

    return Align(
      alignment: Alignment.topLeft,
      child: Padding(
        padding: const EdgeInsets.only(top: 14, left: 14),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.76),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: statusColor.withValues(alpha: 0.55), width: 1),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: DefaultTextStyle(
                style: const TextStyle(color: Colors.white, fontSize: 11, height: 1.32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'VeilMode Debug',
                          style: TextStyle(
                            color: statusColor,
                            fontWeight: FontWeight.w700,
                            fontSize: 11,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '$statusBadge  gen ${dbg?.generation ?? 0}',
                          style: const TextStyle(color: Colors.white70, fontSize: 10),
                        ),
                        if (flags.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              flags.join(' '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.amberAccent,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    if (dbg == null)
                      Text(
                        ctrl.isEnabled ? 'Waiting for sidecar debug data…' : 'Scene Detection is Off',
                        style: const TextStyle(color: Colors.white60),
                      )
                    else ...[
                      Text(
                        'Gate: ${dbg.gateRiskSummary}${dbg.gateFromCache ? " [cache]" : ""}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        'Sub clues: ${dbg.subtitleCluesCount}  Cache: ${dbg.cachedMinuteHits}m / ${dbg.cachedReviewHits}r',
                        style: const TextStyle(color: Colors.white70),
                      ),
                      Text(
                        'Screened: $screenedSummary | Active: ${dbg.inFlightReviewsCount} | Q: ${dbg.queuedReviews}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white70),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        nextText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.amberAccent, fontWeight: FontWeight.w600),
                      ),
                      if (nearestReviews.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        for (final r in nearestReviews)
                          Text(
                            _formatReviewLine(r),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: r.status != 'completed'
                                  ? Colors.orangeAccent
                                  : r.sexualActivity == 'confirmed'
                                      ? Colors.deepOrangeAccent
                                      : Colors.white70,
                              fontSize: 10,
                            ),
                          ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static List<VeilModeSceneDebugReview> _selectNearestReviews(
    List<VeilModeSceneDebugReview> reviews,
    int posMs, {
    int limit = 4,
  }) {
    if (reviews.length <= limit) return reviews;
    int distanceTo(VeilModeSceneDebugReview r) {
      if (posMs >= r.startMs && posMs < r.endMs) return 0;
      final dStart = (posMs - r.startMs).abs();
      final dEnd = (posMs - r.endMs).abs();
      return math.min(dStart, dEnd);
    }

    final ranked = [...reviews]
      ..sort((a, b) {
        final cmp = distanceTo(a).compareTo(distanceTo(b));
        return cmp != 0 ? cmp : a.startMs.compareTo(b.startMs);
      });
    final picked = ranked.take(limit).toList()
      ..sort((a, b) => a.startMs.compareTo(b.startMs));
    return picked;
  }

  static String _formatNextRange(List<VeilModeSceneRange> ranges, int posMs) {
    for (final r in ranges) {
      if (posMs >= r.startMs && posMs < r.endMs) {
        return 'In flagged range now (${formatSceneMs(r.startMs)}→${formatSceneMs(r.endMs)})';
      }
      if (r.startMs > posMs) {
        final inSec = computeSceneCountdownSec(r.startMs, posMs);
        return 'Next X: ${formatSceneMs(r.startMs)}→${formatSceneMs(r.endMs)} (in ${inSec}s)';
      }
    }
    return 'Next X: none';
  }

  static String _formatReviewLine(VeilModeSceneDebugReview r) {
    final span = '${formatSceneMs(r.startMs)}–${formatSceneMs(r.endMs)}';
    final verdict = r.status != 'completed'
        ? 'ERR'
        : r.sexualActivity == 'confirmed'
            ? 'X'
            : r.sexualActivity == 'negative'
                ? 'N'
                : 'K';
    final nud = r.nudity == 'confirmed' ? ' +nud' : '';
    final esc = r.escalated ? ' [esc]' : '';
    final cache = r.fromCache ? ' [cache]' : '';
    final dur = r.durationMs != null ? ' ${(r.durationMs! / 1000).toStringAsFixed(1)}s' : '';
    return '$span: $verdict$nud$esc$cache$dur';
  }
}
