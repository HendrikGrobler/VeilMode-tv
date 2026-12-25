import 'dart:io';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../services/settings_service.dart';
import '../../widgets/focusable_list_tile.dart';
import '../../widgets/setting_tile.dart';
import '../../widgets/settings_builder.dart';
import '../../widgets/settings_page.dart';
import '../../widgets/settings_section.dart';
import 'famvid_filter_settings_screen.dart';
import 'settings_utils.dart';

/// Top-level VeilMode configuration screen for audio muting, subtitle censoring,
/// categories/words, and sidecar connection.
class VeilModeSettingsScreen extends StatelessWidget {
  const VeilModeSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsBuilder(
      prefs: const [
        SettingsService.useExoPlayer,
        SettingsService.famvidFilterEnabled,
        SettingsService.famvidFilterRulesJson,
        SettingsService.famvidFilterProfile,
        SettingsService.veilModeSceneDetectionEnabled,
        SettingsService.veilModeSceneAutoSkipEnabled,
        SettingsService.veilModeScenePauseForRecap,
        SettingsService.veilModeSceneBridgeGapSec,
        SettingsService.veilModeSceneIncludeConnectedK,
        SettingsService.veilModeSceneLeadWarningSec,
        SettingsService.veilModeDevModeEnabled,
        SettingsService.veilModeDebugHudEnabled,
        SettingsService.veilModeBypassRiskGate,
      ],
      builder: (context) {
        final svc = SettingsService.instance;
        final exoActive = !Platform.isAndroid || svc.read(SettingsService.useExoPlayer);
        final filterEnabled = svc.read(SettingsService.famvidFilterEnabled);
        final sceneEnabled = svc.read(SettingsService.veilModeSceneDetectionEnabled);
        final sceneAutoSkip = svc.read(SettingsService.veilModeSceneAutoSkipEnabled);
        final devModeEnabled = svc.read(SettingsService.veilModeDevModeEnabled);

        return SettingsPage(
          title: const Text('VeilMode'),
          children: [
            SettingsGroup(
              children: [
                const SettingSwitchTile(
                  pref: SettingsService.veilModeSceneDetectionEnabled,
                  icon: Symbols.fast_forward_rounded,
                  title: 'Scene Detection (Smart Skip)',
                  subtitle:
                      'Detects explicit scenes using your VeilMode sidecar (auto-skip or preview indicators)',
                ),
                if (!exoActive)
                  const SettingSwitchTile(
                    pref: SettingsService.useExoPlayer,
                    icon: Symbols.play_circle_rounded,
                    title: 'Use ExoPlayer (Required for VeilMode)',
                    subtitle: 'VeilMode audio muting and subtitle censoring run inside ExoPlayer',
                  ),
                const SettingSwitchTile(
                  pref: SettingsService.famvidFilterEnabled,
                  icon: Symbols.hearing_disabled_rounded,
                  title: 'Word-Level Profanity Muting',
                  subtitle:
                      'Mutes flagged words and censors subtitles using your VeilMode sidecar (forces decoded PCM while active)',
                ),
                if (filterEnabled)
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
            if (sceneEnabled)
              SettingsGroup(
                title: 'Scene Detection',
                children: [
                  const SettingSwitchTile(
                    pref: SettingsService.veilModeSceneAutoSkipEnabled,
                    icon: Symbols.skip_next_rounded,
                    title: 'Auto-Skip Flagged Scenes',
                    subtitle: 'Automatically jumps past flagged scenes (off = preview banners only)',
                  ),
                  if (sceneAutoSkip)
                    const SettingSwitchTile(
                      pref: SettingsService.veilModeScenePauseForRecap,
                      icon: Symbols.pause_circle_rounded,
                      title: 'Pause to Show Recap',
                      subtitle:
                          'Briefly pauses after skipping so you can read the plot recap, then auto-resumes',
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
                        : 'Shows a compact ${v}s countdown before a flagged scene starts',
                    options: const [
                      DialogOption(value: 0, title: 'Off', subtitle: 'Jump or alert immediately with no countdown'),
                      DialogOption(value: 2, title: '2 s', subtitle: 'Brief heads-up'),
                      DialogOption(value: 3, title: '3 s (Default)', subtitle: 'Clear warning during lead-in scenes'),
                      DialogOption(value: 5, title: '5 s', subtitle: 'Extra time to decide on manual skip'),
                      DialogOption(value: 8, title: '8 s', subtitle: 'Early warning'),
                    ],
                  ),
                ],
              ),
            if (filterEnabled)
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
            if (filterEnabled)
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
            if (filterEnabled || sceneEnabled || devModeEnabled)
              SettingsGroup(
                title: 'Connection',
                children: [_sidecarUrlTile(context)],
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
          currentUrl.isEmpty ? 'Not set (e.g. https://filter.yourdomain.com or http://192.168.1.x:8787)' : currentUrl,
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
            await SettingsService.instance.write(SettingsService.famvidSidecarUrl, saved);
          }
        },
      ),
    );
  }
}
