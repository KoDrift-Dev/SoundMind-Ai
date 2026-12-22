import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

typedef StreamFallbackResolver = Future<(String, Map<String, String>)?>
    Function(String failedUrl);

/// Kept only for backwards compatibility with older call sites.
/// Online playback now goes through [YoutubeStreamAudioSource] below.
class LocalStreamProxy {
  LocalStreamProxy._internal();
  static final LocalStreamProxy instance = LocalStreamProxy._internal();

  bool get isRunning => false;

  Future<void> ensureStarted() async {}

  Uri proxyUriSync(
    String remoteUrl,
    Map<String, String> headers, {
    StreamFallbackResolver? onFallback,
  }) {
    return Uri.parse(remoteUrl);
  }
}

/// Plays a googlevideo.com stream using **bounded, chunked `Range` requests**
/// made by Dart's own [HttpClient] (the same way `YoutubeService._probeRange`
/// verifies the URL).
///
/// Why this exists: the URL passes the Dart probe (`Range: bytes=0-65535`,
/// `bytes=1048576-1064959`) but ExoPlayer's direct request (open-ended
/// `Range: bytes=0-`) gets `403` from googlevideo for ANDROID/IOS client URLs.
/// Here ExoPlayer only talks to just_audio's localhost server, and this class
/// fetches the real bytes in small bounded ranges, so YouTube never sees an
/// open-ended request.
///
/// Android note: just_audio's [StreamAudioSource] uses a localhost HTTP server,
/// so `android:usesCleartextTraffic="true"` must be set in AndroidManifest.xml.
class YoutubeStreamAudioSource extends StreamAudioSource {
  static const int _chunkBytes = 512 * 1024; // stays well below the 1 MB cap
  static const Duration _headerTimeout = Duration(seconds: 10);
  static const Duration _dataIdleTimeout = Duration(seconds: 15);

  final String url;
  final Map<String, String> headers;
  final Uri _uri;
  final String _contentType;
  int? _totalBytes;

  YoutubeStreamAudioSource({
    required this.url,
    required this.headers,
    dynamic tag,
  })  : _uri = Uri.parse(url),
        _contentType = _guessContentType(Uri.parse(url)),
        super(tag: tag);

  /// googlevideo URLs carry `mime=audio%2Fmp4` (or `audio%2Fwebm`).
  static String _guessContentType(Uri uri) {
    final mime = uri.queryParameters['mime'];
    if (mime != null && mime.contains('/')) return mime;
    return 'audio/mp4';
  }

  HttpClient _newClient() {
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 8);
    client.idleTimeout = const Duration(seconds: 5);
    return client;
  }

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    final from = start ?? 0;
    final client = _newClient();
    try {
      final int total = _totalBytes ?? await _discoverLength(client);
      _totalBytes = total;
      if (from >= total) {
        client.close(force: true);
        return StreamAudioResponse(
          sourceLength: total,
          contentLength: 0,
          offset: from,
          stream: const Stream<List<int>>.empty(),
          contentType: _contentType,
        );
      }
      final stop = (end == null || end > total) ? total : end; // exclusive

      // Open the first chunk NOW so a 403 fails fast (ExoPlayer gets an error
      // immediately and AudioPlayerService can run its fallback logic).
      final first = await _openChunk(client, from, stop);
      return StreamAudioResponse(
        sourceLength: total,
        contentLength: stop - from,
        offset: from,
        stream: _stream(client, first, from, stop),
        contentType: _contentType,
      );
    } catch (e) {
      client.close(force: true);
      debugPrint('YoutubeStreamAudioSource: request($start, $end) failed: $e');
      rethrow;
    }
  }

  Future<int> _discoverLength(HttpClient client) async {
    final clen = int.tryParse(_uri.queryParameters['clen'] ?? '');
    if (clen != null && clen > 0) return clen;

    final req = await client.getUrl(_uri).timeout(_headerTimeout);
    headers.forEach((k, v) => req.headers.set(k, v));
    req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-1');
    final res = await req.close().timeout(_headerTimeout);
    if (res.statusCode != HttpStatus.partialContent) {
      throw HttpException('HTTP ${res.statusCode} while probing length',
          uri: _uri);
    }
    await res.drain<void>();
    final cr = res.headers.value(HttpHeaders.contentRangeHeader) ?? '';
    final m = RegExp(r'/(\d+)$').firstMatch(cr);
    final total = m == null ? null : int.tryParse(m.group(1)!);
    if (total == null || total <= 0) {
      throw HttpException('Unknown content length (Content-Range="$cr")',
          uri: _uri);
    }
    return total;
  }

  Future<HttpClientResponse> _openChunk(
      HttpClient client, int pos, int stop) async {
    final chunkEnd = math.min(pos + _chunkBytes, stop) - 1; // inclusive
    final req = await client.getUrl(_uri).timeout(_headerTimeout);
    headers.forEach((k, v) => req.headers.set(k, v));
    req.headers.set(HttpHeaders.rangeHeader, 'bytes=$pos-$chunkEnd');
    final res = await req.close().timeout(_headerTimeout);
    if (res.statusCode != HttpStatus.partialContent) {
      throw HttpException(
          'HTTP ${res.statusCode} for Range bytes=$pos-$chunkEnd',
          uri: _uri);
    }
    return res;
  }

  Stream<List<int>> _stream(
    HttpClient client,
    HttpClientResponse first,
    int from,
    int stop,
  ) async* {
    var pos = from;
    var useFirst = true;
    try {
      while (pos < stop) {
        final res = useFirst ? first : await _openChunk(client, pos, stop);
        useFirst = false;
        final before = pos;
        await for (final data in res.timeout(_dataIdleTimeout)) {
          final remaining = stop - pos;
          if (data.length >= remaining) {
            yield data.length == remaining
                ? data
                : data.sublist(0, remaining);
            pos += remaining;
            break;
          }
          pos += data.length;
          yield data;
        }
        if (pos == before) {
          throw HttpException('Empty chunk at byte $pos', uri: _uri);
        }
      }
    } finally {
      client.close(force: true);
    }
  }
}
