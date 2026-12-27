// audio_player_service.dart
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:just_audio/just_audio.dart';
import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import '../models/track.dart';
import '../online/models/online_search_result.dart';
import '../repositories/audio_repository.dart';
import 'equalizer_service.dart';
import 'youtube_service.dart';
import 'local_stream_proxy.dart';
import 'queue_mix.dart';
import 'taste_profile_service.dart';
import 'feed_mix.dart';
import 'sponsorblock_service.dart';
import 'user_preferences_service.dart';

/// Supported Audio Boost levels, shown to the user as percentages.
/// These NEVER touch `player.volume` (which must stay within 0.0-1.0).
/// Boost is implemented as a real Android LoudnessEnhancer audio effect
/// measured in decibels, completely independent of the volume slider.
const List<double> kAudioBoostLevels = [1.0, 1.25, 1.5, 1.75, 2.0];

/// Converts a boost multiplier (e.g. 1.25 = 125%) to the decibel gain
/// LoudnessEnhancer expects. 100% => 0 dB (no boost).
/// Multiplied by 100.0 because the native API expects millibels (mB).
double _boostToDecibels(double multiplier) => (20 * math.log(multiplier) / math.ln10) * 100.0;

class AudioPlayerService extends ChangeNotifier {
  static final AudioPlayerService instance = AudioPlayerService._internal();

  // A single AndroidLoudnessEnhancer attached to the one-and-only player
  // via an AudioPipeline. This is a real audio effect (not a fake slider):
  // on non-Android platforms it simply has no effect, which is a genuine
  // just_audio/platform limitation, not something we're hiding behind a
  // "coming soon" label.
  final AndroidLoudnessEnhancer _loudnessEnhancer = AndroidLoudnessEnhancer();
  late final AudioPlayer player = AudioPlayer(
    audioPipeline: AudioPipeline(androidAudioEffects: [
      _loudnessEnhancer,
    ]),
  );

  List<Track> currentPlaylist = [];
  // ignore: deprecated_member_use
  ConcatenatingAudioSource? _playlistSource;
  int? _resolvingTrackIndex;
  final Set<String> _retriedOnlineIds = {};
  Future<bool>? _recoveryInFlight;
  Timer? _coolPeriodRetryTimer;
  int _coolPeriodAutoRetries = 0;
  String? _coolPeriodRetryTrackId;
  Timer? _errorRetryTimer;
  int _errorAutoRetries = 0;
  String? _errorRetryTrackId;

  BaseAudioHandler? _audioHandler;

  /// Attaches the global audio handler for OS foreground service and MediaSession lifecycle coordination.
  void attachAudioHandler(BaseAudioHandler handler) {
    _audioHandler = handler;
  }

  @visibleForTesting
  Track? testTrackOverride;

  /// True only after the user explicitly calls [loadPlaylist] or [playMusicOnly].
  /// Reset to false by [stopAndReset]. Prevents the mini player from appearing
  /// after a quiet [restorePersistedQueue] on app launch.
  bool hasUserStartedPlayback = false;

  /// Returns currently playing track or null.
  Track? get currentTrack {
    if (testTrackOverride != null) return testTrackOverride;
    if (!hasUserStartedPlayback) return null;
    if (_resolvingTrackIndex != null &&
        _resolvingTrackIndex! >= 0 &&
        _resolvingTrackIndex! < currentPlaylist.length) {
      return currentPlaylist[_resolvingTrackIndex!];
    }
    final idx = player.currentIndex;
    if (idx != null && idx >= 0 && idx < currentPlaylist.length) {
      return currentPlaylist[idx];
    }
    return null;
  }

  // ───────────────────────── Playback History ─────────────────────────

  final List<Track> _playbackHistory = [];
  List<Track> get playbackHistory => List.unmodifiable(_playbackHistory);

  // ── Recent-play suppression for auto surfaces ──────────────────
  // NOT a permanent block and NOT a per-song blacklist: no title is
  // ever banned, and the version the user chose always plays. What
  // this prevents is the flood: play one creator's version of a
  // song and the auto-generated feed/queue must not fill up with
  // every other creator/singer/language version of that same song.
  // Suppression only covers a recent window (feed: last
  // [recentPlayedFeedSuppressionCount] plays, auto-queue: last
  // [recentPlayedQueueExclusionCount]); after that the song can
  // naturally resurface, one version at a time. Explicit user
  // intent always wins: manual search shows every version, and
  // tap-to-play / Add to queue / history / favorites are never
  // filtered. History is persisted so the window survives restarts.
  static const _playedHistoryKey = 'sm_queue_played_history';
  final List<({String? id, String title, String? artist})> _playedSongs = [];
  bool _playedHistoryLoaded = false;

  /// Most-recent-first played songs, for feed suppression helpers.
  List<({String title, String? artist})> get recentPlayedSongs =>
      [for (final p in _playedSongs) (title: p.title, artist: p.artist)];

  Future<void> ensurePlayedHistoryLoaded() => _ensurePlayedHistoryLoaded();

  Future<void> _ensurePlayedHistoryLoaded() async {
    if (_playedHistoryLoaded) return;
    _playedHistoryLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final key in [_playedHistoryKey, 'online_play_history']) {
        final raw = prefs.getString(key);
        if (raw == null || raw.isEmpty) continue;
        final decoded = jsonDecode(raw);
        if (decoded is! List) continue;
        for (final e in decoded.take(100)) {
          if (e is! Map) continue;
          final id = e['id'] as String?;
          final title = e['title'] as String?;
          if (title == null || title.isEmpty) continue;
          final artist = e['artist'] as String?;
          // Merge without duplicates: a play recorded before this
          // load finished must not be counted twice in the window.
          final alreadyKnown = _playedSongs.any((p) =>
              (id != null && id.isNotEmpty && p.id == id) ||
              isSameSongTitle(title, p.title,
                  artistA: artist, artistB: p.artist));
          if (!alreadyKnown) {
            _playedSongs.add((id: id, title: title, artist: artist));
          }
        }
      }
      if (_playedSongs.length > 100) {
        _playedSongs.removeRange(100, _playedSongs.length);
      }
    } catch (_) {}
  }

  void _recordPlayedOnline(Track track) {
    final id = track.onlineId;
    if (id == null || id.isEmpty) return;
    _playedSongs.removeWhere((p) =>
        p.id == id ||
        isSameSongTitle(track.title, p.title,
            artistA: track.artist, artistB: p.artist));
    _playedSongs
        .insert(0, (id: id, title: track.title, artist: track.artist));
    if (_playedSongs.length > 100) {
      _playedSongs.removeRange(100, _playedSongs.length);
    }
    unawaited(() async {
      try {
        await _ensurePlayedHistoryLoaded();
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
            _playedHistoryKey,
            jsonEncode([
              for (final p in _playedSongs)
                {'id': p.id, 'title': p.title, 'artist': p.artist},
            ]));
      } catch (_) {}
    }());
  }

  bool _isVariantOfRecent(
      String? onlineId, String title, String? artist, int window) {
    final recent = _playedSongs.take(window);
    if (onlineId != null &&
        onlineId.isNotEmpty &&
        recent.any((p) => p.id == onlineId)) {
      return true;
    }
    return isPlayedSong(title, artist,
        [for (final p in recent) (title: p.title, artist: p.artist)]);
  }

  /// True when this song is a variant (any channel/singer/language)
  /// of one of the last [recentPlayedFeedSuppressionCount] plays.
  /// Auto-generated feed pools drop these so one played song does
  /// not flood the feed with its other versions. Manual search,
  /// history and favorites never consult this.
  bool isRecentlyPlayedVariant(
          String? onlineId, String title, String? artist) =>
      _isVariantOfRecent(
          onlineId, title, artist, recentPlayedFeedSuppressionCount);

  /// True when this online song played within the recent queue
  /// window (by id, or same core title from a different channel).
  /// Sync best-effort for UI queue builders; the async paths load
  /// persisted history first. Not a lifetime ban — older plays
  /// fall out of the window and may return naturally.
  bool wasPlayedOnline(String? onlineId, String title, String? artist) =>
      _isVariantOfRecent(
          onlineId, title, artist, recentPlayedQueueExclusionCount);

  Timer? _sleepTimer;
  DateTime? _sleepEndTime;
  bool _sleepEndOfSong = false;
  Duration? _sleepSetDuration;
  StreamSubscription<ProcessingState>? _sleepEndSub;
  final StreamController<Duration?> _sleepTimerStreamCtrl = StreamController<Duration?>.broadcast();
  Stream<Duration?> get sleepTimerStream => _sleepTimerStreamCtrl.stream;

  // ───────────────────────── A-B Repeat ─────────────────────────
  Duration? abPointA;
  Duration? abPointB;
  final StreamController<void> _abRepeatStreamCtrl = StreamController<void>.broadcast();
  Stream<void> get abRepeatStream => _abRepeatStreamCtrl.stream;
  bool _abSeekInFlight = false;

  // ───────────────────────── Device Volume (hardware) ─────────────────────────
  // This IS the physical media volume: the slider moves the hardware
  // buttons, and the hardware buttons move the slider. `player.volume`
  // itself is intentionally left at a fixed 1.0 always — it is not used
  // as a second, competing volume control.
  final StreamController<double> _deviceVolumeStreamCtrl = StreamController<double>.broadcast();
  Stream<double> get deviceVolumeStream => _deviceVolumeStreamCtrl.stream;
  double _lastKnownDeviceVolume = 1.0;
  double get lastKnownDeviceVolume => _lastKnownDeviceVolume;

  // ───────────────────────── Audio Boost ─────────────────────────
  double _audioBoost = 1.0;
  double get audioBoost => _audioBoost;
  final StreamController<double> _audioBoostStreamCtrl = StreamController<double>.broadcast();
  Stream<double> get audioBoostStream => _audioBoostStreamCtrl.stream;

  bool _initialized = false;

  // ── SponsorBlock + home widget ──
  List<SponsorSegment> _sponsorSegments = const [];
  String? _sponsorVideoId;
  bool _sponsorSeekInFlight = false;
  static const _widgetChannel = MethodChannel('soundmind/widget');

  // ── Taste learning: previous track + how much of it was heard ──
  Track? _tastePrevTrack;
  Duration _tasteLastPosition = Duration.zero;
  Duration? _tasteLastDuration;
  DateTime? _tasteTrackStartedAt;

  AudioPlayerService._internal() {
    // player.volume is a fixed unity gain — never surfaced to the UI —
    // so nothing can ever feed an out-of-range value into a 0.0-1.0 Slider.
    player.setVolume(1.0);

    _initAudioSession();
    _initDeviceVolume();

    // Hook native hardware audio effects (Equalizer, BassBoost) into ExoPlayer session
    player.androidAudioSessionIdStream.listen((sessionId) {
      if (sessionId != null && sessionId > 0) {
        EqualizerService.instance.attachToSession(sessionId);
      }
    });

    // A-B repeat, guarded against re-entrant seeks (positionStream can
    // emit again before an in-flight seek resolves).
    player.positionStream.listen((pos) async {
      _tasteLastPosition = pos;
      _tasteLastDuration = player.duration;
      final a = abPointA;
      final b = abPointB;
      if (a == null || b == null || _abSeekInFlight) return;
      if (pos >= b) {
        _abSeekInFlight = true;
        try {
          await player.seek(a);
        } finally {
          _abSeekInFlight = false;
        }
      }
    });

    // SponsorBlock: skip sponsor/self-promo/non-music segments on
    // online tracks. Cheap in-memory check; never touches resolving.
    player.positionStream.listen((pos) async {
      if (_sponsorSegments.isEmpty || _sponsorSeekInFlight) return;
      if (!UserPreferencesService.instance.sponsorBlockEnabled) return;
      final segment = SponsorBlockService.segmentAt(_sponsorSegments, pos);
      if (segment == null) return;
      _sponsorSeekInFlight = true;
      try {
        debugPrint('SponsorBlock: skipping ${segment.category} '
            '${segment.start.inSeconds}s-${segment.end.inSeconds}s');
        await player.seek(segment.end);
      } catch (_) {
      } finally {
        _sponsorSeekInFlight = false;
      }
    });

    // Home-screen widget play/pause state.
    player.playingStream.listen((_) => _updateHomeWidget());
    // Widget buttons (prev/play-pause/next/suggestion tap) arrive here
    // from the native provider while the process is alive, so controls
    // work from the home screen WITHOUT opening the app UI.
    _widgetChannel.setMethodCallHandler((call) async {
      if (call.method == 'widgetAction') {
        final args = (call.arguments as Map?) ?? const {};
        await handleWidgetAction(
          args['action'] as String? ?? '',
          index: (args['index'] as num?)?.toInt() ?? -1,
        );
      }
      return null;
    });
    // Seed widget suggestions (offline library + last online pool).
    unawaited(refreshWidgetSuggestions());

    // Listen for playback events and decode errors to gracefully skip corrupted tracks
    player.playbackEventStream.listen(
      (event) {},
      onError: (Object e, StackTrace st) {
        debugPrint('AudioPlayerService: Playback stream error caught: $e');
        final cur = player.currentIndex;
        if (cur != null) {
          _recoverFromLoadFailure(cur);
        }
      },
    );

    // Auto-advance when track finishes if at the end of queue and auto-next is enabled
    player.processingStateStream.listen((state) {
      if (state == ProcessingState.completed) {
        _recordTasteForPrevious(completed: true);
      }
      if (state == ProcessingState.completed && _isAutoNextEnabled) {
        debugPrint('AudioPlayerService: Track completed with auto-next active');
        _handleAutoNextAtEnd();
      }
    });

    // Handle track changes (History & A-B Repeat Reset)
    player.currentIndexStream.listen((index) {
      if (abPointA != null || abPointB != null) {
        abPointA = null;
        abPointB = null;
        _abRepeatStreamCtrl.add(null);
      }

      if (index != null && index >= 0 && index < currentPlaylist.length) {
        final track = currentPlaylist[index];
        _recordTasteForPrevious(nextTrack: track);
        
        // Remove track if it exists to bubble it to the top.
        // (Online tracks have null id: match on onlineId there, or
        // every online entry would be wiped by the next one.)
        _playbackHistory.removeWhere((t) =>
            (track.id != null && t.id == track.id) ||
            (track.onlineId != null &&
                track.onlineId!.isNotEmpty &&
                t.onlineId == track.onlineId));
        _recordPlayedOnline(track);
        _playbackHistory.insert(0, track);
        
        // Cap history to 50 items to prevent memory growth
        if (_playbackHistory.length > 50) {
          _playbackHistory.removeLast();
        }

        // Persist playback history to SQLite database
        if (track.id != null) {
          AudioRepository.instance.recordPlayback(track.id!);
        }

        // SponsorBlock segments + widget for the new track.
        _onTrackExtras(track);

        // Persist active queue state
        _persistCurrentQueue();
        
        // Notify listening UI screens (Home & Collections)
        notifyListeners();

        // Check if queue needs auto-next replenishment
        if (_isAutoNextEnabled) {
          _checkAndReplenishAutoNext();
        }
      }
    });
  }

  void _onTrackExtras(Track track) {
    _updateHomeWidget(track: track);
    final videoId = track.onlineId;
    if (videoId == null || videoId.isEmpty) {
      _sponsorSegments = const [];
      _sponsorVideoId = null;
      return;
    }
    if (_sponsorVideoId == videoId) return;
    _sponsorVideoId = videoId;
    _sponsorSegments = const [];
    SponsorBlockService.instance.segmentsFor(videoId).then((segments) {
      // Ignore stale results if the track changed meanwhile.
      if (_sponsorVideoId == videoId) _sponsorSegments = segments;
    });
  }

  /// Apply the user's skip-silence preference to the player.
  Future<void> applySkipSilencePreference() async {
    try {
      await player.setSkipSilenceEnabled(
          UserPreferencesService.instance.skipSilenceEnabled);
    } catch (e) {
      debugPrint('AudioPlayerService: skip silence failed: $e');
    }
  }

  Future<void> _updateHomeWidget({Track? track}) async {
    try {
      final t = track ?? currentTrack;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('sm_widget_title', t?.title ?? 'SoundMind');
      await prefs.setString('sm_widget_artist',
          t?.artist ?? 'Pick a suggestion below');
      await prefs.setBool('sm_widget_playing', player.playing);
      await prefs.setBool('sm_widget_has_track', t != null);
      await _widgetChannel.invokeMethod('updateWidget');
    } catch (_) {
      // Widget is best-effort; never disturb playback.
    }
  }

  // ─────────────────── Smart home-screen widget ───────────────────
  // The widget shows offline + online suggestions and, once something
  // is playing, prev / play-pause / next controls. Suggestions are
  // persisted as JSON in SharedPreferences; the native provider only
  // renders them and forwards taps back here.

  static const _widgetSuggestionsKey = 'sm_widget_suggestions';
  static const _widgetOnlinePoolKey = 'sm_widget_online_pool';

  Map<String, dynamic> _widgetEntry({
    required String title,
    required String artist,
    required bool online,
    String? onlineId,
    String? filePath,
    String artUrl = '',
    int? durationMs,
  }) =>
      {
        'title': title,
        'artist': artist,
        'online': online,
        'onlineId': onlineId,
        'filePath': filePath,
        'artUrl': artUrl,
        'durationMs': durationMs,
      };

  /// Home feed calls this with its fresh taste-ranked online pool so
  /// widget suggestions stay current; the pool is persisted so the
  /// widget still has online suggestions after a cold start.
  Future<void> publishWidgetOnlineSuggestions(
      List<OnlineSearchResult> online) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final entries = online
          .where((t) => t.id.isNotEmpty)
          .take(12)
          .map((t) => _widgetEntry(
                title: t.title,
                artist: t.artist,
                online: true,
                onlineId: t.id,
                artUrl: t.thumbnailUrl ?? '',
              ))
          .toList();
      if (entries.isNotEmpty) {
        await prefs.setString(_widgetOnlinePoolKey, jsonEncode(entries));
      }
    } catch (_) {}
    await refreshWidgetSuggestions();
  }

  /// Rebuild the interleaved offline/online suggestion list (max 4):
  /// offline = favorites / most-played / recently played library music
  /// (rules-filtered via getMusicOnlyTracks), online = last published
  /// home pool, falling back to online tracks from playback history.
  Future<void> refreshWidgetSuggestions() async {
    try {
      final prefs = await SharedPreferences.getInstance();

      var online = <Map<String, dynamic>>[];
      final poolJson = prefs.getString(_widgetOnlinePoolKey);
      if (poolJson != null && poolJson.isNotEmpty) {
        online = (jsonDecode(poolJson) as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
      if (online.isEmpty) {
        online = _playbackHistory
            .where((t) => t.onlineId != null && t.onlineId!.isNotEmpty)
            .map((t) => _widgetEntry(
                  title: t.title,
                  artist: t.artist,
                  online: true,
                  onlineId: t.onlineId,
                  artUrl: t.artUrl,
                  durationMs: t.duration,
                ))
            .toList();
      }

      final library = await AudioRepository.instance.getMusicOnlyTracks();
      final offlineTracks = library.where((t) => t.isOfflineTrack).toList()
        ..sort((a, b) {
          if (a.isFavorite != b.isFavorite) return a.isFavorite ? -1 : 1;
          final byPlays = b.playCount.compareTo(a.playCount);
          if (byPlays != 0) return byPlays;
          final aLast = a.lastPlayed?.millisecondsSinceEpoch ?? 0;
          final bLast = b.lastPlayed?.millisecondsSinceEpoch ?? 0;
          return bLast.compareTo(aLast);
        });
      final offline = offlineTracks
          .take(8)
          .map((t) => _widgetEntry(
                title: t.title,
                artist: t.artist,
                online: false,
                filePath: t.filePath,
                artUrl: t.artUrl,
                durationMs: t.duration,
              ))
          .toList();

      // Interleave online/offline, skip the currently playing song and
      // duplicate titles, cap at 4 rows the widget can show.
      final currentTitle = currentTrack?.title;
      final mixed = <Map<String, dynamic>>[];
      var oi = 0, fi = 0;
      while (mixed.length < 4 && (oi < online.length || fi < offline.length)) {
        for (final pickOnline in [true, false]) {
          if (mixed.length >= 4) break;
          final source = pickOnline ? online : offline;
          var i = pickOnline ? oi : fi;
          while (i < source.length) {
            final entry = source[i++];
            final entryTitle = entry['title'] as String? ?? '';
            if (entryTitle.trim().isEmpty) continue;
            // Same song from another channel must not repeat here
            // either, nor duplicate the currently playing song.
            if (currentTitle != null &&
                isSameSongTitle(entryTitle, currentTitle,
                    artistA: entry['artist'] as String?,
                    artistB: currentTrack?.artist)) {
              continue;
            }
            if (mixed.any((m) => isSameSongTitle(
                entryTitle, m['title'] as String? ?? '',
                artistA: entry['artist'] as String?,
                artistB: m['artist'] as String?))) {
              continue;
            }
            mixed.add(entry);
            break;
          }
          if (pickOnline) {
            oi = i;
          } else {
            fi = i;
          }
        }
      }

      await prefs.setString(_widgetSuggestionsKey, jsonEncode(mixed));
      await _widgetChannel.invokeMethod('updateWidget');
    } catch (_) {
      // Widget is best-effort; never disturb playback.
    }
  }

  Future<List<Map<String, dynamic>>> _widgetSuggestions() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_widgetSuggestionsKey);
      if (raw == null || raw.isEmpty) return const [];
      return (jsonDecode(raw) as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Cold start: the native side stored the widget tap that launched
  /// the app; execute it once playback state is restored.
  Future<void> handleInitialWidgetAction() async {
    try {
      final args =
          await _widgetChannel.invokeMapMethod<String, dynamic>(
              'getInitialWidgetAction');
      if (args == null) return;
      await handleWidgetAction(
        args['action'] as String? ?? '',
        index: (args['index'] as num?)?.toInt() ?? -1,
      );
    } catch (_) {}
  }

  Future<void> handleWidgetAction(String action, {int index = -1}) async {
    try {
      switch (action) {
        case 'toggle':
          if (currentTrack == null ||
              player.processingState == ProcessingState.idle) {
            await _playWidgetSuggestion(0);
          } else if (player.playing) {
            await player.pause();
          } else {
            await player.play();
          }
          break;
        case 'next':
          if (currentTrack == null) {
            await _playWidgetSuggestion(0);
          } else {
            await skipToNext();
            if (!player.playing) await player.play();
          }
          break;
        case 'prev':
          if (currentTrack == null) {
            await _playWidgetSuggestion(0);
          } else {
            await skipToPrevious();
            if (!player.playing) await player.play();
          }
          break;
        case 'suggestion':
          await _playWidgetSuggestion(index);
          break;
      }
    } catch (e) {
      debugPrint('AudioPlayerService: widget action $action failed: $e');
    }
    await _updateHomeWidget();
    unawaited(refreshWidgetSuggestions());
  }

  Future<void> _playWidgetSuggestion(int index) async {
    final suggestions = await _widgetSuggestions();
    if (suggestions.isEmpty || index < 0 || index >= suggestions.length) {
      // Nothing cached yet (fresh install): fall back to library music.
      await playMusicOnly();
      return;
    }
    final entry = suggestions[index];
    if (entry['online'] != true) {
      // Offline: queue all offline suggestions so next/prev work.
      final offline = suggestions.where((e) => e['online'] != true).toList();
      final tracks = offline
          .map((e) => Track(
                filePath: e['filePath'] as String?,
                title: e['title'] as String? ?? '',
                artist: e['artist'] as String? ?? '',
                artUrl: e['artUrl'] as String? ?? '',
                duration: (e['durationMs'] as num?)?.toInt(),
                isMusic: true,
              ))
          .toList();
      final at = offline.indexOf(entry);
      await loadPlaylist(tracks, at < 0 ? 0 : at);
      return;
    }

    // Online: same single foreground resolve as tapping in the app
    // (one resolve at a time, pacing/cooldown untouched), then queue
    // the remaining online suggestions paced in the background.
    final pending = Track(
      onlineId: entry['onlineId'] as String?,
      title: entry['title'] as String? ?? '',
      artist: entry['artist'] as String? ?? '',
      artUrl: entry['artUrl'] as String? ?? '',
      duration: (entry['durationMs'] as num?)?.toInt(),
      isMusic: true,
      isResolving: true,
    );
    await loadPlaylist([pending], 0);
    final youtube = YoutubeService();
    final streamUrl = await youtube.getAudioStreamUrl(pending.onlineId ?? '');
    if (streamUrl != null && streamUrl.isNotEmpty) {
      await hydratePendingTrack(streamUrl);
      final rest = suggestions
          .where((e) => e['online'] == true && e != entry)
          .take(3)
          .toList();
      unawaited(() async {
        for (final item in rest) {
          await Future.delayed(const Duration(seconds: 4));
          try {
            final url = await youtube.getAudioStreamUrl(
                item['onlineId'] as String? ?? '',
                background: true);
            if (url != null && url.isNotEmpty) {
              await addToQueue(
                Track(
                  onlineId: item['onlineId'] as String?,
                  filePath: url,
                  title: item['title'] as String? ?? '',
                  artist: item['artist'] as String? ?? '',
                  artUrl: item['artUrl'] as String? ?? '',
                  isMusic: true,
                ),
                dedupeSameSong: true,
              );
            }
          } catch (_) {}
        }
      }());
    } else {
      markPendingTrackFailed(youtube.lastStreamFailureMessage ??
          'Could not stream this track. Please try another.');
    }
  }

  Future<void> _initAudioSession() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
      // With handleInterruptions (default true on AudioPlayer) and this
      // session configuration, just_audio automatically:
      //  - ducks/pauses on transient focus loss (calls, nav prompts, other apps)
      //  - pauses on permanent focus loss
      //  - pauses when headphones are unplugged / Bluetooth disconnects
      //    (audio_session's "becoming noisy" handling)
      // without any extra code here.
    } catch (e) {
      debugPrint('AudioPlayerService: failed to configure AudioSession: $e');
    }
  }

  Future<void> _initDeviceVolume() async {
    try {
      await FlutterVolumeController.setAndroidAudioStream(stream: AudioStream.music);
      final vol = await FlutterVolumeController.getVolume();
      _lastKnownDeviceVolume = vol ?? 1.0;
      _deviceVolumeStreamCtrl.add(vol ?? 1.0);
    } catch (e) {
      debugPrint('AudioPlayerService: failed to read device volume: $e');
    }
    // Hardware buttons -> UI. This listener is global to the plugin, and
    // this service is the single owner of it.
    FlutterVolumeController.addListener((volume) {
      _lastKnownDeviceVolume = volume;
      _deviceVolumeStreamCtrl.add(volume);
    });
  }

  /// UI -> hardware. Range is always 0.0-1.0.
  Future<void> setDeviceVolume(double value) async {
    final clamped = value.clamp(0.0, 1.0);
    _lastKnownDeviceVolume = clamped;
    _deviceVolumeStreamCtrl.add(clamped);
    try {
      await FlutterVolumeController.setVolume(clamped);
    } catch (e) {
      debugPrint('AudioPlayerService: failed to set device volume: $e');
    }
  }

  /// Sets Audio Boost. Must be one of [kAudioBoostLevels]. Implemented as a
  /// real LoudnessEnhancer gain in decibels — structurally unable to leak
  /// into player.volume or any 0.0-1.0 Slider.
  Future<void> setAudioBoost(double multiplier) async {
    if (!kAudioBoostLevels.contains(multiplier)) return;
    _audioBoost = multiplier;
    _audioBoostStreamCtrl.add(_audioBoost);
    try {
      final db = _boostToDecibels(multiplier);
      await _loudnessEnhancer.setEnabled(multiplier > 1.0);
      await _loudnessEnhancer.setTargetGain(db);
    } catch (e) {
      // Genuine platform limitation: LoudnessEnhancer is Android-only.
      // On iOS/desktop this is a no-op rather than a crash.
      debugPrint('AudioPlayerService: Audio Boost unavailable on this platform: $e');
    }
  }

  // ───────────────────────── Auto-Next Online Queue ─────────────────────────
  bool _isAutoNextEnabled = false;
  bool get isAutoNextEnabled => _isAutoNextEnabled;

  final Set<String> _queuedOnlineIds = {};
  bool _isReplenishingAutoNext = false;
  Timer? _autoNextDeferTimer;
  Timer? _autoNextWatchdog;
  int _autoNextAttempt = 0;
  DateTime? _lastAutoNextReplenishAt;

  /// Keep this many songs queued ahead of the current one so
  /// playback is non-stop: buds in, song after song, queue never
  /// empties while online music is playing.
  static const _autoNextBufferTarget = 6;
  String? _currentAutoNextSeedVideoId;
  String? _currentAutoNextSeedTitle;
  String? _currentAutoNextSeedArtist;

  /// Activates auto-next for an online track and begins replenishing the queue.
  void startAutoNextForOnlineTrack({
    required String seedTrackId,
    required String title,
    required String artist,
  }) {
    debugPrint('AudioPlayerService: Enabling Auto-Next for "$title" by "$artist" ($seedTrackId)');
    _isAutoNextEnabled = true;
    _currentAutoNextSeedVideoId = seedTrackId;
    _currentAutoNextSeedTitle = title;
    _currentAutoNextSeedArtist = artist;
    // _queuedOnlineIds is NOT cleared: a song queued/played earlier
    // in the session must not return under a new seed.
    if (seedTrackId.isNotEmpty) {
      _queuedOnlineIds.add(seedTrackId);
    }
    for (final t in currentPlaylist) {
      if (t.onlineId != null && t.onlineId!.isNotEmpty) {
        _queuedOnlineIds.add(t.onlineId!);
      }
    }
    _autoNextDeferTimer?.cancel();
    // Fill the queue almost immediately (was 20s: user opened the
    // queue after one song and it was empty, 27 Dec). 3s lets the
    // seed stream settle first; searches stay serial/paced.
    _autoNextDeferTimer = Timer(const Duration(seconds: 3), () {
      _checkAndReplenishAutoNext();
    });
    // Watchdog: even if a track-change check is missed or a
    // replenish found nothing, keep topping the queue up.
    _autoNextWatchdog?.cancel();
    _autoNextWatchdog =
        Timer.periodic(const Duration(seconds: 15), (_) {
      // Not gated on player.playing: a song that ended on an empty
      // queue is not "playing", and the old gate meant the watchdog
      // never recovered it.
      if (_isAutoNextEnabled) {
        _checkAndReplenishAutoNext();
      }
    });
  }

  /// Disables auto-next mode (e.g. when playing local tracks or stopping).
  void stopAutoNext() {
    _autoNextDeferTimer?.cancel();
    _autoNextDeferTimer = null;
    _autoNextWatchdog?.cancel();
    _autoNextWatchdog = null;
    _isAutoNextEnabled = false;
    _currentAutoNextSeedVideoId = null;
    _currentAutoNextSeedTitle = null;
    _currentAutoNextSeedArtist = null;
    _isReplenishingAutoNext = false;
  }

  void _checkAndReplenishAutoNext() {
    if (!_isAutoNextEnabled) return;
    if (_isReplenishingAutoNext) {
      _autoNextDeferTimer?.cancel();
      _autoNextDeferTimer = Timer(const Duration(seconds: 5), () {
        _checkAndReplenishAutoNext();
      });
      return;
    }
    final curIdx = player.currentIndex ?? 0;
    final remaining = (currentPlaylist.length - 1) - curIdx;
    if (remaining >= _autoNextBufferTarget) return;
    final last = _lastAutoNextReplenishAt;
    // Urgent (<=2 left): replenish now, cooldown must not starve
    // the queue. Otherwise keep the calm 45s pacing.
    if (remaining > 2 && last != null) {
      final elapsed = DateTime.now().difference(last);
      const cooldown = Duration(seconds: 45);
      if (elapsed < cooldown) {
        _autoNextDeferTimer?.cancel();
        _autoNextDeferTimer = Timer(cooldown - elapsed, () {
          _checkAndReplenishAutoNext();
        });
        return;
      }
    }
    _replenishAutoNextQueue();
  }

  Future<void> _replenishAutoNextQueue() async {
    if (!_isAutoNextEnabled || _isReplenishingAutoNext) return;
    _isReplenishingAutoNext = true;

    try {
      // Seed from the song actually playing now, so the queue
      // follows its genre/mood — not a stale first seed, and not
      // the last queued song (that drifted the genre away).
      final playing = currentTrack;
      final seedId = (playing?.onlineId?.isNotEmpty ?? false)
          ? playing!.onlineId!
          : (_currentAutoNextSeedVideoId ?? '');
      final seedTitle = playing?.title ?? _currentAutoNextSeedTitle ?? '';
      final seedArtist = playing?.artist ?? _currentAutoNextSeedArtist ?? '';

      if (seedId.isEmpty && seedTitle.isEmpty) {
        _isReplenishingAutoNext = false;
        return;
      }

      debugPrint('AudioPlayerService: Fetching auto-next recommendations for "$seedTitle" ($seedId)...');
      await _ensurePlayedHistoryLoaded();
      // Prune session-queued IDs down to what is actually in the
      // queue now: the set only ever grew, so after a while every
      // related candidate was "already queued" and the queue
      // starved empty. Played songs stay excluded via played
      // history (recent 50, any channel).
      _queuedOnlineIds.retainWhere((id) =>
          id == seedId ||
          currentPlaylist.any((t) => t.onlineId == id));
      var candidates = await YoutubeService.instance.getRelatedOrAutoNextTracks(
        seedId,
        seedTitle,
        seedArtist,
      );

      bool isFresh(OnlineSearchResult c) =>
          !_queuedOnlineIds.contains(c.id) &&
          !currentPlaylist.any((t) => t.onlineId == c.id) &&
          !wasPlayedOnline(c.id, c.title, c.artist);

      // Genre-aware top-up: selected genres first, then learned
      // taste, then universal mix — walking deeper search pages on
      // each attempt so an exhausted page-1 pool never empties the
      // queue. Searches stay calm/serial (search slot), max 3.
      final attempt = _autoNextAttempt++;
      // Same genre rule as every feed surface: selected genres only;
      // universal = every genre in rotation. No personalized or
      // fixed Bollywood/Pakistani fallback diluting the mix.
      const eligibleGenres = [
        'Bollywood', 'Punjabi', 'Coke Studio', 'Qawali', 'Sufi',
        'Ghazal', 'Slow and Reverb', 'Lo-fi', 'Hollywood', 'Pop',
        'Hip Hop', 'Rock', 'Indie', 'Acoustic', 'Folk', 'Classical',
        'Jazz', 'EDM', 'R&B', 'Trap', 'Instrumental', 'Ambient',
        'Devotional',
      ];
      final preferredGenres =
          UserPreferencesService.instance.getPreferredGenres();
      final effectiveGenres = effectiveFeedGenres(
        preferredGenres: preferredGenres,
        eligibleGenres: eligibleGenres,
      );
      final genreByQuery = <String, String>{
        for (var i = 0; i < effectiveGenres.length; i++)
          genreQueryForRotation(effectiveGenres[i], attempt + i):
              effectiveGenres[i],
      };
      final plan = buildAutoNextQueryPlan(
        genreQueries: genreByQuery.keys.toList(),
        attempt: attempt,
        includeUniversalFallback: false,
      );
      String? genreForQuery(String query) => genreByQuery[query];

      var searches = 0;
      for (final query in plan) {
        if (candidates.where(isFresh).length >= 10 || searches >= 3) break;
        searches++;
        try {
          final genre = genreForQuery(query);
          final results = await YoutubeService.instance.searchVideosPage(
            query,
            page: autoNextPageForAttempt(attempt),
            targetGenre: genre,
          );
          final seen = candidates.map((c) => c.id).toSet();
          var genreResults =
              TasteProfileService.filterForGenre(results, genre);
          if (genreResults.isEmpty && results.isNotEmpty) {
            genreResults = results;
          }
          candidates = [
            ...candidates,
            ...genreResults.where((r) => !seen.contains(r.id)),
          ];
        } catch (_) {}
      }
      // Taste-rank the pool (genre/artist the user actually plays
      // first); related-to-current keeps a head start via order.
      candidates = TasteProfileService.instance.rankOnline(candidates);

      final unqueuedCandidates = candidates.where((c) {
        if (_queuedOnlineIds.contains(c.id)) return false;
        if (currentPlaylist.any((t) => t.onlineId == c.id)) return false;
        // Already played (this or a previous session), any channel.
        if (wasPlayedOnline(c.id, c.title, c.artist)) return false;
        return true;
      }).toList();

      debugPrint('AudioPlayerService: Found ${unqueuedCandidates.length} candidate auto-next tracks');

      // Queue-visible-first: add metadata placeholders immediately so
      // the queue shows auto-next right away, then resolve streams
      // paced in the background (2s apart, no burst). A placeholder
      // reached before resolution is handled by load-failure recovery.
      // Mix artists: never queue a run of the same singer. Avoid the
      // seed/current singer and whoever is already last in the queue
      // when the candidate pool offers alternatives.
      final remainingNow =
          (currentPlaylist.length - 1) - (player.currentIndex ?? 0);
      final toQueue = pickDiverseArtists(
        unqueuedCandidates,
        artistOf: (c) => c.artist,
        // Fill the whole buffer plus spares for resolve failures
        // (was fixed 5 < buffer 6, so queue sat below target).
        count: (_autoNextBufferTarget - remainingNow + 2).clamp(5, 8),
        avoidArtists: {
          seedArtist,
          if (currentTrack != null) currentTrack!.artist,
          if (currentPlaylist.isNotEmpty) currentPlaylist.last.artist,
        },
        titleOf: (c) => c.title,
        avoidTitles: [
          seedTitle,
          if (currentTrack != null) currentTrack!.title,
          ...currentPlaylist.map((t) => t.title),
          ..._playedSongs
              .take(recentPlayedQueueExclusionCount)
              .map((p) => p.title),
        ],
      );
      final placeholders = <Track>[];
      for (final candidate in toQueue) {
        if (!_isAutoNextEnabled) break;
        final track = Track(
          onlineId: candidate.id,
          title: candidate.title,
          artist: candidate.artist,
          album: candidate.album,
          artUrl: candidate.thumbnailUrl ?? '',
          isMusic: true,
          isResolving: true,
        );
        if (await addToQueue(track, dedupeSameSong: true)) {
          _queuedOnlineIds.add(candidate.id);
          placeholders.add(track);
        }
      }
      debugPrint('AudioPlayerService: auto-next queue visible (${placeholders.length} tracks), resolving streams paced...');
      for (final track in placeholders) {
        if (!_isAutoNextEnabled) break;
        try {
          final streamUrl =
              await YoutubeService.instance
                  .getAudioStreamUrl(track.onlineId!, background: true);
          final idx = currentPlaylist.indexOf(track);
          if (streamUrl != null && streamUrl.isNotEmpty) {
            track.filePath = streamUrl;
            track.isResolving = false;
            if (idx >= 0 && _playlistSource != null && idx < _playlistSource!.length) {
              try {
                await _playlistSource!.removeAt(idx);
                await _playlistSource!.insert(idx, _createAudioSource(track));
              } catch (e) {
                debugPrint('AudioPlayerService: queue source swap failed: $e');
              }
            }
            debugPrint('AudioPlayerService: Successfully auto-queued "${track.title}"');
          } else if (idx >= 0) {
            await removeFromQueue(idx);
            _queuedOnlineIds.remove(track.onlineId);
          }
          notifyListeners();
        } catch (e) {
          debugPrint('AudioPlayerService: Failed to resolve auto-next ${track.onlineId}: $e');
        }
        await Future.delayed(const Duration(seconds: 4));
      }
    } catch (e) {
      debugPrint('AudioPlayerService: Error in _replenishAutoNextQueue: $e');
    } finally {
      _isReplenishingAutoNext = false;
      _lastAutoNextReplenishAt = DateTime.now();
      // Still below buffer (thin pool / resolve failures): retry
      // soon with the next query/page instead of waiting for a
      // track change that may be the last song.
      if (_isAutoNextEnabled) {
        final curIdx = player.currentIndex ?? 0;
        final remaining = (currentPlaylist.length - 1) - curIdx;
        if (remaining < _autoNextBufferTarget) {
          _autoNextDeferTimer?.cancel();
          _autoNextDeferTimer = Timer(
              Duration(seconds: remaining <= 0 ? 5 : (remaining <= 2 ? 10 : 25)),
              () {
            _checkAndReplenishAutoNext();
          });
        }
      }
    }
  }

  Future<void> _handleAutoNextAtEnd() async {
    if (!_isAutoNextEnabled) return;
    if (_isReplenishingAutoNext) {
      for (int i = 0; i < 50; i++) {
        await Future.delayed(const Duration(milliseconds: 200));
        if (!_isReplenishingAutoNext || player.hasNext) break;
      }
    }
    // Non-stop: keep trying fresh sources/pages until a next song
    // exists (bounded, calm — each attempt is serial). This used
    // to be else-only: a song ending mid-replenish waited 3s, found
    // no next, and playback just stopped on an empty queue.
    for (var i = 0; i < 3 && !player.hasNext; i++) {
      await _replenishAutoNextQueue();
    }

    if (player.hasNext) {
      try {
        await player.seekToNext();
        player.play();
      } catch (e) {
        debugPrint('AudioPlayerService: Error advancing to auto-next track: $e');
      }
    }
  }

  Future<void> loadPlaylist(List<Track> tracks, int initialIndex) async {
    if (tracks.isEmpty) return;
    // A new selection supersedes any pending error auto-retry.
    _cancelErrorAutoRetry();

    // P5.3 RED TEAM: Strictly filter out any non-music track to guarantee music-only playback
    final safeTracks = tracks.where((t) => t.isMusic).toList();
    if (safeTracks.isEmpty) {
      debugPrint('AudioPlayerService: Blocked loadPlaylist - no verified music tracks in list');
      return;
    }

    final hasOnlineTracks = safeTracks.any((t) => t.onlineId != null || (t.filePath != null && t.filePath!.startsWith('http')));
    if (!hasOnlineTracks) {
      stopAutoNext();
    } else {
      // Any online queue gets non-stop auto-next (not just a single
      // song): when the picked list runs out, genre-matched songs
      // keep coming. Seed from the track being started.
      final startIdx =
          (initialIndex >= 0 && initialIndex < safeTracks.length)
              ? initialIndex
              : 0;
      final seed = safeTracks[startIdx].onlineId != null
          ? safeTracks[startIdx]
          : safeTracks.firstWhere((t) => t.onlineId != null,
              orElse: () => safeTracks.first);
      if (!seed.isResolving && seed.onlineId != null) {
        startAutoNextForOnlineTrack(
          seedTrackId: seed.onlineId!,
          title: seed.title,
          artist: seed.artist,
        );
      }
    }

    final targetTrack = (initialIndex >= 0 && initialIndex < tracks.length) ? tracks[initialIndex] : null;
    int safeIndex = 0;
    if (targetTrack != null && targetTrack.isMusic) {
      safeIndex = safeTracks.indexOf(targetTrack);
      if (safeIndex < 0) safeIndex = 0;
    } else {
      safeIndex = initialIndex.clamp(0, safeTracks.length - 1);
    }

    // If target track is still resolving its stream URL:
    if (safeTracks[safeIndex].isResolving) {
      currentPlaylist = List.from(safeTracks);
      _resolvingTrackIndex = safeIndex;
      hasUserStartedPlayback = true;
      clearAbRepeat();
      try {
        await player.stop();
      } catch (_) {}
      notifyListeners();
      return;
    }

    _resolvingTrackIndex = null;

    bool isSamePlaylist = currentPlaylist.length == safeTracks.length &&
        currentPlaylist.isNotEmpty &&
        currentPlaylist.first.id == safeTracks.first.id;

    bool isSameIndex = player.currentIndex == safeIndex;

    if (isSamePlaylist && isSameIndex) {
      hasUserStartedPlayback = true;
      if (!player.playing) {
        player.play();
      }
      return;
    }

    currentPlaylist = List.from(safeTracks);
    clearAbRepeat();

    final audioSources = currentPlaylist.map(_createAudioSource).toList();
    // ignore: deprecated_member_use
    _playlistSource = ConcatenatingAudioSource(children: audioSources);

    try {
      hasUserStartedPlayback = true;
      await player.setAudioSource(_playlistSource!, initialIndex: safeIndex);
      player.play();
      _persistCurrentQueue();
    } on PlayerException {
      await _recoverFromLoadFailure(safeIndex);
    } on PlayerInterruptedException {
      // A newer load call superseded this one — safe to ignore.
    } catch (_) {
      // Unknown failure: leave state as-is rather than crash the app.
    }
  }

  /// Hydrates a pending online track with the resolved audio stream URL and starts playback.
  Future<void> hydratePendingTrack(String streamUrl) async {
    final idx = _resolvingTrackIndex ?? 0;
    if (idx >= 0 && idx < currentPlaylist.length) {
      final track = currentPlaylist[idx];
      track.filePath = streamUrl;
      track.isResolving = false;
      track.resolutionError = null;

      final audioSources = currentPlaylist.map(_createAudioSource).toList();
      // ignore: deprecated_member_use
      _playlistSource = ConcatenatingAudioSource(children: audioSources);
      _resolvingTrackIndex = null;

      bool playing = false;
      try {
        hasUserStartedPlayback = true;
        // Pre-signal playWhenReady to ExoPlayer so audio starts immediately upon first buffer packets
        player.play();
        final readySw = Stopwatch()..start();
        await player.setAudioSource(_playlistSource!, initialIndex: idx);
        readySw.stop();
        debugPrint('AudioPlayerService [PROFILER]: ExoPlayer audio source prepared in ${readySw.elapsedMilliseconds}ms');
        playing = true;
        if (track.onlineId != null) _retriedOnlineIds.remove(track.onlineId);
        _persistCurrentQueue();
      } on PlayerException {
        playing = await _recoverFromLoadFailure(idx);
      } on PlayerInterruptedException {
        // Superseded by a recovery/new load: use that result.
        playing = await (_recoveryInFlight ?? Future.value(false));
      } catch (e) {
        debugPrint('AudioPlayerService: failed to play hydrated stream: $e');
        track.resolutionError = 'Failed to load audio stream. Tap Retry.';
        _scheduleErrorAutoRetry(track);
      }
      notifyListeners();

      // Only start auto-next if this track really started (don't chain
      // more 403s when the seed track itself failed to play).
      if (playing && track.onlineId != null && track.onlineId!.isNotEmpty) {
        startAutoNextForOnlineTrack(
          seedTrackId: track.onlineId!,
          title: track.title,
          artist: track.artist,
        );
      }
    }
  }

  /// True only for the friendly cool-period wording. The break UI must
  /// show ONLY while a real stream failure's cooldown is still running;
  /// once it expires the wording is stale and must never linger (e.g.
  /// last night's break still showing next morning on app open).
  static bool isCoolPeriodError(String? error) =>
      error?.contains('short break') ?? false;

  /// Clears expired cool-period ("Taking a break") errors from the
  /// queue. No-op while a cooldown is genuinely still running, unless
  /// [force] (fresh app session / restored queue: no stream was even
  /// attempted, so no break may show). Returns true if anything changed.
  bool clearStaleCoolPeriodErrors({bool force = false}) {
    if (!force && YoutubeService.instance.botCooldownRemaining != null) {
      return false;
    }
    var changed = false;
    for (final track in currentPlaylist) {
      if (isCoolPeriodError(track.resolutionError)) {
        track.resolutionError = null;
        changed = true;
      }
    }
    if (changed) {
      _coolPeriodRetryTimer?.cancel();
      _coolPeriodRetryTimer = null;
      _coolPeriodAutoRetries = 0;
      _coolPeriodRetryTrackId = null;
      notifyListeners();
    }
    return changed;
  }

  /// Marks the current pending online track as failed to resolve so the UI can show an error.
  void markPendingTrackFailed(String error) {
    final idx = _resolvingTrackIndex ?? 0;
    if (idx >= 0 && idx < currentPlaylist.length) {
      final track = currentPlaylist[idx];
      track.isResolving = false;
      // A break message is only valid while its cooldown is actually
      // running. If it already expired, showing "Taking a break" would
      // be the stale bug — but the load DID fail, so keep a plain
      // stream error: the player shows Retry in place of Play and an
      // auto-retry is scheduled below.
      track.resolutionError =
          (isCoolPeriodError(error) &&
                  YoutubeService.instance.botCooldownRemaining == null)
              ? 'Stream error. Tap Retry.'
              : error;
      notifyListeners();
      if (YoutubeService.instance.botCooldownRemaining != null) {
        _scheduleCoolPeriodRetry(track);
      } else {
        _scheduleErrorAutoRetry(track);
      }
    }
  }

  /// Backoff before each automatic reload after a load error (network
  /// or otherwise): attempt 0 → 5s, 1 → 15s, 2 → 30s, then stop and
  /// leave the manual Retry button. Paced, never a hammer loop.
  static Duration? errorAutoRetryDelay(int attempt) => switch (attempt) {
        0 => const Duration(seconds: 5),
        1 => const Duration(seconds: 15),
        2 => const Duration(seconds: 30),
        _ => null,
      };

  /// After a load error, automatically reload the same track a few
  /// times with backoff (e.g. net drops for a moment and comes back).
  /// Only while that track is still current and nothing is playing —
  /// never hijack whatever the user started meanwhile. Bot cooldown
  /// errors keep their own cool-period schedule instead.
  void _scheduleErrorAutoRetry(Track track) {
    if (track.onlineId == null || track.onlineId!.isEmpty) return;
    if (track.resolutionError == null) return;
    if (YoutubeService.instance.botCooldownRemaining != null) return;
    if (_errorRetryTrackId != track.onlineId) {
      _errorRetryTrackId = track.onlineId;
      _errorAutoRetries = 0;
    }
    final delay = errorAutoRetryDelay(_errorAutoRetries);
    _errorRetryTimer?.cancel();
    if (delay == null) {
      debugPrint('AudioPlayerService: auto-retry exhausted for '
          '${track.onlineId}, manual Retry stays');
      return;
    }
    debugPrint('AudioPlayerService: load error, auto-retry '
        '${_errorAutoRetries + 1} in ${delay.inSeconds}s for '
        '${track.onlineId}');
    _errorRetryTimer = Timer(delay, () {
      final idx = currentPlaylist.indexOf(track);
      if (idx < 0 || player.playing || track.isResolving) return;
      if (track.resolutionError == null) return;
      // User moved on to another track; don't interrupt it.
      if (_resolvingTrackIndex != idx &&
          player.currentIndex != null &&
          player.currentIndex != idx) {
        return;
      }
      _errorAutoRetries++;
      retryCurrentTrack(manual: false);
    });
  }

  void _cancelErrorAutoRetry({bool resetCount = false}) {
    _errorRetryTimer?.cancel();
    _errorRetryTimer = null;
    if (resetCount) {
      _errorAutoRetries = 0;
      _errorRetryTrackId = null;
    }
  }

  /// Reloads the current online track after a load error — wired to
  /// the Retry button that replaces Play on the player, and to the
  /// auto-retry timer. During a bot cooldown it does NOT hit the
  /// network (that deepens the flag); the cool-period auto-retry
  /// already resumes the track when the break ends. Returns false
  /// when no reload was attempted.
  Future<bool> retryCurrentTrack({bool manual = true}) async {
    final track = currentTrack;
    if (track == null ||
        track.onlineId == null ||
        track.onlineId!.isEmpty ||
        track.isResolving ||
        player.playing) {
      return false;
    }
    final idx = currentPlaylist.indexOf(track);
    if (idx < 0) return false;
    if (YoutubeService.instance.botCooldownRemaining != null) {
      _scheduleCoolPeriodRetry(track);
      return false;
    }
    _cancelErrorAutoRetry(resetCount: manual);
    if (manual) _errorRetryTrackId = track.onlineId;
    track.isResolving = true;
    track.resolutionError = null;
    _resolvingTrackIndex = idx;
    notifyListeners();
    try {
      final url =
          await YoutubeService.instance.getAudioStreamUrl(track.onlineId!);
      if (url != null && url.isNotEmpty) {
        _cancelErrorAutoRetry(resetCount: true);
        await hydratePendingTrack(url);
      } else {
        markPendingTrackFailed(
            YoutubeService.instance.lastStreamFailureMessage ??
                'Could not stream this track. Tap Retry.');
      }
    } catch (e) {
      debugPrint('AudioPlayerService: retry resolve failed: $e');
      markPendingTrackFailed(
          'Failed to load stream. Check your connection and retry.');
    }
    return true;
  }

  /// Cool period (YouTube temporarily limiting this connection): instead
  /// of leaving a stream error, wait out the break and retry the same
  /// track once automatically. One calm attempt per cool period, max 3,
  /// and only if that track is still the current one \u2014 never hijack
  /// whatever the user started playing meanwhile (e.g. offline songs).
  void _scheduleCoolPeriodRetry(Track track) {
    final remaining = YoutubeService.instance.botCooldownRemaining;
    if (remaining == null) {
      // No active cooldown: any break wording on the queue is stale.
      clearStaleCoolPeriodErrors();
      return;
    }
    if (_coolPeriodRetryTrackId != track.onlineId) {
      _coolPeriodRetryTrackId = track.onlineId;
      _coolPeriodAutoRetries = 0;
    }
    // Even when auto-retries are exhausted (or the track has no online
    // id) the expiry timer must still run, otherwise the break message
    // stays on the track forever after the cooldown ends.
    final canRetry = track.onlineId != null && _coolPeriodAutoRetries < 3;
    _coolPeriodRetryTimer?.cancel();
    debugPrint('AudioPlayerService: cool period ${remaining.inSeconds}s, '
        '${canRetry ? 'auto-retry' : 'expiry-clear'} scheduled for '
        '${track.onlineId}');
    _coolPeriodRetryTimer =
        Timer(remaining + const Duration(seconds: 5), () async {
      // Cooldown got extended by a newer flag: wait for the new expiry.
      if (YoutubeService.instance.botCooldownRemaining != null) {
        _scheduleCoolPeriodRetry(track);
        return;
      }
      final idx = currentPlaylist.indexOf(track);
      if (!canRetry || idx < 0 || player.playing) {
        if (idx >= 0 &&
            !player.playing &&
            (_resolvingTrackIndex == idx ||
                player.currentIndex == null ||
                player.currentIndex == idx)) {
          // Break over, auto-retries done, track still current and
          // silent: drop the break wording but keep a plain stream
          // error so the player shows Retry instead of a dead Play.
          track.resolutionError = 'Stream error. Tap Retry.';
          notifyListeners();
        } else {
          // Track gone, or user is playing something else: clear the
          // stale break wording instead of leaving it on screen.
          clearStaleCoolPeriodErrors();
        }
        return;
      }
      // User moved on to something else; don't interrupt it, and don't
      // leave last night's break wording on the abandoned track.
      if (_resolvingTrackIndex != idx &&
          player.currentIndex != null &&
          player.currentIndex != idx) {
        clearStaleCoolPeriodErrors();
        return;
      }
      _coolPeriodAutoRetries++;
      track.isResolving = true;
      track.resolutionError = null;
      _resolvingTrackIndex = idx;
      notifyListeners();
      final url =
          await YoutubeService.instance.getAudioStreamUrl(track.onlineId!);
      if (url != null && url.isNotEmpty) {
        _coolPeriodAutoRetries = 0;
        await hydratePendingTrack(url);
      } else {
        markPendingTrackFailed(
            YoutubeService.instance.lastStreamFailureMessage ??
                'Could not stream this track. Please try another track.');
      }
    });
  }

  /// Centralized Bluetooth-safe playback initiator.
  /// Strictly queries verified Music tracks only and loads them into player.
  Future<void> playMusicOnly({int initialIndex = 0}) async {
    final musicTracks = await AudioRepository.instance.getMusicOnlyTracks();
    if (musicTracks.isEmpty) return;
    final safeIndex = initialIndex.clamp(0, musicTracks.length - 1);
    await loadPlaylist(musicTracks, safeIndex);
  }

  /// Skips to the next track in the playlist.
  Future<void> skipToNext() async {
    try {
      if (player.hasNext) {
        await player.seekToNext();
      } else if (_isAutoNextEnabled) {
        await _handleAutoNextAtEnd();
      }
    } catch (e) {
      debugPrint('AudioPlayerService: Error in skipToNext: $e');
    }
  }

  /// Skips to the previous track in the playlist.
  Future<void> skipToPrevious() async {
    try {
      if (player.hasPrevious) {
        await player.seekToPrevious();
      } else {
        await player.seek(Duration.zero);
      }
    } catch (e) {
      debugPrint('AudioPlayerService: Error in skipToPrevious: $e');
    }
  }

  /// Skips directly to a specific item index in the current queue.
  Future<void> skipToQueueItem(int index) async {
    if (index >= 0 && index < currentPlaylist.length) {
      await player.seek(Duration.zero, index: index);
    }
  }

  /// Persists active playlist, index, and playback position to SQLite.
  Future<void> _persistCurrentQueue() async {
    try {
      if (currentPlaylist.isNotEmpty && player.currentIndex != null) {
        await AudioRepository.instance.saveQueue(
          tracks: currentPlaylist,
          currentIndex: player.currentIndex!,
          positionMs: player.position.inMilliseconds,
        );
      }
    } catch (e) {
      debugPrint('AudioPlayerService: Error persisting queue: $e');
    }
  }

  /// Restores persisted queue from previous app session.
  Future<void> restorePersistedQueue() async {
    try {
      final saved = await AudioRepository.instance.loadQueue();
      if (saved != null && saved.tracks.isNotEmpty) {
        // Red-team defense: enforce music-only on loaded queue
        final safeTracks = saved.tracks.where((t) => t.isMusic).toList();
        if (safeTracks.isEmpty) return;

        // Fresh session: nothing has been streamed yet, so any
        // resolution state is stale by definition and must not show.
        for (final t in safeTracks) {
          t.isResolving = false;
          t.resolutionError = null;
        }
        currentPlaylist = List.from(safeTracks);
        final safeIndex = saved.currentIndex.clamp(0, currentPlaylist.length - 1);
        final audioSources = currentPlaylist.map(_createAudioSource).toList();
        // ignore: deprecated_member_use
        _playlistSource = ConcatenatingAudioSource(children: audioSources);
        await player.setAudioSource(
          _playlistSource!,
          initialIndex: safeIndex,
          initialPosition: Duration(milliseconds: saved.positionMs),
        );
        notifyListeners();
      }
    } catch (e) {
      debugPrint('AudioPlayerService: Error restoring queue: $e');
    }
  }

  /// Feeds the finished/skipped previous track into the taste profile.
  /// Fire-and-forget: learning must never block playback or UI.
  void _recordTasteForPrevious({Track? nextTrack, bool completed = false}) {
    final prev = _tastePrevTrack;
    if (prev != null && prev.title.isNotEmpty) {
      final durSec = _tasteLastDuration?.inSeconds ??
          ((prev.duration ?? 0) > 10000
              ? (prev.duration! ~/ 1000)
              : (prev.duration ?? 0));
      final listened = _tasteTrackStartedAt == null
          ? _tasteLastPosition.inSeconds
          : DateTime.now().difference(_tasteTrackStartedAt!).inSeconds;
      final completion = completed
          ? 1.0
          : (durSec > 0
              ? (_tasteLastPosition.inSeconds / durSec).clamp(0.0, 1.0)
              : 0.0);
      final isRepeat = nextTrack != null &&
          ((prev.id != null && prev.id == nextTrack.id) ||
              (prev.onlineId != null && prev.onlineId == nextTrack.onlineId) ||
              (prev.title == nextTrack.title && prev.artist == nextTrack.artist));
      unawaited(TasteProfileService.instance.recordTrackPlay(
        prev,
        completion: completion.toDouble(),
        listenedSeconds: listened,
        isRepeat: isRepeat,
      ));
    }
    _tastePrevTrack = nextTrack;
    _tasteLastPosition = Duration.zero;
    _tasteLastDuration = null;
    _tasteTrackStartedAt = DateTime.now();
  }

  /// Toggles favorite state with cross-instance synchronization and database persistence.
  Future<void> toggleFavorite(Track track) async {
    final newFav = !track.isFavorite;
    track.isFavorite = newFav;

    final cur = currentTrack;
    if ((cur?.id != null && cur!.id == track.id) ||
        (cur?.onlineId != null && cur!.onlineId == track.onlineId)) {
      cur.isFavorite = newFav;
    }

    for (final t in currentPlaylist) {
      if ((t.id != null && t.id == track.id) ||
          (t.onlineId != null && t.onlineId == track.onlineId)) {
        t.isFavorite = newFav;
      }
    }

    await AudioRepository.instance.toggleFavoriteTrack(track, newFav);
    unawaited(TasteProfileService.instance.recordFavorite(
      title: track.title,
      artist: track.artist,
      genre: track.genre,
      isFavorite: newFav,
    ));
    notifyListeners();
  }

  // ───────────────────────── QUEUE HARDENING (P4.2) ─────────────────────────

  /// Adds a verified music track to the end of the active playback queue.
  Future<bool> addToQueue(Track track,
      {bool dedupeSameSong = false}) async {
    if (!track.isMusic) {
      debugPrint('AudioPlayerService: Rejected non-music track from playback queue: ${track.title}');
      return false;
    }
    // Auto-queue paths (auto-next, mixes, widget suggestions) must
    // never queue the same song again under a different channel /
    // upload title. Explicit user "Add to queue" stays allowed.
    if (dedupeSameSong) await _ensurePlayedHistoryLoaded();
    if (dedupeSameSong && wasPlayedOnline(track.onlineId, track.title, track.artist)) {
      debugPrint(
          'AudioPlayerService: Skipped already-played queue song: ${track.title}');
      return false;
    }
    if (dedupeSameSong &&
        currentPlaylist.any((t) =>
            (track.onlineId != null &&
                track.onlineId!.isNotEmpty &&
                t.onlineId == track.onlineId) ||
            isSameSongTitle(track.title, t.title,
                artistA: track.artist, artistB: t.artist))) {
      debugPrint(
          'AudioPlayerService: Skipped same-song queue duplicate: ${track.title}');
      return false;
    }
    currentPlaylist.add(track);
    if (_playlistSource != null) {
      try {
        await _playlistSource!.add(_createAudioSource(track));
      } catch (e) {
        debugPrint('AudioPlayerService: Error adding to playlistSource: $e');
      }
    }
    await _persistCurrentQueue();
    notifyListeners();
    return true;
  }

  /// Queues a whole online mix (up to ~49 tracks) as visible
  /// placeholders, then resolves streams paced one at a time
  /// (8s apart, background) so the queue shows the full 50-song
  /// mix without a resolve burst. Already-played songs and
  /// same-song variants are skipped by addToQueue dedupe.
  Future<void> queueOnlineMixTracks(
      List<OnlineSearchResult> items) async {
    final placeholders = <Track>[];
    for (final item in items) {
      final track = Track(
        onlineId: item.id,
        title: item.title,
        artist: item.artist,
        album: item.album,
        artUrl: item.thumbnailUrl ?? '',
        isMusic: true,
        isResolving: true,
      );
      if (await addToQueue(track, dedupeSameSong: true)) {
        _queuedOnlineIds.add(item.id);
        placeholders.add(track);
      }
    }
    debugPrint(
        'AudioPlayerService: mix queued (${placeholders.length} tracks), resolving paced...');
    for (final track in placeholders) {
      // User moved on / queue cleared: stop resolving this mix.
      if (!currentPlaylist.contains(track)) break;
      if (track.filePath != null && track.filePath!.startsWith('http')) {
        continue;
      }
      // Cool period: do not hammer; placeholders resolve on reach
      // via load-failure recovery / Retry.
      if (YoutubeService.instance.botCooldownRemaining != null) break;
      try {
        final streamUrl = await YoutubeService.instance
            .getAudioStreamUrl(track.onlineId!, background: true);
        final idx = currentPlaylist.indexOf(track);
        if (streamUrl != null && streamUrl.isNotEmpty && idx >= 0) {
          track.filePath = streamUrl;
          track.isResolving = false;
          if (_playlistSource != null && idx < _playlistSource!.length) {
            try {
              await _playlistSource!.removeAt(idx);
              await _playlistSource!.insert(idx, _createAudioSource(track));
            } catch (_) {}
          }
          notifyListeners();
        }
      } catch (_) {}
      await Future.delayed(const Duration(seconds: 8));
    }
  }

  /// Inserts a verified music track as the next item to play in the active queue.
  Future<bool> insertNext(Track track) async {
    if (!track.isMusic) {
      debugPrint('AudioPlayerService: Rejected non-music track from playback queue: ${track.title}');
      return false;
    }
    final curIdx = player.currentIndex ?? (currentPlaylist.isNotEmpty ? 0 : -1);
    final insertIdx = (curIdx >= 0 && curIdx < currentPlaylist.length) ? curIdx + 1 : currentPlaylist.length;

    currentPlaylist.insert(insertIdx, track);
    if (_playlistSource != null) {
      try {
        final sourceIdx = insertIdx.clamp(0, _playlistSource!.length);
        await _playlistSource!.insert(sourceIdx, _createAudioSource(track));
      } catch (e) {
        debugPrint('AudioPlayerService: Error inserting into playlistSource: $e');
      }
    }
    await _persistCurrentQueue();
    notifyListeners();
    return true;
  }

  /// Removes an item at [index] from the active playback queue.
  Future<void> removeFromQueue(int index) async {
    if (index < 0 || index >= currentPlaylist.length) return;
    if (currentPlaylist.length <= 1) {
      await player.stop();
      currentPlaylist.clear();
      await _persistCurrentQueue();
      notifyListeners();
      return;
    }

    currentPlaylist.removeAt(index);
    if (_playlistSource != null && index < _playlistSource!.length) {
      try {
        await _playlistSource!.removeAt(index);
      } catch (e) {
        debugPrint('AudioPlayerService: Error removing from playlistSource: $e');
      }
    }
    await _persistCurrentQueue();
    notifyListeners();
  }

  /// Reorders an item in the active playback queue from [oldIndex] to [newIndex].
  Future<void> reorderQueue(int oldIndex, int newIndex) async {
    if (oldIndex < 0 || oldIndex >= currentPlaylist.length) return;
    if (newIndex < 0 || newIndex >= currentPlaylist.length) return;

    final item = currentPlaylist.removeAt(oldIndex);
    currentPlaylist.insert(newIndex, item);

    if (_playlistSource != null &&
        oldIndex < _playlistSource!.length &&
        newIndex < _playlistSource!.length) {
      try {
        await _playlistSource!.move(oldIndex, newIndex);
      } catch (e) {
        debugPrint('AudioPlayerService: Error moving in playlistSource: $e');
      }
    }
    await _persistCurrentQueue();
    notifyListeners();
  }

  /// Clears the playback queue except for currently playing track, or all if stopped.
  Future<void> clearQueue() async {
    final cur = currentTrack;
    if (cur != null) {
      currentPlaylist = [cur];
      final audioSources = [_createAudioSource(cur)];
      // ignore: deprecated_member_use
      _playlistSource = ConcatenatingAudioSource(children: audioSources);
      try {
        await player.setAudioSource(_playlistSource!, initialIndex: 0);
      } catch (e) {
        debugPrint('AudioPlayerService: Error setting audioSource in clearQueue: $e');
      }
      if (_isAutoNextEnabled && cur.onlineId != null) {
        _queuedOnlineIds.clear();
        _queuedOnlineIds.add(cur.onlineId!);
        _checkAndReplenishAutoNext();
      }
    } else {
      stopAutoNext();
      await player.stop();
      currentPlaylist.clear();
      _playlistSource = null;
    }
    await _persistCurrentQueue();
    notifyListeners();
  }


  /// Completely stops playback, clears the queue, releases the audio session,
  /// stops the Android foreground service, and dismisses the media notification.
  Future<void> stopAndReset() async {
    stopAutoNext();
    _cancelErrorAutoRetry(resetCount: true);
    currentPlaylist.clear();
    testTrackOverride = null;
    _resolvingTrackIndex = null;
    _playlistSource = null;
    hasUserStartedPlayback = false;
    // Notify NOW, before the async teardown: currentTrack is already
    // null, so mini-player/bubble unmount in this frame instead of
    // reappearing while player.stop() is still in flight.
    notifyListeners();
    try {
      await player.stop();
      // Detach source so currentIndex becomes null → currentTrack == null
      // ignore: deprecated_member_use
      await player.setAudioSource(ConcatenatingAudioSource(children: []));
    } catch (e) {
      debugPrint('AudioPlayerService: Error stopping player in stopAndReset: $e');
    }
    try {
      await _audioHandler?.stop();
    } catch (e) {
      debugPrint('AudioPlayerService: Error stopping audioHandler: $e');
    }
    notifyListeners();
    await _persistCurrentQueue();
  }

  /// Explicit stop action wired to player controls and lifecycle events.
  Future<void> stopPlayback() => stopAndReset();


  /// Reorders queue item handling Flutter's ReorderableListView index shift.
  Future<void> reorderQueueItem(int oldIndex, int newIndex) async {
    int target = newIndex;
    if (oldIndex < newIndex) {
      target = newIndex - 1;
    }
    await reorderQueue(oldIndex, target);
  }

  /// Toggles shuffle mode on the underlying audio player.
  Future<void> toggleShuffle() async {
    final next = !player.shuffleModeEnabled;
    await player.setShuffleModeEnabled(next);
    notifyListeners();
  }

  /// Cycles loop mode: off -> all -> one -> off.
  Future<void> cycleLoopMode() async {
    final current = player.loopMode;
    final next = switch (current) {
      LoopMode.off => LoopMode.all,
      LoopMode.all => LoopMode.one,
      LoopMode.one => LoopMode.off,
    };
    await player.setLoopMode(next);
    notifyListeners();
  }

  /// Shares one in-flight recovery between the playbackEventStream error
  /// listener and the `on PlayerException` handlers (they fire for the same
  /// error, and two parallel setAudioSource calls interrupt each other).
  /// Returns true only if the failed track was re-loaded with a fallback URL.
  Future<bool> _recoverFromLoadFailure(int failedIndex) {
    final inFlight = _recoveryInFlight;
    if (inFlight != null) return inFlight;
    final f = _doRecoverFromLoadFailure(failedIndex).whenComplete(() {
      _recoveryInFlight = null;
    });
    _recoveryInFlight = f;
    return f;
  }

  Future<bool> _doRecoverFromLoadFailure(int failedIndex) async {
    final resumePos = player.position;
    if (failedIndex >= 0 && failedIndex < currentPlaylist.length) {
      final failedTrack = currentPlaylist[failedIndex];
      final onlineId = failedTrack.onlineId;
      final isOnline = onlineId != null ||
          (failedTrack.filePath != null &&
              failedTrack.filePath!.startsWith('http'));
      if (isOnline &&
          onlineId != null &&
          onlineId.isNotEmpty &&
          !_retriedOnlineIds.contains(onlineId)) {
        _retriedOnlineIds.add(onlineId);
        debugPrint(
            'AudioPlayerService: ExoPlayer load failed for $onlineId, retrying once with fallback stream...');
        final fallbackUrl = await YoutubeService.instance
            .resolveAudioStreamFallback(onlineId,
                failedUrl: failedTrack.filePath);
        if (fallbackUrl != null && fallbackUrl.isNotEmpty) {
          failedTrack.filePath = fallbackUrl;
          failedTrack.resolutionError = null;
          final audioSources = currentPlaylist.map(_createAudioSource).toList();
          // ignore: deprecated_member_use
          _playlistSource = ConcatenatingAudioSource(children: audioSources);
          try {
            await player.setAudioSource(_playlistSource!,
                initialIndex: failedIndex, initialPosition: resumePos);
            player.play();
            notifyListeners();
            return true;
          } catch (e) {
            debugPrint(
                'AudioPlayerService: Fallback stream also failed for $onlineId: $e');
          }
        }
      }
      if (isOnline && currentPlaylist.length == 1) {
        failedTrack.isResolving = false;
        final remaining = YoutubeService.instance.botCooldownRemaining;
        failedTrack.resolutionError = remaining != null
            ? YoutubeService.coolPeriodMessage(remaining)
            : 'Stream failed to play (403 or network error). Tap Retry.';
        notifyListeners();
        if (remaining != null) {
          _scheduleCoolPeriodRetry(failedTrack);
        } else {
          _scheduleErrorAutoRetry(failedTrack);
        }
        return false;
      }
    }
    if (_playlistSource == null) return false;
    // Try at most one next track to avoid cascading 403/timeout loops across
    // the entire queue.
    final nextIdx = failedIndex + 1;
    if (nextIdx < currentPlaylist.length) {
      try {
        await player.seek(Duration.zero, index: nextIdx);
        await player.play();
      } catch (_) {
        if (failedIndex >= 0 && failedIndex < currentPlaylist.length) {
          currentPlaylist[failedIndex].resolutionError =
              'Unable to play stream.';
          notifyListeners();
        }
      }
    }
    return false;
  }

  AudioSource _createAudioSource(Track track) {
    final isOnline = track.filePath != null && track.filePath!.startsWith('http');
    if (isOnline) {
      final url = track.filePath!;
      final headers = YoutubeService.instance.headersForUrl(url);
      final host = Uri.tryParse(url)?.host ?? '';
      if (host.contains('googlevideo.com')) {
        // ExoPlayer's own open-ended `Range: bytes=0-` request gets 403 from
        // googlevideo even though the URL passes our bounded-range probe, so
        // fetch through Dart in bounded chunks instead.
        return YoutubeStreamAudioSource(url: url, headers: headers, tag: track);
      }
      return AudioSource.uri(
        Uri.parse(url),
        headers: headers,
        tag: track,
      );
    }
    return AudioSource.uri(
      Uri.file(track.filePath ?? ''),
      tag: track,
    );
  }

  // ───────────────────────── A-B Repeat methods ─────────────────────────
  void setAbPointA(Duration pos) {
    abPointA = pos;
    // We intentionally DO NOT clear abPointB here, so both markers can coexist.
    _abRepeatStreamCtrl.add(null);
  }

  void setAbPointB(Duration pos) {
    abPointB = pos;
    _abRepeatStreamCtrl.add(null);
  }

  void clearAbRepeat() {
    abPointA = null;
    abPointB = null;
    _abSeekInFlight = false;
    _abRepeatStreamCtrl.add(null);
  }

  // ───────────────────────── Sleep Timer ─────────────────────────
  // Persisted (end time / end-of-song mode) so the timer survives an
  // app restart instead of silently resetting to Off. The remaining
  // time is also readable synchronously: the broadcast stream alone
  // has no replay, so a reopened menu used to show "Off" selected
  // while a timer was actually running.
  static const _sleepEndKey = 'sm_sleep_end_ms';
  static const _sleepEndOfSongKey = 'sm_sleep_end_of_song';
  static const _sleepSetKey = 'sm_sleep_set_min';

  /// Current sleep-timer state for UI initial values:
  /// null = off, -1s = end of current song, else time remaining.
  /// The duration the user originally picked (e.g. exactly 30 min),
  /// so a reopened menu can mark that option selected even though
  /// the remaining time has ticked below it (29:59 != 30).
  Duration? get sleepTimerSetDuration =>
      _sleepEndOfSong ? const Duration(seconds: -1) : _sleepSetDuration;

  Duration? get sleepTimerRemaining {
    if (_sleepEndOfSong) return const Duration(seconds: -1);
    final end = _sleepEndTime;
    if (end == null) return null;
    final remaining = end.difference(DateTime.now());
    return remaining.isNegative ? Duration.zero : remaining;
  }

  Future<void> _persistSleepTimer() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_sleepEndOfSong) {
        await prefs.setBool(_sleepEndOfSongKey, true);
        await prefs.remove(_sleepEndKey);
      } else if (_sleepEndTime != null) {
        await prefs.setBool(_sleepEndOfSongKey, false);
        await prefs.setInt(_sleepSetKey, _sleepSetDuration?.inMinutes ?? 0);
        await prefs.setInt(
            _sleepEndKey, _sleepEndTime!.millisecondsSinceEpoch);
      } else {
        await prefs.remove(_sleepEndKey);
        await prefs.remove(_sleepEndOfSongKey);
        await prefs.remove(_sleepSetKey);
      }
    } catch (_) {}
  }

  /// Restore a persisted sleep timer after app start. An end time
  /// that already passed while the app was dead is cleared, not
  /// fired (nothing is playing yet anyway).
  Future<void> restoreSleepTimer() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_sleepEndOfSongKey) == true) {
        setSleepTimerToEndOfSong();
        return;
      }
      final endMs = prefs.getInt(_sleepEndKey);
      if (endMs == null) return;
      final remaining =
          DateTime.fromMillisecondsSinceEpoch(endMs).difference(DateTime.now());
      if (remaining.inSeconds <= 0) {
        await prefs.remove(_sleepEndKey);
        return;
      }
      final setMin = prefs.getInt(_sleepSetKey) ?? 0;
      setSleepTimer(remaining,
          setDuration: setMin > 0 ? Duration(minutes: setMin) : null);
    } catch (_) {}
  }

  void _cancelSleepInternals() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    // The end-of-song subscription MUST be cancelled too: it used to
    // leak, so turning the timer Off (or picking minutes) still
    // paused playback when the song ended.
    _sleepEndSub?.cancel();
    _sleepEndSub = null;
    _sleepEndOfSong = false;
    _sleepEndTime = null;
    _sleepSetDuration = null;
  }

  void setSleepTimer(Duration duration, {Duration? setDuration}) {
    _cancelSleepInternals();
    if (duration.inSeconds <= 0) {
      _sleepTimerStreamCtrl.add(null);
      unawaited(_persistSleepTimer());
      return;
    }
    _sleepEndTime = DateTime.now().add(duration);
    _sleepSetDuration = setDuration ?? duration;
    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      final end = _sleepEndTime;
      if (end == null) return;
      final now = DateTime.now();
      if (now.isAfter(end)) {
        player.pause();
        cancelSleepTimer();
      } else {
        _sleepTimerStreamCtrl.add(end.difference(now));
      }
    });
    _sleepTimerStreamCtrl.add(duration);
    unawaited(_persistSleepTimer());
  }

  void cancelSleepTimer() {
    _cancelSleepInternals();
    _sleepTimerStreamCtrl.add(null);
    unawaited(_persistSleepTimer());
  }

  void setSleepTimerToEndOfSong() {
    _cancelSleepInternals();
    _sleepEndOfSong = true;
    _sleepTimerStreamCtrl.add(const Duration(seconds: -1));
    _sleepEndSub = player.processingStateStream.listen((state) {
      if (state == ProcessingState.completed) {
        player.pause();
        cancelSleepTimer();
      }
    });
    unawaited(_persistSleepTimer());
  }

  @override
  void dispose() {
    _cancelSleepInternals();
    _sleepTimerStreamCtrl.close();
    _abRepeatStreamCtrl.close();
    _audioBoostStreamCtrl.close();
    _deviceVolumeStreamCtrl.close();
    FlutterVolumeController.removeListener();
    EqualizerService.instance.release();
    player.dispose();
    super.dispose();
  }
}