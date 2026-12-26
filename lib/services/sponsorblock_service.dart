// sponsorblock_service.dart
// SponsorBlock segments (sponsor / self-promo / interaction reminders /
// non-music parts) for online tracks: https://sponsor.ajay.app
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

class SponsorSegment {
  final Duration start;
  final Duration end;
  final String category;
  const SponsorSegment(this.start, this.end, this.category);
}

class SponsorBlockService {
  SponsorBlockService._();
  static final SponsorBlockService instance = SponsorBlockService._();

  static const categories = ['sponsor', 'selfpromo', 'interaction', 'music_offtopic'];
  final Map<String, List<SponsorSegment>> _cache = {};

  Future<List<SponsorSegment>> segmentsFor(String videoId) async {
    final hit = _cache[videoId];
    if (hit != null) return hit;
    var segments = const <SponsorSegment>[];
    try {
      final uri = Uri.https('sponsor.ajay.app', '/api/skipSegments', {
        'videoID': videoId,
        'categories': jsonEncode(categories),
      });
      final resp = await http.get(uri).timeout(const Duration(seconds: 8));
      if (resp.statusCode == 200) {
        final list = jsonDecode(resp.body) as List;
        segments = list.whereType<Map<String, dynamic>>().map((m) {
          final seg = (m['segment'] as List).cast<num>();
          return SponsorSegment(
            Duration(milliseconds: (seg[0] * 1000).round()),
            Duration(milliseconds: (seg[1] * 1000).round()),
            m['category'] as String? ?? 'sponsor',
          );
        }).where((s) => s.end > s.start).toList()
          ..sort((a, b) => a.start.compareTo(b.start));
      }
      // 404 = no segments for this video, a normal result.
    } catch (e) {
      debugPrint('SponsorBlock fetch failed: $e');
    }
    _cache[videoId] = segments;
    return segments;
  }

  /// Segment containing [pos] (with a small head start so the skip lands
  /// before the sponsor actually begins), or null.
  static SponsorSegment? segmentAt(List<SponsorSegment> segments, Duration pos) {
    for (final s in segments) {
      if (pos >= s.start - const Duration(milliseconds: 250) && pos < s.end - const Duration(milliseconds: 500)) {
        return s;
      }
      if (s.start > pos) break;
    }
    return null;
  }
}
