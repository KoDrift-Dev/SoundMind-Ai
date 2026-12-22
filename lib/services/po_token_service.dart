import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// On-device BotGuard PO-token provider (YMusic/NewPipe style).
///
/// A hidden 1x1 WebView on youtube.com origin runs the BotGuard VM via
/// bgutils-js (MIT, pinned version) and mints:
///  - player tokens bound to a videoId (serviceIntegrityDimensions.poToken)
///  - GVS tokens bound to visitorData (appended as `pot=` on stream URLs)
///
/// Web BotGuard tokens are platform-bound: they only work with WEB /
/// WEB_REMIX clients, never IOS/ANDROID. Callers must pair them correctly.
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

  /// Controller for the hidden widget mounted in MaterialApp.builder.
  WebViewController get controller => _controller ??= _create();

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
    unawaited(c.loadRequest(Uri.parse('https://www.youtube.com/')));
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
    debugPrint('PoToken: invalidated, will re-mint on next request');
  }

  Future<bool> _ensurePage() async {
    final c = controller;
    for (var i = 0; i < 40 && !_pageReady; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    if (!_pageReady) {
      try {
        await c.loadRequest(Uri.parse('https://www.youtube.com/'));
      } catch (_) {}
      for (var i = 0; i < 40 && !_pageReady; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
    return _pageReady;
  }

  /// Mint a PO token bound to [binding] (videoId or visitorData).
  /// Returns null on any failure; never throws.
  Future<String?> mint(String binding) async {
    if (binding.isEmpty) return null;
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
      const BG = await import('https://cdn.jsdelivr.net/npm/bgutils-js@4.0.3/dist/exports/botguard.js');
      const WP = await import('https://cdn.jsdelivr.net/npm/bgutils-js@4.0.3/dist/exports/webpo.js');
      const UT = await import('https://cdn.jsdelivr.net/npm/bgutils-js@4.0.3/dist/exports/utils.js');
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
