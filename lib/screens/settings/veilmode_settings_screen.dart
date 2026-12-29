import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../services/settings_service.dart';
import '../../services/veilmode_health_service.dart';
import '../../widgets/focusable_list_tile.dart';
import '../../widgets/setting_tile.dart';
import '../../widgets/settings_builder.dart';
import '../../widgets/settings_page.dart';
import '../../widgets/settings_section.dart';
import 'famvid_filter_settings_screen.dart';
import 'settings_utils.dart';

String _nudityModeShortLabel(String mode) => switch (mode) {
      'intimate_only' => 'Intimate Nudity',
      'off' => 'No Nudity',
      _ => 'All Nudity',
    };

String _maskModeShortLabel(String mode) => switch (mode) {
      'full' => '****',
      'partial' => 'F***',
      'none' => 'No mask',
      _ => '***',
    };

/// Top-level VeilMode hub with dedicated sub-screens for Scene Detection and
/// Profanity Filtering. All settings remain configurable even when auto-enable
/// is off globally so defaults apply whenever a feature is toggled per video.
class VeilModeSettingsScreen extends StatefulWidget {
  const VeilModeSettingsScreen({super.key});

  @override
  State<VeilModeSettingsScreen> createState() => _VeilModeSettingsScreenState();
}

class _VeilModeSettingsScreenState extends State<VeilModeSettingsScreen> {
  bool _testingSidecar = false;
  VeilModeHealthCheckResult? _healthResult;
  String? _testedUrl;

  Future<void> _runSidecarHealthCheck(String url) async {
    if (_testingSidecar || url.trim().isEmpty) return;
    setState(() {
      _testingSidecar = true;
    });
    final result = await testVeilModeSidecarConnection(url);
    if (!mounted) return;
    setState(() {
      _testingSidecar = false;
      _healthResult = result;
      _testedUrl = url;
    });
  }

  @override
  Widget build(BuildContext context) {
    return SettingsBuilder(
      prefs: const [
        SettingsService.famvidFilterEnabled,
        SettingsService.famvidFilterRulesJson,
        SettingsService.famvidFilterProfile,
        SettingsService.famvidMutePadMs,
        SettingsService.famvidSubtitleMaskMode,
        SettingsService.veilModeSceneDetectionEnabled,
        SettingsService.veilModeSceneSkipSex,
        SettingsService.veilModeSceneNudityMode,
        SettingsService.veilModeScenePaddingSec,
        SettingsService.veilModeDevModeEnabled,
        SettingsService.veilModeDebugHudEnabled,
        SettingsService.veilModeBypassRiskGate,
      ],
      builder: (context) {
        final svc = SettingsService.instance;
        final sceneOn = svc.read(SettingsService.veilModeSceneDetectionEnabled);
        final skipSex = svc.read(SettingsService.veilModeSceneSkipSex);
        final nudityMode = svc.read(SettingsService.veilModeSceneNudityMode);
        final padSec = svc.read(SettingsService.veilModeScenePaddingSec);
        final contentParts = <String>[
          if (skipSex) 'Sex',
          if (nudityMode != 'off') _nudityModeShortLabel(nudityMode),
        ];
        final contentSummary = contentParts.isEmpty ? 'No categories' : contentParts.join(' + ');
        final sceneSummary =
            '${sceneOn ? 'Auto-on' : 'Manual per video'} · $contentSummary · ${padSec}s pad';

        final profanityOn = svc.read(SettingsService.famvidFilterEnabled);
        final mutePadMs = svc.read(SettingsService.famvidMutePadMs);
        final maskMode = svc.read(SettingsService.famvidSubtitleMaskMode);
        final profanitySummary =
            '${profanityOn ? 'Auto-on' : 'Manual per video'} · ${FamvidFilterSettingsScreen.readCurrentRules(svc).summaryLine()} · ${mutePadMs}ms · ${_maskModeShortLabel(maskMode)}';

        final devModeEnabled = svc.read(SettingsService.veilModeDevModeEnabled);

        return SettingsPage(
          title: const Text('VeilMode'),
          children: [
            SettingsGroup(
              title: 'Filtering',
              children: [
                FocusableListTile(
                  leading: const Icon(Symbols.fast_forward_rounded),
                  title: const Text('Scene Detection (Smart Skip)'),
                  subtitle: Text(sceneSummary),
                  trailing: const Icon(Symbols.chevron_right_rounded),
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(builder: (_) => const VeilModeSceneSettingsScreen()),
                    );
                  },
                ),
                FocusableListTile(
                  leading: const Icon(Symbols.hearing_disabled_rounded),
                  title: const Text('Profanity Filtering'),
                  subtitle: Text(profanitySummary),
                  trailing: const Icon(Symbols.chevron_right_rounded),
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(builder: (_) => const VeilModeProfanitySettingsScreen()),
                    );
                  },
                ),
              ],
            ),
            SettingsGroup(
              title: 'Connection',
              children: [
                _sidecarUrlTile(context),
                _testSidecarTile(context),
              ],
            ),
            SettingsGroup(
              title: 'Developer',
              children: [
                const SettingSwitchTile(
                  pref: SettingsService.veilModeDevModeEnabled,
                  icon: Symbols.tune_rounded,
                  title: 'Developer Mode',
                  subtitle:
                      'Unlocks Debug HUD, Bypass Risk Gate, and per-video Re-run (Bypass Cache) controls',
                ),
                if (devModeEnabled) ...[
                  const SettingSwitchTile(
                    pref: SettingsService.veilModeDebugHudEnabled,
                    icon: Symbols.info_rounded,
                    title: 'Show Debug HUD',
                    subtitle:
                        'Displays live gate, screener, reviewer, and upcoming skip diagnostics during playback',
                  ),
                  const SettingSwitchTile(
                    pref: SettingsService.veilModeBypassRiskGate,
                    icon: Symbols.visibility_rounded,
                    title: 'Bypass Risk Gate',
                    subtitle:
                        'Forces visual screening even on titles the risk gate would normally skip',
                  ),
                ],
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _sidecarUrlTile(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: SettingsService.instance.listenable(SettingsService.famvidSidecarUrl),
      builder: (context, currentUrl, _) => FocusableListTile(
        leading: const Icon(Symbols.dns_rounded),
        title: const Text('Sidecar Service URL'),
        subtitle: Text(
          currentUrl.isEmpty
              ? 'Not set (e.g. https://filter.yourdomain.com or http://192.168.1.x:8787)'
              : currentUrl,
        ),
        trailing: const Icon(Symbols.chevron_right_rounded),
        onTap: () async {
          final controller = TextEditingController(text: currentUrl);
          final saved = await showDialog<String>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('VeilMode Sidecar URL'),
              content: TextField(
                controller: controller,
                autofocus: true,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  hintText: 'https://filter.yourdomain.com',
                  helperText: 'HTTPS endpoint for remote viewers, or LAN http://ip:8787',
                ),
                onSubmitted: (v) => Navigator.of(dialogContext).pop(v.trim()),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(dialogContext).pop(controller.text.trim()),
                  child: const Text('Save'),
                ),
              ],
            ),
          );
          controller.dispose();
          if (saved != null) {
            final changed = saved != currentUrl;
            await SettingsService.instance.write(SettingsService.famvidSidecarUrl, saved);
            if (changed && mounted) {
              setState(() {
                _healthResult = null;
                _testedUrl = null;
              });
            }
          }
        },
      ),
    );
  }

  Widget _testSidecarTile(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: SettingsService.instance.listenable(SettingsService.famvidSidecarUrl),
      builder: (context, currentUrl, _) {
        final hasUrl = currentUrl.trim().isNotEmpty;
        final result = _testedUrl == currentUrl ? _healthResult : null;

        final Widget leading;
        if (_testingSidecar) {
          leading = const SizedBox(
            width: 24,
            height: 24,
            child: Center(
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        } else if (result != null) {
          leading = Icon(
            result.ok ? Symbols.check_circle_rounded : Symbols.error_rounded,
            color: result.ok ? Colors.greenAccent : Colors.orangeAccent,
          );
        } else {
          leading = const Icon(Symbols.network_check_rounded);
        }

        final String subtitleText;
        Color? subtitleColor;
        if (!hasUrl) {
          subtitleText = 'Set a Sidecar Service URL above first';
        } else if (_testingSidecar) {
          subtitleText = 'Checking ${currentUrl.trim().replaceAll(RegExp(r'/+$'), '')}/health…';
        } else if (result != null) {
          subtitleText = '${result.title} — ${result.detail}';
          subtitleColor = result.ok ? Colors.greenAccent : Colors.orangeAccent;
        } else {
          subtitleText = 'Verify the sidecar is reachable';
        }

        return FocusableListTile(
          leading: leading,
          title: const Text('Test Connection'),
          subtitle: Text(
            subtitleText,
            style: subtitleColor != null ? TextStyle(color: subtitleColor) : null,
          ),
          trailing: Text(
            _testingSidecar ? 'Testing…' : 'Test',
            style: TextStyle(
              color: !hasUrl || _testingSidecar
                  ? Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.45)
                  : Theme.of(context).colorScheme.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
          onTap: (!hasUrl || _testingSidecar)
              ? null
              : () => unawaited(_runSidecarHealthCheck(currentUrl)),
        );
      },
    );
  }
}

/// Dedicated Scene Detection (Smart Skip) settings screen. All options remain
/// visible and editable even when auto-enable is off globally.
class VeilModeSceneSettingsScreen extends StatelessWidget {
  const VeilModeSceneSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsBuilder(
      prefs: const [
        SettingsService.veilModeSceneDetectionEnabled,
        SettingsService.veilModeSceneSkipSex,
        SettingsService.veilModeSceneNudityMode,
        SettingsService.veilModeScenePauseForRecap,
        SettingsService.veilModeSceneRecapDuration,
        SettingsService.veilModeScenePaddingSec,
        SettingsService.veilModeSceneLeadWarningSec,
        SettingsService.veilModeSceneShowGateStatus,
        SettingsService.veilModeScenePauseOnUnscanned,
        SettingsService.veilModeSceneSeekPauseDelay,
        SettingsService.veilModeSceneBridgeGapSec,
        SettingsService.veilModeSceneIncludeConnectedK,
      ],
      builder: (context) => SettingsPage(
        title: const Text('Scene Detection'),
        children: [
          const SettingsGroup(
            title: 'Activation',
            children: [
              SettingSwitchTile(
                pref: SettingsService.veilModeSceneDetectionEnabled,
                icon: Symbols.fast_forward_rounded,
                title: 'Enable Automatically on Playback',
                subtitle:
                    'When off, turn on manually per video — all settings below still apply',
              ),
            ],
          ),
          SettingsGroup(
            title: 'Content',
            children: [
              const SettingSwitchTile(
                pref: SettingsService.veilModeSceneSkipSex,
                icon: Symbols.block_rounded,
                title: 'Skip Sexual Activity',
                subtitle: 'Skips active sex scenes shown or strongly implied (even clothed or obscured)',
              ),
              SettingSelectionTile<String>(
                pref: SettingsService.veilModeSceneNudityMode,
                icon: Symbols.visibility_off_rounded,
                title: 'Nudity Filtering',
                subtitleBuilder: (mode) => switch (mode) {
                  'intimate_only' =>
                    'Intimate Context Only — skips nudity only during sexual or intimate scenes',
                  'off' => 'Off — only skips active sexual scenes',
                  _ => 'All Exposed Nudity — skips bare breasts, genitalia, or buttocks even in non-sexual scenes',
                },
                options: const [
                  DialogOption(
                    value: 'all',
                    title: 'All Exposed Nudity (Default)',
                    subtitle: 'Skips exposed breasts, genitalia, or buttocks even in non-sexual scenes',
                  ),
                  DialogOption(
                    value: 'intimate_only',
                    title: 'Intimate Context Only',
                    subtitle: 'Skips nudity only during sexual or intimate scenes (leaves non-sexual nudity alone)',
                  ),
                  DialogOption(
                    value: 'off',
                    title: 'Off',
                    subtitle: 'Only skips active sexual scenes',
                  ),
                ],
              ),
            ],
          ),
          SettingsGroup(
            title: 'Behavior & Timing',
            children: [
              const SettingSwitchTile(
                pref: SettingsService.veilModeScenePauseForRecap,
                icon: Symbols.pause_circle_rounded,
                title: 'Pause to Show Recap',
                subtitle:
                    'Pauses briefly after skipping a scene to show a plain recap, then fades back in',
              ),
              SettingSelectionTile<String>(
                pref: SettingsService.veilModeSceneRecapDuration,
                icon: Symbols.schedule_rounded,
                title: 'Recap Display Duration',
                subtitleBuilder: (mode) => switch (mode) {
                  'brief' => 'Brief (2–6 s) — dismisses quickly',
                  'extended' => 'Extended (5–12 s) — stays on screen longer',
                  _ => 'Standard (3–8 s) — balanced duration',
                },
                options: const [
                  DialogOption(
                    value: 'brief',
                    title: 'Brief',
                    subtitle: '2–6 s — dismisses quickly',
                  ),
                  DialogOption(
                    value: 'standard',
                    title: 'Standard (Default)',
                    subtitle: '3–8 s — balanced duration',
                  ),
                  DialogOption(
                    value: 'extended',
                    title: 'Extended',
                    subtitle: '5–12 s — stays on screen longer',
                  ),
                ],
              ),
              SettingSelectionTile<int>(
                pref: SettingsService.veilModeScenePaddingSec,
                icon: Symbols.unfold_more_rounded,
                title: 'Scene Padding',
                subtitleBuilder: (v) => v == 0
                    ? '0 s — exact detected edges (may briefly flash scene start)'
                    : 'Pads ${v}s before and after each skipped scene',
                options: const [
                  DialogOption(value: 0, title: '0 s', subtitle: 'Exact detected boundaries only'),
                  DialogOption(value: 1, title: '1 s', subtitle: 'Tight buffer'),
                  DialogOption(value: 2, title: '2 s (Default)', subtitle: 'Avoids start-of-scene flashes'),
                  DialogOption(value: 3, title: '3 s', subtitle: 'Extra margin'),
                  DialogOption(value: 4, title: '4 s', subtitle: 'Wide buffer'),
                  DialogOption(value: 5, title: '5 s', subtitle: 'Maximum safety margin'),
                ],
              ),
              SettingSelectionTile<int>(
                pref: SettingsService.veilModeSceneLeadWarningSec,
                icon: Symbols.timer_rounded,
                title: 'Incoming Skip Warning',
                subtitleBuilder: (v) => v == 0
                    ? 'Off — no countdown before entering a flagged scene'
                    : 'Shows a subtle ${v}s countdown before a flagged scene starts',
                options: const [
                  DialogOption(value: 0, title: 'Off', subtitle: 'Jump or alert immediately with no countdown'),
                  DialogOption(value: 2, title: '2 s', subtitle: 'Brief heads-up'),
                  DialogOption(value: 3, title: '3 s (Default)', subtitle: 'Clear warning before the skip'),
                  DialogOption(value: 5, title: '5 s', subtitle: 'Extra time to decide on manual skip'),
                  DialogOption(value: 8, title: '8 s', subtitle: 'Early warning'),
                ],
              ),
              const SettingSwitchTile(
                pref: SettingsService.veilModeSceneShowGateStatus,
                icon: Symbols.info_rounded,
                title: 'Show Gate Check Result',
                subtitle:
                    'Briefly shows a subtle pill when playback starts indicating whether scene scanning is active or skipped',
              ),
              const SettingSwitchTile(
                pref: SettingsService.veilModeScenePauseOnUnscanned,
                icon: Symbols.hourglass_top_rounded,
                title: 'Pause on Unscanned Video',
                subtitle:
                    'Pauses at startup and during playback if video has not been scanned yet (off = plays with warning badge)',
              ),
              SettingSelectionTile<String>(
                pref: SettingsService.veilModeSceneSeekPauseDelay,
                icon: Symbols.speed_rounded,
                title: 'Seek Settle Delay',
                subtitleBuilder: (preset) => switch (preset) {
                  'quick' => 'Quick (0.6 s) — pauses quickly after stepping through video',
                  'relaxed' => 'Relaxed (2.0 s) — extra time for multiple skips before pausing',
                  _ => 'Standard (1.2 s) — balanced delay for repeated skip taps',
                },
                options: const [
                  DialogOption(
                    value: 'quick',
                    title: 'Quick (0.6 s)',
                    subtitle: 'Pauses quickly after stepping through video',
                  ),
                  DialogOption(
                    value: 'standard',
                    title: 'Standard (1.2 s) (Default)',
                    subtitle: 'Balanced delay for repeated skip taps',
                  ),
                  DialogOption(
                    value: 'relaxed',
                    title: 'Relaxed (2.0 s)',
                    subtitle: 'Extra time for multiple skips before pausing',
                  ),
                ],
              ),
              SettingSelectionTile<int>(
                pref: SettingsService.veilModeSceneBridgeGapSec,
                icon: Symbols.merge_rounded,
                title: 'Bridge Nearby Scenes',
                subtitleBuilder: (v) => v == 0
                    ? '0 s (Off — keep separate scenes independent)'
                    : 'Merge scenes within $v s (including across sex & nudity)',
                options: const [
                  DialogOption(value: 0, title: '0 s (Off)', subtitle: 'Only merge touching or overlapping spans'),
                  DialogOption(value: 5, title: '5 s', subtitle: 'Bridge very short cutaways'),
                  DialogOption(value: 10, title: '10 s (Default)', subtitle: 'Smoothly bridges brief cutaways mid-scene'),
                  DialogOption(value: 15, title: '15 s', subtitle: 'Wider bridging'),
                  DialogOption(value: 20, title: '20 s', subtitle: 'Aggressive bridging'),
                ],
              ),
              const SettingSwitchTile(
                pref: SettingsService.veilModeSceneIncludeConnectedK,
                icon: Symbols.link_rounded,
                title: 'Include Lead-in & Aftermath (K)',
                subtitle:
                    'Absorbs uncertain intimacy windows attached to a confirmed scene (standalone kisses stay untouched)',
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Dedicated Profanity Filtering settings screen consolidating words/rules,
/// audio muting, and subtitle censoring. Always editable even when off globally.
class VeilModeProfanitySettingsScreen extends StatelessWidget {
  const VeilModeProfanitySettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsBuilder(
      prefs: const [
        SettingsService.famvidFilterEnabled,
        SettingsService.famvidFilterRulesJson,
        SettingsService.famvidFilterProfile,
        SettingsService.famvidMutePadMs,
        SettingsService.famvidCenterChannelOnly,
        SettingsService.famvidSubtitleMaskMode,
        SettingsService.famvidPreferExternalSrt,
      ],
      builder: (context) {
        final svc = SettingsService.instance;
        return SettingsPage(
          title: const Text('Profanity Filtering'),
          children: [
            const SettingsGroup(
              title: 'Activation',
              children: [
                SettingSwitchTile(
                  pref: SettingsService.famvidFilterEnabled,
                  icon: Symbols.hearing_disabled_rounded,
                  title: 'Enable Automatically on Playback',
                  subtitle:
                      'When off, turn on manually per video — all settings below still apply',
                ),
              ],
            ),
            SettingsGroup(
              title: 'Words & Rules',
              children: [
                FocusableListTile(
                  leading: const Icon(Symbols.tune_rounded),
                  title: const Text('Categories & Words'),
                  subtitle: Text(FamvidFilterSettingsScreen.readCurrentRules(svc).summaryLine()),
                  trailing: const Icon(Symbols.chevron_right_rounded),
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(builder: (_) => const FamvidFilterSettingsScreen()),
                    );
                  },
                ),
              ],
            ),
            SettingsGroup(
              title: 'Audio',
              children: [
                SettingSelectionTile<int>(
                  pref: SettingsService.famvidMutePadMs,
                  icon: Symbols.timer_rounded,
                  title: 'Mute Padding',
                  subtitleBuilder: (v) => v == 0
                      ? '0 ms (Exact alignment — no extra padding)'
                      : '$v ms before and after each muted word',
                  options: const [
                    DialogOption(value: 0, title: '0 ms', subtitle: 'Exact aligned word edges only'),
                    DialogOption(value: 60, title: '60 ms', subtitle: 'Very tight'),
                    DialogOption(value: 100, title: '100 ms', subtitle: 'Tight'),
                    DialogOption(value: 150, title: '150 ms', subtitle: 'Balanced'),
                    DialogOption(value: 200, title: '200 ms (Default)', subtitle: 'Cleanly covers consonant edges'),
                    DialogOption(value: 250, title: '250 ms', subtitle: 'Wide'),
                    DialogOption(value: 300, title: '300 ms', subtitle: 'Extra wide'),
                    DialogOption(value: 400, title: '400 ms', subtitle: 'Maximum safety margin'),
                  ],
                ),
                SettingSelectionTile<bool>(
                  pref: SettingsService.famvidCenterChannelOnly,
                  icon: Symbols.surround_sound_rounded,
                  title: 'Audio Mute Channels',
                  subtitleBuilder: (centerOnly) => centerOnly
                      ? 'Center Channel Only (5.1 / 7.1) — keeps background music & effects playing'
                      : 'All Channels — mutes all speakers cleanly',
                  options: const [
                    DialogOption(
                      value: false,
                      title: 'All Channels',
                      subtitle: 'Mutes all speakers during flagged words (clearest, most noticeable mute)',
                    ),
                    DialogOption(
                      value: true,
                      title: 'Center Channel Only (5.1 / 7.1)',
                      subtitle: 'Mutes center dialogue channel only so background music & effects stay audible',
                    ),
                  ],
                ),
              ],
            ),
            SettingsGroup(
              title: 'Subtitles',
              children: [
                SettingSelectionTile<String>(
                  pref: SettingsService.famvidSubtitleMaskMode,
                  icon: Symbols.subtitles_rounded,
                  title: 'Subtitle Masking',
                  subtitleBuilder: (mode) => switch (mode) {
                    'full' => 'Full (****) — replaces every character with *',
                    'partial' => 'Partial (F***) — keeps the first letter',
                    'none' => 'Off — leaves subtitle text untouched (audio filtering only)',
                    _ => 'Constant (***) — hides word length to prevent mental autocomplete',
                  },
                  options: const [
                    DialogOption(
                      value: 'fixed',
                      title: 'Constant (***)',
                      subtitle: 'Replaces every flagged word with *** so word length is hidden',
                    ),
                    DialogOption(
                      value: 'full',
                      title: 'Full (****)',
                      subtitle: 'Replaces every character with * (e.g. ****, *******)',
                    ),
                    DialogOption(
                      value: 'partial',
                      title: 'Partial (F***)',
                      subtitle: 'Keeps the first letter and masks the rest (e.g. F***, a******)',
                    ),
                    DialogOption(
                      value: 'none',
                      title: 'Off',
                      subtitle: 'Leaves subtitle text untouched (audio filtering only)',
                    ),
                  ],
                ),
                const SettingSwitchTile(
                  pref: SettingsService.famvidPreferExternalSrt,
                  icon: Symbols.closed_caption_rounded,
                  title: 'Auto-Enable External SRT',
                  subtitle:
                      'Automatically selects external .srt subtitles when available so censored text matches audio filtering',
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}
