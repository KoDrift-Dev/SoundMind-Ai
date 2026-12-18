import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:dio/dio.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import '../online/models/online_search_result.dart';
import '../utils/duration_formatter.dart';
import 'innertube_search.dart';

class YoutubeService {
  static final YoutubeService instance = YoutubeService();

  final YoutubeExplode _yt = YoutubeExplode();

  /// Innertube search (primary). The library's HTML search is kept as a
  /// fallback when Innertube fails — see innertube_search.dart.
  final InnertubeSearchClient _innertube = InnertubeSearchClient();

  VideoSearchList? _browseSearchList;

  // ---- Search speed layer -------------------------------------------------
  double _latencyEwmaMs = 4000;
  bool _prefsLoaded = false;

  Duration get _attemptTimeout => Duration(
      milliseconds: (_latencyEwmaMs * 3).clamp(10000, 25000).round());
  Duration get _hedgeDelay => Duration(
      milliseconds: (_latencyEwmaMs * 1.5).clamp(4000, 12000).round());

  void _recordLatency(Stopwatch sw) {
    final ms = sw.elapsedMilliseconds.toDouble();
    if (ms <= 0) return;
    _latencyEwmaMs = _latencyEwmaMs * 0.7 + ms * 0.3;
    unawaited(_persistNetProfile());
  }

  Future<void> _persistNetProfile() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble('yt_latency_ewma_ms', _latencyEwmaMs);
      final w = _lastWinningClient;
      if (w != null) {
        await prefs.setInt('yt_winning_client_idx', _streamClients.indexOf(w));
      }
    } catch (_) {}
  }

  Future<void> _ensureNetProfileLoaded() async {
    if (_prefsLoaded) return;
    _prefsLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getDouble('yt_latency_ewma_ms');
      if (saved != null && saved > 0) _latencyEwmaMs = saved;
      final winnerIdx = prefs.getInt('yt_winning_client_idx');
      if (winnerIdx != null &&
          winnerIdx >= 0 &&
          winnerIdx < _streamClients.length) {
        _lastWinningClient = _streamClients[winnerIdx];
      }
      final cooldownMs = prefs.getInt('yt_bot_cooldown_until_ms');
      if (cooldownMs != null) {
        final until = DateTime.fromMillisecondsSinceEpoch(cooldownMs);
        if (until.isAfter(DateTime.now())) _botCooldownUntil = until;
      }
      final rawCache = prefs.getString('yt_stream_cache_v1');
      if (rawCache != null) {
        final decoded = jsonDecode(rawCache);
        if (decoded is Map) {
          decoded.forEach((id, v) {
            if (v is Map && v['u'] is String && v['t'] is int) {
              final entry = _CachedStreamUrl(v['u'] as String,
                  DateTime.fromMillisecondsSinceEpoch(v['t'] as int));
              if (entry.isValid) _streamCache[id.toString()] = entry;
            }
          });
        }
      }
    } catch (_) {}
  }

  static const Duration _freshTtl = Duration(minutes: 10);
  static const Duration _staleTtl = Duration(hours: 6);
  static const int _maxConcurrentSearches = 2;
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

  Future<void> _waitForStreamGate() async {
    while (_streamResolving > 0) {
      final c = Completer<void>();
      _streamGateWaiters.add(c);
      await c.future;
    }
  }

  void _streamResolveStarted() => _streamResolving++;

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
    if (e is DioException) {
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

  Future<T> _withSearchSlot<T>(Future<T> Function() run,
      {bool priority = false}) async {
    await _waitForStreamGate();
    await _acquireSearchSlot(priority: priority);
    if (_streamResolving > 0) {
      _releaseSearchSlot();
      await _waitForStreamGate();
      await _acquireSearchSlot(priority: priority);
    }
    try {
      return await run();
    } finally {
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
                    thumbnailUrl: m['thumb'] as String?,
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
    Future<List<OnlineSearchResult>> Function() fetch,
  ) async {
    await _ensureNetProfileLoaded();
    await _ensureDiskCacheLoaded();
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

  static const String _androidUserAgent =
      'com.google.android.youtube/20.10.38 (Linux; U; Android 11) gzip';

  static const Map<String, String> playbackHeaders = {
    'User-Agent': _androidUserAgent,
    'Origin': 'https://www.youtube.com',
  };

  static const Map<String, String> genreToQuery = {
    'All': 'Pakistani and Indian top hit music songs',
    'Trending': 'trending Pakistani and Indian hit songs latest',
    'Pop': 'Pakistani pop and Bollywood pop hits songs',
    'Rock': 'Pakistani rock and Sufi rock songs',
    'Hip Hop': 'desi hip hop Pakistani Indian rap songs',
    'Classical': 'classical Indian Pakistani raag sangeet',
    'Qawali': 'Qawali Nusrat Fateh Ali Khan Rahat Sabri',
    'Sufi': 'Sufi songs Pakistani Indian',
    'Jazz': 'desi jazz fusion music',
    'Lo-fi': 'desi lofi Pakistani Indian chill songs',
    'Slow and Reverb': 'slowed and reverb Bollywood Pakistani songs',
    'EDM': 'desi EDM remix party songs',
    'Bollywood': 'Bollywood songs playlist latest hits',
    'Hollywood': 'Hollywood soundtrack songs',
    'Coke Studio': 'Coke Studio Pakistan hit songs',
    'Punjabi': 'Punjabi hit songs Pakistani Indian',
    'Indie': 'Pakistani indie and Indian indie songs',
    'Acoustic': 'acoustic unplugged Urdu Hindi songs',
    'Instrumental': 'desi instrumental flute sitar violin music',
    'Devotional': 'devotional spiritual music songs',
    'Ghazal': 'ghazal classics Mehdi Hassan Ghulam Ali Jagjit Singh',
    'R&B': 'desi R&B urban music songs',
    'Trap': 'desi trap beats songs',
    'Ambient': 'ambient relaxing Pakistani Indian music',
    'Folk': 'Pakistani and Indian folk traditional songs',
  };

  static String queryForGenre(String genre) {
    return genreToQuery[genre] ?? '$genre music';
  }

  static const List<String> negativeContentKeywords = [
    'bhajan',
    'aarti',
    'mandir',
    'devotional',
    'kirtan',
    'stuti',
    'chalisa',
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

  static bool isLikelyNonMusicTitle(String title) {
    if (title.isEmpty) return false;
    for (final pattern in nonMusicTitlePatterns) {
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

  List<OnlineSearchResult> _mapVideos(
    Iterable<Video> videos, {
    String? query,
    String? targetGenre,
    bool isManualSearch = false,
  }) {
    if (isManualSearch) {
      final List<OnlineSearchResult> results = [];
      for (final v in videos) {
        if (v.duration == null) continue;
        final sec = v.duration!.inSeconds;
        if (sec < 15 || sec > 10800) continue;

        results.add(
          OnlineSearchResult(
            id: v.id.value,
            title: v.title,
            artist: v.author,
            thumbnailUrl: v.thumbnails.highResUrl,
            duration: formatDuration(v.duration),
            source: 'YouTube',
            previewUrl: null,
          ),
        );
      }
      return results;
    }

    final bool allowDevotional =
        (targetGenre != null && targetGenre.trim().toLowerCase() == 'devotional') ||
        (query != null && hasNegativeKeywords(query));

    final List<OnlineSearchResult> results = [];
    for (final v in videos) {
      if (v.duration == null) continue;
      final sec = v.duration!.inSeconds;
      if (sec < 60 || sec > 1200) continue;
      if (isLikelyNonMusicTitle(v.title)) continue;
      if (!allowDevotional && hasNegativeKeywords(v.title)) continue;

      results.add(
        OnlineSearchResult(
          id: v.id.value,
          title: v.title,
          artist: v.author,
          thumbnailUrl: v.thumbnails.highResUrl,
          duration: formatDuration(v.duration),
          source: 'YouTube',
          previewUrl: null,
        ),
      );
    }
    return results;
  }

  Future<_SearchOutcome> _fetchFirstPage(
    String query, {
    String? targetGenre,
    bool isManualSearch = false,
  }) {
    return _withSearchSlot(priority: isManualSearch, () {
      final completer = Completer<_SearchOutcome>();
      final fetchSw = Stopwatch()..start();
      var settled = 0;
      var htmlStarted = false;
      Object? lastError;
      StackTrace? lastStack;
      _SearchOutcome? emptyOutcome;

      void settle(_SearchOutcome? outcome, Object? error, StackTrace? stack) {
        if (completer.isCompleted) return;
        if (outcome != null && outcome.results.isNotEmpty) {
          _recordLatency(fetchSw);
          completer.complete(outcome);
          return;
        }
        if (outcome != null) emptyOutcome ??= outcome;
        if (error != null) {
          lastError = error;
          lastStack = stack;
        }
        settled++;
        if (settled >= 2) {
          if (emptyOutcome != null) {
            completer.complete(emptyOutcome);
          } else {
            completer.completeError(
                lastError ?? StateError('Search failed'), lastStack);
          }
        }
      }

      Future<void> runInnertube() async {
        try {
          final page = await _innertube.search(query).timeout(_attemptTimeout);
          settle(
              _SearchOutcome(
                _mapVideos(page.videos,
                    query: query,
                    targetGenre: targetGenre,
                    isManualSearch: isManualSearch),
                innertubeToken: page.continuationToken,
                usedInnertube: true,
              ),
              null,
              null);
        } catch (e, st) {
          _noteNetFailure(e);
          debugPrint('YoutubeService: Innertube search failed (${e.runtimeType})');
          settle(null, e, st);
        }
      }

      Future<void> runHtml() async {
        if (htmlStarted || completer.isCompleted) return;
        htmlStarted = true;
        try {
          final videos =
              await _yt.search.search(query).timeout(_attemptTimeout);
          settle(
              _SearchOutcome(
                _mapVideos(videos,
                    query: query,
                    targetGenre: targetGenre,
                    isManualSearch: isManualSearch),
                htmlList: videos,
                usedInnertube: false,
              ),
              null,
              null);
        } catch (e, st) {
          _noteNetFailure(e);
          debugPrint('YoutubeService: HTML search failed (${e.runtimeType})');
          settle(null, e, st);
        }
      }

      unawaited(runInnertube());
      Timer(_hedgeDelay, () => unawaited(runHtml()));
      return completer.future;
    });
  }

  Future<List<OnlineSearchResult>> searchVideos(
    String query, {
    String? targetGenre,
    bool isManualSearch = false,
  }) async {
    if (!isManualSearch) {
      return _cachedSearch(
        _cacheKey(query, targetGenre, 1),
        () async => (await _fetchFirstPage(query, targetGenre: targetGenre))
            .results,
      );
    }
    try {
      final outcome = await _fetchFirstPage(query,
          targetGenre: targetGenre, isManualSearch: true);
      _lastSearchUsedInnertube = outcome.usedInnertube;
      _lastSearchInnertubeToken = outcome.innertubeToken;
      _lastSearchList = outcome.htmlList;
      _lastSearchQuery = query;
      return outcome.results;
    } catch (e) {
      debugPrint('YoutubeService search error (${e.runtimeType}): $e');
      rethrow;
    }
  }

  Future<List<OnlineSearchResult>> loadMoreSearchVideos() async {
    try {
      if (_lastSearchUsedInnertube) {
        final token = _lastSearchInnertubeToken;
        if (token == null || token.isEmpty) return [];
        final page = await _withSearchSlot(
            () => _innertube.nextPage(token).timeout(_attemptTimeout),
            priority: true);
        _lastSearchInnertubeToken = page.continuationToken;
        return _mapVideos(
          page.videos,
          query: _lastSearchQuery,
          isManualSearch: true,
        );
      }
      if (_lastSearchList == null) return [];
      final nextPage = await _withSearchSlot(
          () => _lastSearchList!.nextPage().timeout(_attemptTimeout),
          priority: true);
      if (nextPage == null) return [];
      _lastSearchList = nextPage;
      return _mapVideos(
        _lastSearchList!,
        query: _lastSearchQuery,
        isManualSearch: true,
      );
    } catch (e) {
      debugPrint('YoutubeService loadMoreSearchVideos error (${e.runtimeType}): $e');
      return [];
    }
  }

  Future<List<OnlineSearchResult>> searchVideosPage(
    String query, {
    int page = 1,
    String? targetGenre,
  }) {
    if (page <= 1) return searchVideos(query, targetGenre: targetGenre);
    return _cachedSearch(
      _cacheKey(query, targetGenre, page),
      () => _fetchPage(query, page: page, targetGenre: targetGenre),
    );
  }

  Future<List<OnlineSearchResult>> _fetchPage(
    String query, {
    required int page,
    String? targetGenre,
  }) async {
    final tokenKey = _cacheKey(query, targetGenre, 0);
    final knownToken = _pageTokens[tokenKey]?[page];
    if (knownToken != null && knownToken.isNotEmpty) {
      try {
        final result = await _withSearchSlot(
            () => _innertube.nextPage(knownToken).timeout(_attemptTimeout));
        if (result.continuationToken != null) {
          (_pageTokens[tokenKey] ??= {})[page + 1] =
              result.continuationToken!;
        }
        final mapped = _mapVideos(result.videos,
            query: query, targetGenre: targetGenre);
        if (mapped.isNotEmpty) return mapped;
      } catch (e) {
        debugPrint(
            'YoutubeService: cached-token page fetch failed (${e.runtimeType}), re-walking');
        _pageTokens.remove(tokenKey);
      }
    }

    try {
      final outcome = await _fetchFirstPage(query, targetGenre: targetGenre);
      var token = outcome.innertubeToken;
      if (token != null) (_pageTokens[tokenKey] ??= {})[2] = token;
      if (!outcome.usedInnertube) {
        var list = outcome.htmlList;
        var mapped = outcome.results;
        var step = 1;
        while (step < page && list != null) {
          final next = await _withSearchSlot(
              () => list!.nextPage().timeout(_attemptTimeout));
          if (next == null) break;
          list = next;
          mapped = _mapVideos(list, query: query, targetGenre: targetGenre);
          step++;
        }
        if (mapped.isNotEmpty) return mapped;
      } else {
        var mapped = outcome.results;
        var step = 1;
        while (step < page && token != null && token.isNotEmpty) {
          final current = await _withSearchSlot(
              () => _innertube.nextPage(token!).timeout(_attemptTimeout));
          token = current.continuationToken;
          if (token != null) {
            (_pageTokens[tokenKey] ??= {})[step + 2] = token;
          }
          mapped = _mapVideos(current.videos,
              query: query, targetGenre: targetGenre);
          step++;
        }
        if (mapped.isNotEmpty) return mapped;
      }
      return await searchVideos(query, targetGenre: targetGenre);
    } catch (e) {
      debugPrint('YoutubeService paged search error (${e.runtimeType}): $e');
      return [];
    }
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
        final video = await _yt.videos.get(videoId).timeout(const Duration(seconds: 15));
        final related = await _yt.videos.getRelatedVideos(video).timeout(const Duration(seconds: 15));
        if (related != null) {
          final mapped = _mapVideos(related);
          for (final item in mapped) {
            if (!seenIds.contains(item.id)) {
              seenIds.add(item.id);
              results.add(item);
              if (results.length >= 8) break;
            }
          }
        }
      } catch (e) {
        debugPrint('YoutubeService: getRelatedVideos failed ($e), falling back to search');
      }
    }

    if (results.length < 5) {
      try {
        final cleanArtist = artist.replaceAll(RegExp(r'[^\w\s]'), ' ').trim();
        final cleanTitle = title.replaceAll(RegExp(r'[^\w\s]'), ' ').trim();
        final query = cleanArtist.isNotEmpty && !cleanArtist.toLowerCase().contains('unknown')
            ? '$cleanArtist songs'
            : '$cleanTitle music';
        final searchResults = await searchVideos(query);
        for (final item in searchResults) {
          if (!seenIds.contains(item.id)) {
            seenIds.add(item.id);
            results.add(item);
            if (results.length >= 8) break;
          }
        }
      } catch (e) {
        debugPrint('YoutubeService: AutoNext search fallback failed: $e');
      }
    }

    return results;
  }

  Future<List<String>> getQuerySuggestions(String query) async {
    final clean = query.trim();
    if (clean.isEmpty) return [];
    try {
      final suggestions = await _yt.search
          .getQuerySuggestions(clean)
          .timeout(const Duration(seconds: 15));
      return suggestions.toList();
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
        final outcome =
            await _fetchFirstPage(query, targetGenre: targetGenre);
        _lastBrowseQuery = query;
        _lastBrowseGenre = targetGenre;
        _browseUsedInnertube = outcome.usedInnertube;
        _browseInnertubeToken = outcome.innertubeToken;
        _browseSearchList = outcome.htmlList;
        return outcome.results;
      },
    );
    if (!fetched) {
      _lastBrowseQuery = query;
      _lastBrowseGenre = targetGenre;
    }
    return results;
  }

  Future<List<OnlineSearchResult>> loadMoreBrowse() async {
    try {
      if (_browseUsedInnertube) {
        final token = _browseInnertubeToken;
        if (token == null || token.isEmpty) return [];
        final page = await _withSearchSlot(
            () => _innertube.nextPage(token).timeout(_attemptTimeout),
            priority: true);
        _browseInnertubeToken = page.continuationToken;
        return _mapVideos(page.videos,
            query: _lastBrowseQuery, targetGenre: _lastBrowseGenre);
      }
      if (_browseSearchList == null) return [];
      final nextPage = await _withSearchSlot(
          () => _browseSearchList!.nextPage().timeout(_attemptTimeout),
          priority: true);
      if (nextPage == null) return [];
      _browseSearchList = nextPage;
      return _mapVideos(_browseSearchList!, query: _lastBrowseQuery, targetGenre: _lastBrowseGenre);
    } catch (e) {
      debugPrint('YoutubeService loadMoreBrowse error (${e.runtimeType}): $e');
      return [];
    }
  }

  final Map<String, _CachedStreamUrl> _streamCache = {};
  final Map<String, Future<String?>> _streamInFlight = {};

  static List<YoutubeApiClient> get _streamClients => [
        YoutubeApiClient.ios,
        YoutubeApiClient.androidVr,
        YoutubeApiClient.androidSdkless,
      ];

  YoutubeApiClient? _lastWinningClient;

  static const Duration _minManifestGap = Duration(milliseconds: 2500);
  static const Duration _botCooldown = Duration(seconds: 90);
  DateTime? _lastManifestAt;
  DateTime? _botCooldownUntil;
  Future<void> _paceChain = Future.value();

  String? lastStreamFailureMessage;

  bool get inBotCooldown => _inBotCooldown;

  bool get _inBotCooldown =>
      _botCooldownUntil != null &&
      DateTime.now().isBefore(_botCooldownUntil!);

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
        e is VideoUnplayableException ||
        e is VideoUnavailableException;
  }

  Future<(StreamManifest?, bool)> _manifestWithClients(
      String videoId, List<YoutubeApiClient> clients,
      {Duration timeout = const Duration(seconds: 20),
      bool requireWatchPage = false}) async {
    await _paceManifestRequest();
    try {
      final manifest = await _yt.videos.streamsClient
          .getManifest(videoId,
              ytClients: clients, requireWatchPage: requireWatchPage)
          .timeout(timeout);
      if (manifest.audioOnly.isEmpty && manifest.muxed.isEmpty) {
        return (null, false);
      }
      return (manifest, false);
    } catch (e) {
      final reason = e.toString().replaceAll('\n', ' ');
      debugPrint(
          'YoutubeService: manifest clients=${clients.map((c) => c.toString()).join(',')} failed for $videoId wp=$requireWatchPage (${e.runtimeType}): ${reason.length > 160 ? reason.substring(0, 160) : reason}');
      return (null, _looksLikeBotCheck(e));
    }
  }

  Future<StreamManifest?> _fetchManifestFast(String videoId) async {
    await _ensureNetProfileLoaded();
    if (_inBotCooldown) {
      final secs = _botCooldownUntil!.difference(DateTime.now()).inSeconds;
      lastStreamFailureMessage =
          'YouTube is rate-limiting this connection. Please wait about ${secs}s and try again, or switch network.';
      return null;
    }

    final sw = Stopwatch()..start();
    final primary = _lastWinningClient ?? YoutubeApiClient.ios;

    // Pass 1: Fast single client without watch page (20s timeout)
    final (first, firstBot) = await _manifestWithClients(
      videoId,
      [primary],
      timeout: const Duration(seconds: 20),
      requireWatchPage: false,
    );
    if (first != null) {
      _lastWinningClient = primary;
      lastStreamFailureMessage = null;
      _recordLatency(sw);
      unawaited(_persistNetProfile());
      return first;
    }

    // Pass 2: Try remaining clients WITH watch page — even if Pass 1 timed out.
    final fallbackClients = _streamClients.where((c) => c != primary).toList();
    final (second, secondBot) = await _manifestWithClients(
      videoId,
      fallbackClients,
      timeout: const Duration(seconds: 25),
      requireWatchPage: true,
    );
    if (second != null) {
      lastStreamFailureMessage = null;
      _recordLatency(sw);
      return second;
    }

    if (firstBot && secondBot) {
      _botCooldownUntil = DateTime.now().add(_botCooldown);
      unawaited(_persistBotCooldown());
      lastStreamFailureMessage =
          'YouTube is rate-limiting this connection right now. Wait a minute and try again.';
    } else {
      lastStreamFailureMessage =
          'Could not load this stream. Check your connection and try again.';
    }
    return null;
  }

  Future<void> _persistBotCooldown() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final until = _botCooldownUntil;
      if (until != null) {
        await prefs.setInt(
            'yt_bot_cooldown_until_ms', until.millisecondsSinceEpoch);
      }
    } catch (_) {}
  }

  String? _pickStreamUrl(StreamManifest manifest) {
    // Prefer audio-only streams first to avoid fetching large video streams.
    if (manifest.audioOnly.isNotEmpty) {
      final mp4Audio = manifest.audioOnly
          .where((s) => s.container.name.toLowerCase() == 'mp4')
          .toList()
        ..sort((a, b) => b.bitrate.compareTo(a.bitrate));
      if (mp4Audio.isNotEmpty) {
        return mp4Audio.first.url.toString();
      }
      return manifest.audioOnly.withHighestBitrate().url.toString();
    }
    // Fallback to lowest-resolution muxed stream only if audioOnly is unavailable.
    if (manifest.muxed.isNotEmpty) {
      final muxedList = manifest.muxed.toList()
        ..sort((a, b) {
          final resComp =
              a.videoResolution.height.compareTo(b.videoResolution.height);
          if (resComp != 0) return resComp;
          return a.bitrate.compareTo(b.bitrate);
        });
      return muxedList.first.url.toString();
    }
    return null;
  }

  Future<String?> getAudioStreamUrl(String videoId) {
    final cached = _streamCache[videoId];
    if (cached != null && cached.isValid) {
      return Future.value(cached.url);
    }
    return _streamInFlight.putIfAbsent(videoId, () async {
      await _ensureNetProfileLoaded();
      _streamResolveStarted();
      final sw = Stopwatch()..start();
      try {
        final manifest = await _fetchManifestFast(videoId);
        final url = manifest == null ? null : _pickStreamUrl(manifest);
        if (url != null && url.isNotEmpty) {
          _streamCache[videoId] = _CachedStreamUrl(url, DateTime.now());
          unawaited(_persistStreamCache());
          debugPrint(
              'YoutubeService: $videoId stream resolved in ${sw.elapsedMilliseconds}ms');
          return url;
        }
        debugPrint(
            'YoutubeService: $videoId stream failed after ${sw.elapsedMilliseconds}ms (all clients)');
        return null;
      } catch (e, stack) {
        FirebaseCrashlytics.instance.recordError(e, stack, fatal: false);
        debugPrint('YoutubeService: $videoId stream error (${e.runtimeType}): $e');
        return null;
      } finally {
        _streamResolveFinished();
        _streamInFlight.remove(videoId);
      }
    });
  }

  Future<List<MuxedStreamInfo>> getAvailableQualities(String videoId) async {
    try {
      final manifest = await _fetchManifestFast(videoId);
      if (manifest == null) return [];
      return manifest.muxed.toList()
        ..sort((a, b) => a.bitrate.compareTo(b.bitrate));
    } catch (e) {
      debugPrint('YoutubeService getAvailableQualities error (${e.runtimeType}): $e');
      return [];
    }
  }

  Future<MuxedStreamInfo?> getFreshStreamForQuality(
      String videoId, int itag) async {
    try {
      final manifest = await _fetchManifestFast(videoId);
      if (manifest == null || manifest.muxed.isEmpty) return null;
      for (final s in manifest.muxed) {
        if (s.tag == itag) return s;
      }
      final sorted = manifest.muxed.toList()
        ..sort((a, b) => b.bitrate.compareTo(a.bitrate));
      return sorted.first;
    } catch (e) {
      debugPrint('YoutubeService getFreshStreamForQuality error (${e.runtimeType}): $e');
      return null;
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
          'yt_stream_cache_v1',
          jsonEncode({
            for (final e in capped)
              e.key: {
                'u': e.value.url,
                't': e.value.timestamp.millisecondsSinceEpoch,
              }
          }));
    } catch (_) {}
  }

  void clearStreamCache() {
    _streamCache.clear();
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
    _streamCache.clear();
    _searchCache.clear();
    _pageTokens.clear();
    _diskCacheSaveTimer?.cancel();
    _yt.close();
  }
}

class _CachedStreamUrl {
  final String url;
  final DateTime timestamp;

  const _CachedStreamUrl(this.url, this.timestamp);

  /// YouTube stream URLs are valid for ~6 hours; cached entries are fresh for 3 hours.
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