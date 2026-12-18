// taste_profile_service.dart
//
// On-device taste profile: learns what the user actually likes from
// plays (completion %), early skips, searches, likes and repeats, and
// ranks feed candidates by taste match. Everything stays on the phone
// (SharedPreferences JSON) — no server, no account.
//
// Cold start (onboarding skipped, no history): profile is empty, the
// home feed falls back to a general trending + latest + mixed-genre
// feed, and every play/search/like from then on shapes the profile.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/track.dart';
import '../online/models/online_search_result.dart';

class TasteProfileService {
  TasteProfileService._internal();
  static final TasteProfileService instance = TasteProfileService._internal();

  static const String _key = 'sm_taste_profile_v1';

  /// Scores decay so recent taste wins over old habits.
  static const double _decayPerDay = 0.985;

  final Map<String, double> _artists = {};
  final Map<String, double> _genres = {};
  final Map<String, double> _keywords = {};
  final List<String> _recentSearches = [];
  int _eventCount = 0;
  int _lastDecayMs = 0;
  bool _loaded = false;
  Future<void>? _loading;
  Timer? _saveTimer;

  bool get hasProfile => _eventCount >= 3 || _artists.isNotEmpty || _genres.isNotEmpty;
  bool get isColdStart => !hasProfile;
  int get eventCount => _eventCount;
  List<String> get recentSearches => List.unmodifiable(_recentSearches);

  List<MapEntry<String, double>> get topArtists => _sorted(_artists);
  List<MapEntry<String, double>> get topGenres => _sorted(_genres);
  List<MapEntry<String, double>> get topKeywords => _sorted(_keywords);

  List<MapEntry<String, double>> _sorted(Map<String, double> m) {
    final entries = m.entries.where((e) => e.value > 0.05).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return entries;
  }

  Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _readMap(decoded['artists'], _artists);
          _readMap(decoded['genres'], _genres);
          _readMap(decoded['keywords'], _keywords);
          final searches = decoded['searches'];
          if (searches is List) {
            _recentSearches.addAll(searches.map((e) => e.toString()).take(30));
          }
          _eventCount = (decoded['events'] as num?)?.toInt() ?? 0;
          _lastDecayMs = (decoded['lastDecay'] as num?)?.toInt() ?? 0;
        }
      }
      _applyDecay();
    } catch (e) {
      debugPrint('TasteProfile load error: $e');
    } finally {
      _loaded = true;
    }
  }

  void _readMap(dynamic raw, Map<String, double> into) {
    if (raw is Map) {
      raw.forEach((k, v) {
        if (v is num) into[k.toString()] = v.toDouble();
      });
    }
  }

  void _applyDecay() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_lastDecayMs == 0) {
      _lastDecayMs = now;
      return;
    }
    final days = (now - _lastDecayMs) / Duration.millisecondsPerDay;
    if (days < 1) return;
    final factor = math.pow(_decayPerDay, days).toDouble();
    for (final map in [_artists, _genres, _keywords]) {
      map.updateAll((_, v) => v * factor);
      map.removeWhere((_, v) => v.abs() < 0.05);
    }
    _lastDecayMs = now;
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    // Throttled: a burst of plays/skips writes once, never per-event IO
    // on the UI path.
    _saveTimer = Timer(const Duration(seconds: 2), () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
          _key,
          jsonEncode({
            'artists': _artists,
            'genres': _genres,
            'keywords': _keywords,
            'searches': _recentSearches,
            'events': _eventCount,
            'lastDecay': _lastDecayMs,
          }),
        );
      } catch (e) {
        debugPrint('TasteProfile save error: $e');
      }
    });
  }

  // ── Signal recording ────────────────────────────────────────────────

  static const Set<String> _stopWords = {
    'the', 'and', 'feat', 'ft', 'official', 'video', 'audio', 'song',
    'songs', 'music', 'lyrics', 'lyrical', 'hd', 'full', 'new', 'latest',
    'hits', 'hit', 'best', 'top', 'with', 'from', 'pakistani', 'indian',
    'desi', 'viral', 'trending', 'playlist',
  };

  /// Language / mood / style hints worth learning from titles & queries.
  static const List<String> _signalWords = [
    'punjabi', 'urdu', 'hindi', 'english', 'qawali', 'qawwali', 'sufi',
    'ghazal', 'lofi', 'lo-fi', 'slowed', 'reverb', 'acoustic', 'unplugged',
    'remix', 'coke studio', 'bollywood', 'folk', 'classical', 'rap',
    'hip hop', 'trap', 'edm', 'rock', 'indie', 'devotional', 'naat',
    'hamd', 'tilawat', 'sad', 'romantic', 'party', 'chill', 'live',
  ];

  List<String> _extractKeywords(String text) {
    final lower = text.toLowerCase();
    final found = <String>{};
    for (final w in _signalWords) {
      if (lower.contains(w)) found.add(w);
    }
    for (final token in lower.split(RegExp(r'[^a-z0-9]+'))) {
      if (token.length >= 4 && !_stopWords.contains(token)) {
        found.add(token);
      }
    }
    return found.take(8).toList();
  }

  void _bump(Map<String, double> map, String key, double delta) {
    final k = key.trim().toLowerCase();
    if (k.isEmpty || k == 'unknown artist' || k == 'unknown') return;
    map[k] = ((map[k] ?? 0) + delta).clamp(-20.0, 60.0);
    if (map.length > 300) {
      final sorted = _sorted(map);
      final keep = sorted.take(200).map((e) => e.key).toSet();
      map.removeWhere((key, _) => !keep.contains(key));
    }
  }

  void _applySignal({
    required String title,
    required String artist,
    String? genre,
    required double weight,
  }) {
    if (weight == 0) return;
    _bump(_artists, artist, weight * 1.6);
    if (genre != null && genre.isNotEmpty && genre != 'Online') {
      _bump(_genres, genre, weight * 1.2);
    }
    for (final kw in _extractKeywords('$title $artist')) {
      _bump(_keywords, kw, weight * 0.35);
    }
    _eventCount++;
    _scheduleSave();
  }

  /// A play ended (track changed / completed). [completion] 0..1 of the
  /// track actually heard; [listenedSeconds] guards short intros.
  Future<void> recordPlay({
    required String title,
    required String artist,
    String? genre,
    required double completion,
    required int listenedSeconds,
    bool isRepeat = false,
  }) async {
    await ensureLoaded();
    double weight;
    if (completion >= 0.85) {
      weight = 2.0; // finished it — strong like
    } else if (completion >= 0.5 || listenedSeconds >= 90) {
      weight = 1.2;
    } else if (listenedSeconds >= 30) {
      weight = 0.4;
    } else if (listenedSeconds >= 8) {
      weight = -0.8; // early skip — mild dislike
    } else {
      weight = -0.3; // instant skip may be accidental / wrong tap
    }
    if (isRepeat && weight > 0) weight *= 1.8;
    _applySignal(title: title, artist: artist, genre: genre, weight: weight);
  }

  Future<void> recordTrackPlay(Track track,
      {required double completion,
      required int listenedSeconds,
      bool isRepeat = false}) {
    return recordPlay(
      title: track.title,
      artist: track.artist,
      genre: track.genre,
      completion: completion,
      listenedSeconds: listenedSeconds,
      isRepeat: isRepeat,
    );
  }

  Future<void> recordFavorite({
    required String title,
    required String artist,
    String? genre,
    required bool isFavorite,
  }) async {
    await ensureLoaded();
    _applySignal(
      title: title,
      artist: artist,
      genre: genre,
      weight: isFavorite ? 3.0 : -2.0,
    );
  }

  Future<void> recordSearch(String query) async {
    final q = query.trim();
    if (q.length < 3) return;
    await ensureLoaded();
    _recentSearches.remove(q);
    _recentSearches.insert(0, q);
    if (_recentSearches.length > 30) {
      _recentSearches.removeRange(30, _recentSearches.length);
    }
    // A search is intent: learn its keywords, and if it names a known
    // artist/genre, boost that directly.
    for (final kw in _extractKeywords(q)) {
      _bump(_keywords, kw, 0.8);
    }
    final lower = q.toLowerCase();
    for (final artist in _artists.keys.toList()) {
      if (lower.contains(artist)) _bump(_artists, artist, 1.5);
    }
    for (final genre in _genres.keys.toList()) {
      if (lower.contains(genre)) _bump(_genres, genre, 1.5);
    }
    _eventCount++;
    _scheduleSave();
  }

  /// Onboarding genre picks seed the profile. Skipping seeds nothing —
  /// the feed stays general until real behaviour teaches it.
  Future<void> seedGenres(List<String> genres) async {
    if (genres.isEmpty) return;
    await ensureLoaded();
    for (final g in genres) {
      _bump(_genres, g, 4.0);
      for (final kw in _extractKeywords(g)) {
        _bump(_keywords, kw, 0.6);
      }
    }
    _eventCount += genres.length;
    _scheduleSave();
  }

  // ── Scoring / ranking ───────────────────────────────────────────────

  double scoreFor({required String title, required String artist, String? genre}) {
    if (isColdStart) return 0;
    double score = 0;
    score += (_artists[artist.trim().toLowerCase()] ?? 0) * 3.0;
    // Partial artist match (collabs, "Arijit Singh & Shilpa Rao", channel names)
    final artistLower = artist.toLowerCase();
    for (final e in topArtists.take(10)) {
      if (e.key.length >= 4 && artistLower.contains(e.key)) {
        score += e.value * 1.5;
        break;
      }
    }
    if (genre != null) {
      score += (_genres[genre.trim().toLowerCase()] ?? 0) * 2.0;
    }
    final text = '$title $artist'.toLowerCase();
    for (final kw in _extractKeywords(text)) {
      score += (_keywords[kw] ?? 0) * 0.5;
    }
    return score;
  }

  /// Rank online candidates: taste match first, then [sourceBoost]
  /// (trending/latest pools pass a boost), with small jitter so refresh
  /// still feels fresh. Cold start = boost + jitter only (general feed).
  List<OnlineSearchResult> rankOnline(
    List<OnlineSearchResult> pool, {
    double sourceBoost = 0,
    String? genre,
    math.Random? random,
  }) {
    final rng = random ?? math.Random();
    final scored = pool.map((t) {
      final taste = scoreFor(title: t.title, artist: t.artist, genre: genre);
      final jitter = rng.nextDouble() * 2.0;
      return MapEntry(t, taste + sourceBoost + jitter);
    }).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return scored.map((e) => e.key).toList();
  }

  /// Queries that fetch more of what the user loves: top artists first,
  /// then top genres / recent searches.
  List<String> personalizedQueries({int max = 4}) {
    final queries = <String>[];
    for (final e in topArtists.take(2)) {
      queries.add('${_titleCase(e.key)} songs');
    }
    for (final e in topGenres.take(2)) {
      queries.add('${_titleCase(e.key)} songs latest');
    }
    if (queries.length < max && _recentSearches.isNotEmpty) {
      queries.add(_recentSearches.first);
    }
    return queries.take(max).toList();
  }

  String? get becauseArtist {
    final top = topArtists;
    return top.isEmpty ? null : _titleCase(top.first.key);
  }

  String? get topGenreLabel {
    final top = topGenres;
    return top.isEmpty ? null : _titleCase(top.first.key);
  }

  String _titleCase(String s) => s
      .split(' ')
      .map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}')
      .join(' ');
}
