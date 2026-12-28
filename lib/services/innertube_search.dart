import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart' show compute, visibleForTesting;
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

/// One page of Innertube search results: the videos plus the token needed
/// to load the next page (null when there is no next page).
class InnertubeSearchPage {
  final List<Video> videos;
  final String? continuationToken;

  const InnertubeSearchPage(this.videos, this.continuationToken);
}

/// Searches YouTube through the official Innertube `youtubei/v1/search`
/// endpoint — the same JSON API the YouTube web client itself uses.
class InnertubeSearchClient {
  static const String _endpoint = 'https://www.youtube.com/youtubei/v1/search';

  /// Public WEB-client API key used by YouTube's own web app.
  static const String _apiKey = 'AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8';

  /// WEB client version.
  static const String _clientVersion = '2.20261120.00.00';

  /// Consistent desktop Chrome User-Agent matching clientName=WEB (X-YouTube-Client-Name: 1).
  static const String _webUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  /// Same filter as `youtube_explode_dart`'s `TypeFilters.video`.
  static const String _videoOnlyParams = 'EgIQAQ==';

  Dio _dio;

  InnertubeSearchClient([Dio? dio]) : _dio = dio ?? _createDio();

  static Dio _createDio() {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 10),
        sendTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 15),
        headers: const {
          'Content-Type': 'application/json',
          'User-Agent': _webUserAgent,
          'Accept': 'application/json',
          'Accept-Encoding': 'gzip',
          'Origin': 'https://www.youtube.com',
          'Referer': 'https://www.youtube.com/',
          'X-YouTube-Client-Name': '1',
          'X-YouTube-Client-Version': _clientVersion,
        },
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        client.connectionTimeout = const Duration(seconds: 10);
        client.idleTimeout = const Duration(seconds: 15);
        client.maxConnectionsPerHost = 6;
        return client;
      },
    );
    return dio;
  }

  /// Closes the underlying connection pool and creates a fresh Dio instance
  /// (useful when switching VPNs/networks so stale sockets are dropped).
  void resetConnections() {
    try {
      _dio.close(force: true);
    } catch (_) {}
    _dio = _createDio();
  }

  Map<String, dynamic> _requestBody() => {
    'context': {
      'client': {
        'clientName': 'WEB',
        'clientVersion': _clientVersion,
        'hl': 'en',
        'gl': 'PK',
      },
    },
  };

  /// First page of results for [query].
  Future<InnertubeSearchPage> search(
    String query, {
    CancelToken? cancelToken,
  }) async {
    final body = _requestBody()
      ..['query'] = query
      ..['params'] = _videoOnlyParams;
    final raw = await _post(body, cancelToken: cancelToken);
    final parsed = await compute(_parseRawSearch, raw);
    return _toPage(parsed);
  }

  /// YouTube Music radio mix for a seed song — the same RDAMVM
  /// queue YMusic/YT Music show as "Mix - song 50+". One request
  /// returns ~50 related tracks (genre/mood/artist-similarity
  /// ranked by YouTube itself), guest mode, no account needed.
  Future<List<Video>> radioMix(
    String videoId, {
    CancelToken? cancelToken,
  }) async {
    final body = {
      'context': {
        'client': {
          'clientName': 'WEB_REMIX',
          'clientVersion': '1.20231204.01.00',
          'hl': 'en',
          'gl': 'PK',
        },
      },
      'videoId': videoId,
      'playlistId': 'RDAMVM$videoId',
      'isAudioOnly': true,
    };
    final response = await _dio.post<String>(
      'https://music.youtube.com/youtubei/v1/next'
      '?key=AIzaSyC9XL3ZjWddXya6X74dJoCTL-WEYFDNX30',
      data: jsonEncode(body),
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.plain,
        headers: const {
          'Origin': 'https://music.youtube.com',
          'Referer': 'https://music.youtube.com/',
          'X-YouTube-Client-Name': '67',
          'X-YouTube-Client-Version': '1.20231204.01.00',
        },
      ),
    );
    final data = response.data;
    if (data == null || data.isEmpty) return const [];
    final parsed = await compute(_parseRawRadio, data);
    return _toPage({'videos': parsed, 'token': null}).videos;
  }

  @visibleForTesting
  static List<Map<String, dynamic>> parseRadioResponseForTest(
          Map<String, dynamic> data) =>
      _parseRadioResponse(data);

  /// Walk the whole tree for playlistPanelVideoRenderer rows —
  /// YT moves the panel around; the row shape is stable.
  static List<Map<String, dynamic>> _parseRadioResponse(
      Map<String, dynamic> data) {
    final out = <Map<String, dynamic>>[];
    final seen = <String>{};
    void walk(dynamic node) {
      if (node is Map) {
        final r = node['playlistPanelVideoRenderer'];
        if (r is Map) {
          final id = r['videoId'] as String?;
          final title = _runsText(r['title']);
          if (id != null && id.isNotEmpty && title != null &&
              seen.add(id)) {
            final artist = _runsText(r['shortBylineText']) ??
                (_runsText(r['longBylineText']) ?? 'Unknown')
                    .split('•')
                    .first
                    .trim();
            final duration = _parseDuration(
                _runsText(r['lengthText']) ??
                    (r['lengthText'] as Map?)?['simpleText'] as String?);
            out.add({
              'id': id,
              'title': title,
              'author': artist.isEmpty ? 'Unknown' : artist,
              // Radio rows carry no channelId; Video requires a
              // valid one — use a stable placeholder channel.
              'channelId': 'UC0000000000000000000000',
              'published': null,
              'description': '',
              'durationSec': duration?.inSeconds,
              'views': 0,
              'live': false,
            });
          }
        }
        for (final v in node.values) {
          walk(v);
        }
      } else if (node is List) {
        for (final v in node) {
          walk(v);
        }
      }
    }

    walk(data);
    return out;
  }

  /// Next page using a continuation token from a previous page.
  Future<InnertubeSearchPage> nextPage(
    String continuationToken, {
    CancelToken? cancelToken,
  }) async {
    final body = _requestBody()..['continuation'] = continuationToken;
    final raw = await _post(body, cancelToken: cancelToken);
    final parsed = await compute(_parseRawContinuation, raw);
    return _toPage(parsed);
  }

  InnertubeSearchPage _toPage(Map<String, dynamic> parsed) {
    final videos = <Video>[];
    for (final m in (parsed['videos'] as List? ?? const [])) {
      final map = Map<String, dynamic>.from(m as Map);
      try {
        videos.add(Video(
          VideoId(map['id'] as String),
          map['title'] as String,
          map['author'] as String,
          ChannelId(map['channelId'] as String),
          null,
          map['published'] as String?,
          null,
          map['description'] as String? ?? '',
          map['durationSec'] == null
              ? null
              : Duration(seconds: map['durationSec'] as int),
          ThumbnailSet(map['id'] as String),
          null,
          Engagement(map['views'] as int? ?? 0, null, null),
          map['live'] as bool? ?? false,
        ));
      } catch (_) {}
    }
    return InnertubeSearchPage(videos, parsed['token'] as String?);
  }

  Future<String> _post(
    Map<String, dynamic> body, {
    CancelToken? cancelToken,
  }) async {
    final response = await _dio.post<String>(
      '$_endpoint?key=$_apiKey',
      data: jsonEncode(body),
      cancelToken: cancelToken,
      options: Options(responseType: ResponseType.plain),
    );
    final data = response.data;
    if (data == null || data.isEmpty) {
      throw const FormatException('Innertube search returned an empty body');
    }
    return data;
  }

  @visibleForTesting
  static Map<String, dynamic> parseSearchResponseForTest(
          Map<String, dynamic> data) =>
      _parseSearchResponse(data);

  @visibleForTesting
  static Map<String, dynamic> parseContinuationResponseForTest(
          Map<String, dynamic> data) =>
      _parseContinuationResponse(data);

  /// Recursive supplement: YouTube moves the continuation token
  /// around (inside itemSectionRenderer contents, shelf renderers,
  /// reloadContinuationItemsCommand...). When the targeted parse
  /// finds no token or no videos, walk the whole tree so infinite
  /// scroll does not silently stop after the first page.
  static void _walkForVideosAndToken(
    dynamic node,
    List<Map<String, dynamic>> videos,
    Set<String> seenIds,
    void Function(String) onToken,
  ) {
    if (node is Map) {
      if (node.containsKey('videoRenderer')) {
        final video = _parseVideoItem(node);
        if (video != null && seenIds.add(video['id'] as String)) {
          videos.add(video);
        }
      }
      final cont = node['continuationItemRenderer'];
      if (cont is Map) {
        final token = cont['continuationEndpoint']?['continuationCommand']
            ?['token'];
        if (token is String && token.isNotEmpty) onToken(token);
      }
      for (final value in node.values) {
        _walkForVideosAndToken(value, videos, seenIds, onToken);
      }
    } else if (node is List) {
      for (final value in node) {
        _walkForVideosAndToken(value, videos, seenIds, onToken);
      }
    }
  }

  static Map<String, dynamic> _supplement(
      Map<String, dynamic> data, Map<String, dynamic> parsed) {
    final videos = (parsed['videos'] as List).cast<Map<String, dynamic>>();
    var token = parsed['token'] as String?;
    // Always walk: YouTube also puts real results inside shelves
    // (e.g. "People also watched") outside the main item sections.
    // Returning early when the main list + token existed silently
    // dropped those results from every search. Main order is kept;
    // shelf-only videos append after, deduped by id.
    final seenIds = videos.map((v) => v['id'] as String).toSet();
    _walkForVideosAndToken(data, videos, seenIds, (t) => token ??= t);
    return {'videos': videos, 'token': token};
  }

  static Map<String, dynamic> _parseSearchResponse(Map<String, dynamic> data) {
    final videos = <Map<String, dynamic>>[];
    String? token;
    for (final section in _sectionContents(data)) {
      final map = section is Map<String, dynamic> ? section : null;
      if (map == null) continue;
      if (map.containsKey('itemSectionRenderer')) {
        final items =
            map['itemSectionRenderer']?['contents'] as List? ?? const [];
        for (final item in items) {
          final video = _parseVideoItem(item);
          if (video != null) videos.add(video);
        }
      } else if (map.containsKey('continuationItemRenderer')) {
        token =
            map['continuationItemRenderer']?['continuationEndpoint']?['continuationCommand']?['token']
                as String?;
      }
    }
    return _supplement(data, {'videos': videos, 'token': token});
  }

  static Map<String, dynamic> _parseContinuationResponse(
      Map<String, dynamic> data) {
    final videos = <Map<String, dynamic>>[];
    String? token;
    final commands = data['onResponseReceivedCommands'] as List? ?? const [];
    for (final command in commands) {
      final cmd = command is Map<String, dynamic> ? command : null;
      final items =
          cmd?['appendContinuationItemsAction']?['continuationItems']
              as List? ??
          const [];
      for (final item in items) {
        final map = item is Map<String, dynamic> ? item : null;
        if (map == null) continue;
        if (map.containsKey('continuationItemRenderer')) {
          token =
              map['continuationItemRenderer']?['continuationEndpoint']?['continuationCommand']?['token']
                  as String?;
          continue;
        }
        if (map.containsKey('itemSectionRenderer')) {
          final inner =
              map['itemSectionRenderer']?['contents'] as List? ?? const [];
          for (final innerItem in inner) {
            final video = _parseVideoItem(innerItem);
            if (video != null) videos.add(video);
          }
          continue;
        }
        final video = _parseVideoItem(item);
        if (video != null) videos.add(video);
      }
    }
    return _supplement(data, {'videos': videos, 'token': token});
  }

  static List<dynamic> _sectionContents(Map<String, dynamic> data) {
    try {
      final contents =
          data['contents']?['twoColumnSearchResultsRenderer']?['primaryContents']?['sectionListRenderer']?['contents']
              as List?;
      return contents ?? const [];
    } catch (_) {
      return const [];
    }
  }

  /// Parses one `videoRenderer` item into a serializable map, or null when the
  /// item is not a video or is missing required fields. Never throws.
  static Map<String, dynamic>? _parseVideoItem(dynamic item) {
    try {
      final map = item is Map<String, dynamic> ? item : null;
      final renderer = map?['videoRenderer'] as Map<String, dynamic>?;
      if (renderer == null) return null;

      final videoId = renderer['videoId'] as String?;
      if (videoId == null || videoId.isEmpty) return null;

      final title = _runsText(renderer['title']);
      if (title == null || title.isEmpty) return null;

      final author =
          _runsText(renderer['ownerText']) ??
          _runsText(renderer['longBylineText']) ??
          (renderer['channelName'] is Map
              ? (renderer['channelName'] as Map)['simpleText'] as String?
              : null) ??
          'Unknown';

      // A missing/invalid channel id must not drop the video:
      // some renderers omit owner navigation. Use a placeholder
      // channel (same as radio rows) and keep the result.
      final channelId = _channelId(renderer) ?? 'UC0000000000000000000000';

      final description =
          _runsText(_firstSnippet(renderer['detailedMetadataSnippets'])) ?? '';

      final durationText = renderer['lengthText']?['simpleText'] as String?;
      final duration = _parseDuration(durationText);

      final publishedText =
          renderer['publishedTimeText']?['simpleText'] as String?;

      final viewCount = _parseViewCount(renderer['viewCountText']);

      return {
        'id': videoId,
        'title': title,
        'author': author,
        'channelId': channelId,
        'published': publishedText,
        'description': description,
        'durationSec': duration?.inSeconds,
        'views': viewCount,
        'live': _isLive(renderer),
      };
    } catch (_) {
      return null;
    }
  }

  static String? _channelId(Map<String, dynamic> renderer) {
    try {
      final runs = renderer['ownerText']?['runs'] as List?;
      if (runs == null || runs.isEmpty) return null;
      final first = runs.first as Map?;
      final nav = first?['navigationEndpoint'] as Map?;
      final browseId = nav?['browseEndpoint']?['browseId'] as String?;
      if (browseId == null || browseId.isEmpty) return null;
      if (!ChannelId.validateChannelId(browseId)) return null;
      return browseId;
    } catch (_) {
      return null;
    }
  }

  static dynamic _firstSnippet(dynamic snippets) {
    try {
      final list = snippets as List?;
      if (list == null || list.isEmpty) return null;
      return (list.first as Map?)?['snippetText'];
    } catch (_) {
      return null;
    }
  }

  static String? _runsText(dynamic node) {
    try {
      final map = node is Map<String, dynamic> ? node : null;
      if (map == null) return null;
      final runs = map['runs'] as List?;
      if (runs != null && runs.isNotEmpty) {
        final buffer = StringBuffer();
        for (final run in runs) {
          final text = (run as Map?)?['text'] as String?;
          if (text != null) buffer.write(text);
        }
        final joined = buffer.toString().trim();
        if (joined.isNotEmpty) return joined;
      }
      final simple = map['simpleText'] as String?;
      if (simple != null && simple.trim().isNotEmpty) return simple.trim();
      return null;
    } catch (_) {
      return null;
    }
  }

  static Duration? _parseDuration(String? text) {
    if (text == null) return null;
    final clean = text.trim();
    if (clean.isEmpty || clean == 'LIVE' || clean == 'SHORTS') return null;
    final parts = clean.split(':');
    try {
      if (parts.length == 1) {
        return Duration(seconds: int.parse(parts.first));
      }
      if (parts.length == 2) {
        return Duration(
          minutes: int.parse(parts[0]),
          seconds: int.parse(parts[1]),
        );
      }
      if (parts.length == 3) {
        return Duration(
          hours: int.parse(parts[0]),
          minutes: int.parse(parts[1]),
          seconds: int.parse(parts[2]),
        );
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  static int _parseViewCount(dynamic node) {
    try {
      final map = node is Map<String, dynamic> ? node : null;
      if (map == null) return 0;
      String? text = map['simpleText'] as String?;
      text ??= _runsText(map);
      if (text == null) return 0;
      final digits = text.replaceAll(RegExp(r'[^0-9]'), '');
      if (digits.isEmpty) return 0;
      return int.parse(digits);
    } catch (_) {
      return 0;
    }
  }

  static bool _isLive(Map<String, dynamic> renderer) {
    try {
      final badges = renderer['badges'] as List? ?? const [];
      for (final badge in badges) {
        final label =
            (badge as Map?)?['metadataBadgeRenderer']?['label'] as String?;
        if (label != null && label.toUpperCase().contains('LIVE')) {
          return true;
        }
      }
    } catch (_) {
      // ignore
    }
    return false;
  }
}

List<Map<String, dynamic>> _parseRawRadio(String raw) =>
    InnertubeSearchClient._parseRadioResponse(
        jsonDecode(raw) as Map<String, dynamic>);

Map<String, dynamic> _parseRawSearch(String raw) =>
    InnertubeSearchClient._parseSearchResponse(
        jsonDecode(raw) as Map<String, dynamic>);

Map<String, dynamic> _parseRawContinuation(String raw) =>
    InnertubeSearchClient._parseContinuationResponse(
        jsonDecode(raw) as Map<String, dynamic>);
