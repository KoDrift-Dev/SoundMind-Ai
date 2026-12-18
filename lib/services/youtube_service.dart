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
  // Root cause of the 15s timeouts: Innertube (15s) then HTML (15s)
  // ran sequentially, and the home feed fired many searches at once.
  // Now: per-attempt 15s, HTML hedges in after 10s and races Innertube
  // (first non-empty success wins), identical in-flight queries are
  // coalesced, at most 4 searches hit the network at once (manual
  // search jumps the queue), and results are cached memory+disk with
  // stale-while-revalidate so repeat/cold-start feeds render instantly.
  // Adaptive timeouts: fixed short timeouts (7s) regressed everything
  // on a slow network; fixed long ones make fast networks wait. We
  // measure real request latency (EWMA, persisted) and size timeouts
  // from it: slow network -> generous, fast network -> snappy.
  double _latencyEwmaMs = 4000;
  bool _prefsLoaded = false;

  Duration get _attemptTimeout => Duration(
      milliseconds: (_latencyEwmaMs * 3).clamp(8000, 25000).round());
  Duration get _hedgeDelay => Duration(
      milliseconds: (_latencyEwmaMs * 1.5).clamp(4000, 12000).round());
  Duration get _manifestTimeout => Duration(
      milliseconds: (_latencyEwmaMs * 2.5).clamp(8000, 20000).round());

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
      // Restore persisted stream URLs (valid ~3h) so repeat plays and
      // app restarts need no manifest request at all.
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

  // Stream priority: while a stream URL is resolving (user tapped play),
  // no NEW search/browse request starts — on a weak network the feed
  // flood was starving playback and everything timed out together.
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
      // Hand the slot straight to the next waiter.
      _searchQueue.removeAt(0).complete();
    } else if (_activeSearches > 0) {
      _activeSearches--;
    }
  }

  Future<T> _withSearchSlot<T>(Future<T> Function() run,
      {bool priority = false}) async {
    await _waitForStreamGate();
    await _acquireSearchSlot(priority: priority);
    // A stream resolve may have started while queued: yield to it.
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
              .whereType<Map>()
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
      } catch (_) {
        // Corrupt cache must never break search.
      }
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

  /// Cache + dedupe + stale-while-revalidate wrapper for feed/browse
  /// searches. Manual search bypasses the result cache (its pagination
  /// state must be live) but still gets dedupe/race/queue in the fetch.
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
        // Show stale instantly, refresh quietly in background.
        unawaited(_dedupedFetch(key, fetch).catchError(
            (_) => <OnlineSearchResult>[]));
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

  // The User-Agent that matches the androidSdkless client used to fetch streams.
  // The playback request MUST use the same UA so YouTube doesn't reject the URL.
  static const String _androidUserAgent =
      'com.google.android.youtube/20.10.38 (Linux; U; Android 11) gzip';

  static const Map<String, String> playbackHeaders = {
    'User-Agent': _androidUserAgent,
    'Origin': 'https://www.youtube.com',
  };

  /// Curated search queries per genre in kBrowseGenres focused exclusively on Pakistani and Indian music.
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

  /// Returns a curated query for a genre, falling back to '$genre music' if unknown.
  static String queryForGenre(String genre) {
    return genreToQuery[genre] ?? '$genre music';
  }

  /// Keywords identifying religious / devotional content.
  /// Content matching these keywords is excluded globally from search results and feeds
  /// UNLESS the genre being searched is explicitly 'Devotional' or the user's query
  /// explicitly contains one of these keywords.
  static const List<String> negativeContentKeywords = [
    'bhajan',
    'aarti',
    'mandir',
    'devotional',
    'kirtan',
    'stuti',
    'chalisa',
  ];

  /// Returns true if the title or text contains negative religious/devotional keywords.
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

  /// Heuristic patterns to identify and exclude strong non-music video titles
  /// (movie trailers, drama/TV episodes, full films, web series, podcasts, etc.).
  ///
  /// NOTE: This is a heuristic improvement, not a perfect filter. Some non-music
  /// content may still slip through, and occasionally a legitimately-titled music
  /// piece with overlapping phrasing (e.g. "Part 1") could theoretically be excluded.
  /// This trade-off is accepted to ensure a cleaner, music-first experience.
  static final List<RegExp> nonMusicTitlePatterns = [
    RegExp(r'\b(?:official\s+)?trailer\b', caseSensitive: false),
    RegExp(r'\bteaser\b', caseSensitive: false),
    RegExp(r'\bfull\s+(?:movie|film)\b', caseSensitive: false),
    RegExp(r'\bweb\s*series\b', caseSensitive: false),
    RegExp(r'\bpodcast(?:\s+episode)?\b', caseSensitive: false),
    RegExp(r'\bepisode\b', caseSensitive: false),
    RegExp(r'\b[sS]\d{1,2}\s*[eE]\d{1,2}\b', caseSensitive: false), // e.g. S01E01
    RegExp(r'\bseason\s+\d+\b', caseSensitive: false),               // e.g. Season 1
    RegExp(r'\bep(?:isode)?\.?\s*\d+\b', caseSensitive: false),      // e.g. Ep 1, Ep. 02
    RegExp(r'\b(?:part|pt)\.?\s*\d+\b', caseSensitive: false),       // e.g. Part 1, Pt. 2
    RegExp(r'\bdrama\s+series\b', caseSensitive: false),
  ];

  /// Returns true if the title contains strong non-music signals.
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

  /// Innertube continuation state. When the last search went through
  /// Innertube, pagination continues there; otherwise the library's
  /// VideoSearchList is used.
  String? _lastSearchInnertubeToken;
  bool _lastSearchUsedInnertube = false;

  List<OnlineSearchResult> _mapVideos(
    Iterable<Video> videos, {
    String? query,
    String? targetGenre,
    bool isManualSearch = false,
  }) {
    // When user manually searches in Search: NO filter applied! All data is displayed without restriction.
    if (isManualSearch) {
      final List<OnlineSearchResult> results = [];
      for (final v in videos) {
        if (v.duration == null) continue;
        final sec = v.duration!.inSeconds;
        // Basic sanity check: skip sub-15s clips or multi-hour livestreams (>3 hours)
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
      // Filter out non-song content: < 60s (Shorts clips) and > 20 mins (1200s, long videos/podcasts)
      if (sec < 60 || sec > 1200) continue;

      // Filter out non-music content (trailers, drama episodes, full films, etc.)
      if (isLikelyNonMusicTitle(v.title)) continue;

      // Filter out devotional/religious content unless explicitly requested/in Devotional genre
      if (!allowDevotional && hasNegativeKeywords(v.title)) continue;

      results.add(
        OnlineSearchResult(
          id: v.id.value,
          title: v.title,
          artist: v.author,
          thumbnailUrl: v.thumbnails.highResUrl,
          duration: formatDuration(v.duration),
          source: 'YouTube',
          previewUrl: null, // Resolved immediately before playback
        ),
      );
    }
    return results;
  }

  /// One hedged first-page fetch: Innertube starts immediately, HTML
  /// joins after [_hedgeDelay] if Innertube is still pending; first
  /// non-empty success wins, each attempt capped at [_attemptTimeout].
  /// Generous timeouts: this user's network needs them (7s cut regressed everything).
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
        // HTML always joins via the hedge timer unless we already won,
        // so both attempts must settle before giving up.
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
      // Timeouts/network failures are expected noise, not crashes:
      // log locally only, never to Crashlytics.
      debugPrint('YoutubeService search error (${e.runtimeType}): $e');
      rethrow;
    }
  }

  /// Loads more search results for manual search ("unlimited data").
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

  /// Searches YouTube and returns the requested result [page] for [query].
  ///
  /// Page 1 is the first ~20 results. Pages 2+ follow Innertube
  /// continuation tokens (or the library's nextPage in the HTML fallback),
  /// so the SAME query returns genuinely different videos on each page.
  /// This is what makes the home feed show new songs on every refresh
  /// instead of re-shuffling the same top results.
  ///
  /// Never touches the manual-search pagination state
  /// ([_lastSearchInnertubeToken]/[_lastSearchList]), so the Search
  /// screen's own "load more" keeps working. Safe to call in parallel
  /// for different queries.
  Future<List<OnlineSearchResult>> searchVideosPage(
    String query, {
    int page = 1,
    String? targetGenre,
  }) {
    if (page <= 1) return searchVideos(query, targetGenre: targetGenre);
    // Cached (memory+disk, stale-while-revalidate) + deduped, so feed
    // refreshes and duplicate section queries don't re-hit YouTube.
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
    // Fast path: continuation token for this page already known from a
    // previous walk — one request instead of re-walking every page.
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

    // Walk Innertube continuations, remembering every page token.
    try {
      final outcome = await _fetchFirstPage(query, targetGenre: targetGenre);
      var token = outcome.innertubeToken;
      if (token != null) (_pageTokens[tokenKey] ??= {})[2] = token;
      if (!outcome.usedInnertube) {
        // HTML won the race: paginate its list instead.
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
      // Continuation came back empty: page 1 beats an empty section.
      return await searchVideos(query, targetGenre: targetGenre);
    } catch (e) {
      // Timeout/network noise: local log only, no Crashlytics.
      debugPrint('YoutubeService paged search error (${e.runtimeType}): $e');
      return [];
    }
  }

  /// Fetches related or similar auto-next tracks for a given online song.
  Future<List<OnlineSearchResult>> getRelatedOrAutoNextTracks(
    String videoId,
    String title,
    String artist,
  ) async {
    final List<OnlineSearchResult> results = [];
    final Set<String> seenIds = {videoId};

    // 1. First attempt: Direct YouTube related videos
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

    // 2. Second attempt / Fallback: Targeted query based on artist and title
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
    // Browse results are cacheable like feed searches; the pagination
    // state is refreshed whenever a real fetch happens. On a cache hit
    // loadMoreBrowse simply continues from the last fetched token.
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

  /// Stream clients: deliberately SHORT. Hammering 7 clients x 2 passes
  /// x alternate uploads (28s of burst requests) is exactly the pattern
  /// that trips YouTube's IP bot-check ("Sign in to confirm you're not
  /// a bot" -> VideoUnplayable/Unavailable on public videos). Long-term
  /// proper behaviour: ONE primary attempt (learned best, else
  /// androidSdkless — no PO token needed), and only if that is
  /// bot-checked, ONE alternate (androidVr / tv — also
  /// PO-token-free) with the watch-page session. Then stop.
  static List<YoutubeApiClient> get _streamClients => [
        YoutubeApiClient.androidSdkless,
        YoutubeApiClient.androidVr,
        YoutubeApiClient.tv,
      ];

  YoutubeApiClient? _lastWinningClient;

  // ---- Bot-check pacing + cooldown -------------------------------------
  // Minimum gap between manifest requests so resolves never burst, and
  // a cooldown after a confirmed bot-check: firing more requests while
  // flagged only extends the flag. During cooldown we fail fast with an
  // honest message instead of burning 25s per tap.
  static const Duration _minManifestGap = Duration(milliseconds: 2500);
  static const Duration _botCooldown = Duration(seconds: 90);
  DateTime? _lastManifestAt;
  DateTime? _botCooldownUntil;
  Future<void> _paceChain = Future.value();

  /// Human-readable reason for the last stream failure (for UI).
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
        e is VideoUnplayableException ||
        e is VideoUnavailableException;
  }

  /// Returns (manifest, wasBotCheck).
  Future<(StreamManifest?, bool)> _manifestWithClient(
      String videoId, YoutubeApiClient client,
      {Duration timeout = const Duration(seconds: 10),
      bool requireWatchPage = false}) async {
    await _paceManifestRequest();
    try {
      final manifest = await _yt.videos.streamsClient
          .getManifest(videoId,
              ytClients: [client], requireWatchPage: requireWatchPage)
          .timeout(timeout);
      if (manifest.muxed.isEmpty && manifest.audioOnly.isEmpty) {
        return (null, false);
      }
      return (manifest, false);
    } catch (e) {
      final reason = e.toString().replaceAll('\n', ' ');
      debugPrint(
          'YoutubeService: manifest client failed for $videoId wp=$requireWatchPage (${e.runtimeType}): ${reason.length > 160 ? reason.substring(0, 160) : reason}');
      return (null, _looksLikeBotCheck(e));
    }
  }

  /// At most TWO manifest requests per resolve, paced. Primary first;
  /// alternate only when the primary was bot-checked (a network timeout
  /// on a slow connection is not fixed by switching clients, and extra
  /// requests only deepen the flag).
  Future<StreamManifest?> _fetchManifestFast(String videoId) async {
    await _ensureNetProfileLoaded();
    if (_inBotCooldown) {
      final secs =
          _botCooldownUntil!.difference(DateTime.now()).inSeconds;
      lastStreamFailureMessage =
          'YouTube is rate-limiting this connection. Please wait about ${secs}s and try again, or switch network (mobile data).';
      debugPrint('YoutubeService: bot-check cooldown, ${secs}s left');
      return null;
    }
    final primary = _lastWinningClient ?? YoutubeApiClient.androidSdkless;
    final alternate = primary == YoutubeApiClient.androidVr
        ? YoutubeApiClient.tv
        : YoutubeApiClient.androidVr;
    final sw = Stopwatch()..start();

    final (first, firstBot) = await _manifestWithClient(videoId, primary,
        timeout: _manifestTimeout, requireWatchPage: false);
    if (first != null) {
      _lastWinningClient = primary;
      lastStreamFailureMessage = null;
      _recordLatency(sw);
      unawaited(_persistNetProfile());
      return first;
    }
    if (!firstBot) {
      lastStreamFailureMessage =
          'Could not reach YouTube in time. Check your connection and try again.';
      return null;
    }
    // Bot-checked: one paced alternate with the watch-page session
    // (cookies + visitor id), which often passes on a residential IP.
    final (second, secondBot) = await _manifestWithClient(videoId, alternate,
        timeout: _manifestTimeout, requireWatchPage: true);
    if (second != null) {
      _lastWinningClient = alternate;
      lastStreamFailureMessage = null;
      _recordLatency(sw);
      unawaited(_persistNetProfile());
      return second;
    }
    if (secondBot) {
      _botCooldownUntil = DateTime.now().add(_botCooldown);
      unawaited(_persistBotCooldown());
      lastStreamFailureMessage =
          'YouTube is rate-limiting this connection right now. Wait a minute and try again, or switch to mobile data.';
      debugPrint(
          'YoutubeService: bot-check confirmed, cooling down ${_botCooldown.inSeconds}s');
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
    // Muxed preferred: audio-only formats hit YouTube's PO-token 403
    // for some clients; muxed is unaffected and we never render video.
    // Lowest resolution = least decode overhead on the phone.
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
    if (manifest.audioOnly.isNotEmpty) {
      return manifest.audioOnly.withHighestBitrate().url.toString();
    }
    return null;
  }

  Future<String?> getAudioStreamUrl(String videoId) {
    final cached = _streamCache[videoId];
    if (cached != null && cached.isValid) {
      return Future.value(cached.url);
    }
    // Dedupe concurrent resolves of the same video (tap + queue refill).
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
