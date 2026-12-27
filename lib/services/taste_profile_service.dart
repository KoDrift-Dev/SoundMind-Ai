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
import 'youtube_service.dart';

class TasteProfileService {
  TasteProfileService._internal();
  static final TasteProfileService instance = TasteProfileService._internal();

  static const String _key = 'sm_taste_profile_v1';

  /// Scores decay so recent taste wins over old habits.
  // Fast decay (half-life ~8 days): one song must never own the feed
  // for weeks. Recent, repeated listening is what should count.
  static const double _decayPerDay = 0.92;

  // Hard caps so no single artist/genre/keyword can dominate ranking,
  // however often it is played in one sitting.
  static const double _artistCap = 2.0;
  static const double _genreCap = 10.0;
  static const double _keywordCap = 4.0;

  final Map<String, double> _artists = {};
  final Map<String, double> _genres = {};
  final Map<String, double> _keywords = {};
  final List<String> _recentSearches = [];
  int _eventCount = 0;
  int _lastDecayMs = 0;
  bool _loaded = false;
  Future<void>? _loading;
  Timer? _saveTimer;

  // One play is not a profile. Until a few real signals exist the
  // feed stays general (Bollywood + Pakistani trending mix).
  bool get hasProfile => _eventCount >= 3;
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
          // v2 (27 Dec): old profiles learned the ARTIST + every title
          // word, so one song flooded the feed with that singer. Drop
          // those two maps once; learned categories/searches stay.
          if (decoded['v'] != 2) {
            _artists.clear();
            _keywords.clear();
          }
          _lastDecayMs = (decoded['lastDecay'] as num?)?.toInt() ?? 0;
        }
      }
      // Migrate profiles written before caps existed: an artist that
      // ballooned from a single play is pulled back to the cap.
      _clampMap(_artists, _artistCap);
      _clampMap(_genres, _genreCap);
      _clampMap(_keywords, _keywordCap);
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

  void _clampMap(Map<String, double> map, double cap) {
    map.updateAll((_, v) => v.clamp(-cap, cap));
  }

  void _applyDecay() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_lastDecayMs == 0) {
      _lastDecayMs = now;
      return;
    }
    final days = (now - _lastDecayMs) / Duration.millisecondsPerDay;
    if (days <= 0) return;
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
            'v': 2,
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
    // ONLY style/category signal words. Arbitrary title tokens
    // ("chan", "kitha") used to be learned, so the same song's words
    // boosted every upload of it — the feed must learn the song's
    // CATEGORY, never the song itself.
    return found.take(8).toList();
  }


  /// Category = genre/mood/language family of a song. This is what
  /// the feed learns from a play (like YouTube/YMusic): one Punjabi
  /// romantic song teaches "Punjabi + Romantic", NOT that singer.
  static const Map<String, List<String>> _categorySignals = {
    'Punjabi': ['punjabi', 'bhangra', 'speed records', 'white hill music', 'geet mp3', 'desi melodies'],
    'Bollywood': ['bollywood', 'hindi song', 't-series', 'zee music', 'sony music india', 'yrf', 'tips official', 'saregama'],
    'Pakistani': ['pakistani', 'urdu song', 'urdu pop'],
    'Coke Studio': ['coke studio'],
    'Qawali': ['qawali', 'qawwali', 'nusrat fateh', 'rahat fateh'],
    'Sufi': ['sufi', 'kalam', 'bulleh shah', 'shah hussain'],
    'Ghazal': ['ghazal', 'mehdi hassan', 'ghulam ali', 'jagjit singh'],
    'OST': ['ost', 'drama ost', 'original soundtrack', 'ary digital', 'har pal geo', 'hum tv', 'geo entertainment'],
    'Romantic': ['romantic', 'love song', 'ishq', 'mohabbat', 'pyaar', 'pyar'],
    'Sad': ['sad song', 'dard', 'judai', 'bewafa', 'tanhai', 'heartbreak', 'broken heart'],
    'Lo-fi': ['lofi', 'lo-fi', 'lo fi'],
    'Slow and Reverb': ['slowed', 'reverb'],
    'Remix': ['remix', 'mashup', 'dj mix', 'party song', 'dance song'],
    'Rap': ['rap song', 'hip hop', 'trap', 'drill', 'young stunners', 'talha anjum', 'talhah yunus'],
    'Folk': ['folk', 'saraiki', 'sindhi', 'balochi', 'pashto', 'lok geet'],
    'Acoustic': ['acoustic', 'unplugged'],
    'Indie': ['indie'],
    'Hollywood': ['english song', 'english pop'],
  };

  static const Map<String, String> _categoryQueries = {
    'Punjabi': 'Punjabi hit songs Pakistani Indian latest',
    'Bollywood': 'latest Bollywood hit songs new',
    'Pakistani': 'latest Pakistani Urdu hit songs new',
    'Coke Studio': 'Coke Studio Pakistan hit songs',
    'Qawali': 'qawali Nusrat Fateh Ali Khan Rahat Fateh Ali Khan best',
    'Sufi': 'sufi kalam Pakistani songs best',
    'Ghazal': 'ghazal classics Mehdi Hassan Ghulam Ali Jagjit Singh',
    'OST': 'Pakistani drama OST songs latest hit',
    'Romantic': 'romantic Urdu Hindi love songs latest hit',
    'Sad': 'sad Urdu Hindi songs dard bhare latest',
    'Lo-fi': 'desi lofi Bollywood Pakistani chill songs slowed',
    'Slow and Reverb': 'slowed reverb Bollywood Pakistani songs latest',
    'Remix': 'Bollywood Punjabi remix party songs latest',
    'Rap': 'Pakistani Indian rap hip hop songs latest',
    'Folk': 'Punjabi Sindhi Saraiki folk songs Pakistani',
    'Acoustic': 'acoustic unplugged Urdu Hindi Bollywood songs',
    'Indie': 'Pakistani indie Indian indie songs latest',
    'Hollywood': 'latest English pop hit songs trending',
  };

  /// Categories a song belongs to, from title + artist/channel.
  static List<String> classifyCategories(String title, String artist) {
    final text = '$title $artist'.toLowerCase();
    final out = <String>[];
    _categorySignals.forEach((category, signals) {
      if (signals.any(text.contains)) out.add(category);
    });
    return out;
  }

  static String queryForCategory(String category) =>
      _categoryQueries[category] ?? YoutubeService.queryForGenre(category);

  /// Genres whose songs carry a verifiable marker in title/channel
  /// (e.g. every real Coke Studio upload says "Coke Studio"). For
  /// these, a section labelled with the genre must ONLY show songs
  /// that actually match it — search results for the genre query
  /// still return general trending songs, which is how "Trending in
  /// Coke Studio" ended up full of non-Coke-Studio songs (27 Dec).
  /// Broad genres (Bollywood, Punjabi, Pop...) have no such marker
  /// in most titles, so they are bound by query, not filtered here.
  static const Set<String> strictMarkerGenres = {
    'coke studio', 'qawali', 'ghazal', 'sufi', 'lo-fi',
    'slow and reverb', 'acoustic', 'folk', 'classical',
    'instrumental', 'devotional',
  };

  static bool isStrictMarkerGenre(String? genre) =>
      genre != null &&
      strictMarkerGenres.contains(genre.trim().toLowerCase());

  /// True when [title]/[artist] verifiably belong to [genre].
  /// Non-strict genres always pass (query-bound, see above).
  static bool matchesGenre(String title, String artist, String? genre) {
    if (!isStrictMarkerGenre(genre)) return true;
    final g = genre!.trim().toLowerCase();
    final categories =
        classifyCategories(title, artist).map((c) => c.toLowerCase());
    if (categories.contains(g)) return true;
    final text = '$title $artist'.toLowerCase();
    // Marker spellings the category signals may miss.
    if (g == 'coke studio') return text.contains('coke studio');
    if (g == 'lo-fi') {
      return text.contains('lofi') ||
          text.contains('lo-fi') ||
          text.contains('lo fi');
    }
    if (g == 'slow and reverb') {
      return text.contains('slowed') || text.contains('reverb');
    }
    if (g == 'classical') {
      return text.contains('classical') ||
          text.contains('raag') ||
          text.contains('sangeet');
    }
    if (g == 'instrumental') return text.contains('instrumental');
    if (g == 'devotional') {
      return text.contains('devotional') ||
          text.contains('naat') ||
          text.contains('hamd');
    }
    return text.contains(g);
  }

  /// Drop songs that do not verifiably belong to [genre] (strict
  /// marker genres only; other genres pass through untouched).
  static List<OnlineSearchResult> filterForGenre(
      List<OnlineSearchResult> pool, String? genre) {
    if (!isStrictMarkerGenre(genre)) return pool;
    return pool
        .where((t) => matchesGenre(t.title, t.artist, genre))
        .toList();
  }

  void _bump(Map<String, double> map, String key, double delta,
      {double cap = 60.0}) {
    final k = key.trim().toLowerCase();
    if (k.isEmpty || k == 'unknown artist' || k == 'unknown') return;
    map[k] = ((map[k] ?? 0) + delta).clamp(-cap, cap);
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
    // Every new signal mildly decays the old profile, so listening to
    // other artists actively dilutes a previously dominant one.
    for (final map in [_artists, _genres, _keywords]) {
      map.updateAll((_, v) => v * 0.98);
    }
    // Artist is a whisper, category is the signal: one finished play
    // moves the singer by 0.3 (cap 2) but its categories by the full
    // weight. The feed follows genre/mood, never one singer.
    _bump(_artists, artist, weight * 0.15, cap: _artistCap);
    if (genre != null && genre.isNotEmpty && genre != 'Online') {
      _bump(_genres, genre, weight * 1.0, cap: _genreCap);
    }
    for (final category in classifyCategories(title, artist)) {
      if (genre != null &&
          category.toLowerCase() == genre.trim().toLowerCase()) {
        continue;
      }
      _bump(_genres, category, weight * 1.0, cap: _genreCap);
    }
    // Learn style words from the title only — never the artist's own
    // name as a keyword, or it double-boosts that artist everywhere.
    final artistTokens =
        artist.toLowerCase().split(RegExp(r'[^a-z0-9]+')).toSet();
    for (final kw in _extractKeywords(title)) {
      if (artistTokens.contains(kw)) continue;
      _bump(_keywords, kw, weight * 0.1, cap: _keywordCap);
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

  /// Wipe everything learned (artists/genres/keywords/searches).
  /// Feed returns to the general cold-start mix and re-learns.
  Future<void> resetProfile() async {
    await ensureLoaded();
    _artists.clear();
    _genres.clear();
    _keywords.clear();
    _recentSearches.clear();
    _eventCount = 0;
    _lastDecayMs = DateTime.now().millisecondsSinceEpoch;
    _saveTimer?.cancel();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }

  /// Clear only remembered searches; taste weights stay.
  Future<void> clearRecentSearches() async {
    await ensureLoaded();
    _recentSearches.clear();
    _scheduleSave();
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
      _bump(_keywords, kw, 0.3, cap: _keywordCap);
    }
    for (final category in classifyCategories(q, '')) {
      _bump(_genres, category, 0.8, cap: _genreCap);
    }
    final lower = q.toLowerCase();
    for (final artist in _artists.keys.toList()) {
      if (lower.contains(artist)) {
        _bump(_artists, artist, 0.1, cap: _artistCap);
      }
    }
    for (final genre in _genres.keys.toList()) {
      if (lower.contains(genre)) _bump(_genres, genre, 0.6, cap: _genreCap);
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
      _bump(_genres, g, 3.0, cap: _genreCap);
      for (final kw in _extractKeywords(g)) {
        _bump(_keywords, kw, 0.6, cap: _keywordCap);
      }
    }
    _eventCount += genres.length;
    _scheduleSave();
  }

  // ── Scoring / ranking ───────────────────────────────────────────────

  /// Saturating contribution: weight 2 (one finished play) nudges,
  /// weight 6 (repeated listening) helps — neither can bury the
  /// trending/source boost or every other artist in the pool.
  double _saturate(double weight, double max) {
    if (weight <= 0) return weight.clamp(-max, 0.0);
    return max * (1 - math.exp(-weight / 3.0));
  }

  double scoreFor({required String title, required String artist, String? genre}) {
    if (isColdStart) return 0;
    double score = 0;
    final artistLower = artist.trim().toLowerCase();
    final exact = _artists[artistLower];
    if (exact != null) {
      score += _saturate(exact, 1.2);
    } else {
      // Partial artist match (collabs, channel names) — only when there
      // is no exact match, never stacked on top of it.
      for (final e in topArtists.take(10)) {
        if (e.key.length >= 4 && artistLower.contains(e.key)) {
          score += _saturate(e.value, 0.6);
          break;
        }
      }
    }
    // Category match is the main taste signal.
    var categoryScore = 0.0;
    final categories = classifyCategories(title, artist);
    if (genre != null && genre.isNotEmpty) categories.add(genre);
    for (final category in categories.toSet()) {
      categoryScore +=
          _saturate(_genres[category.trim().toLowerCase()] ?? 0, 3.0);
    }
    score += categoryScore.clamp(-4.5, 4.5);
    final text = '$title $artist'.toLowerCase();
    for (final kw in _extractKeywords(text)) {
      score += _saturate(_keywords[kw] ?? 0, 0.3);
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

    // Diversity re-rank: each already-picked track by the same artist
    // penalises the next one, so a section is a mix of singers even
    // when one artist scores highest. Nothing is dropped — repeats
    // are only pushed down, and a genuinely single-artist pool still
    // returns in score order.
    String artistKey(String artist) => artist
        .toLowerCase()
        .split(RegExp(r'\s*(?:&|,| x | feat\.?| ft\.?|\(|\|)\s*'))
        .first
        .trim();
    final picked = <OnlineSearchResult>[];
    final remaining = List.of(scored);
    final pickedByArtist = <String, int>{};
    while (remaining.isNotEmpty) {
      var bestIndex = 0;
      var bestAdjusted = double.negativeInfinity;
      for (var i = 0; i < remaining.length; i++) {
        final repeats = pickedByArtist[artistKey(remaining[i].key.artist)] ?? 0;
        final adjusted = remaining[i].value -
            repeats * 3.5 -
            (repeats >= 2 ? (repeats - 1) * 6.0 : 0.0);
        if (adjusted > bestAdjusted) {
          bestAdjusted = adjusted;
          bestIndex = i;
        }
      }
      final chosen = remaining.removeAt(bestIndex).key;
      picked.add(chosen);
      final key = artistKey(chosen.artist);
      pickedByArtist[key] = (pickedByArtist[key] ?? 0) + 1;
    }
    return picked;
  }

  /// Queries for the personalized pools, driven by what the user
  /// actually listens to / searches / picked — never fixed to one
  /// region. A Hollywood listener gets Hollywood queries; only a
  /// cold start (no signal at all) falls back to the general
  /// Bollywood + Pakistani trending mix. Empty = no signal yet.
  List<String> personalizedQueries({int max = 4}) {
    // CATEGORY queries only — never an artist-named or raw-search
    // query. "$artist songs similar" returned that singer's whole
    // catalogue and flooded the feed (27 Dec report). Top learned
    // categories rotate so the feed is a mix of the user's genres.
    final categories = topGenres
        .where((e) => e.value >= 1.2)
        .take(3)
        .map((e) => _titleCase(e.key))
        .toList();
    if (categories.isEmpty) return const [];
    final queries = <String>[
      for (final c in categories) queryForCategory(c),
      'new ${categories.first} songs latest hits',
    ];
    return queries.toSet().take(max).toList();
  }

  /// Dynamic Trending section for the Online tab: label + queries
  /// follow the user's top genre, then their onboarding picks, then
  /// their searches / most-listened artist. Only with no signal at
  /// all does it stay the general Pakistan & Bollywood mix.
  /// [rotation] cycles through ALL selected genres (7 picks = each
  /// load features the next one), and the label + queries always
  /// name the SAME genre. Before, the label was pinned to the first
  /// pick (Coke Studio) while the songs rotated through other
  /// genres'/general queries — label said Coke Studio, no song was.
  ({String label, List<String> queries, String? genre}) trendingSection(
      List<String> preferredGenres, {int rotation = 0}) {
    // Selected genre (onboarding/settings) beats learned taste: if the
    // user picked genres, the feed must follow them (26 Dec report).
    if (preferredGenres.isNotEmpty) {
      final g = preferredGenres[rotation % preferredGenres.length];
      return (
        label: 'Trending in $g',
        genre: g,
        queries: [
          YoutubeService.queryForGenre(g),
          'new $g songs latest hits',
        ],
      );
    }
    final genre = topGenreLabel;
    if (genre != null) {
      return (
        label: 'Trending in $genre',
        genre: genre,
        queries: [
          queryForCategory(genre),
          'new $genre songs latest hits',
        ],
      );
    }
    // No artist/search-driven trending: category or universal only.
    return (
      label: 'Trending in Pakistan & Bollywood',
      genre: null,
      queries: const [
        'trending Pakistani and Indian hit songs latest',
        'latest Bollywood Pakistani viral hit songs',
      ],
    );
  }

  /// Only after repeated listening (roughly 3+ finished plays), so
  /// "Because you listened to X" is earned, not triggered by one song.
  String? get becauseArtist {
    final top = topArtists;
    // Earned only by heavy repeated listening (~7+ finished plays of
    // one singer), never by one song.
    if (top.isEmpty || _eventCount < 10 || top.first.value < 1.8) return null;
    return _titleCase(top.first.key);
  }

  String? get topGenreLabel {
    final top = topGenres;
    if (top.isEmpty || top.first.value < 2.5) return null;
    return _titleCase(top.first.key);
  }

  String _titleCase(String s) => s
      .split(' ')
      .map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}')
      .join(' ');
}
