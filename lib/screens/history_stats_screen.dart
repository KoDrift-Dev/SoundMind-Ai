// history_stats_screen.dart
// Listening history & stats: total plays, top tracks/artists, recent.
import 'package:flutter/material.dart';

import '../core/widgets/ambient_background.dart';
import '../models/track.dart';
import '../repositories/audio_repository.dart';
import '../services/audio_player_service.dart';
import '../widgets/premium_pill.dart';
import '../widgets/skeleton_loading.dart';

class HistoryStatsScreen extends StatefulWidget {
  final Color accentColor;
  const HistoryStatsScreen({super.key, required this.accentColor});

  @override
  State<HistoryStatsScreen> createState() => _HistoryStatsScreenState();
}

class _HistoryStatsScreenState extends State<HistoryStatsScreen> {
  bool _loading = true;
  List<Track> _recent = [];
  List<Track> _topTracks = [];
  List<MapEntry<String, int>> _topArtists = [];
  int _totalPlays = 0;
  int _favorites = 0;
  int _libraryCount = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final repo = AudioRepository.instance;
    final recent = await repo.getRecentlyPlayed(limit: 30);
    final all = (await repo.getExistingTrackMap()).values.toList();
    final played = all.where((t) => t.playCount > 0).toList()
      ..sort((a, b) => b.playCount.compareTo(a.playCount));
    final artistPlays = <String, int>{};
    for (final t in played) {
      final artist = t.artist.trim().isEmpty ? 'Unknown artist' : t.artist.trim();
      artistPlays[artist] = (artistPlays[artist] ?? 0) + t.playCount;
    }
    final topArtists = artistPlays.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    if (!mounted) return;
    setState(() {
      _recent = recent;
      _topTracks = played.take(10).toList();
      _topArtists = topArtists.take(10).toList();
      _totalPlays = played.fold(0, (sum, t) => sum + t.playCount);
      _favorites = all.where((t) => t.isFavorite).length;
      _libraryCount = all.length;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final textColor = isDark ? Colors.white : Colors.black87;
    final muted = isDark ? Colors.white60 : Colors.black54;

    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(child: AmbientBackground(isThemeOne: isDark)),
          SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    IconButton(
                      icon: Icon(Icons.arrow_back_rounded, color: textColor),
                      onPressed: () => Navigator.pop(context),
                    ),
                    Text('History & Stats',
                        style: TextStyle(
                            color: textColor, fontSize: 20, fontWeight: FontWeight.bold)),
                  ],
                ),
                Expanded(
                  child: _loading
                      ? SingleChildScrollView(child: SkeletonTrackRows(isDark: Theme.of(context).brightness == Brightness.dark, count: 9))
                      : ListView(
                          physics: const BouncingScrollPhysics(),
                          padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
                          children: [
                            Row(
                              children: [
                                _statCard('Total plays', '$_totalPlays', Icons.play_circle_fill_rounded, textColor, muted),
                                const SizedBox(width: 12),
                                _statCard('Favorites', '$_favorites', Icons.favorite_rounded, textColor, muted),
                                const SizedBox(width: 12),
                                _statCard('Library', '$_libraryCount', Icons.library_music_rounded, textColor, muted),
                              ],
                            ),
                            if (_topTracks.isEmpty && _recent.isEmpty) ...[
                              const SizedBox(height: 48),
                              Center(
                                child: Text('No listening history yet.\nPlay some music and your stats will appear here.',
                                    textAlign: TextAlign.center, style: TextStyle(color: muted)),
                              ),
                            ],
                            if (_topArtists.isNotEmpty) ...[
                              _header('Top Artists', textColor),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  for (final e in _topArtists)
                                    PremiumPill(
                                      label: e.key,
                                      trailingLabel: '${e.value}',
                                      selected: false,
                                      isDark: isDark,
                                      accentColor: widget.accentColor,
                                      icon: Icons.person_rounded,
                                      height: 36,
                                      fontSize: 12,
                                    ),
                                ],
                              ),
                            ],
                            if (_topTracks.isNotEmpty) ...[
                              _header('Most Played', textColor),
                              for (var i = 0; i < _topTracks.length; i++)
                                _trackTile(_topTracks[i], '${i + 1}', '${_topTracks[i].playCount} plays', textColor, muted),
                            ],
                            if (_recent.isNotEmpty) ...[
                              _header('Recently Played', textColor),
                              for (final t in _recent)
                                _trackTile(t, null, _ago(t.lastPlayed), textColor, muted),
                            ],
                          ],
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _header(String title, Color textColor) => Padding(
        padding: const EdgeInsets.only(top: 28, bottom: 12),
        child: Text(title,
            style: TextStyle(color: textColor, fontSize: 17, fontWeight: FontWeight.bold)),
      );

  Widget _statCard(String label, String value, IconData icon, Color textColor, Color muted) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
        decoration: BoxDecoration(
          gradient: LinearGradient(colors: [
            widget.accentColor.withValues(alpha: 0.22),
            widget.accentColor.withValues(alpha: 0.06),
          ], begin: Alignment.topLeft, end: Alignment.bottomRight),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: widget.accentColor.withValues(alpha: 0.25)),
        ),
        child: Column(
          children: [
            Icon(icon, color: widget.accentColor),
            const SizedBox(height: 8),
            Text(value,
                style: TextStyle(color: textColor, fontSize: 20, fontWeight: FontWeight.bold)),
            Text(label, style: TextStyle(color: muted, fontSize: 11)),
          ],
        ),
      ),
    );
  }

  Widget _trackTile(Track t, String? rank, String trailing, Color textColor, Color muted) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: rank == null
          ? Icon(Icons.music_note_rounded, color: widget.accentColor)
          : SizedBox(
              width: 28,
              child: Text(rank,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: widget.accentColor, fontWeight: FontWeight.bold)),
            ),
      title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis,
          style: TextStyle(color: textColor)),
      subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis,
          style: TextStyle(color: muted)),
      trailing: Text(trailing, style: TextStyle(color: muted, fontSize: 12)),
      onTap: () => AudioPlayerService.instance.loadPlaylist([t], 0),
    );
  }

  String _ago(DateTime? dt) {
    if (dt == null) return '';
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }
}
