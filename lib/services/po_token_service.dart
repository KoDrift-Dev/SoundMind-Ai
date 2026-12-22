import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// On-device BotGuard PO-token provider (YMusic/NewPipe style).
///
/// A hidden 1x1 WebView runs the BotGuard VM via bgutils-js (MIT, pinned
/// version) and mints:
///  - player tokens bound to a videoId (serviceIntegrityDimensions.poToken)
///  - GVS tokens bound to visitorData (appended as `pot=` on stream URLs)
///
/// The page is a BLANK html string with baseUrl https://www.youtube.com/ —
/// origin is youtube.com (BotGuard + /api/jnn same-origin fetch work, and
/// tokens minted off youtube.com get refused), but there is no CSP header,
/// so the bgutils CDN import is not blocked. Loading youtube.com itself
/// fails: its CSP script-src blocks cdn.jsdelivr.net (device log 22 Dec:
/// "PoToken: mint failed Failed to fetch dynamically imported module").
///
/// Any failure returns null and playback falls back to token-free clients,
/// so this can never make playback worse than before.
class PoTokenService {
  PoTokenService._();
  static final PoTokenService instance = PoTokenService._();

  WebViewController? _controller;
  bool _pageReady = false;
  bool _minterReady = false;
  DateTime? _minterExpiresAt;
  int _seq = 0;
  final Map<int, Completer<String?>> _pending = {};
  final Map<String, (String, DateTime)> _tokenCache = {};
  final Map<String, Future<String?>> _mintInFlight = {};

  static const _blankPage =
      '<!doctype html><html><head><meta charset="utf-8">'
      '<title>YouTube</title></head><body></body></html>';

  /// Controller for the hidden widget mounted in MaterialApp.builder.
  WebViewController get controller => _controller ??= _create();

  Future<void> _loadBlank(WebViewController c) => c.loadHtmlString(
        _blankPage,
        baseUrl: 'https://www.youtube.com/',
      );

  WebViewController _create() {
    final c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
      )
      ..addJavaScriptChannel('PoTokenBridge', onMessageReceived: _onMessage)
      ..setNavigationDelegate(
        NavigationDelegate(onPageFinished: (_) => _pageReady = true),
      );
    unawaited(_loadBlank(c));
    return c;
  }

  void _onMessage(JavaScriptMessage msg) {
    try {
      final data = jsonDecode(msg.message) as Map<String, dynamic>;
      final id = data['id'] as int?;
      if (id == null) return;
      final completer = _pending.remove(id);
      if (completer == null || completer.isCompleted) return;
      final token = data['token'] as String?;
      final ttl = (data['ttl'] as num?)?.toInt();
      if (token != null && token.isNotEmpty) {
        _minterReady = true;
        if (ttl != null && ttl > 60) {
          _minterExpiresAt = DateTime.now().add(Duration(seconds: ttl - 300));
        }
        completer.complete(token);
      } else {
        debugPrint('PoToken: mint failed ${data['error']}');
        completer.complete(null);
      }
    } catch (e) {
      debugPrint('PoToken: bridge parse error $e');
    }
  }

  bool get _minterValid =>
      _minterReady &&
      (_minterExpiresAt == null || DateTime.now().isBefore(_minterExpiresAt!));

  /// Drop the minter (token rejected / 403): next mint re-runs BotGuard.
  void invalidate() {
    _minterReady = false;
    _minterExpiresAt = null;
    _tokenCache.clear();
    debugPrint('PoToken: invalidated, will re-mint on next request');
  }

  Future<bool> _ensurePage() async {
    final c = controller;
    for (var i = 0; i < 40 && !_pageReady; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    if (!_pageReady) {
      try {
        await _loadBlank(c);
      } catch (_) {}
      for (var i = 0; i < 40 && !_pageReady; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
    return _pageReady;
  }

  /// Mint a PO token bound to [binding] (videoId or visitorData).
  /// Cached per binding for 30 min; concurrent mints share one run.
  /// Returns null on any failure; never throws.
  Future<String?> mint(String binding) {
    if (binding.isEmpty) return Future.value(null);
    final cached = _tokenCache[binding];
    if (cached != null &&
        DateTime.now().difference(cached.$2) < const Duration(minutes: 30)) {
      return Future.value(cached.$1);
    }
    return _mintInFlight.putIfAbsent(binding, () async {
      try {
        final token = await _mintUncached(binding);
        if (token != null) {
          _tokenCache[binding] = (token, DateTime.now());
          debugPrint(
              'PoToken: mint ok len=${token.length} binding=${binding.length > 20 ? 'visitorData' : binding}');
        }
        return token;
      } finally {
        _mintInFlight.remove(binding);
      }
    });
  }

  Future<String?> _mintUncached(String binding) async {
    try {
      if (!await _ensurePage()) return null;
      final id = ++_seq;
      final completer = Completer<String?>();
      _pending[id] = completer;
      final script = _mintScript(id, binding, forceInit: !_minterValid);
      await controller.runJavaScript(script);
      return await completer.future.timeout(
        const Duration(seconds: 25),
        onTimeout: () {
          _pending.remove(id);
          debugPrint('PoToken: mint timeout');
          return null;
        },
      );
    } catch (e) {
      debugPrint('PoToken: mint error $e');
      return null;
    }
  }

  String _mintScript(int id, String binding, {required bool forceInit}) {
    final b = jsonEncode(binding);
    return '''
(async () => {
  const send = (o) => PoTokenBridge.postMessage(JSON.stringify(o));
  try {
    if (${forceInit ? 'true' : 'false'} || !window.__smMinter) {
      const load = async (name) => {
        try {
          return await import('https://cdn.jsdelivr.net/npm/bgutils-js@4.0.3/dist/exports/' + name);
        } catch (e) {
          return await import('https://unpkg.com/bgutils-js@4.0.3/dist/exports/' + name);
        }
      };
      const BG = await load('botguard.js');
      const WP = await load('webpo.js');
      const UT = await load('utils.js');
      const requestKey = 'O43z0dpjhgX20SCx4KAo';
      const jnn = async (action, payload) => {
        const r = await fetch('https://www.youtube.com/api/jnn/v1/' + action, {
          method: 'POST',
          headers: {
            'content-type': 'application/json+protobuf',
            'x-goog-api-key': UT.GOOG_API_KEY,
            'x-user-agent': 'grpc-web-javascript/0.1'
          },
          body: JSON.stringify(payload)
        });
        return r.json();
      };
      const challenge = BG.parseChallengeData(await jnn('Create', [requestKey]));
      if (!challenge) throw new Error('challenge parse failed');
      const js = challenge.interpreterJavascript &&
        challenge.interpreterJavascript.privateDoNotAccessOrElseSafeScriptWrappedValue;
      if (!js) throw new Error('no interpreter js');
      const s = document.createElement('script');
      s.textContent = js;
      document.head.appendChild(s);
      const client = await BG.BotGuardClient.create({
        globalObject: globalThis,
        globalName: challenge.globalName,
        program: challenge.program
      });
      const webPoSignalOutput = [];
      const bgResponse = await client.snapshot({ webPoSignalOutput });
      const itData = await jnn('GenerateIT', [requestKey, bgResponse]);
      const integrityToken = Array.isArray(itData) ? itData[0] : undefined;
      if (!integrityToken) throw new Error('no integrity token');
      window.__smTtl = Array.isArray(itData) ? itData[1] : null;
      window.__smMinter = await WP.WebPoMinter.create(
        { integrityToken }, webPoSignalOutput);
    }
    const token = await window.__smMinter.mintAsWebsafeString($b);
    send({ id: $id, token: token, ttl: window.__smTtl || null });
  } catch (e) {
    window.__smMinter = null;
    send({ id: $id, token: null, error: String(e && e.message || e) });
  }
})();
''';
  }
}
