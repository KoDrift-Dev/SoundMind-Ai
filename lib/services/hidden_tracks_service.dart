import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/track.dart';
import '../online/models/online_search_result.dart';

/// "Not interested" hides (user 28 Dec: 3-dot menu option so a song
/// never shows again). Persisted keys cover the exact item AND the
/// same song (normalized title+artist), so another channel/version
/// of a hidden online song does not sneak back into the feed.
///
/// Scope is the auto-generated surfaces (Home For You / Offline /
/// Online sections). Manual search and the Library still find the
/// song — hiding is a feed preference, not deleting music.
class HiddenTracksService extends ChangeNotifier {
  HiddenTracksService._();
  static final HiddenTracksService instance = HiddenTracksService._();

  static const String _prefKey = 'hidden_track_keys_v1';

  final Set<String> _keys = {};
  bool _loaded = false;
  Future<void>? _loading;

  bool get isLoaded => _loaded;
  Set<String> get keys => Set.unmodifiable(_keys);

  Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    return _loading ??= () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        _keys.addAll(prefs.getStringList(_prefKey) ?? const []);
      } catch (_) {}
      _loaded = true;
      notifyListeners();
    }();
  }

  static String normalize(String value) =>
      value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();

  static String songKey(String title, String artist) =>
      'song:${normalize(title)}|${normalize(artist)}';

  static String onlineKey(String id) => 'online:$id';

  static String localKey(Track track) =>
      'local:${track.filePath ?? track.id?.toString() ?? track.title}';

  bool isHiddenOnline(OnlineSearchResult track) =>
      _keys.contains(onlineKey(track.id)) ||
      _keys.contains(songKey(track.title, track.artist));

  bool isHiddenLocal(Track track) =>
      _keys.contains(localKey(track)) ||
      (track.onlineId != null && _keys.contains(onlineKey(track.onlineId!))) ||
      _keys.contains(songKey(track.title, track.artist));

  List<OnlineSearchResult> filterOnline(List<OnlineSearchResult> tracks) =>
      _keys.isEmpty ? tracks : tracks.where((t) => !isHiddenOnline(t)).toList();

  List<Track> filterLocal(List<Track> tracks) =>
      _keys.isEmpty ? tracks : tracks.where((t) => !isHiddenLocal(t)).toList();

  Future<void> hideOnline(OnlineSearchResult track) =>
      _hide({onlineKey(track.id), songKey(track.title, track.artist)});

  Future<void> hideLocal(Track track) => _hide({
    localKey(track),
    if (track.onlineId != null) onlineKey(track.onlineId!),
    songKey(track.title, track.artist),
  });

  Future<void> _hide(Set<String> newKeys) async {
    await ensureLoaded();
    final before = _keys.length;
    _keys.addAll(newKeys);
    if (_keys.length == before) return;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_prefKey, _keys.toList());
    } catch (_) {}
  }

  /// Test seam: seed keys without touching SharedPreferences.
  @visibleForTesting
  void debugSeed(Set<String> keys) {
    _keys
      ..clear()
      ..addAll(keys);
    _loaded = true;
  }
}
