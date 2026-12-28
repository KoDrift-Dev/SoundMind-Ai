import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import '../online/models/online_search_result.dart';
import '../utils/duration_formatter.dart';
import 'innertube_player.dart';
import 'innertube_search.dart';
import 'queue_mix.dart';

/// Custom [YoutubeHttpClient] with tuned socket timeouts, connection pooling,
/// modern browser headers, and resilience against YouTube's `HEAD` probe on
/// high-res video streams (e.g., itag 313/137) returning 403 inside
/// `StreamClient.getManifest()` when audio-only streams are still valid.
class _ResilientYoutubeHttpClient extends YoutubeHttpClient {
  static HttpClient _createNativeHttpClient() {
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 10);
    client.idleTimeout = const Duration(seconds: 15);
    client.maxConnectionsPerHost = 6;
    client.autoUncompress = true;
    return client;
  }

  _ResilientYoutubeHttpClient() : super(IOClient(_createNativeHttpClient()));

  static const Map<String, String> _modernHeaders = {
    'user-agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
    'cookie': 'CONSENT=YES+cb',
    'accept':
        'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,image/apng,*/*;q=0.8',
    'accept-language': 'en-US,en;q=0.9',
  };

  @override
  Map<String, String> get headers => _modernHeaders;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final isMediaHeadProbe = request.method.toUpperCase() == 'HEAD' &&
        request.url.host.contains('googlevideo.com');
    if (isMediaHeadProbe) {
      try {
        final response = await super.send(request).timeout(
              const Duration(seconds: 6),
            );
        if (response.statusCode == 403) {
          await response.stream.drain<void>();
          return http.StreamedResponse(
            const Stream<List<int>>.empty(),
            200,
            request: request,
            headers: response.headers,
          );
        }
        return response;
      } on TimeoutException {
        return http.StreamedResponse(
          const Stream<List<int>>.empty(),
          200,
          request: request,
        );
      }
    }
    return super.send(request);
  }
}

class YoutubeService {
  static final YoutubeService instance = YoutubeService._internal();
  factory YoutubeService() => instance;

  YoutubeService._internal()
      : _yt = YoutubeExplode(httpClient: _ResilientYoutubeHttpClient());

  YoutubeExplode _yt;

  /// Innertube search (primary). `youtube_explode_dart` HTML search is used
  /// only as a sequential fallback when Innertube fails.
  final InnertubeSearchClient _innertube = InnertubeSearchClient();

  VideoSearchList? _browseSearchList;

  // ---- Search speed layer -------------------------------------------------
  double _latencyEwmaMs = 4000;
  bool _prefsLoaded = false;

  Duration get _attemptTimeout => Duration(
      milliseconds: (_latencyEwmaMs * 2.5).clamp(12000, 20000).round());

  void _recordLatency(Stopwatch sw) {
    final ms = sw.elapsedMilliseconds.toDouble();
    if (ms <= 0) return;
    _latencyEwmaMs = (_latencyEwmaMs * 0.7 + ms * 0.3).clamp(1500, 12000);
    unawaited(_persistNetProfile());
  }

  Future<void> _persistNetProfile() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble('yt_latency_ewma_ms', _latencyEwmaMs);
      final w = _lastWinningClient;
      if (w != null) {
        await prefs.setInt('yt_winning_client_idx_v2', _streamClients.indexOf(w));
      }
    } catch (_) {}
  }

  Future<void> _ensureNetProfileLoaded() async {
    if (_prefsLoaded) return;
    _prefsLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getDouble('yt_latency_ewma_ms');
      if (saved != null && saved > 0) {
        _latencyEwmaMs = saved.clamp(1500, 12000);
      }
      final winnerIdx = prefs.getInt('yt_winning_client_idx_v2');
      if (winnerIdx != null &&
          winnerIdx >= 0 &&
          winnerIdx < _streamClients.length) {
        _lastWinningClient = _streamClients[winnerIdx];
      }
      final rawCache = prefs.getString('yt_stream_cache_v4');
      if (rawCache != null) {
        final decoded = jsonDecode(rawCache);
        if (decoded is Map) {
          decoded.forEach((id, v) {
            if (v is Map && v['u'] is String && v['t'] is int) {
              final rawHeaders = v['h'];
              final Map<String, String> headers = rawHeaders is Map
                  ? rawHeaders.map(
                      (k, val) => MapEntry(k.toString(), val.toString()))
                  : playbackHeaders;
              final entry = _CachedStreamUrl(
                v['u'] as String,
                DateTime.fromMillisecondsSinceEpoch(v['t'] as int),
                headers,
              );
              if (entry.isValid) {
                _streamCache[id.toString()] = entry;
                _urlHeaders[entry.url] = headers;
              }
            }
          });
        }
      }
    } catch (_) {}
  }

  static const Duration _freshTtl = Duration(minutes: 45);
  static const Duration _staleTtl = Duration(hours: 6);
  static const int _maxConcurrentSearches = 1;
  static const String _diskCacheKey = 'yt_search_cache_v1';

  final Map<String, _CachedSearch> _searchCache = {};
  final Map<String, Future<List<OnlineSearchResult>>> _searchInFlight = {};
  final Map<String, Map<int, String>> _pageTokens = {};
  Future<void>? _diskCacheLoad;
  Timer? _diskCacheSaveTimer;

  int _activeSearches = 0;
  final List<Completer<void>> _searchQueue = [];

  int _streamResolving = 0;
  final List<Completer<void>> _streamGateWaiters = [];
  final Set<CancelToken> _bgCancelTokens = {};

  Future<void> _waitForStreamGate() async {
    while (_streamResolving > 0) {
      final c = Completer<void>();
      _streamGateWaiters.add(c);
      await c.future;
    }
  }

  void _streamResolveStarted() {
    _streamResolving++;
    if (_bgCancelTokens.isNotEmpty) {
      final tokens = List.of(_bgCancelTokens);
      _bgCancelTokens.clear();
      for (final token in tokens) {
        if (!token.isCancelled) {
          token.cancel('stream_priority');
        }
      }
    }
  }

  void _streamResolveFinished() {
    if (_streamResolving > 0) _streamResolving--;
    if (_streamResolving == 0) {
      final waiters = List.of(_streamGateWaiters);
      _streamGateWaiters.clear();
      for (final w in waiters) {
        if (!w.isCompleted) w.complete();
      }
    }
  }

  void _noteNetFailure(Object e) {
    if (e is DioException && e.type != DioExceptionType.cancel) {
      debugPrint(
          'YoutubeService: Dio ${e.type} status=${e.response?.statusCode} ${e.message}');
    }
  }

  Future<void> _acquireSearchSlot({bool priority = false}) {
    if (_activeSearches < _maxConcurrentSearches) {
      _activeSearches++;
      return Future.value();
    }
    final completer = Completer<void>();
    if (priority) {
      _searchQueue.insert(0, completer);
    } else {
      _searchQueue.add(completer);
    }
    return completer.future;
  }

  void _releaseSearchSlot() {
    if (_searchQueue.isNotEmpty) {
      _searchQueue.removeAt(0).complete();
    } else if (_activeSearches > 0) {
      _activeSearches--;
    }
  }

  Future<T> _withSearchSlot<T>(
    Future<T> Function(CancelToken? cancelToken) run, {
    bool priority = false,
  }) async {
    // Priority only jumps the SEARCH queue; it never jumps ahead of a
    // stream resolve. Playback pacing/cooldown stays untouched.
    await _waitForStreamGate();
    await _acquireSearchSlot(priority: priority);
    if (!priority && _streamResolving > 0) {
      _releaseSearchSlot();
      await _waitForStreamGate();
      await _acquireSearchSlot(priority: priority);
    }
    final CancelToken? bgToken = priority ? null : CancelToken();
    if (bgToken != null) {
      _bgCancelTokens.add(bgToken);
    }
    try {
      return await run(bgToken);
    } finally {
      if (bgToken != null) {
        _bgCancelTokens.remove(bgToken);
      }
      _releaseSearchSlot();
    }
  }

  String _cacheKey(String query, String? genre, int page) =>
      'p$page|${(genre ?? '').trim().toLowerCase()}|${query.trim().toLowerCase()}';

  Future<void> _ensureDiskCacheLoaded() {
    return _diskCacheLoad ??= () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString(_diskCacheKey);
        if (raw == null || raw.isEmpty) return;
        final decoded = await compute(_decodeJson, raw);
        if (decoded is! Map) return;
        decoded.forEach((key, value) {
          if (key is! String || value is! Map) return;
          final ts = value['ts'];
          final items = value['items'];
          if (ts is! int || items is! List) return;
          final results = items
              .whereType()
              .map((m) => OnlineSearchResult(
                    id: '${m['id'] ?? ''}',
                    title: '${m['title'] ?? ''}',
                    artist: '${m['artist'] ?? ''}',
                    thumbnailUrl: _normalizeThumb(m['thumb'] as String?, '${m['id'] ?? ''}'),
                    duration: m['dur'] as String?,
                    source: 'YouTube',
                  ))
              .where((r) => r.id.isNotEmpty)
              .toList();
          if (results.isNotEmpty) {
            _searchCache.putIfAbsent(
                key,
                () => _CachedSearch(
                    results, DateTime.fromMillisecondsSinceEpoch(ts)));
          }
        });
      } catch (_) {}
    }();
  }

  void _scheduleDiskCacheSave() {
    _diskCacheSaveTimer?.cancel();
    _diskCacheSaveTimer = Timer(const Duration(seconds: 2), () async {
      try {
        final entries = _searchCache.entries
            .where((e) =>
                DateTime.now().difference(e.value.fetchedAt) < _staleTtl)
            .toList()
          ..sort((a, b) => b.value.fetchedAt.compareTo(a.value.fetchedAt));
        final out = <String, dynamic>{};
        for (final e in entries.take(60)) {
          out[e.key] = {
            'ts': e.value.fetchedAt.millisecondsSinceEpoch,
            'items': e.value.results
                .take(30)
                .map((r) => {
                      'id': r.id,
                      'title': r.title,
                      'artist': r.artist,
                      'thumb': r.thumbnailUrl,
                      'dur': r.duration,
                    })
                .toList(),
          };
        }
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_diskCacheKey, await compute(_encodeJson, out));
      } catch (_) {}
    });
  }

  void _storeCache(String key, List<OnlineSearchResult> results) {
    if (results.isEmpty) return;
    _searchCache[key] = _CachedSearch(results, DateTime.now());
    _scheduleDiskCacheSave();
  }

  Future<List<OnlineSearchResult>> _cachedSearch(
    String key,
    Future<List<OnlineSearchResult>> Function() fetch, {
    bool forceRefresh = false,
  }) async {
    await _ensureNetProfileLoaded();
    await _ensureDiskCacheLoaded();
    if (forceRefresh) return _dedupedFetch(key, fetch);
    final cached = _searchCache[key];
    if (cached != null) {
      final age = DateTime.now().difference(cached.fetchedAt);
      if (age < _freshTtl) return cached.results;
      if (age < _staleTtl) {
        unawaited(_dedupedFetch(key, fetch)
            .catchError((_) => <OnlineSearchResult>[]));
        return cached.results;
      }
    }
    return _dedupedFetch(key, fetch);
  }

  Future<List<OnlineSearchResult>> _dedupedFetch(
    String key,
    Future<List<OnlineSearchResult>> Function() fetch,
  ) {
    return _searchInFlight.putIfAbsent(key, () async {
      try {
        final results = await fetch();
        _storeCache(key, results);
        return results;
      } finally {
        _searchInFlight.remove(key);
      }
    });
  }

  // ---- Stream server (yt-dlp) ---------------------------------------------
  /// Set with: --dart-define=STREAM_SERVER_URL=http://host:8000
  ///           --dart-define=STREAM_SERVER_KEY=your-api-key
  static const String streamServerUrl =
      String.fromEnvironment('STREAM_SERVER_URL');
  static const String streamServerKey =
      String.fromEnvironment('STREAM_SERVER_KEY');
  static bool get useStreamServer => streamServerUrl.isNotEmpty;

  /// Plain HTTP URL (Range-capable) that ExoPlayer and the downloader can use.
  static String serverStreamUrl(String videoId) =>
      '${streamServerUrl.replaceAll(RegExp(r'/+$'), '')}/stream/$videoId';

  static bool _isServerUrl(String url) =>
      useStreamServer &&
      url.startsWith(streamServerUrl.replaceAll(RegExp(r'/+$'), ''));

  static const String _androidUserAgent =
      'com.google.android.youtube/20.10.38 (Linux; U; Android 11) gzip';

  /// Default headers for native mobile stream playback (no Origin header).
  static const Map<String, String> playbackHeaders = {
    'User-Agent': _androidUserAgent,
  };

  /// Returns exact verified headers for [url]. Falls back to [playbackHeaders].
  Map<String, String> headersForUrl(String url) {
    if (_isServerUrl(url)) {
      return {if (streamServerKey.isNotEmpty) 'X-API-Key': streamServerKey};
    }
    final saved = _urlHeaders[url];
    if (saved != null && saved.isNotEmpty) {
      return Map<String, String>.from(saved);
    }
    return Map<String, String>.from(playbackHeaders);
  }

  Map<String, String> _headersForClient(YoutubeApiClient client) {
    final clientMap = client.payload['context']?['client'];
    final clientName =
        clientMap is Map ? clientMap['clientName'] as String? : null;
    final ua = clientMap is Map ? clientMap['userAgent'] as String? : null;
    final isWebClient =
        clientName == 'WEB' || clientName == 'MWEB' || clientName == 'TVHTML5';
    final effectiveUa = (ua != null && ua.isNotEmpty)
        ? ua
        : _androidUserAgent;
    return {
      'User-Agent': effectiveUa,
      if (isWebClient) 'Origin': 'https://www.youtube.com',
      if (isWebClient) 'Referer': 'https://www.youtube.com/',
    };
  }

  static const Map<String, String> genreToQuery = {
    'All': 'Pakistani and Indian top hit music songs',
    'Trending': 'trending Pakistani and Indian hit songs latest',
    'Pop': 'latest Pakistani pop Bollywood pop hit songs 2026',
    'Rock': 'Pakistani rock band songs Junoon Strings Atif Aslam rock',
    'Hip Hop': 'desi hip hop Pakistani Indian rap songs latest',
    'Classical': 'Pakistani Indian classical raag sangeet ustad',
    'Qawali': 'Qawali Nusrat Fateh Ali Khan Rahat Sabri',
    'Sufi': 'Sufi songs Pakistani Indian',
    'Jazz': 'Pakistani Indian jazz fusion Coke Studio instrumental',
    'Lo-fi': 'desi lofi Bollywood Pakistani chill songs slowed',
    'Slow and Reverb': 'slowed reverb Bollywood Pakistani songs latest',
    'EDM': 'Bollywood Punjabi EDM remix party songs latest',
    'Bollywood': 'latest Bollywood hit songs new',
    'Hollywood': 'latest English pop hit songs 2026 trending',
    'Coke Studio': 'Coke Studio Pakistan songs',
    'Punjabi': 'Punjabi hit songs Pakistani Indian',
    'Indie': 'Pakistani indie Indian indie songs latest',
    'Acoustic': 'acoustic unplugged Urdu Hindi Bollywood songs',
    'Instrumental': 'desi instrumental flute sitar rabab Pakistani music',
    'Devotional': 'devotional spiritual music songs',
    'Ghazal': 'ghazal classics Mehdi Hassan Ghulam Ali Jagjit Singh',
    'R&B': 'Pakistani Indian R&B urban songs latest',
    'Trap': 'desi trap Pakistani Indian rap songs',
    'Ambient': 'relaxing Urdu Hindi instrumental ambient music',
    'Folk': 'Punjabi Sindhi Saraiki folk songs Pakistani',
  };

  static String queryForGenre(String genre) {
    return genreToQuery[genre] ?? '$genre music';
  }

  // Feed is for a Pakistani audience: devotional/other-region content
  // the user never asked for is filtered unless Devotional is the
  // explicitly selected genre.
  static const List<String> negativeContentKeywords = [
    'bhajan', 'aarti', 'mandir', 'devotional', 'kirtan', 'stuti',
    'chalisa', 'hanuman', 'shiv bhajan', 'krishna bhajan', 'ram bhajan',
    'mata bhajan', 'devi bhajan', 'pooja', 'puja', 'stotra', 'mantra',
    'gospel', 'worship song', 'afrobeat', 'amapiano', 'african music',
    'भजन', 'आरती', 'कीर्तन', 'चालीसा', 'मंत्र',
  ];

  static bool hasNegativeKeywords(String text) {
    if (text.isEmpty) return false;
    final lower = text.toLowerCase();
    for (final kw in negativeContentKeywords) {
      if (lower.contains(kw)) {
        return true;
      }
    }
    return false;
  }

  static final List<RegExp> nonMusicTitlePatterns = [
    RegExp(r'\b(?:official\s+)?trailer\b', caseSensitive: false),
    RegExp(r'\bteaser\b', caseSensitive: false),
    RegExp(r'\bfull\s+(?:movie|film)\b', caseSensitive: false),
    RegExp(r'\bweb\s*series\b', caseSensitive: false),
    RegExp(r'\bpodcast(?:\s+episode)?\b', caseSensitive: false),
    RegExp(r'\bepisode\b', caseSensitive: false),
    RegExp(r'\b[sS]\d{1,2}\s*[eE]\d{1,2}\b', caseSensitive: false),
    RegExp(r'\bseason\s+\d+\b', caseSensitive: false),
    RegExp(r'\bep(?:isode)?\.?\s*\d+\b', caseSensitive: false),
    RegExp(r'\b(?:part|pt)\.?\s*\d+\b', caseSensitive: false),
    RegExp(r'\bdrama\s+series\b', caseSensitive: false),
  ];

  // Compilation / long-mix videos ("ALL TRENDING SONGS IN ONE
  // PLAYLIST", jukeboxes, non-stop mixes) are not single songs and
  // must not fill discovery/search. Long-form genres (qawali, ghazal,
  // classical...) legitimately run long, so duration alone only
  // filters outside them.
  static final List<RegExp> compilationTitlePatterns = [
    RegExp(r'\bplaylist\b', caseSensitive: false),
    RegExp(r'\bcompilation\b', caseSensitive: false),
    RegExp(r'\bjukebox\b', caseSensitive: false),
    RegExp(r'\bnon[\s-]?stop\b', caseSensitive: false),
    RegExp(r'\ball\s+trending\b', caseSensitive: false),
    RegExp(r'\btrending\s+songs?\s+of\b', caseSensitive: false),
    RegExp(r'\btop\s+(?:50|100)\b', caseSensitive: false),
    RegExp(r'\bmega\s*mix\b', caseSensitive: false),
    RegExp(r'\bsongs?\s+collection\b', caseSensitive: false),
    RegExp(r'\b\d+\s*hours?\b', caseSensitive: false),
  ];

  static const Set<String> longFormGenres = {
    'qawali', 'ghazal', 'classical', 'sufi', 'devotional',
    'instrumental', 'ambient', 'folk',
  };

  static bool isCompilation(String title, int seconds,
      {String? targetGenre, String? query}) {
    final q = (query ?? '').toLowerCase();
    // User explicitly asked for a playlist/compilation: honour it.
    if (q.contains('playlist') ||
        q.contains('compilation') ||
        q.contains('jukebox') ||
        q.contains('non stop') ||
        q.contains('nonstop')) {
      return false;
    }
    final longForm =
        longFormGenres.contains((targetGenre ?? '').trim().toLowerCase());
    if (seconds > 420 &&
        compilationTitlePatterns.any((p) => p.hasMatch(title))) {
      return true;
    }
    if (!longForm && seconds > 900) return true;
    return false;
  }

  static bool isLikelyNonMusicTitle(String title,
      {String? targetGenre, String? query}) {
    if (title.isEmpty) return false;
    // Music series use season/episode words for SONGS: "Pasoori |
    // Coke Studio Season 14" is a song, not a TV episode. Filtering
    // it made Coke Studio Singles come back empty (27 Dec report)
    // even though YouTube search is full of Coke Studio songs.
    final context =
        '$title ${targetGenre ?? ''} ${query ?? ''}'.toLowerCase();
    final musicSeries = context.contains('coke studio');
    for (final pattern in nonMusicTitlePatterns) {
      if (musicSeries &&
          (pattern.pattern.contains('season') ||
              pattern.pattern.contains('episode') ||
              pattern.pattern.contains('ep(?:isode)'))) {
        continue;
      }
      if (pattern.hasMatch(title)) {
        return true;
      }
    }
    return false;
  }

  VideoSearchList? _lastSearchList;
  String? _lastSearchQuery;
  String? _lastSearchInnertubeToken;
  bool _lastSearchUsedInnertube = false;

  /// Manual search = what YouTube itself shows for that query, in
  /// YouTube's own order. NO duration cap, compilation, non-music,
  /// negative-keyword or same-song filtering here: those rules are
  /// for auto-generated feed/queue only. Applying them to manual
  /// search hid real results for ANY query — e.g. an 18:36 full
  /// version was dropped as a "compilation" purely for being over
  /// 15 minutes, while YouTube shows it first. The user typed the
  /// query; every version/result YouTube returns must show.
  static List<OnlineSearchResult> mapManualSearchResults(
      Iterable<Video> videos) {
    final results = <OnlineSearchResult>[];
    final seenIds = <String>{};
    for (final v in videos) {
      if (!seenIds.add(v.id.value)) continue;
      results.add(
        OnlineSearchResult(
          id: v.id.value,
          title: v.title,
          artist: v.author,
          thumbnailUrl: 'https://i.ytimg.com/vi/${v.id.value}/hqdefault.jpg',
          duration: v.duration == null ? null : formatDuration(v.duration),
          source: 'YouTube',
          previewUrl: null,
        ),
      );
    }
    return results;
  }

  List<OnlineSearchResult> _mapVideos(
    Iterable<Video> videos, {
    String? query,
    String? targetGenre,
    bool isManualSearch = false,
  }) {
    if (isManualSearch) {
      return mapManualSearchResults(videos);
    }

    final bool allowDevotional =
        (targetGenre != null &&
                targetGenre.trim().toLowerCase() == 'devotional') ||
            (query != null && hasNegativeKeywords(query));

    final List<OnlineSearchResult> results = [];
    for (final v in videos) {
      if (v.duration == null) continue;
      final sec = v.duration!.inSeconds;
      // Long-form genres (qawali/ghazal/sufi/classical...) legitimately
      // run past 20 minutes; capping them at 1200s emptied those
      // genre lists. Compilation rules still apply on top.
      final longForm =
          longFormGenres.contains((targetGenre ?? '').trim().toLowerCase());
      if (sec < 60 || sec > (longForm ? 3600 : 1200)) continue;
      if (isCompilation(v.title, sec,
          targetGenre: targetGenre, query: query)) {
        continue;
      }
      if (isLikelyNonMusicTitle(v.title,
          targetGenre: targetGenre, query: query)) {
        continue;
      }
      if (!allowDevotional &&
            (hasNegativeKeywords(v.title) || hasNegativeKeywords(v.author))) {
          continue;
        }

      results.add(
        OnlineSearchResult(
          id: v.id.value,
          title: v.title,
          artist: v.author,
          thumbnailUrl: 'https://i.ytimg.com/vi/${v.id.value}/hqdefault.jpg',
          duration: formatDuration(v.duration),
          source: 'YouTube',
          previewUrl: null,
        ),
      );
    }
    // Same-song variants (different channels/languages/spellings)
    // collapse to ONE version at the source, so an auto-generated
    // feed/queue/mix never shows the same song three times. This
    // is not a block: that one version is discoverable/playable,
    // and manual search (isManualSearch, handled above) keeps
    // every version — there the user asked for that song.
    return dedupeSameSongs(results,
        titleOf: (t) => t.title, artistOf: (t) => t.artist);
  }

  bool _isCancelledError(Object e) =>
      e is DioException && e.type == DioExceptionType.cancel;

  Future<_SearchOutcome> _fetchFirstPage(
    String query, {
    String? targetGenre,
    bool isManualSearch = false,
    bool priority = false,
  }) {
    return _withSearchSlot(
        priority: isManualSearch || priority, (cancelToken) async {
      final fetchSw = Stopwatch()..start();

      try {
        final page = await _innertube
            .search(query, cancelToken: cancelToken)
            .timeout(_attemptTimeout);
        final mapped = _mapVideos(
          page.videos,
          query: query,
          targetGenre: targetGenre,
          isManualSearch: isManualSearch,
        );
        _recordLatency(fetchSw);
        return _SearchOutcome(
          mapped,
          innertubeToken: page.continuationToken,
          usedInnertube: true,
        );
      } catch (e) {
        if (_isCancelledError(e) || (!isManualSearch && !priority && _streamResolving > 0)) {
          return const _SearchOutcome([], usedInnertube: true);
        }
        _noteNetFailure(e);
        debugPrint(
            'YoutubeService: Innertube search failed (${e.runtimeType}), falling back to HTML');
      }

      if (!isManualSearch && !priority && _streamResolving > 0) {
        return const _SearchOutcome([], usedInnertube: false);
      }
      final videos = await _yt.search.search(query).timeout(_attemptTimeout);
      final mapped = _mapVideos(
        videos,
        query: query,
        targetGenre: targetGenre,
        isManualSearch: isManualSearch,
      );
      _recordLatency(fetchSw);
      return _SearchOutcome(
        mapped,
        htmlList: videos,
        usedInnertube: false,
      );
    });
  }

  Future<List<OnlineSearchResult>> searchVideos(
    String query, {
    String? targetGenre,
    bool isManualSearch = false,
    bool priority = false,
    bool forceRefresh = false,
  }) async {
    if (!isManualSearch) {
      return _cachedSearch(
        _cacheKey(query, targetGenre, 1),
        () async => (await _fetchFirstPage(query,
                targetGenre: targetGenre, priority: priority))
            .results,
        forceRefresh: forceRefresh,
      );
    }
    try {
      final outcome = await _fetchFirstPage(query,
          targetGenre: targetGenre, isManualSearch: true);
      _lastSearchUsedInnertube = outcome.usedInnertube;
      _lastSearchInnertubeToken = outcome.innertubeToken;
      _lastSearchList = outcome.htmlList;
      _lastSearchQuery = query;
      _lastSearchPage = 1;
      return outcome.results;
    } catch (e) {
      debugPrint('YoutubeService search error (${e.runtimeType}): $e');
      rethrow;
    }
  }

  int _lastSearchPage = 1;

  /// Next page of the manual search. Continuation token first; when
  /// YouTube gives no token (or an empty page), fall back to walking
  /// result pages of the same query so scroll never dead-ends after
  /// the first ~20 results. One request at a time via the search
  /// slot — pagination must not burst against the bot limit.
  Future<List<OnlineSearchResult>> loadMoreSearchVideos() async {
    try {
      if (_lastSearchUsedInnertube) {
        final token = _lastSearchInnertubeToken;
        if (token != null && token.isNotEmpty) {
          final page = await _withSearchSlot(
              (ct) => _innertube
                  .nextPage(token, cancelToken: ct)
                  .timeout(_attemptTimeout),
              priority: true);
          _lastSearchInnertubeToken = page.continuationToken;
          final mapped = _mapVideos(
            page.videos,
            query: _lastSearchQuery,
            isManualSearch: true,
          );
          if (mapped.isNotEmpty) {
            _lastSearchPage++;
            return mapped;
          }
        }
      } else if (_lastSearchList != null) {
        final nextPage = await _withSearchSlot(
            (_) => _lastSearchList!.nextPage().timeout(_attemptTimeout),
            priority: true);
        if (nextPage != null) {
          _lastSearchList = nextPage;
          final mapped = _mapVideos(
            _lastSearchList!,
            query: _lastSearchQuery,
            isManualSearch: true,
          );
          if (mapped.isNotEmpty) {
            _lastSearchPage++;
            return mapped;
          }
        }
      }
      // Fallback: page-walk the same query (manual filter rules).
      final query = _lastSearchQuery;
      if (query == null || query.isEmpty) return [];
      _lastSearchPage++;
      return await searchVideosPage(query,
          page: _lastSearchPage, isManualSearch: true);
    } catch (e) {
      debugPrint(
          'YoutubeService loadMoreSearchVideos error (${e.runtimeType}): $e');
      return [];
    }
  }

  Future<List<OnlineSearchResult>> searchVideosPage(
    String query, {
    int page = 1,
    String? targetGenre,
    bool isManualSearch = false,
    bool priority = false,
    bool forceRefresh = false,
  }) {
    if (page <= 1) {
      return searchVideos(query,
          targetGenre: targetGenre,
          isManualSearch: isManualSearch,
          priority: priority,
          forceRefresh: forceRefresh);
    }
    return _cachedSearch(
      '${isManualSearch ? 'manual|' : ''}${_cacheKey(query, targetGenre, page)}',
      () => _fetchPage(query,
          page: page,
          targetGenre: targetGenre,
          isManualSearch: isManualSearch,
          priority: priority),
      forceRefresh: forceRefresh,
    );
  }

  Future<List<OnlineSearchResult>> _fetchPage(
    String query, {
    required int page,
    String? targetGenre,
    bool isManualSearch = false,
    bool priority = false,
  }) async {
    final tokenKey = _cacheKey(query, targetGenre, 0);
    final knownToken = _pageTokens[tokenKey]?[page];
    if (knownToken != null && knownToken.isNotEmpty) {
      try {
        final result = await _withSearchSlot(
            (ct) => _innertube
                .nextPage(knownToken, cancelToken: ct)
                .timeout(_attemptTimeout),
            priority: priority);
        if (result.continuationToken != null) {
          (_pageTokens[tokenKey] ??= {})[page + 1] =
              result.continuationToken!;
        }
        final mapped = _mapVideos(result.videos,
            query: query,
            targetGenre: targetGenre,
            isManualSearch: isManualSearch);
        if (mapped.isNotEmpty) return mapped;
      } catch (e) {
        if (_isCancelledError(e)) return [];
        debugPrint(
            'YoutubeService: cached-token page fetch failed (${e.runtimeType}), re-walking');
        _pageTokens.remove(tokenKey);
      }
    }

    try {
      final outcome = await _fetchFirstPage(query,
          targetGenre: targetGenre,
          isManualSearch: isManualSearch,
          priority: priority);
      if (outcome.results.isEmpty) return [];
      var token = outcome.innertubeToken;
      if (token != null) (_pageTokens[tokenKey] ??= {})[2] = token;
      if (!outcome.usedInnertube) {
        var list = outcome.htmlList;
        var mapped = outcome.results;
        var step = 1;
        while (step < page && list != null) {
          final next = await _withSearchSlot(
              (_) => list!.nextPage().timeout(_attemptTimeout),
              priority: priority);
          if (next == null) break;
          list = next;
          mapped = _mapVideos(list,
              query: query,
              targetGenre: targetGenre,
              isManualSearch: isManualSearch);
          step++;
        }
        return mapped;
      } else {
        var mapped = outcome.results;
        var step = 1;
        while (step < page && token != null && token.isNotEmpty) {
          final current = await _withSearchSlot(
              (ct) => _innertube
                  .nextPage(token!, cancelToken: ct)
                  .timeout(_attemptTimeout),
              priority: priority);
          token = current.continuationToken;
          if (token != null) {
            (_pageTokens[tokenKey] ??= {})[step + 2] = token;
          }
          mapped = _mapVideos(current.videos,
              query: query,
              targetGenre: targetGenre,
              isManualSearch: isManualSearch);
          step++;
        }
        return mapped;
      }
    } catch (e) {
      // Cancelled on purpose by stream_priority -> not an error.
      if (_isCancelledError(e)) return [];
      debugPrint('YoutubeService paged search error (${e.runtimeType}): $e');
      return [];
    }
  }

  /// YMusic-style Mix: YouTube Music radio (RDAMVM) seeded by one
  /// song — ~50 tracks ranked by YouTube's own genre/mood/artist
  /// similarity. Cached + serial search slot (pacing untouched).
  /// Falls back to related/search when radio returns too little
  /// (small-channel uploads sometimes get no radio).
  Future<List<OnlineSearchResult>> getRadioMix(
    String videoId,
    String title,
    String artist,
  ) async {
    if (videoId.isEmpty) return const [];
    final radio = await _cachedSearch('radio|$videoId', () async {
      try {
        final videos = await _withSearchSlot(
          (ct) => _innertube
              .radioMix(videoId, cancelToken: ct)
              .timeout(_attemptTimeout),
        );
        return _mapVideos(videos);
      } catch (e) {
        debugPrint(
            'YoutubeService: radio mix failed (${e.runtimeType}), fallback');
        return <OnlineSearchResult>[];
      }
    });
    var tracks = radio;
    if (tracks.length < 15) {
      final related =
          await getRelatedOrAutoNextTracks(videoId, title, artist);
      final seen = tracks.map((t) => t.id).toSet();
      tracks = [
        ...tracks,
        ...related.where((t) => seen.add(t.id)),
      ];
    }
    // Seed first (Mix starts with its song), variants collapsed,
    // artists spread so the mix is not one singer in a row.
    final seed = tracks.where((t) => t.id == videoId).toList();
    final rest = spreadByArtist(
      dedupeSameSongs(
        tracks.where((t) => t.id != videoId).toList(),
        titleOf: (t) => t.title,
        artistOf: (t) => t.artist,
        avoidTitles: [title],
      ),
      artistOf: (t) => t.artist,
      avoidFirstArtist: artist,
    );
    return [...seed, ...rest].take(50).toList();
  }

  Future<List<OnlineSearchResult>> getRelatedOrAutoNextTracks(
    String videoId,
    String title,
    String artist,
  ) async {
    final List<OnlineSearchResult> results = [];
    final Set<String> seenIds = {videoId};

    if (videoId.isNotEmpty) {
      try {
        final video =
            await _yt.videos.get(videoId).timeout(const Duration(seconds: 12));
        final related = await _yt.videos
            .getRelatedVideos(video)
            .timeout(const Duration(seconds: 12));
        if (related != null) {
          final mapped = _mapVideos(related);
          for (final item in mapped) {
            if (!seenIds.contains(item.id)) {
              seenIds.add(item.id);
              results.add(item);
              if (results.length >= 20) break;
            }
          }
        }
      } catch (e) {
        debugPrint(
            'YoutubeService: getRelatedVideos failed ($e), falling back to search');
      }
    }

    if (results.length < 5) {
      try {
        final cleanTitle = title.replaceAll(RegExp(r'[^\w\s]'), ' ').trim();
        // NOT '$cleanArtist songs' — that filled the queue with one
        // singer. A similar/mix query returns varied artists.
        final query = cleanTitle.isNotEmpty
            ? '$cleanTitle similar songs mix'
            : 'latest Bollywood Pakistani songs mix';
        final searchResults = await searchVideos(query);
        for (final item in searchResults) {
          if (!seenIds.contains(item.id)) {
            seenIds.add(item.id);
            results.add(item);
            if (results.length >= 20) break;
          }
        }
      } catch (e) {
        debugPrint('YoutubeService: AutoNext search fallback failed: $e');
      }
    }

    return results;
  }

  /// YouTube's own search suggestions (the list YouTube shows while
  /// typing), localised for this app's audience (gl=PK). The
  /// youtube_explode helper hardcodes gl=en, so its suggestions did
  /// not match what YouTube shows the user; query the suggest
  /// endpoint directly and only fall back to the helper on failure.
  Future<List<String>> getQuerySuggestions(String query) async {
    final clean = query.trim();
    if (clean.isEmpty) return [];
    try {
      final uri = Uri.https(
        'suggestqueries-clients6.youtube.com',
        '/complete/search',
        {
          'client': 'youtube',
          'hl': 'en',
          'gl': 'PK',
          'q': clean,
          'callback': 'func',
        },
      );
      final response = await http
          .get(uri, headers: const {
            'user-agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
          })
          .timeout(const Duration(seconds: 6));
      final parsed = parseSuggestResponse(response.body);
      if (parsed.isNotEmpty) return parsed;
    } catch (_) {}
    try {
      final suggestions = await _yt.search
          .getQuerySuggestions(clean)
          .timeout(const Duration(seconds: 8));
      return suggestions.toList();
    } catch (_) {
      return [];
    }
  }

  @visibleForTesting
  static List<String> parseSuggestResponse(String body) {
    try {
      final start = body.indexOf('func(');
      if (start < 0) return [];
      final jsonStr = body.substring(start + 5, body.lastIndexOf(')'));
      final data = jsonDecode(jsonStr) as List<dynamic>;
      if (data.length < 2 || data[1] is! List) return [];
      final out = <String>[];
      final seen = <String>{};
      for (final e in data[1] as List<dynamic>) {
        final text =
            e is List && e.isNotEmpty ? e[0].toString() : e.toString();
        final clean = text.trim();
        if (clean.isNotEmpty && seen.add(clean.toLowerCase())) {
          out.add(clean);
        }
      }
      return out;
    } catch (_) {
      return [];
    }
  }

  String? _lastBrowseQuery;
  String? _lastBrowseGenre;
  String? _browseInnertubeToken;
  bool _browseUsedInnertube = false;

  Future<List<OnlineSearchResult>> searchBrowse(
    String query, {
    String? targetGenre,
  }) async {
    var fetched = false;
    final results = await _cachedSearch(
      'browse|${_cacheKey(query, targetGenre, 1)}',
      () async {
        fetched = true;
        final outcome = await _fetchFirstPage(query, targetGenre: targetGenre);
        _lastBrowseQuery = query;
        _lastBrowseGenre = targetGenre;
        _browseUsedInnertube = outcome.usedInnertube;
        _browseInnertubeToken = outcome.innertubeToken;
        _browseSearchList = outcome.htmlList;
        _browsePageNum = 1;
        return outcome.results;
      },
    );
    if (!fetched) {
      _lastBrowseQuery = query;
      _lastBrowseGenre = targetGenre;
    }
    return results;
  }

  int _browsePageNum = 1;

  Future<List<OnlineSearchResult>> loadMoreBrowse() async {
    try {
      if (_browseUsedInnertube) {
        final token = _browseInnertubeToken;
        if (token != null && token.isNotEmpty) {
          final page = await _withSearchSlot(
              (ct) => _innertube
                  .nextPage(token, cancelToken: ct)
                  .timeout(_attemptTimeout),
              priority: true);
          _browseInnertubeToken = page.continuationToken;
          final mapped = _mapVideos(page.videos,
              query: _lastBrowseQuery, targetGenre: _lastBrowseGenre);
          if (mapped.isNotEmpty) {
            _browsePageNum++;
            return mapped;
          }
        }
      } else if (_browseSearchList != null) {
        final nextPage = await _withSearchSlot(
            (_) => _browseSearchList!.nextPage().timeout(_attemptTimeout),
            priority: true);
        if (nextPage != null) {
          _browseSearchList = nextPage;
          final mapped = _mapVideos(_browseSearchList!,
              query: _lastBrowseQuery, targetGenre: _lastBrowseGenre);
          if (mapped.isNotEmpty) {
            _browsePageNum++;
            return mapped;
          }
        }
      }
      // No continuation left: page-walk the same browse query.
      final query = _lastBrowseQuery;
      if (query == null || query.isEmpty) return [];
      _browsePageNum++;
      return await searchVideosPage(query,
          page: _browsePageNum, targetGenre: _lastBrowseGenre);
    } catch (e) {
      debugPrint('YoutubeService loadMoreBrowse error (${e.runtimeType}): $e');
      return [];
    }
  }

  // ---- Stream resolution layer --------------------------------------------
  final Map<String, _CachedStreamUrl> _streamCache = {};
  final Map<String, Map<String, String>> _urlHeaders = {};
  final Map<String, YoutubeApiClient> _urlClients = {};
  final Map<String, String> _urlClientNames = {};

  /// Primary resolver: direct InnerTube player + BotGuard PO token
  /// (YMusic style). youtube_explode_dart below is only a fallback.
  Future<String?> _resolveViaInnertube(String videoId,
      {String? excludeClient, bool background = false}) async {
    final stream = await InnertubePlayer.instance.resolve(
      videoId,
      excludeClient: excludeClient,
      background: background,
      probe: (c) =>
          _probeStreamUrl(c.url, c.headers, totalBytes: c.contentLength),
    );
    if (stream == null) return null;
    _urlHeaders[stream.url] = stream.headers;
    _urlClientNames[stream.url] = stream.clientName;
    _streamCache[videoId] =
        _CachedStreamUrl(stream.url, DateTime.now(), stream.headers);
    unawaited(_persistStreamCache());
    lastStreamFailureMessage = null;
    lastStreamFailureIsNetwork = false;
    lastStreamFailureIsCoolPeriod = false;
    return stream.url;
  }
  final Map<String, Future<String?>> _streamInFlight = {};

  /// Prefer androidSdkless first (most reliable for direct ExoPlayer streaming),
  /// then ios, tv, and androidVr as fallbacks.
  static List<YoutubeApiClient> get _streamClients => [
        YoutubeApiClient.androidVr,
        YoutubeApiClient.tv,
        YoutubeApiClient.androidSdkless,
        YoutubeApiClient.ios,
      ];

  YoutubeApiClient? _lastWinningClient;

  static const Duration _minManifestGap = Duration(milliseconds: 800);
  static const Duration _botCooldown = Duration(seconds: 30);
  DateTime? _lastManifestAt;
  DateTime? _botCooldownUntil;
  Future<void> _paceChain = Future.value();

  String? lastStreamFailureMessage;
  bool lastStreamFailureIsNetwork = false;

  /// True when the last failure was the cool period (YouTube temporarily
  /// limiting this connection), not a broken track. UI shows a calm
  /// break message and auto-retries when the period ends.
  bool lastStreamFailureIsCoolPeriod = false;

  /// Combined cool period: the Innertube escalating cooldown (2/5/10 min)
  /// and this service's own short one, whichever ends later.
  Duration? get botCooldownRemaining {
    Duration? remaining = InnertubePlayer.instance.botCooldownRemaining;
    final until = _botCooldownUntil;
    if (until != null) {
      final own = until.difference(DateTime.now());
      if (own > Duration.zero && (remaining == null || own > remaining)) {
        remaining = own;
      }
    }
    return remaining;
  }

  bool get inBotCooldown => botCooldownRemaining != null;

  /// Friendly break wording shown instead of a stream error while the
  /// connection cools down. Per-connection only: other users/networks
  /// are unaffected.
  static String coolPeriodMessage(Duration remaining) {
    final mins = (remaining.inSeconds / 60).ceil();
    final when = mins <= 1 ? 'about a minute' : 'about $mins minutes';
    return 'Taking a short break \u2014 online music will resume automatically '
        'in $when. Offline songs still work.';
  }

  String get _coolPeriodMessage =>
      coolPeriodMessage(botCooldownRemaining ?? const Duration(minutes: 2));

  bool get _inBotCooldown =>
      _botCooldownUntil != null && DateTime.now().isBefore(_botCooldownUntil!);

  void resetNetworkState() {
    _botCooldownUntil = null;
    lastStreamFailureMessage = null;
    lastStreamFailureIsNetwork = false;
    lastStreamFailureIsCoolPeriod = false;
    _latencyEwmaMs = 4000;
    _streamCache.clear();
    _urlHeaders.clear();
    _innertube.resetConnections();
    try {
      _yt.close();
    } catch (_) {}
    _yt = YoutubeExplode(httpClient: _ResilientYoutubeHttpClient());
  }

  Future<void> _paceManifestRequest() {
    final prev = _paceChain;
    final completer = Completer<void>();
    _paceChain = completer.future;
    return prev.then((_) async {
      final last = _lastManifestAt;
      if (last != null) {
        final wait = _minManifestGap - DateTime.now().difference(last);
        if (wait > Duration.zero) await Future.delayed(wait);
      }
      _lastManifestAt = DateTime.now();
      completer.complete();
    });
  }

  bool _looksLikeBotCheck(Object e) {
    final t = e.toString().toLowerCase();
    return t.contains('not a bot') ||
        t.contains('sign in to confirm') ||
        t.contains('403') ||
        e is RequestLimitExceededException;
  }

  bool _looksLikeNetworkError(Object e) {
    return e is TimeoutException ||
        e is SocketException ||
        e is HttpException ||
        (e is DioException && e.type != DioExceptionType.cancel);
  }

  Future<(StreamManifest?, bool, bool)> _manifestWithClient(
    String videoId,
    YoutubeApiClient client, {
    Duration timeout = const Duration(seconds: 12),
    bool requireWatchPage = false,
  }) async {
    await _paceManifestRequest();
    try {
      final manifest = await _yt.videos.streamsClient
          .getManifest(
            videoId,
            ytClients: [client],
            requireWatchPage: requireWatchPage,
          )
          .timeout(timeout);
      if (manifest.audioOnly.isEmpty && manifest.muxed.isEmpty) {
        return (null, false, false);
      }
      return (manifest, false, false);
    } catch (e) {
      final reason = e.toString().replaceAll('\n', ' ');
      debugPrint(
          'YoutubeService: manifest client=${client.payload['context']?['client']?['clientName']} failed for $videoId wp=$requireWatchPage (${e.runtimeType}): ${reason.length > 160 ? reason.substring(0, 160) : reason}');
      return (null, _looksLikeBotCheck(e), _looksLikeNetworkError(e));
    }
  }

  Future<bool> _probeRange(
    HttpClient client,
    Uri uri,
    Map<String, String> headers,
    String rangeValue,
  ) async {
    try {
      final req = await client.getUrl(uri);
      headers.forEach((k, v) => req.headers.set(k, v));
      req.headers.set('Range', rangeValue);
      final res = await req.close().timeout(const Duration(seconds: 8));
      var receivedBytes = 0;
      await for (final chunk in res) {
        receivedBytes += chunk.length;
      }
      final ok =
          (res.statusCode == 200 || res.statusCode == 206) && receivedBytes > 0;
      debugPrint(
          'YoutubeService: probe GET Range=$rangeValue status=${res.statusCode} bytes=$receivedBytes ok=$ok');
      return ok;
    } catch (e) {
      debugPrint('YoutubeService: probe Range=$rangeValue exception: $e');
      return false;
    }
  }

  /// Probes both the start of the stream (`0-65535`) AND past YouTube's 1 MB
  /// cutoff (`1048576-1064959`).
  Future<bool> _probeStreamUrl(
    String url,
    Map<String, String> headers, {
    int? totalBytes,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return false;
    }
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 6);
    try {
      // Deep probe FIRST: a FULL-SIZE chunk near the end of the file.
      // URLs without a GVS PO token pass the start/1 MB probes but 403
      // here (device log 22 Dec), so checking deep first rejects bad
      // candidates in one request instead of three.
      const deepSize = 524288;
      if (totalBytes != null && totalBytes > 1048576 + 131072) {
        final deepStart = totalBytes - deepSize;
        final deepOk = await _probeRange(
            client, uri, headers, 'bytes=$deepStart-${totalBytes - 1}');
        if (!deepOk) return false;
      } else if (totalBytes == null) {
        final deepOk =
            await _probeRange(client, uri, headers, 'bytes=2097152-2621439');
        if (!deepOk) return false;
      }
      final startOk = await _probeRange(client, uri, headers, 'bytes=0-65535');
      return startOk;
    } finally {
      client.close(force: true);
    }
  }

  Future<String?> _pickAndVerifyStreamUrl(
    StreamManifest manifest,
    YoutubeApiClient client, {
    bool preferMuxed = false,
  }) async {
    final headers = _headersForClient(client);
    final clientName =
        client.payload['context']?['client']?['clientName'] ?? 'unknown';

    final audioCandidates = <StreamInfo>[];
    if (manifest.audioOnly.isNotEmpty) {
      // Order: mp4/aac (itag=140) first, then webm/opus, then others
      final webmAudio = manifest.audioOnly
          .where((s) => s.container.name.toLowerCase() == 'webm')
          .toList()
        ..sort((a, b) => b.bitrate.compareTo(a.bitrate));
      final mp4Audio = manifest.audioOnly
          .where((s) => s.container.name.toLowerCase() == 'mp4')
          .toList()
        ..sort((a, b) => b.bitrate.compareTo(a.bitrate));
      final otherAudio = manifest.audioOnly
          .where((s) =>
              s.container.name.toLowerCase() != 'mp4' &&
              s.container.name.toLowerCase() != 'webm')
          .toList()
        ..sort((a, b) => b.bitrate.compareTo(a.bitrate));
      // mp4/aac (itag 140) first: webm/opus (itag 249/250/251) frequently hits
      // the 1 MB 403 cap, which wasted ~4 s of probing per track.
      audioCandidates.addAll(mp4Audio);
      audioCandidates.addAll(webmAudio);
      audioCandidates.addAll(otherAudio);
    }

    final muxedCandidates = manifest.muxed.toList()
      ..sort((a, b) {
        final resComp =
            a.videoResolution.height.compareTo(b.videoResolution.height);
        if (resComp != 0) return resComp;
        return a.bitrate.compareTo(b.bitrate);
      });

    final ordered = preferMuxed
        ? <StreamInfo>[...muxedCandidates, ...audioCandidates]
        : <StreamInfo>[...audioCandidates, ...muxedCandidates];

    // No pot= here: explode clients are mobile/TV, and a web BotGuard
    // token is platform-bound — it cannot unlock their ~1 MB cap
    // (device log 22 Dec: pot=true probes still 403).
    for (final s in ordered) {
      final url = s.url.toString();
      final ok = await _probeStreamUrl(
        url,
        headers,
        totalBytes: s.size.totalBytes,
      );
      final kind = s is MuxedStreamInfo ? 'muxed' : 'audioOnly';
      if (ok) {
        _urlHeaders[url] = headers;
        _urlClients[url] = client;
        debugPrint(
            'YoutubeService: verified client=$clientName type=$kind itag=${s.tag} container=${s.container.name} headers=$headers');
        return url;
      }
      debugPrint(
          'YoutubeService: probe 403/1MB-cap client=$clientName type=$kind itag=${s.tag} container=${s.container.name}');
    }
    return null;
  }

  Future<(StreamManifest?, YoutubeApiClient?, String?)> _fetchVerifiedManifest(
    String videoId, {
    bool preferMuxed = false,
    YoutubeApiClient? excludeClient,
  }) async {
    await _ensureNetProfileLoaded();
    if (_inBotCooldown) {
      lastStreamFailureMessage = _coolPeriodMessage;
      lastStreamFailureIsNetwork = true;
      lastStreamFailureIsCoolPeriod = true;
      return (null, null, null);
    }

    final sw = Stopwatch()..start();
    final eligible = _streamClients
        .where((c) => excludeClient == null || c != excludeClient)
        .toList();
    final preferred = _lastWinningClient ?? _streamClients.first;
    final primary = eligible.contains(preferred) ? preferred : eligible.first;

    final (first, firstBot, firstNet) = await _manifestWithClient(
      videoId,
      primary,
      timeout: const Duration(seconds: 12),
      requireWatchPage: false,
    );
    if (first != null) {
      final verifiedUrl = await _pickAndVerifyStreamUrl(
        first,
        primary,
        preferMuxed: preferMuxed,
      );
      if (verifiedUrl != null) {
        _lastWinningClient = primary;
        lastStreamFailureMessage = null;
        lastStreamFailureIsNetwork = false;
        lastStreamFailureIsCoolPeriod = false;
        _recordLatency(sw);
        unawaited(_persistNetProfile());
        return (first, primary, verifiedUrl);
      }
    }

    var sawBot = firstBot || (first != null);
    var sawNet = firstNet;
    final fallbackClients = eligible.where((c) => c != primary).toList();
    for (final client in fallbackClients) {
      final (manifest, bot, net) = await _manifestWithClient(
        videoId,
        client,
        timeout: const Duration(seconds: 14),
        requireWatchPage: true,
      );
      sawBot = sawBot || bot;
      sawNet = sawNet || net;
      if (manifest != null) {
        final verifiedUrl = await _pickAndVerifyStreamUrl(
          manifest,
          client,
          preferMuxed: preferMuxed,
        );
        if (verifiedUrl != null) {
          _lastWinningClient = client;
          lastStreamFailureMessage = null;
          lastStreamFailureIsNetwork = false;
          _recordLatency(sw);
          unawaited(_persistNetProfile());
          return (manifest, client, verifiedUrl);
        }
        sawBot = true;
      }
    }

    if (sawBot && !sawNet) {
      _botCooldownUntil = DateTime.now().add(_botCooldown);
      lastStreamFailureMessage = _coolPeriodMessage;
      lastStreamFailureIsNetwork = true;
      lastStreamFailureIsCoolPeriod = true;
    } else if (sawNet) {
      lastStreamFailureMessage =
          'Connection timed out while loading stream. Check your network/VPN and retry.';
      lastStreamFailureIsNetwork = true;
      lastStreamFailureIsCoolPeriod = false;
    } else {
      lastStreamFailureMessage = 'This track is unavailable on YouTube.';
      lastStreamFailureIsNetwork = false;
      lastStreamFailureIsCoolPeriod = false;
    }
    return (null, null, null);
  }

  Future<(StreamManifest?, YoutubeApiClient?)> _fetchManifestWithClient(
      String videoId) async {
    final (manifest, client, _) = await _fetchVerifiedManifest(videoId);
    return (manifest, client);
  }

  Future<String?> getAudioStreamUrl(String videoId,
      {bool background = false}) {
    if (useStreamServer) {
      return Future.value(serverStreamUrl(videoId));
    }
    final cached = _streamCache[videoId];
    if (cached != null && cached.isValid) {
      _urlHeaders[cached.url] = cached.headers;
      return Future.value(cached.url);
    }
    return _streamInFlight.putIfAbsent(videoId, () async {
      await _ensureNetProfileLoaded();
      _streamResolveStarted();
      final sw = Stopwatch()..start();
      try {
        final innerUrl =
            await _resolveViaInnertube(videoId, background: background);
        if (innerUrl != null) {
          debugPrint(
              'YoutubeService: $videoId innertube resolved in ${sw.elapsedMilliseconds}ms');
          return innerUrl;
        }
        // Bot-flagged: explode fallback probing every client/format is
        // exactly the hammering that deepened the flag (49s fail in log).
        // Fail fast; cooldown + one calm VISIONOS retry is the way back.
        if (InnertubePlayer.instance.inBotCooldown) {
          lastStreamFailureMessage = _coolPeriodMessage;
          lastStreamFailureIsNetwork = true;
          lastStreamFailureIsCoolPeriod = true;
          debugPrint('YoutubeService: $videoId skipped explode fallback '
              '(bot cooldown)');
          return null;
        }
        final (_, client, url) = await _fetchVerifiedManifest(videoId);
        if (url != null && url.isNotEmpty && client != null) {
          final headers = _headersForClient(client);
          _urlHeaders[url] = headers;
          _urlClients[url] = client;
          _streamCache[videoId] = _CachedStreamUrl(url, DateTime.now(), headers);
          unawaited(_persistStreamCache());
          debugPrint(
              'YoutubeService: $videoId stream resolved in ${sw.elapsedMilliseconds}ms');
          return url;
        }
        debugPrint(
            'YoutubeService: $videoId stream failed after ${sw.elapsedMilliseconds}ms');
        return null;
      } catch (e, stack) {
        FirebaseCrashlytics.instance.recordError(e, stack, fatal: false);
        debugPrint(
            'YoutubeService: $videoId stream error (${e.runtimeType}): $e');
        return null;
      } finally {
        _streamResolveFinished();
        _streamInFlight.remove(videoId);
      }
    });
  }

  Future<String?> resolveAudioStreamFallback(
    String videoId, {
    String? failedUrl,
  }) async {
    // The server already picks a working format; nothing else to try.
    if (useStreamServer) return null;
    _streamCache.remove(videoId);
    unawaited(_persistStreamCache());
    // Do NOT clear bot cooldown here: recovery retrying instantly with
    // every client is part of the burst that flags the IP.
    final excludedClient = failedUrl != null ? _urlClients[failedUrl] : null;
    if (excludedClient != null && _lastWinningClient == excludedClient) {
      _lastWinningClient = null;
    }
    _streamResolveStarted();
    try {
      final innerUrl = await _resolveViaInnertube(videoId,
          excludeClient:
              failedUrl != null ? _urlClientNames[failedUrl] : null);
      if (innerUrl != null) return innerUrl;
      if (InnertubePlayer.instance.inBotCooldown) return null;
      final (_, client, url) = await _fetchVerifiedManifest(
        videoId,
        preferMuxed: true,
        excludeClient: excludedClient,
      );
      if (url != null && url.isNotEmpty && client != null) {
        final headers = _headersForClient(client);
        _urlHeaders[url] = headers;
        _urlClients[url] = client;
        _streamCache[videoId] = _CachedStreamUrl(url, DateTime.now(), headers);
        unawaited(_persistStreamCache());
        return url;
      }
      return null;
    } finally {
      _streamResolveFinished();
    }
  }

  /// maxresdefault 404s for many videos; hqdefault always exists.
  static String? _normalizeThumb(String? thumb, String id) {
    if (id.isNotEmpty) return 'https://i.ytimg.com/vi/$id/hqdefault.jpg';
    return thumb;
  }

  /// Background prefetch: fills the search cache (memory + disk) for a
  /// query/page the UI will ask for next, so refresh/next is instant.
  /// Non-priority: waits behind stream resolution, never bursts.
  Future<void> prefetchSearchPage(String query,
      {int page = 1, String? targetGenre}) async {
    if (InnertubePlayer.instance.inBotCooldown) return;
    try {
      await searchVideosPage(query, page: page, targetGenre: targetGenre);
    } catch (_) {}
  }

  /// Download resolver: same verified InnerTube path as playback
  /// (VISIONOS first). The old explode-muxed path 403s past ~1 MB,
  /// which is why downloads never completed. Caller must fetch the
  /// URL in bounded Range chunks, not one open-ended GET.
  Future<({String url, Map<String, String> headers, int? totalBytes, int itag, int bitrate})?>
      resolveDownloadStream(String videoId) async {
    _streamResolveStarted();
    try {
      // Foreground: the user tapped Download. As a background job it
      // queued behind every auto-next/queue-fill resolve and sat at
      // 0 B indefinitely (27 Dec screenshot). Still serialized with
      // the same pacing/cooldown — only queue priority changes.
      final stream = await InnertubePlayer.instance.resolve(
        videoId,
        background: false,
        probe: (c) =>
            _probeStreamUrl(c.url, c.headers, totalBytes: c.contentLength),
      );
      if (stream != null) {
        _urlHeaders[stream.url] = stream.headers;
        _urlClientNames[stream.url] = stream.clientName;
        debugPrint(
            'YoutubeService: download stream ${stream.clientName} itag=${stream.itag}');
        return (
          url: stream.url,
          headers: stream.headers,
          totalBytes: stream.contentLength,
          itag: stream.itag,
          bitrate: stream.bitrate,
        );
      }
      if (InnertubePlayer.instance.inBotCooldown) return null;
      // Fallback: explode manifest (may still cap, but last resort).
      final (manifest, client) = await _fetchManifestWithClient(videoId);
      if (manifest == null) return null;
      final candidates = manifest.audioOnly.isNotEmpty
          ? manifest.audioOnly.toList()
          : manifest.muxed.toList();
      if (candidates.isEmpty) return null;
      candidates.sort((a, b) => b.bitrate.compareTo(a.bitrate));
      final best = candidates.first;
      final headers =
          client != null ? _headersForClient(client) : playbackHeaders;
      _urlHeaders[best.url.toString()] = headers;
      return (
        url: best.url.toString(),
        headers: headers,
        totalBytes: best.size.totalBytes,
        itag: best.tag,
        bitrate: best.bitrate.bitsPerSecond,
      );
    } catch (e) {
      debugPrint('YoutubeService resolveDownloadStream error: $e');
      return null;
    } finally {
      _streamResolveFinished();
    }
  }

  Future<List<MuxedStreamInfo>> getAvailableQualities(String videoId) async {
    _streamResolveStarted();
    try {
      final (manifest, client) = await _fetchManifestWithClient(videoId);
      if (manifest == null) return [];
      final headers =
          client != null ? _headersForClient(client) : playbackHeaders;
      for (final s in manifest.muxed) {
        _urlHeaders[s.url.toString()] = headers;
      }
      return manifest.muxed.toList()
        ..sort((a, b) => a.bitrate.compareTo(b.bitrate));
    } catch (e) {
      debugPrint(
          'YoutubeService getAvailableQualities error (${e.runtimeType}): $e');
      return [];
    } finally {
      _streamResolveFinished();
    }
  }

  Future<MuxedStreamInfo?> getFreshStreamForQuality(
      String videoId, int itag) async {
    _streamResolveStarted();
    try {
      final (manifest, client) = await _fetchManifestWithClient(videoId);
      if (manifest == null || manifest.muxed.isEmpty) return null;
      final headers =
          client != null ? _headersForClient(client) : playbackHeaders;
      for (final s in manifest.muxed) {
        _urlHeaders[s.url.toString()] = headers;
        if (s.tag == itag) return s;
      }
      final sorted = manifest.muxed.toList()
        ..sort((a, b) => b.bitrate.compareTo(a.bitrate));
      return sorted.first;
    } catch (e) {
      debugPrint(
          'YoutubeService getFreshStreamForQuality error (${e.runtimeType}): $e');
      return null;
    } finally {
      _streamResolveFinished();
    }
  }

  Future<void> _persistStreamCache() async {
    try {
      _streamCache.removeWhere((_, v) => !v.isValid);
      final entries = _streamCache.entries.toList()
        ..sort((a, b) => b.value.timestamp.compareTo(a.value.timestamp));
      final capped = entries.take(50);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          'yt_stream_cache_v4',
          jsonEncode({
            for (final e in capped)
              e.key: {
                'u': e.value.url,
                't': e.value.timestamp.millisecondsSinceEpoch,
                'h': e.value.headers,
              }
          }));
    } catch (_) {}
  }

  void clearStreamCache() {
    _streamCache.clear();
    _urlHeaders.clear();
  }

  void dispose() {
    _browseSearchList = null;
    _lastBrowseQuery = null;
    _lastBrowseGenre = null;
    _browseInnertubeToken = null;
    _browseUsedInnertube = false;
    _lastSearchList = null;
    _lastSearchQuery = null;
    _lastSearchInnertubeToken = null;
    _lastSearchUsedInnertube = false;
  }
}

class _CachedStreamUrl {
  final String url;
  final DateTime timestamp;
  final Map<String, String> headers;

  const _CachedStreamUrl(this.url, this.timestamp, this.headers);

  bool get isValid => DateTime.now().difference(timestamp).inHours < 3;
}

class _CachedSearch {
  final List<OnlineSearchResult> results;
  final DateTime fetchedAt;
  const _CachedSearch(this.results, this.fetchedAt);
}

class _SearchOutcome {
  final List<OnlineSearchResult> results;
  final String? innertubeToken;
  final VideoSearchList? htmlList;
  final bool usedInnertube;
  const _SearchOutcome(
    this.results, {
    this.innertubeToken,
    this.htmlList,
    required this.usedInnertube,
  });
}

Object? _decodeJson(String raw) => jsonDecode(raw);
String _encodeJson(Map<String, dynamic> value) => jsonEncode(value);