// lyrics_service.dart
// Synced lyrics via LRCLIB (free, no API key): https://lrclib.net
// Falls back to plain lyrics, caches per title+artist in memory + prefs.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class LyricLine {
  final Duration time;
  final String text;
  const LyricLine(this.time, this.text);
}

class LyricsResult {
  final List<LyricLine> synced;
  final String? plain;
  const LyricsResult({this.synced = const [], this.plain});
  bool get isEmpty => synced.isEmpty && (plain == null || plain!.trim().isEmpty);
  bool get hasSynced => synced.isNotEmpty;
}

class LyricsService {
  LyricsService._();
  static final LyricsService instance = LyricsService._();

  static const _cacheKey = 'sm_lyrics_cache_v1';
  final Map<String, LyricsResult> _mem = {};
  Map<String, dynamic>? _disk;

  /// Strip "(Official Video)", "[Lyrics]", "ft. ..." noise for matching.
  static String cleanTitle(String raw) {
    var t = raw;
    t = t.replaceAll(RegExp(r'\([^)]*\)'), ' ');
    t = t.replaceAll(RegExp(r'\[[^\]]*\]'), ' ');
    t = t.replaceAll(
        RegExp(
            r'\b(official|video|audio|lyrics?|lyrical|hd|4k|full song|visualizer|remastered)\b',
            caseSensitive: false),
        ' ');
    // "Artist - Title" uploads: keep the part after the first dash.
    if (t.contains(' - ')) t = t.split(' - ').sublist(1).join(' - ');
    return t.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String cleanArtist(String raw) {
    var a = raw.replaceAll(RegExp(r'\s*-\s*Topic$', caseSensitive: false), '');
    a = a.split(RegExp(r'\b(feat\.?|ft\.?|featuring)\b', caseSensitive: false)).first;
    return a.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Parse LRC: [mm:ss.xx]text (multiple stamps per line supported).
  static List<LyricLine> parseLrc(String lrc) {
    final out = <LyricLine>[];
    final stamp = RegExp(r'\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]');
    for (final rawLine in lrc.split('\n')) {
      final matches = stamp.allMatches(rawLine).toList();
      if (matches.isEmpty) continue;
      final text = rawLine.replaceAll(stamp, '').trim();
      for (final m in matches) {
        final min = int.parse(m.group(1)!);
        final sec = int.parse(m.group(2)!);
        var ms = 0;
        final frac = m.group(3);
        if (frac != null) {
          ms = int.parse(frac.padRight(3, '0').substring(0, 3));
        }
        out.add(LyricLine(Duration(minutes: min, seconds: sec, milliseconds: ms), text));
      }
    }
    out.sort((a, b) => a.time.compareTo(b.time));
    return out;
  }

  String _key(String title, String artist) =>
      '${cleanTitle(title).toLowerCase()}|${cleanArtist(artist).toLowerCase()}';

  Future<LyricsResult> fetch({
    required String title,
    required String artist,
    Duration? duration,
  }) async {
    final key = _key(title, artist);
    final hit = _mem[key];
    if (hit != null) return hit;

    // Disk cache.
    try {
      final prefs = await SharedPreferences.getInstance();
      _disk ??= jsonDecode(prefs.getString(_cacheKey) ?? '{}') as Map<String, dynamic>;
      final cached = _disk![key];
      if (cached is Map) {
        final syncedRaw = cached['synced'] as String?;
        final result = LyricsResult(
          synced: syncedRaw == null ? const [] : parseLrc(syncedRaw),
          plain: cached['plain'] as String?,
        );
        if (!result.isEmpty) {
          _mem[key] = result;
          return result;
        }
      }
    } catch (_) {}

    final cleanT = cleanTitle(title);
    final cleanA = cleanArtist(artist);
    LyricsResult result = const LyricsResult();

    // 1) Exact get (best match, uses duration when known).
    try {
      final params = {
        'track_name': cleanT,
        'artist_name': cleanA,
        if (duration != null && duration.inSeconds > 0)
          'duration': '${duration.inSeconds}',
      };
      final uri = Uri.https('lrclib.net', '/api/get', params);
      final resp = await http.get(uri, headers: {
        'User-Agent': 'SoundMind v1.0 (https://github.com/tahseenalam345-tech/SoundMind-Ai)',
      }).timeout(const Duration(seconds: 10));
      if (resp.statusCode == 200) {
        result = _fromJson(jsonDecode(resp.body) as Map<String, dynamic>);
      }
    } catch (e) {
      debugPrint('LyricsService get failed: $e');
    }

    // 2) Search fallback: pick first with synced lyrics, else first plain.
    if (result.isEmpty) {
      try {
        final uri = Uri.https('lrclib.net', '/api/search', {
          'track_name': cleanT,
          'artist_name': cleanA,
        });
        final resp = await http.get(uri, headers: {
          'User-Agent': 'SoundMind v1.0 (https://github.com/tahseenalam345-tech/SoundMind-Ai)',
        }).timeout(const Duration(seconds: 10));
        if (resp.statusCode == 200) {
          final list = (jsonDecode(resp.body) as List).whereType<Map<String, dynamic>>();
          Map<String, dynamic>? best;
          for (final item in list) {
            if ((item['syncedLyrics'] as String?)?.trim().isNotEmpty ?? false) {
              best = item;
              break;
            }
            best ??= item;
          }
          if (best != null) result = _fromJson(best);
        }
      } catch (e) {
        debugPrint('LyricsService search failed: $e');
      }
    }

    if (!result.isEmpty) {
      _mem[key] = result;
      // Persist raw text so synced timing survives restarts.
      try {
        final prefs = await SharedPreferences.getInstance();
        _disk ??= {};
        _disk![key] = {
          'synced': result.hasSynced
              ? result.synced
                  .map((l) =>
                      '[${l.time.inMinutes.toString().padLeft(2, '0')}:${(l.time.inSeconds % 60).toString().padLeft(2, '0')}.${(l.time.inMilliseconds % 1000).toString().padLeft(3, '0')}]${l.text}')
                  .join('\n')
              : null,
          'plain': result.plain,
        };
        // Keep cache bounded.
        if (_disk!.length > 60) {
          final keys = _disk!.keys.take(_disk!.length - 60).toList();
          for (final k in keys) {
            _disk!.remove(k);
          }
        }
        await prefs.setString(_cacheKey, jsonEncode(_disk));
      } catch (_) {}
    }
    return result;
  }

  LyricsResult _fromJson(Map<String, dynamic> json) {
    final syncedRaw = json['syncedLyrics'] as String?;
    final plain = json['plainLyrics'] as String?;
    return LyricsResult(
      synced: (syncedRaw == null || syncedRaw.trim().isEmpty)
          ? const []
          : parseLrc(syncedRaw),
      plain: plain,
    );
  }
}
