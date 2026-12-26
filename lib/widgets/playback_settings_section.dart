// playback_settings_section.dart
// Settings section: streaming quality, SponsorBlock, skip silence,
// history & stats, playlist M3U export/import.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../screens/history_stats_screen.dart';
import '../services/audio_player_service.dart';
import '../services/playlist_m3u_service.dart';
import '../services/user_preferences_service.dart';

class PlaybackSettingsSection extends StatelessWidget {
  final Color accentColor;
  final bool isDark;
  const PlaybackSettingsSection({
    super.key,
    required this.accentColor,
    required this.isDark,
  });

  static const _qualityLabels = {
    'auto': 'Auto (recommended)',
    'high': 'High · ~128 kbps',
    'medium': 'Medium · ~96 kbps',
    'low': 'Low · data saver',
  };

  @override
  Widget build(BuildContext context) {
    final textColor = isDark ? Colors.white : Colors.black87;
    final muted = isDark ? Colors.white60 : Colors.black54;
    return ListenableBuilder(
      listenable: UserPreferencesService.instance,
      builder: (context, _) {
        final prefs = UserPreferencesService.instance;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 24, 4, 12),
              child: Text('Player & Library',
                  style: TextStyle(
                      color: textColor, fontSize: 16, fontWeight: FontWeight.bold)),
            ),
            Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: [
                  accentColor.withValues(alpha: isDark ? 0.14 : 0.08),
                  accentColor.withValues(alpha: 0.03),
                ], begin: Alignment.topLeft, end: Alignment.bottomRight),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: accentColor.withValues(alpha: 0.18)),
              ),
              child: Column(
                children: [
                  _row(
                    context,
                    icon: Icons.high_quality_rounded,
                    label: 'Streaming Quality',
                    value: _qualityLabels[prefs.streamingQuality] ?? 'Auto',
                    textColor: textColor,
                    muted: muted,
                    onTap: () => _qualityDialog(context),
                  ),
                  _divider(muted),
                  _switchRow(
                    icon: Icons.fast_forward_rounded,
                    label: 'SponsorBlock',
                    subtitle: 'Skip sponsor & non-music parts',
                    value: prefs.sponsorBlockEnabled,
                    textColor: textColor,
                    muted: muted,
                    onChanged: prefs.setSponsorBlockEnabled,
                  ),
                  _divider(muted),
                  _switchRow(
                    icon: Icons.volume_off_rounded,
                    label: 'Skip Silence',
                    subtitle: 'Skip silent parts while playing',
                    value: prefs.skipSilenceEnabled,
                    textColor: textColor,
                    muted: muted,
                    onChanged: (v) async {
                      await prefs.setSkipSilenceEnabled(v);
                      await AudioPlayerService.instance.applySkipSilencePreference();
                    },
                  ),
                  _divider(muted),
                  _row(
                    context,
                    icon: Icons.bar_chart_rounded,
                    label: 'History & Stats',
                    value: 'View',
                    textColor: textColor,
                    muted: muted,
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => HistoryStatsScreen(accentColor: accentColor),
                    )),
                  ),
                  _divider(muted),
                  _row(
                    context,
                    icon: Icons.playlist_add_check_rounded,
                    label: 'Export Playlists (M3U)',
                    value: 'Share',
                    textColor: textColor,
                    muted: muted,
                    onTap: () => _exportPlaylists(context),
                  ),
                  _divider(muted),
                  _row(
                    context,
                    icon: Icons.playlist_add_rounded,
                    label: 'Import Playlist (M3U)',
                    value: 'Paste',
                    textColor: textColor,
                    muted: muted,
                    onTap: () => _importDialog(context),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _divider(Color muted) => Divider(
        height: 1,
        indent: 56,
        color: muted.withValues(alpha: 0.15),
      );

  Widget _row(
    BuildContext context, {
    required IconData icon,
    required String label,
    required String value,
    required Color textColor,
    required Color muted,
    required VoidCallback onTap,
  }) {
    return ListTile(
      leading: Icon(icon, color: accentColor),
      title: Text(label, style: TextStyle(color: textColor)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(value, style: TextStyle(color: muted, fontSize: 13)),
          Icon(Icons.chevron_right_rounded, color: muted),
        ],
      ),
      onTap: onTap,
    );
  }

  Widget _switchRow({
    required IconData icon,
    required String label,
    required String subtitle,
    required bool value,
    required Color textColor,
    required Color muted,
    required ValueChanged<bool> onChanged,
  }) {
    return SwitchListTile(
      secondary: Icon(icon, color: accentColor),
      title: Text(label, style: TextStyle(color: textColor)),
      subtitle: Text(subtitle, style: TextStyle(color: muted, fontSize: 12)),
      value: value,
      activeThumbColor: accentColor,
      onChanged: onChanged,
    );
  }

  void _qualityDialog(BuildContext context) {
    final prefs = UserPreferencesService.instance;
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Streaming Quality'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final entry in _qualityLabels.entries)
              RadioListTile<String>(
                title: Text(entry.value),
                value: entry.key,
                // ignore: deprecated_member_use
                groupValue: prefs.streamingQuality,
                activeColor: accentColor,
                // ignore: deprecated_member_use
                onChanged: (v) {
                  if (v != null) prefs.setStreamingQuality(v);
                  Navigator.pop(dialogContext);
                },
              ),
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('Applies to the next song you play.',
                  style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _exportPlaylists(BuildContext context) async {
    try {
      final m3u = await PlaylistM3uService.instance.exportAllPlaylists();
      if (m3u.trim().isEmpty) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('No playlists to export yet.')),
          );
        }
        return;
      }
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/soundmind-playlists.m3u');
      await file.writeAsString(m3u);
      await Share.shareXFiles([XFile(file.path)], text: 'SoundMind playlists');
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Export failed: $e')),
        );
      }
    }
  }

  void _importDialog(BuildContext context) {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Import Playlist (M3U)'),
        content: TextField(
          controller: controller,
          maxLines: 8,
          decoration: const InputDecoration(
            hintText: 'Paste M3U playlist content here...',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              final text = controller.text.trim();
              Navigator.pop(dialogContext);
              if (text.isEmpty) return;
              try {
                final (name, added, skipped) =
                    await PlaylistM3uService.instance.importM3u(text);
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: Text(
                        '"$name" imported: $added songs added${skipped > 0 ? ', $skipped skipped (not in library)' : ''}.'),
                  ));
                }
              } catch (e) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Import failed: $e')),
                  );
                }
              }
            },
            child: const Text('Import'),
          ),
        ],
      ),
    );
  }
}
