import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:plezy/widgets/app_icon.dart';

import '../../../services/veilmode_scene_service.dart';

/// Non-blocking visual shadow-mode indicator shown above video playback while
/// VeilMode Scene Detection initializes or when playback enters/stays in/exits
/// a confirmed flagged scene range.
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
        if (state == null) return const SizedBox.shrink();

        final accent = switch (state.kind) {
          VeilModeSceneBannerKind.initializing => Colors.amber,
          VeilModeSceneBannerKind.reconnecting => Colors.amber,
          VeilModeSceneBannerKind.skipStart => Colors.deepOrangeAccent,
          VeilModeSceneBannerKind.inScene => Colors.amber,
          VeilModeSceneBannerKind.skipEnd => Colors.greenAccent,
          VeilModeSceneBannerKind.degraded => Colors.orangeAccent,
        };

        final icon = switch (state.kind) {
          VeilModeSceneBannerKind.initializing => Symbols.hourglass_top_rounded,
          VeilModeSceneBannerKind.reconnecting => Symbols.sync_rounded,
          VeilModeSceneBannerKind.skipStart => Symbols.fast_forward_rounded,
          VeilModeSceneBannerKind.inScene => Symbols.warning_rounded,
          VeilModeSceneBannerKind.skipEnd => Symbols.check_circle_rounded,
          VeilModeSceneBannerKind.degraded => Symbols.error_outline_rounded,
        };

        final maxWidth = math.min(560.0, MediaQuery.sizeOf(context).width * 0.88);
        final summary = state.summary;
        final span = state.timeSpanLabel;

        return IgnorePointer(
          child: SafeArea(
            child: Align(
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
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
