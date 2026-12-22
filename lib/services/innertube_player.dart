import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'po_token_service.dart';

/// One playable candidate from the InnerTube player response.
class InnertubeStream {
  final String url;
  final Map<String, String> headers;
  final String clientName;
  final int itag;
  final int bitrate;
  final int? contentLength;
  final bool isMuxed;

  const InnertubeStream({
    required this.url,
    required this.headers,
    required this.clientName,
    required this.itag,
    required this.bitrate,
    required this.contentLength,
    required this.isMuxed,
  });
}

class _Client {
  final String name;
  final String endpoint;
  final Map<String, dynamic> context;
  final String userAgent;
  final bool webFamily; // BotGuard PO token applies
  final Map<String, dynamic> extra;

  const _Client(
    this.name,
    this.endpoint,
    this.context,
    this.userAgent, {
    this.webFamily = false,
    this.extra = const {},
  });
}

/// Direct InnerTube `youtubei/v1/player` client (YMusic style), replacing
/// youtube_explode_dart as the primary stream resolver.
///
/// Order is deliberate (device log 22 Dec: IOS/ANDROID URLs without a GVS
/// token serve only ~1 MB then 403 on deep ranges — token is now required
/// for every client on this connection):
///  1. WEB_REMIX + BotGuard PO token (player token bound to videoId,
///     GVS token bound to visitorData appended as `pot=`) — also establishes
///     the visitorData session the GVS token is bound to
///  2. IOS / ANDROID_VR / TV embedded / ANDROID, same `pot=` appended
/// Headers always match the client that produced the URL.
class InnertubePlayer {
  InnertubePlayer._();
  static final InnertubePlayer instance = InnertubePlayer._();

  static const _webUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
  static const _iosUa =
      'com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)';
  static const _androidUa =
      'com.google.android.youtube/20.10.38 (Linux; U; Android 11) gzip';

  static final List<_Client> _clients = [
    const _Client(
      'WEB_REMIX',
      'https://music.youtube.com/youtubei/v1/player?prettyPrint=false',
      {
        'client': {
          'clientName': 'WEB_REMIX',
          'clientVersion': '1.20251208.01.00',
          'hl': 'en',
          'gl': 'PK',
          'userAgent': _webUa,
        },
      },
      _webUa,
      webFamily: true,
    ),
    const _Client(
      'IOS',
      'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
      {
        'client': {
          'clientName': 'IOS',
          'clientVersion': '20.10.4',
          'deviceMake': 'Apple',
          'deviceModel': 'iPhone16,2',
          'userAgent': _iosUa,
          'hl': 'en',
          'gl': 'US',
          'osName': 'IOS',
          'osVersion': '18.1.0.22B83',
          'platform': 'MOBILE',
        },
      },
      _iosUa,
    ),
    const _Client(
      'ANDROID_VR',
      'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
      {
        'client': {
          'clientName': 'ANDROID_VR',
          'clientVersion': '1.56.21',
          'deviceModel': 'Quest 3',
          'osName': 'Android',
          'osVersion': '12',
          'androidSdkVersion': 32,
          'hl': 'en',
          'gl': 'US',
        },
      },
      'com.google.android.apps.youtube.vr.oculus/1.56.21 '
          '(Linux; U; Android 12; Quest 3) gzip',
    ),
    const _Client(
      'TVHTML5_SIMPLY_EMBEDDED_PLAYER',
      'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
      {
        'client': {
          'clientName': 'TVHTML5_SIMPLY_EMBEDDED_PLAYER',
          'clientVersion': '2.0',
          'hl': 'en',
          'gl': 'US',
        },
      },
      _webUa,
      extra: {
        'thirdParty': {'embedUrl': 'https://www.youtube.com/'},
        'contentCheckOk': true,
        'racyCheckOk': true,
      },
    ),
    const _Client(
      'ANDROID',
      'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
      {
        'client': {
          'clientName': 'ANDROID',
          'clientVersion': '20.10.38',
          'userAgent': _androidUa,
          'hl': 'en',
          'osName': 'Android',
          'osVersion': '11',
        },
      },
      _androidUa,
    ),
  ];

  String? _visitorData;

  /// GVS token for appending `pot=` to a stream URL obtained elsewhere
  /// (youtube_explode fallback). Null until a session visitorData exists
  /// and minting succeeds.
  Future<String?> gvsToken() async {
    final vd = _visitorData;
    if (vd == null) return null;
    return PoTokenService.instance.mint(vd);
  }

  /// Try every client in order; [probe] verifies a candidate URL actually
  /// serves bytes past the 1MB cutoff. Returns the first verified stream.
  Future<InnertubeStream?> resolve(
    String videoId, {
    required Future<bool> Function(InnertubeStream) probe,
    String? excludeClient,
  }) async {
    for (final client in _clients) {
      if (client.name == excludeClient) continue;
      try {
        final candidates = await _fetchCandidates(videoId, client);
        for (final c in candidates) {
          if (await probe(c)) {
            debugPrint(
              'InnertubePlayer: verified ${client.name} itag=${c.itag} '
              'br=${c.bitrate} pot=${c.url.contains('pot=')}',
            );
            return c;
          }
          debugPrint(
            'InnertubePlayer: probe failed ${client.name} itag=${c.itag} '
            'pot=${c.url.contains('pot=')}',
          );
          // Do NOT invalidate the minter on a probe 403: re-running
          // BotGuard per candidate was most of the 50 s resolve in the
          // device log. Invalidate only on an explicit bot rejection.
        }
      } catch (e) {
        debugPrint('InnertubePlayer: ${client.name} failed: $e');
      }
    }
    return null;
  }

  Future<List<InnertubeStream>> _fetchCandidates(
    String videoId,
    _Client client,
  ) async {
    // Deep-copy context so visitorData can join the session: the GVS
    // `pot=` token is bound to this visitorData, so the player request
    // must carry the same one or googlevideo rejects past ~1 MB.
    final context = jsonDecode(jsonEncode(client.context))
        as Map<String, dynamic>;
    if (_visitorData != null) {
      (context['client'] as Map<String, dynamic>)['visitorData'] =
          _visitorData;
    }
    final body = <String, dynamic>{
      'context': context,
      'videoId': videoId,
      'contentCheckOk': true,
      'racyCheckOk': true,
      ...client.extra,
    };

    String? gvsToken;
    if (client.webFamily) {
      final playerToken = await PoTokenService.instance.mint(videoId);
      if (playerToken != null) {
        body['serviceIntegrityDimensions'] = {'poToken': playerToken};
      }
    }
    if (_visitorData != null) {
      gvsToken = await PoTokenService.instance.mint(_visitorData!);
    }

    final httpClient = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await httpClient.postUrl(Uri.parse(client.endpoint));
      req.headers.set('Content-Type', 'application/json');
      req.headers.set('User-Agent', client.userAgent);
      req.headers.set('X-YouTube-Client-Name', _clientId(client.name));
      if (client.webFamily) {
        req.headers.set('Origin', 'https://music.youtube.com');
        req.headers.set('Referer', 'https://music.youtube.com/');
      }
      if (_visitorData != null) {
        req.headers.set('X-Goog-Visitor-Id', _visitorData!);
      }
      req.add(utf8.encode(jsonEncode(body)));
      final res = await req.close().timeout(const Duration(seconds: 15));
      final text = await res.transform(utf8.decoder).join();
      if (res.statusCode != 200) {
        debugPrint('InnertubePlayer: ${client.name} HTTP ${res.statusCode}');
        return const [];
      }
      final data = jsonDecode(text) as Map<String, dynamic>;

      final vd = (data['responseContext'] as Map?)?['visitorData'] as String?;
      if (vd != null && vd.isNotEmpty && vd != _visitorData) {
        _visitorData = vd;
        // Session changed: GVS token must be bound to the new visitorData,
        // for every client (IOS/ANDROID URLs 403 past ~1 MB without pot=).
        gvsToken = await PoTokenService.instance.mint(vd);
      }

      final status = (data['playabilityStatus'] as Map?)?['status'] as String?;
      if (status != null && status != 'OK') {
        final reason =
            (data['playabilityStatus'] as Map?)?['reason'] as String?;
        debugPrint('InnertubePlayer: ${client.name} status=$status $reason');
        if (client.webFamily &&
            (reason?.toLowerCase().contains('bot') ?? false)) {
          PoTokenService.instance.invalidate();
        }
        return const [];
      }

      final streaming = data['streamingData'] as Map<String, dynamic>?;
      if (streaming == null) return const [];

      final headers = <String, String>{
        'User-Agent': client.userAgent,
        if (client.webFamily) 'Origin': 'https://music.youtube.com',
        if (client.webFamily) 'Referer': 'https://music.youtube.com/',
      };

      final out = <InnertubeStream>[];
      void collect(List<dynamic>? formats, bool muxed) {
        for (final f in formats ?? const []) {
          if (f is! Map) continue;
          var url = f['url'] as String?;
          if (url == null || url.isEmpty) continue; // ciphered: skip
          final mime = (f['mimeType'] as String? ?? '').toLowerCase();
          if (!muxed && !mime.startsWith('audio/')) continue;
          if (gvsToken != null && !url.contains('pot=')) {
            url = '$url&pot=$gvsToken';
          }
          out.add(
            InnertubeStream(
              url: url,
              headers: headers,
              clientName: client.name,
              itag: (f['itag'] as num?)?.toInt() ?? 0,
              bitrate: (f['bitrate'] as num?)?.toInt() ?? 0,
              contentLength: int.tryParse(f['contentLength']?.toString() ?? ''),
              isMuxed: muxed,
            ),
          );
        }
      }

      collect(streaming['adaptiveFormats'] as List?, false);
      collect(streaming['formats'] as List?, true);

      // itag 140 (aac 128k) first, then audio <=160k by bitrate desc,
      // then the rest, muxed last.
      int rank(InnertubeStream s) {
        if (s.isMuxed) return 4;
        if (s.itag == 140) return 0;
        if (s.bitrate <= 160000) return 1;
        return 2;
      }

      out.sort((a, b) {
        final r = rank(a).compareTo(rank(b));
        if (r != 0) return r;
        return b.bitrate.compareTo(a.bitrate);
      });
      // Probing every format is slow (50 s resolve in device log);
      // itag 140 + two fallbacks are enough.
      return out.take(3).toList();
    } finally {
      httpClient.close(force: true);
    }
  }

  String _clientId(String name) => switch (name) {
    'WEB_REMIX' => '67',
    'ANDROID_VR' => '28',
    'IOS' => '5',
    'TVHTML5_SIMPLY_EMBEDDED_PLAYER' => '85',
    'ANDROID' => '3',
    _ => '1',
  };
}
