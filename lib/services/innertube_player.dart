import 'dart:async';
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
  final bool webFamily; // BotGuard PO token applies (web clients only)
  final bool needsVisitorData; // request must carry the web visitorData
  final Map<String, dynamic> extra;

  const _Client(
    this.name,
    this.endpoint,
    this.context,
    this.userAgent, {
    this.webFamily = false,
    this.needsVisitorData = false,
    this.extra = const {},
  });
}

/// Direct InnerTube `youtubei/v1/player` client (YMusic style), replacing
/// youtube_explode_dart as the primary stream resolver.
///
/// Order is deliberate. Device log 22 Dec (mint ok, still 403) + sandbox
/// reproduction proved three things:
///  1. IOS/ANDROID URLs serve only ~1 MB then 403 on deep ranges. They need
///     iOSGuard/DroidGuard tokens — a web BotGuard `pot=` is platform-bound
///     and does NOT work on them (appending it changed nothing).
///  2. WEB_REMIX's player token is SESSION-bound (visitorData), not
///     videoId-bound like other web clients; sending a videoId-bound token
///     gave UNPLAYABLE "The page needs to be reloaded".
///  3. VISIONOS + web visitorData returns direct URLs, needs no PO token,
///     and deep ranges serve 206 (verified live). Without visitorData it
///     answers LOGIN_REQUIRED bot-check, so the session is established
///     first via a WEB_REMIX search request.
/// Order: VISIONOS, WEB_REMIX (session token + GVS pot=), ANDROID_VR,
/// TV embedded, IOS, ANDROID. Headers match the issuing client.
class InnertubePlayer {
  InnertubePlayer._();
  static final InnertubePlayer instance = InnertubePlayer._();

  /// User streaming-quality preference: 'auto' | 'high' | 'medium' | 'low'.
  /// Set from UserPreferencesService. Only reorders format candidates;
  /// resolve pacing/cooldown/probing are untouched, and every candidate
  /// is still deep-probe verified before use.
  static String streamingQuality = 'auto';

  static const _webUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
  static const _iosUa =
      'com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)';
  static const _androidUa =
      'com.google.android.youtube/20.10.38 (Linux; U; Android 11) gzip';

  static const _visionUa =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 '
      '(KHTML, like Gecko) Version/18.0 Safari/605.1.15';

  static final List<_Client> _clients = [
    const _Client(
      'VISIONOS',
      'https://music.youtube.com/youtubei/v1/player?prettyPrint=false',
      {
        'client': {
          'clientName': 'VISIONOS',
          'clientVersion': '1.02',
          'deviceMake': 'Apple',
          'deviceModel': 'RealityDevice17,1',
          'osName': 'visionOS',
          'osVersion': '26.5.23O471',
          'hl': 'en',
          'gl': 'US',
        },
      },
      _visionUa,
      needsVisitorData: true,
    ),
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
      needsVisitorData: true,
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
      'Mozilla/5.0 (PlayStation; PlayStation 4/12.00) AppleWebKit/605.1.15 '
          '(KHTML, like Gecko) Version/16.0 Safari/605.1.15',
      extra: {
        'thirdParty': {'embedUrl': 'https://www.youtube.com/'},
        'contentCheckOk': true,
        'racyCheckOk': true,
      },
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

  /// Web-session visitorData (short form from WEB_REMIX). Only this one
  /// may join VISIONOS/WEB_REMIX requests and token bindings — the long
  /// visitorData IOS/ANDROID responses return is a different session and
  /// overwriting with it broke the binding (mint len 168 vs 712 in log).
  String? _visitorData;
  Future<String?>? _visitorDataInFlight;

  /// Establish the web visitorData session via a WEB_REMIX search request.
  /// VISIONOS answers LOGIN_REQUIRED bot-check without it; with it, direct
  /// URLs serve deep ranges with no PO token (verified live 22 Dec).
  Future<String?> _ensureVisitorData({bool refresh = false}) {
    if (!refresh && _visitorData != null) return Future.value(_visitorData);
    return _visitorDataInFlight ??= () async {
      try {
        final httpClient = HttpClient()
          ..connectionTimeout = const Duration(seconds: 10);
        try {
          final req = await httpClient.postUrl(Uri.parse(
              'https://music.youtube.com/youtubei/v1/search?prettyPrint=false'));
          req.headers.set('Content-Type', 'application/json');
          req.headers.set('User-Agent', _webUa);
          req.headers.set('Origin', 'https://music.youtube.com');
          req.headers.set('Referer', 'https://music.youtube.com/');
          req.add(utf8.encode(jsonEncode({
            'context': {
              'client': {
                'clientName': 'WEB_REMIX',
                'clientVersion': '1.20251208.01.00',
                'hl': 'en',
                'gl': 'PK',
                'userAgent': _webUa,
              },
            },
            'query': 'music',
          })));
          final res = await req.close().timeout(const Duration(seconds: 15));
          final text = await res.transform(utf8.decoder).join();
          if (res.statusCode == 200) {
            final data = jsonDecode(text) as Map<String, dynamic>;
            final vd =
                (data['responseContext'] as Map?)?['visitorData'] as String?;
            if (vd != null && vd.isNotEmpty) {
              _visitorData = vd;
              debugPrint('InnertubePlayer: visitorData session ok '
                  'len=${vd.length}');
              return vd;
            }
          }
          debugPrint('InnertubePlayer: visitorData fetch HTTP '
              '${res.statusCode}');
        } finally {
          httpClient.close(force: true);
        }
      } catch (e) {
        debugPrint('InnertubePlayer: visitorData fetch failed: $e');
      } finally {
        _visitorDataInFlight = null;
      }
      return _visitorData;
    }();
  }

  // ---- Burst protection (22 Dec regression) ---------------------------
  // After the queue/download/prefetch round, playback + auto-next +
  // shuffle-queue + download resolved in parallel; YouTube bot-flagged
  // the IP and VISIONOS deep probes 403'd on every itag, then every
  // client answered LOGIN_REQUIRED. Rules now:
  //  * ONE resolve at a time, foreground (user tap) jumps the queue.
  //  * Background resolves (auto-next/download/queue-fill) are dropped
  //    fast during bot cooldown instead of hammering.
  //  * VISIONOS bot-check / all-probe-403 = IP flag signal: refresh the
  //    session once, retry VISIONOS once, then STOP. Trying the other
  //    five clients (known 1MB-cap) only deepens the flag and took 49s.
  //  * 90s cooldown after a flag; foreground still tries VISIONOS once.
  final List<_ResolveJob> _resolveQueue = [];
  bool _resolveRunning = false;
  DateTime? _botCooldownUntil;
  DateTime? _lastFlaggedAttemptAt;
  int _flagStreak = 0;
  DateTime? _lastResolveStartedAt;
  bool _sawBotCheck = false;

  bool get inBotCooldown => botCooldownRemaining != null;

  /// Time left in the current cool period, or null when not cooling down.
  /// UI uses this to tell the user how long the break is instead of
  /// showing a stream error.
  Duration? get botCooldownRemaining {
    final until = _botCooldownUntil;
    if (until == null) return null;
    final remaining = until.difference(DateTime.now());
    return remaining > Duration.zero ? remaining : null;
  }

  void _enterBotCooldown(String why) {
    // Escalating cooldown: repeated taps/probes against a flagged IP
    // only deepen the flag. 2m -> 5m -> 10m, reset on first success.
    _flagStreak++;
    _lastFlaggedAttemptAt = DateTime.now();
    final mins = _flagStreak >= 3 ? 10 : (_flagStreak == 2 ? 5 : 2);
    _botCooldownUntil = DateTime.now().add(Duration(minutes: mins));
    debugPrint('InnertubePlayer: bot cooldown ${mins}m ($why)');
  }

  Future<InnertubeStream?> resolve(
    String videoId, {
    required Future<bool> Function(InnertubeStream) probe,
    String? excludeClient,
    bool background = false,
  }) {
    final job = _ResolveJob(videoId, probe, excludeClient, background);
    if (background) {
      _resolveQueue.add(job);
    } else {
      // Foreground first, but never preempt a running resolve.
      final firstBg = _resolveQueue.indexWhere((j) => j.background);
      if (firstBg == -1) {
        _resolveQueue.add(job);
      } else {
        _resolveQueue.insert(firstBg, job);
      }
    }
    _pumpResolveQueue();
    return job.completer.future;
  }

  Future<void> _pumpResolveQueue() async {
    if (_resolveRunning) return;
    _resolveRunning = true;
    try {
      while (_resolveQueue.isNotEmpty) {
        final job = _resolveQueue.removeAt(0);
        if (job.background && inBotCooldown) {
          debugPrint('InnertubePlayer: dropping background resolve '
              '${job.videoId} (bot cooldown)');
          job.completer.complete(null);
          continue;
        }
        // Pace resolve starts so back-to-back queue fills don't burst.
        final last = _lastResolveStartedAt;
        if (last != null) {
          final wait = Duration(seconds: job.background ? 4 : 2) -
              DateTime.now().difference(last);
          if (wait > Duration.zero) await Future.delayed(wait);
        }
        _lastResolveStartedAt = DateTime.now();
        try {
          job.completer.complete(await _resolveLocked(job));
        } catch (e) {
          debugPrint('InnertubePlayer: resolve ${job.videoId} error: $e');
          job.completer.complete(null);
        }
      }
    } finally {
      _resolveRunning = false;
    }
  }

  Future<InnertubeStream?> _resolveLocked(_ResolveJob job) async {
    final videoId = job.videoId;
    final probe = job.probe;
    // During cooldown, taps inside 90s of the last flagged attempt fail
    // fast WITHOUT any network request; after that, one calm try.
    if (inBotCooldown && _lastFlaggedAttemptAt != null &&
        DateTime.now().difference(_lastFlaggedAttemptAt!) <
            const Duration(seconds: 90)) {
      debugPrint('InnertubePlayer: cooldown wait, not hammering $videoId');
      return null;
    }
    final clients = inBotCooldown
        ? _clients.where((c) => c.name == 'VISIONOS').toList()
        : _clients;
    for (final client in clients) {
      if (client.name == job.excludeClient) continue;
      try {
        _sawBotCheck = false;
        var candidates = await _fetchCandidates(videoId, client);
        var probed = 0;
        for (final c in candidates) {
          if (probed >= 1) break; // 1 probe/client: fewer requests on a flagged IP
          probed++;
          if (await probe(c)) {
            debugPrint(
              'InnertubePlayer: verified ${client.name} itag=${c.itag} '
              'br=${c.bitrate} pot=${c.url.contains('pot=')}',
            );
            _botCooldownUntil = null;
            _flagStreak = 0;
            return c;
          }
          debugPrint(
            'InnertubePlayer: probe failed ${client.name} itag=${c.itag} '
            'pot=${c.url.contains('pot=')}',
          );
        }
        if (client.name == 'VISIONOS') {
          final flagged = _sawBotCheck || (candidates.isNotEmpty && probed > 0);
          if (flagged) {
            // One fresh-session retry, then stop + cooldown. Hammering
            // WEB_REMIX/VR/TV/IOS/ANDROID after this is what turned a
            // working evening into LOGIN_REQUIRED on every client.
            if (!inBotCooldown) {
              debugPrint('InnertubePlayer: VISIONOS flagged, refreshing '
                  'session and retrying once');
              await _ensureVisitorData(refresh: true);
              _sawBotCheck = false;
              candidates = await _fetchCandidates(videoId, client,
                  retriedWithFreshSession: true);
              for (final c in candidates.take(1)) {
                if (await probe(c)) {
                  debugPrint('InnertubePlayer: verified VISIONOS '
                      '(fresh session) itag=${c.itag}');
                  _botCooldownUntil = null;
                  _flagStreak = 0;
                  return c;
                }
              }
            }
            _enterBotCooldown('VISIONOS bot-check/probe-403');
            return null;
          }
        }
      } catch (e) {
        debugPrint('InnertubePlayer: ${client.name} failed: $e');
      }
    }
    return null;
  }

  Future<List<InnertubeStream>> _fetchCandidates(
    String videoId,
    _Client client, {
    bool retriedWithFreshSession = false,
  }) async {
    // Only session clients carry the web visitorData. Mobile/TV clients
    // must NOT: it is a different session and their URLs reject anyway.
    String? vd;
    if (client.needsVisitorData) {
      vd = await _ensureVisitorData();
    }
    final context = jsonDecode(jsonEncode(client.context))
        as Map<String, dynamic>;
    if (vd != null) {
      (context['client'] as Map<String, dynamic>)['visitorData'] = vd;
    }
    final body = <String, dynamic>{
      'context': context,
      'videoId': videoId,
      'contentCheckOk': true,
      'racyCheckOk': true,
      ...client.extra,
    };

    // BotGuard tokens apply to web clients ONLY. WEB_REMIX's player token
    // is session-bound (visitorData), unlike other web clients which bind
    // to videoId; the GVS pot= is likewise bound to the same visitorData.
    String? gvsToken;
    if (client.webFamily && vd != null) {
      final playerToken = await PoTokenService.instance.mint(vd);
      if (playerToken != null) {
        body['serviceIntegrityDimensions'] = {'poToken': playerToken};
      }
      gvsToken = playerToken;
    }

    final httpClient = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await httpClient.postUrl(Uri.parse(client.endpoint));
      req.headers.set('Content-Type', 'application/json');
      req.headers.set('User-Agent', client.userAgent);
      final clientId = _clientId(client.name);
      if (clientId != null) {
        req.headers.set('X-YouTube-Client-Name', clientId);
      }
      if (client.webFamily) {
        req.headers.set('Origin', 'https://music.youtube.com');
        req.headers.set('Referer', 'https://music.youtube.com/');
      }
      if (vd != null) {
        req.headers.set('X-Goog-Visitor-Id', vd);
      }
      req.add(utf8.encode(jsonEncode(body)));
      final res = await req.close().timeout(const Duration(seconds: 15));
      final text = await res.transform(utf8.decoder).join();
      if (res.statusCode != 200) {
        debugPrint('InnertubePlayer: ${client.name} HTTP ${res.statusCode}');
        return const [];
      }
      final data = jsonDecode(text) as Map<String, dynamic>;

      // Never adopt a mobile/TV response's visitorData into the web
      // session; only session clients may refresh it.
      final respVd =
          (data['responseContext'] as Map?)?['visitorData'] as String?;
      if (client.needsVisitorData &&
          respVd != null &&
          respVd.isNotEmpty &&
          respVd.length < 100) {
        _visitorData = respVd;
      }

      final status = (data['playabilityStatus'] as Map?)?['status'] as String?;
      if (status != null && status != 'OK') {
        final reason =
            (data['playabilityStatus'] as Map?)?['reason'] as String?;
        debugPrint('InnertubePlayer: ${client.name} status=$status $reason');
        final botCheck = reason?.toLowerCase().contains('bot') ?? false;
        if (botCheck) _sawBotCheck = true;
        if (client.webFamily && botCheck) {
          PoTokenService.instance.invalidate();
        }
        // Stale session: refresh visitorData once and retry this client.
        if (client.needsVisitorData &&
            botCheck &&
            !retriedWithFreshSession) {
          await _ensureVisitorData(refresh: true);
          return await _fetchCandidates(videoId, client,
              retriedWithFreshSession: true);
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

      // Candidate order by streaming-quality preference. auto/high keep
      // the proven order (itag 140 aac 128k first). medium targets ~96k,
      // low targets the smallest usable stream (data saver). Muxed last.
      int rank(InnertubeStream s) {
        if (s.isMuxed) return 4;
        if (s.itag == 140) return 0;
        if (s.bitrate <= 160000) return 1;
        return 2;
      }

      final quality = InnertubePlayer.streamingQuality;
      out.sort((a, b) {
        if (a.isMuxed != b.isMuxed) return a.isMuxed ? 1 : -1;
        if (quality == 'low' && !a.isMuxed && !b.isMuxed) {
          return a.bitrate.compareTo(b.bitrate);
        }
        if (quality == 'medium' && !a.isMuxed && !b.isMuxed) {
          return (a.bitrate - 96000).abs().compareTo((b.bitrate - 96000).abs());
        }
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

  // VISIONOS has no confirmed numeric id; omitting the header works
  // (verified live), a wrong id may not.
  String? _clientId(String name) => switch (name) {
    'WEB_REMIX' => '67',
    'ANDROID_VR' => '28',
    'IOS' => '5',
    'TVHTML5_SIMPLY_EMBEDDED_PLAYER' => '85',
    'ANDROID' => '3',
    _ => null,
  };
}

class _ResolveJob {
  final String videoId;
  final Future<bool> Function(InnertubeStream) probe;
  final String? excludeClient;
  final bool background;
  final Completer<InnertubeStream?> completer = Completer();
  _ResolveJob(this.videoId, this.probe, this.excludeClient, this.background);
}
