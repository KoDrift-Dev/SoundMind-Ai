// lyrics_sheet.dart
// Synced lyrics sheet: current line highlighted + auto-scrolled,
// tap a line to seek. Plain lyrics fallback when no synced version.
import 'dart:async';

import 'package:flutter/material.dart';

import '../models/track.dart';
import '../services/audio_player_service.dart';
import '../services/lyrics_service.dart';

class LyricsSheet extends StatefulWidget {
  final Track track;
  final Color accentColor;
  const LyricsSheet({super.key, required this.track, required this.accentColor});

  static void show(BuildContext context, {required Track track, required Color accentColor}) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      showDragHandle: false, // custom handle inside; avoid double handle
      builder: (_) => LyricsSheet(track: track, accentColor: accentColor),
    );
  }

  @override
  State<LyricsSheet> createState() => _LyricsSheetState();
}

class _LyricsSheetState extends State<LyricsSheet> {
  LyricsResult? _result;
  bool _loading = true;
  int _activeIndex = -1;
  final ScrollController _scroll = ScrollController();
  StreamSubscription<Duration>? _posSub;

  @override
  void initState() {
    super.initState();
    _load();
    _posSub = AudioPlayerService.instance.player.positionStream.listen(_onPosition);
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final dur = widget.track.duration != null && widget.track.duration! > 0
        ? Duration(milliseconds: widget.track.duration!)
        : AudioPlayerService.instance.player.duration;
    final result = await LyricsService.instance.fetch(
      title: widget.track.title,
      artist: widget.track.artist,
      duration: dur,
    );
    if (!mounted) return;
    setState(() {
      _result = result;
      _loading = false;
    });
    _onPosition(AudioPlayerService.instance.player.position);
  }

  void _onPosition(Duration pos) {
    final lines = _result?.synced;
    if (lines == null || lines.isEmpty) return;
    var idx = -1;
    for (var i = 0; i < lines.length; i++) {
      if (pos >= lines[i].time) {
        idx = i;
      } else {
        break;
      }
    }
    if (idx != _activeIndex && mounted) {
      setState(() => _activeIndex = idx);
      if (idx >= 0 && _scroll.hasClients) {
        // Keep the active line near the upper third.
        final target = (idx * 52.0 - 140).clamp(0.0, _scroll.position.maxScrollExtent);
        _scroll.animateTo(target,
            duration: const Duration(milliseconds: 450), curve: Curves.easeOutCubic);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? const Color(0xFF14102B) : Colors.white;
    final textColor = isDark ? Colors.white : Colors.black87;
    final muted = isDark ? Colors.white60 : Colors.black54;
    final result = _result;

    return SafeArea(
      child: Container(
        height: MediaQuery.of(context).size.height * 0.78,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: Column(
          children: [
            const SizedBox(height: 10),
            Container(
              width: 44,
              height: 5,
              decoration: BoxDecoration(
                color: muted.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 4),
              child: Row(
                children: [
                  Icon(Icons.lyrics_rounded, color: widget.accentColor),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(widget.track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: textColor, fontWeight: FontWeight.bold, fontSize: 16)),
                        Text(widget.track.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: muted, fontSize: 13)),
                      ],
                    ),
                  ),
                  if (result?.hasSynced ?? false)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: widget.accentColor.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text('Synced',
                          style: TextStyle(color: widget.accentColor, fontSize: 11, fontWeight: FontWeight.bold)),
                    ),
                ],
              ),
            ),
            Expanded(child: _body(textColor, muted)),
          ],
        ),
      ),
    );
  }

  Widget _body(Color textColor, Color muted) {
    if (_loading) {
      return Center(child: CircularProgressIndicator(color: widget.accentColor));
    }
    final result = _result;
    if (result == null || result.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.lyrics_outlined, size: 52, color: widget.accentColor),
              const SizedBox(height: 16),
              Text('No lyrics found',
                  style: TextStyle(color: textColor, fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text('Lyrics for "${widget.track.title}" are not available yet.',
                  textAlign: TextAlign.center, style: TextStyle(color: muted)),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: _load,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Try again'),
              ),
            ],
          ),
        ),
      );
    }
    if (result.hasSynced) {
      return ListView.builder(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(28, 20, 28, 60),
        itemCount: result.synced.length,
        itemBuilder: (context, i) {
          final line = result.synced[i];
          final active = i == _activeIndex;
          return InkWell(
            onTap: () => AudioPlayerService.instance.player.seek(line.time),
            borderRadius: BorderRadius.circular(12),
            child: Container(
              height: 52,
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                line.text.isEmpty ? '♪' : line.text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: active ? widget.accentColor : muted,
                  fontSize: active ? 20 : 16,
                  fontWeight: active ? FontWeight.bold : FontWeight.w500,
                  height: 1.25,
                ),
              ),
            ),
          );
        },
      );
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 20, 28, 60),
      child: Text(result.plain!.trim(),
          style: TextStyle(color: textColor, fontSize: 16, height: 1.6)),
    );
  }
}
