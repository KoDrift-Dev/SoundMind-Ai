// playback_settings_section.dart
// Settings section: streaming quality, SponsorBlock, skip silence,
// history & stats, playlist M3U export/import.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../screens/history_stats_screen.dart';
import '../services/audio_player_service.dart';
import '../core/constants/app_typography.dart';
import '../core/widgets/section_header.dart';
import '../services/playlist_m3u_service.dart';
import '../services/taste_profile_service.dart';
import '../services/user_preferences_service.dart';

class PlaybackSettingsSection extends StatelessWidget {
  final Color accentColor;
  final bool isDark;
  final String searchQuery;
  const PlaybackSettingsSection({
    super.key,
    required this.accentColor,
    required this.isDark,
    this.searchQuery = '',
  });

  bool _matches(List<String> terms) {
    final q = searchQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    return terms.any((t) => t.toLowerCase().contains(q));
  }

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
        final qualityMatch = _matches(['Player & Library', 'Streaming Quality', 'quality', 'data saver']);
        final sponsorMatch = _matches(['Player & Library', 'SponsorBlock', 'sponsor', 'skip']);
        final silenceMatch = _matches(['Player & Library', 'Skip Silence', 'silence', 'skip']);
        final statsMatch = _matches(['Player & Library', 'History & Stats', 'history', 'stats']);
        final exportMatch = _matches(['Player & Library', 'Export Playlists (M3U)', 'export', 'playlist', 'm3u']);
        final importMatch = _matches(['Player & Library', 'Import Playlist (M3U)', 'import', 'playlist', 'm3u']);
        final tasteMatch = _matches(['Player & Library', 'Reset Taste Profile', 'taste', 'personalization', 'feed', 'reset']);
        final searchHistMatch = _matches(['Player & Library', 'Clear Search History', 'search history', 'recent searches', 'clear']);
        if (!qualityMatch && !sponsorMatch && !silenceMatch && !statsMatch &&
            !exportMatch && !importMatch && !tasteMatch && !searchHistMatch) {
          return const SizedBox.shrink();
        }
        final rows = <Widget>[
          if (qualityMatch)
            _row(context, icon: Icons.high_quality_rounded, label: 'Streaming Quality',
              value: _qualityLabels[prefs.streamingQuality] ?? 'Auto',
              textColor: textColor, muted: muted, onTap: () => _qualityDialog(context)),
          if (sponsorMatch)
            _switchRow(icon: Icons.fast_forward_rounded, label: 'SponsorBlock',
              subtitle: 'Skip sponsor & non-music parts', value: prefs.sponsorBlockEnabled,
              textColor: textColor, muted: muted, onChanged: prefs.setSponsorBlockEnabled),
          if (silenceMatch)
            _switchRow(icon: Icons.volume_off_rounded, label: 'Skip Silence',
              subtitle: 'Skip silent parts while playing', value: prefs.skipSilenceEnabled,
              textColor: textColor, muted: muted,
              onChanged: (v) async {
                await prefs.setSkipSilenceEnabled(v);
                await AudioPlayerService.instance.applySkipSilencePreference();
              }),
          if (statsMatch)
            _row(context, icon: Icons.bar_chart_rounded, label: 'History & Stats', value: 'View',
              textColor: textColor, muted: muted,
              onTap: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => HistoryStatsScreen(accentColor: accentColor)))),
          if (exportMatch)
            _row(context, icon: Icons.playlist_add_check_rounded, label: 'Export Playlists (M3U)',
              value: 'Share', textColor: textColor, muted: muted,
              onTap: () => _exportPlaylists(context)),
          if (importMatch)
            _row(context, icon: Icons.playlist_add_rounded, label: 'Import Playlist (M3U)',
              value: 'Paste', textColor: textColor, muted: muted,
              onTap: () => _importDialog(context)),
          if (tasteMatch)
            _row(context, icon: Icons.psychology_rounded, label: 'Reset Taste Profile',
              value: 'Reset', textColor: textColor, muted: muted,
              onTap: () => _confirmResetTaste(context)),
          if (searchHistMatch)
            _row(context, icon: Icons.search_off_rounded, label: 'Clear Search History',
              value: 'Clear', textColor: textColor, muted: muted,
              onTap: () => _confirmClearSearchHistory(context)),
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 22, 2, 10),
              child: Row(
                children: [
                  PremiumSectionIcon(
                      icon: Icons.play_circle_rounded,
                      accentColor: accentColor,
                      size: 30),
                  const SizedBox(width: 10),
                  Text('PLAYER & LIBRARY',
                      style: TextStyle(
                          color: muted,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.8)),
                ],
              ),
            ),
            Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: isDark
                      ? [
                          const Color(0xFF161D31).withValues(alpha: 0.82),
                          const Color(0xFF111827).withValues(alpha: 0.68),
                        ]
                      : [Colors.white, const Color(0xFFF8FAFC)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.08)
                        : const Color(0xFFCBD5E1)),
                boxShadow: [
                  BoxShadow(
                    color: isDark
                        ? Colors.black.withValues(alpha: 0.25)
                        : const Color(0xFF0F172A).withValues(alpha: 0.05),
                    blurRadius: 10,
                    offset: const Offset(0, 3),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: Column(
                  children: [
                    for (var i = 0; i < rows.length; i++) ...[
                      if (i > 0) _divider(muted),
                      rows[i],
                    ],
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _iconTile(IconData icon) => Container(
        width: 32,
        height: 32,
        decoration: BoxDecoration(
          color: accentColor.withValues(alpha: isDark ? 0.16 : 0.12),
          borderRadius: BorderRadius.circular(9),
        ),
        child: Icon(icon, color: accentColor, size: 17),
      );

  Future<void> _confirmResetTaste(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reset Taste Profile?'),
        content: const Text(
            'Your feed will go back to the general mix and SoundMind will learn your taste again from scratch. Playlists, favorites and downloads stay safe.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Reset')),
        ],
      ),
    );
    if (ok != true) return;
    await TasteProfileService.instance.resetProfile();
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Taste profile reset - feed is general again.')));
    }
  }

  Future<void> _confirmClearSearchHistory(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear Search History?'),
        content: const Text(
            'Recent searches (online + local) will be removed. Your taste profile stays.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Clear')),
        ],
      ),
    );
    if (ok != true) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('local_search_history');
    await prefs.remove('online_search_history');
    await TasteProfileService.instance.clearRecentSearches();
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Search history cleared.')));
    }
  }

  Widget _divider(Color muted) => Divider(
        height: 1,
        indent: 59,
        color: muted.withValues(alpha: 0.15),
      );

  // Same metrics as the older settings rows, at the average size of the
  // two designs: 15/12 padding, 32px tile, 14.5 title, 13 value.
  Widget _row(
    BuildContext context, {
    required IconData icon,
    required String label,
    required String value,
    required Color textColor,
    required Color muted,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
        child: Row(
          children: [
            _iconTile(icon),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AppTypography.uiFont,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  color: textColor,
                ),
              ),
            ),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 150),
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AppTypography.uiFont,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: muted,
                ),
              ),
            ),
            const SizedBox(width: 4),
            Icon(Icons.chevron_right_rounded, size: 19, color: muted),
          ],
        ),
      ),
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
    return InkWell(
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
        child: Row(
          children: [
            _iconTile(icon),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AppTypography.uiFont,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: textColor,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AppTypography.uiFont,
                      fontSize: 11.5,
                      color: muted,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Transform.scale(
              scale: 0.85,
              child: Switch(
                value: value,
                activeThumbColor: accentColor,
                onChanged: onChanged,
              ),
            ),
          ],
        ),
      ),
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
