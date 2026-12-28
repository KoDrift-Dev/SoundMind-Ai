// home_screen.dart — 100% redesigned UI (logic preserved)
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/constants/app_strings.dart';
import '../core/constants/app_typography.dart';
import '../core/theme/section_accents.dart';
import '../core/helpers/greeting_helper.dart';
import '../core/helpers/track_collection_helper.dart';

import '../models/track.dart';
import '../repositories/audio_repository.dart';
import '../services/local_recommendation_service.dart';
import '../services/audio_scanner_service.dart';
import '../services/notification_service.dart';
import '../services/user_preferences_service.dart';
import '../widgets/track_artwork.dart';
import '../widgets/premium_pill.dart';
import '../widgets/skeleton_loading.dart';
import '../online/models/online_search_result.dart';
import '../services/youtube_service.dart';
import '../services/online_playback_helper.dart';
import '../services/queue_mix.dart';
import '../services/audio_player_service.dart';
import '../services/taste_profile_service.dart';
import '../services/feed_mix.dart';
import '../services/hidden_tracks_service.dart';
import '../utils/duration_formatter.dart';
import '../widgets/online_section_error_widget.dart';
import '../widgets/track_action_menu.dart';
import '../widgets/audio_permission_flow.dart';
import '../core/widgets/user_avatar.dart';
import '../core/widgets/section_header.dart';
import '../widgets/avatar_picker_sheet.dart';
import 'search_screen.dart';

enum CollectionSort { alphabetical, trackCount, duration, recentlyAdded }

// ─────────────────────────── Home Feed Item (Local / Online) ───────────────────────────

class _HomeFeedItem {
  final Track? localTrack;
  final OnlineSearchResult? onlineTrack;
  final bool isOnline;

  const _HomeFeedItem.local(Track track)
      : localTrack = track,
        onlineTrack = null,
        isOnline = false;

  const _HomeFeedItem.online(OnlineSearchResult track)
      : localTrack = null,
        onlineTrack = track,
        isOnline = true;

  String get title => isOnline ? (onlineTrack?.title ?? '') : (localTrack?.title ?? '');
  String get artist => isOnline ? (onlineTrack?.artist ?? '') : (localTrack?.artist ?? '');
  String? get thumbnailUrl => isOnline ? onlineTrack?.thumbnailUrl : localTrack?.artUrl;
  String get id => isOnline ? (onlineTrack?.id ?? '') : (localTrack?.filePath ?? '');

  String get uniqueKey => isOnline
      ? 'online_${onlineTrack?.id ?? ''}'
      : 'local_${localTrack?.filePath ?? localTrack?.id?.toString() ?? localTrack?.title ?? ''}';

  String get formattedDuration {
    if (isOnline) {
      final d = onlineTrack?.duration;
      return (d != null && d.isNotEmpty) ? formatDurationString(d) : 'Online';
    } else {
      return formatDurationMs(localTrack?.duration);
    }
  }
}

String _trackUniqueKey(Track t) =>
    'local_${t.filePath ?? t.id?.toString() ?? t.title}';

String _onlineUniqueKey(OnlineSearchResult o) => 'online_${o.id}';

/// Offline source tag colour — purple, as it was before (user
/// 27 Dec: black/white badge, "purple color mai waisa kro").
const Color _offlineTagPurple = Color(0xFF8B5CF6);

/// Online cloud tag colour — sky blue, clearly different from the
/// offline purple tag (user 28 Dec: online cloud tag ka color
/// offline ke tag se alag karo; both were purple shades before).
const Color _onlineCloudTag = Color(0xFF38BDF8);
const Color _onlineCloudTagIcon = Color(0xFF7DD3FC);

/// Per-section icon themes (user 28 Dec: trending/popular/mixes har
/// section ka different color theme). Deep muted tones, one per
/// section, applied to the section icon + its action pill only.
const Color _sectionForYou = Color(0xFF8B5CF6);
const Color _sectionTrending = Color(0xFFF97316);
const Color _sectionPopular = Color(0xFFEC4899);
const Color _sectionNewReleases = Color(0xFF14B8A6);
const Color _sectionJumpBack = Color(0xFFF59E0B);
const Color _sectionYourMusic = Color(0xFF22C55E);
const Color _sectionBecause = Color(0xFFF43F5E);
const Color _sectionTopGenre = Color(0xFFEAB308);
const Color _sectionRecordings = Color(0xFF64748B);
const Color _sectionMoreForYou = Color(0xFF6366F1);
const Color _sectionMixes = Color(0xFFD946EF);
const Color _sectionSingles = Color(0xFF0EA5E9);

/// Deduplicated interleaved section builder.
/// Respects [alreadyShown] to guarantee zero duplicate songs across For You sections,
/// while maintaining strict fallback backfilling so sections are never noticeably empty.
List<_HomeFeedItem> _buildDeduplicatedSection({
  required List<Track> localPool,
  required List<OnlineSearchResult> onlinePool,
  required Set<String> alreadyShown,
  required int targetCount,
  required int minCount,
}) {
  final unshownLocal = localPool
      .where((t) => !alreadyShown.contains(_trackUniqueKey(t)))
      .toList();
  final unshownOnline = onlinePool
      .where((o) => !alreadyShown.contains(_onlineUniqueKey(o)))
      .toList();

  int localNeeded = (targetCount / 2).ceil();
  int onlineNeeded = targetCount - localNeeded;

  List<Track> selectedLocal = unshownLocal.take(localNeeded).toList();
  List<OnlineSearchResult> selectedOnline = unshownOnline.take(onlineNeeded).toList();

  // If one source is short, backfill from other unshown source
  int currentTotal = selectedLocal.length + selectedOnline.length;
  if (currentTotal < targetCount) {
    if (selectedLocal.length < localNeeded) {
      final remainingOnline = unshownOnline.skip(selectedOnline.length).toList();
      final neededMore = targetCount - currentTotal;
      selectedOnline.addAll(remainingOnline.take(neededMore));
    } else if (selectedOnline.length < onlineNeeded) {
      final remainingLocal = unshownLocal.skip(selectedLocal.length).toList();
      final neededMore = targetCount - currentTotal;
      selectedLocal.addAll(remainingLocal.take(neededMore));
    }
  }

  // If still below minCount because pools were exhausted, backfill distinct candidates from source pool
  currentTotal = selectedLocal.length + selectedOnline.length;
  if (currentTotal < minCount) {
    for (final o in onlinePool) {
      if (currentTotal >= minCount) break;
      if (!selectedOnline.any((item) => item.id == o.id)) {
        selectedOnline.add(o);
        currentTotal++;
      }
    }
    for (final t in localPool) {
      if (currentTotal >= minCount) break;
      if (!selectedLocal.any((item) => _trackUniqueKey(item) == _trackUniqueKey(t))) {
        selectedLocal.add(t);
        currentTotal++;
      }
    }
  }

  // Interleave 1 online, 1 offline into the final list and register
  // in alreadyShown. Online leads each pair: with offline first the
  // hero + first cards were all offline and online looked missing /
  // very late (user 27 Dec screenshot), even though it was in the mix.
  final List<_HomeFeedItem> result = [];
  int l = 0;
  int o = 0;
  int safety = 0;
  while (result.length < targetCount &&
      (l < selectedLocal.length || o < selectedOnline.length) &&
      safety++ < 1000) {
    if (o < selectedOnline.length) {
      final item = _HomeFeedItem.online(selectedOnline[o++]);
      result.add(item);
      alreadyShown.add(item.uniqueKey);
    }
    if (result.length < targetCount && l < selectedLocal.length) {
      final item = _HomeFeedItem.local(selectedLocal[l++]);
      result.add(item);
      alreadyShown.add(item.uniqueKey);
    }
  }

  return result;
}

class _OnlineMix {
  final String genre;
  final String title;
  final List<OnlineSearchResult> tracks;

  /// YMusic-style radio mix (RDAMVM, ~50 tracks) vs genre search mix.
  final bool isRadio;

  const _OnlineMix({
    required this.genre,
    required this.title,
    required this.tracks,
    this.isRadio = false,
  });
}

/// Online artwork: mqdefault first (320px, loads fast on slow
/// networks — hqdefault left cards blank while it crawled), then
/// the stored thumbnail, then hq/default. A gradient + icon
/// placeholder shows while loading and on error, so a card is
/// never an empty dark box.
class _OnlineThumb extends StatefulWidget {
  final OnlineSearchResult track;
  final Color accentColor;
  final double iconSize;
  final int cacheWidth;
  const _OnlineThumb({required this.track, required this.accentColor, this.iconSize = 24, this.cacheWidth = 320});
  @override
  State<_OnlineThumb> createState() => _OnlineThumbState();
}

class _OnlineThumbState extends State<_OnlineThumb> {
  int _idx = 0;

  List<String> get _candidates {
    final track = widget.track;
    final list = <String>[];
    void add(String? u) {
      if (u != null && u.isNotEmpty && !list.contains(u)) list.add(u);
    }
    if (track.id.isNotEmpty && !track.id.contains('___')) {
      add('https://i.ytimg.com/vi/${track.id}/mqdefault.jpg');
    }
    add(track.thumbnailUrl);
    if (track.id.isNotEmpty && !track.id.contains('___')) {
      add('https://i.ytimg.com/vi/${track.id}/hqdefault.jpg');
      add('https://i.ytimg.com/vi/${track.id}/default.jpg');
    }
    return list;
  }

  @override
  void didUpdateWidget(covariant _OnlineThumb old) {
    super.didUpdateWidget(old);
    if (old.track.id != widget.track.id) _idx = 0;
  }

  @override
  Widget build(BuildContext context) {
    final accentColor = widget.accentColor;
    Widget placeholder() => Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [
                accentColor.withValues(alpha: 0.35),
                accentColor.withValues(alpha: 0.12),
              ],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: Center(
            child: Icon(Icons.music_note_rounded,
                color: accentColor, size: widget.iconSize),
          ),
        );
    final candidates = _candidates;
    if (_idx >= candidates.length) return placeholder();
    return Image.network(
      candidates[_idx],
      fit: BoxFit.cover,
      gaplessPlayback: true,
      cacheWidth: widget.cacheWidth,
      loadingBuilder: (context, child, progress) =>
          progress == null ? child : placeholder(),
      errorBuilder: (_, __, ___) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _idx++);
        });
        return placeholder();
      },
    );
  }
}

/// Shimmering skeleton block for Online sections while data loads,
/// so the page never looks empty/broken on slow networks. Delegates
/// to the shared app-wide skeleton (widgets/skeleton_loading.dart).
class _OnlineSkeletonBox extends StatelessWidget {
  final bool isDark;
  final double? width;
  final double? height;
  final double radius;
  const _OnlineSkeletonBox({required this.isDark, this.width, this.height, this.radius = 14});
  @override
  Widget build(BuildContext context) =>
      SkeletonBox(isDark: isDark, width: width, height: height, radius: radius);
}

// ─────────────────────────── Animated Home Icon ───────────────────────────

class AnimatedHomeIcon extends StatelessWidget {
  final IconData icon;
  final Color? color;
  final double? size;
  final String? semanticLabel;
  final TextDirection? textDirection;

  const AnimatedHomeIcon(
    this.icon, {
    super.key,
    this.color,
    this.size,
    this.semanticLabel,
    this.textDirection,
  });

  // Plain icon on purpose (26 Dec butter-scroll fix): this used to run
  // its own repeat-forever scale AnimationController, and every card
  // carries two of these — dozens of tickers repainting card shadows
  // every frame while the user tried to scroll. At 12-16px the pulse
  // was invisible; the jank was not.
  @override
  Widget build(BuildContext context) {
    return Icon(
      icon,
      color: color,
      size: size,
      semanticLabel: semanticLabel,
      textDirection: textDirection,
    );
  }
}

// ─────────────────────────── Color Helpers ───────────────────────────

class _HomeColors {
  static Color surface(bool isDark) =>
      isDark ? const Color(0xFF0D1117).withValues(alpha: 0.65) : const Color(0xFFF7F8FC).withValues(alpha: 0.70);
  static Color card(bool isDark) =>
      isDark ? const Color(0xFF161B27).withValues(alpha: 0.70) : Colors.white.withValues(alpha: 0.75);
  static Color cardBorder(bool isDark) =>
      isDark ? Colors.white.withValues(alpha: 0.10) : Colors.black.withValues(alpha: 0.08);
  static Color primaryText(bool isDark) =>
      isDark ? Colors.white : const Color(0xFF0D1117);
  static Color secondaryText(bool isDark) =>
      isDark ? const Color(0xFF8B9CB5) : const Color(0xFF64748B);
  static Color divider(bool isDark) =>
      isDark ? Colors.white.withValues(alpha: 0.08) : Colors.black.withValues(alpha: 0.06);
  static Color heroOverlay(bool isDark) =>
      isDark ? Colors.black.withValues(alpha: 0.55) : Colors.black.withValues(alpha: 0.30);
}

// ─────────────────────────── Main Screen ───────────────────────────

class HomeScreen extends StatefulWidget {
  final Color accentColor;
  final bool isThemeOne;
  final List<Track> tracks;
  final void Function(List<Track> playlist, int index) onPlaySelected;
  final void Function(String? category) onNavigateToLibrary;
  final VoidCallback onNavigateToSearch;

  const HomeScreen({
    super.key,
    required this.accentColor,
    required this.isThemeOne,
    required this.tracks,
    required this.onPlaySelected,
    required this.onNavigateToLibrary,
    required this.onNavigateToSearch,
  });

  /// Genres for one feed load: ALL selected genres when <= window,
  /// otherwise a rotating window of the selected/universal list.
  /// (Kept as a small public helper for tests; the feed itself uses
  /// feed_mix directly.)
  static Future<List<String>> selectFeedGenres({
    int weightedCount = 2,
    int discoveryCount = 1,
    SharedPreferences? sharedPrefs,
    math.Random? randomGenerator,
  }) async {
    final eligible = kBrowseGenres
        .where((g) => g != 'All' && g != 'Trending')
        .toList();
    var preferred = UserPreferencesService.instance.getPreferredGenres();
    if (preferred.isEmpty) {
      final prefs = sharedPrefs ?? await SharedPreferences.getInstance();
      final raw = prefs.get('preferred_genres');
      if (raw is List) {
        preferred = raw.map((e) => e.toString()).toList();
      } else if (raw is String && raw.trim().startsWith('[')) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is List) {
            preferred = decoded.map((e) => e.toString()).toList();
          }
        } catch (_) {}
      }
    }
    final effective = effectiveFeedGenres(
      preferredGenres: preferred,
      eligibleGenres: eligible,
    );
    final maxGenres = weightedCount + discoveryCount;
    final rotation = randomGenerator?.nextInt(100000) ?? 0;
    return genreWindow(effective,
        rotation: rotation, maxGenres: maxGenres < 1 ? 1 : maxGenres);
  }

  static List<OnlineSearchResult> get defaultSeedOnlineTracks => _HomeScreenState._defaultSeedOnlineTracks;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _FavoritesScope extends InheritedWidget {
  final Set<String> favoriteKeys;

  const _FavoritesScope({
    required this.favoriteKeys,
    required super.child,
  });

  static bool isFav(
    BuildContext context, {
    Track? localTrack,
    OnlineSearchResult? onlineTrack,
    _HomeFeedItem? feedItem,
  }) {
    final scope = context.dependOnInheritedWidgetOfExactType<_FavoritesScope>();
    final keys = scope?.favoriteKeys ?? const {};
    if (localTrack != null) {
      if (localTrack.isFavorite) return true;
      if (localTrack.id != null && keys.contains('id_${localTrack.id}')) return true;
      if (localTrack.filePath != null && keys.contains('path_${localTrack.filePath}')) return true;
      if (localTrack.onlineId != null && keys.contains('online_${localTrack.onlineId}')) return true;
    }
    if (onlineTrack != null) {
      if (keys.contains('online_${onlineTrack.id}')) return true;
    }
    if (feedItem != null) {
      if (feedItem.isOnline && feedItem.onlineTrack != null) {
        return keys.contains('online_${feedItem.onlineTrack!.id}');
      } else if (!feedItem.isOnline && feedItem.localTrack != null) {
        return isFav(context, localTrack: feedItem.localTrack);
      }
    }
    return false;
  }

  @override
  bool updateShouldNotify(_FavoritesScope oldWidget) =>
      favoriteKeys != oldWidget.favoriteKeys;
}

class _HomeScreenState extends State<HomeScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  bool _wasBackgrounded = false;
  int _selectedTabIndex = 0;

  /// True while the feed is scrolling; pauses the animated tab-world
  /// background so scroll frames get the whole raster budget.
  /// ValueNotifier (not setState) so toggling never rebuilds the feed.
  final ValueNotifier<bool> _feedScrolling = ValueNotifier<bool>(false);

  /// 0 at rest, 1 once scrolled: drives the soft fade under the pinned
  /// tabs so it never dims the first section header at rest (user
  /// 26 Dec: For You header half under topbar). Notifier, no rebuilds.
  final ValueNotifier<double> _feedTopFade = ValueNotifier<double>(0);
  final ScrollController _homeScrollController = ScrollController();
  // _selectedTabIndex: 0 = For You, 1 = Offline, 2 = Online
  String _selectedCategory = AppStrings.allCategory;
  List<String> _dynamicCategories = [AppStrings.allCategory];
  final Map<String, List<Track>> _groupedCollections = {};

  List<Track>? _localTracks;
  bool _isLoading = false;
  bool _isFirstRunScanning = false;
  bool _isScannerActive = false;
  ScanProgress _scanProgress = const ScanProgress();
  StreamSubscription<ScanProgress>? _scanProgressSub;
  Set<String> _favoriteTrackKeys = {};
  bool _hasPermission = true;

  List<Track> _filteredTracks = [];
  List<Track> _displayRail = [];

  /// Offline tab "Your Music" reveals the whole library page by page
  /// as the user scrolls (user 27 Dec: "jitny b library mai ho sb
  /// show ho scroll krty jayn show hoty jayn") — it used to stop at
  /// 15. Paged reveal instead of building every row at once keeps
  /// scroll smooth on large libraries; the outer feed scroller
  /// drives it (see the ScrollNotification handler in build).
  static const int _offlineYourMusicPageSize = 40;
  int _offlineYourMusicVisible = _offlineYourMusicPageSize;
  bool _offlineRevealScheduled = false;

  static const List<OnlineSearchResult> _defaultSeedOnlineTracks = [
    OnlineSearchResult(
      id: '5Eqb_-j3FDA',
      title: 'Pasoori',
      artist: 'Ali Sethi x Shae Gill (Coke Studio)',
      thumbnailUrl: 'https://i.ytimg.com/vi/5Eqb_-j3FDA/hqdefault.jpg',
      duration: '3:44',
      source: 'YouTube',
    ),
    OnlineSearchResult(
      id: 'kw4tT7SCmaY',
      title: 'Afreen Afreen',
      artist: 'Rahat Fateh Ali Khan x Momina Mustehsan',
      thumbnailUrl: 'https://i.ytimg.com/vi/kw4tT7SCmaY/hqdefault.jpg',
      duration: '6:45',
      source: 'YouTube',
    ),
    OnlineSearchResult(
      id: 'BddP6PYo2gs',
      title: 'Kesariya',
      artist: 'Arijit Singh (Brahmāstra)',
      thumbnailUrl: 'https://i.ytimg.com/vi/BddP6PYo2gs/hqdefault.jpg',
      duration: '4:28',
      source: 'YouTube',
    ),
    OnlineSearchResult(
      id: '7D4vNcK6D38',
      title: 'Tu Jhoom',
      artist: 'Abida Parveen x Naseebo Lal (Coke Studio)',
      thumbnailUrl: 'https://i.ytimg.com/vi/7D4vNcK6D38/hqdefault.jpg',
      duration: '6:36',
      source: 'YouTube',
    ),
    OnlineSearchResult(
      id: 'a18py61EcP4',
      title: 'Tajdar-e-Haram',
      artist: 'Atif Aslam (Coke Studio)',
      thumbnailUrl: 'https://i.ytimg.com/vi/a18py61EcP4/hqdefault.jpg',
      duration: '10:28',
      source: 'YouTube',
    ),
    OnlineSearchResult(
      id: 'ElZfdU54Cp8',
      title: 'Apna Bana Le',
      artist: 'Arijit Singh (Bhediya)',
      thumbnailUrl: 'https://i.ytimg.com/vi/ElZfdU54Cp8/hqdefault.jpg',
      duration: '4:21',
      source: 'YouTube',
    ),
    OnlineSearchResult(
      id: 'zQ3PeDGswz4',
      title: 'Kana Yaari',
      artist: 'Kaifi Khalil x Eva B x Abdul Wahab Bugti',
      thumbnailUrl: 'https://i.ytimg.com/vi/zQ3PeDGswz4/hqdefault.jpg',
      duration: '3:35',
      source: 'YouTube',
    ),
    OnlineSearchResult(
      id: 'GvXYBvst16A',
      title: 'Kahani Suno 2.0',
      artist: 'Kaifi Khalil',
      thumbnailUrl: 'https://i.ytimg.com/vi/GvXYBvst16A/hqdefault.jpg',
      duration: '2:53',
      source: 'YouTube',
    ),
    OnlineSearchResult(
      id: 'gvyUuxdRdR4',
      title: 'Raataan Lambiyan',
      artist: 'Jubin Nautiyal & Asees Kaur',
      thumbnailUrl: 'https://i.ytimg.com/vi/gvyUuxdRdR4/hqdefault.jpg',
      duration: '3:50',
      source: 'YouTube',
    ),
    OnlineSearchResult(
      id: 'IJq0yyWug1k',
      title: 'Tum Hi Ho',
      artist: 'Arijit Singh (Aashiqui 2)',
      thumbnailUrl: 'https://i.ytimg.com/vi/IJq0yyWug1k/hqdefault.jpg',
      duration: '4:22',
      source: 'YouTube',
    ),
    OnlineSearchResult(
      id: 'SAcpESN_GO8',
      title: 'Dil Diyan Gallan',
      artist: 'Atif Aslam (Tiger Zinda Hai)',
      thumbnailUrl: 'https://i.ytimg.com/vi/SAcpESN_GO8/hqdefault.jpg',
      duration: '4:20',
      source: 'YouTube',
    ),
    OnlineSearchResult(
      id: 'VAdGW7QDJUI',
      title: 'Chaleya',
      artist: 'Arijit Singh & Shilpa Rao (Jawan)',
      thumbnailUrl: 'https://i.ytimg.com/vi/VAdGW7QDJUI/hqdefault.jpg',
      duration: '3:20',
      source: 'YouTube',
    ),
  ];

  List<OnlineSearchResult> _onlineFeedPool = [];
  List<OnlineSearchResult> _featuredOnlinePool = [];
  List<OnlineSearchResult> _popularOnlinePool = [];
  String _trendingLabel = 'Trending';
  List<OnlineSearchResult> _yourMusicOnlinePool = [];
  List<OnlineSearchResult> _newReleasesPool = [];
  List<OnlineSearchResult> _becausePool = [];
  String? _becauseArtist;
  List<OnlineSearchResult> _topGenrePool = [];
  String? _topGenreLabel;
  // Infinite "More For You" tail: paginated personalized queries.
  List<OnlineSearchResult> _moreForYouPool = [];
  int _moreForYouPage = 1;
  bool _isLoadingMoreForYou = false;
  DateTime? _lastLoadMoreForYouAt;
  DateTime? _lastLoadMoreSinglesAt;
  int _moreForYouQueryIndex = 0;
  int _moreForYouEmptyStreak = 0;
  bool _moreForYouRetryScheduled = false;
  int _feedGeneration = 0;
  // Must start false: _loadOnlineFeedPool's one-at-a-time guard
  // returns early while this is true, so starting true silently
  // skipped the FIRST load on app open and online only arrived
  // after a manual refresh (user 28 Dec: first open home empty,
  // online within secs show ho). The load sets it true itself.
  bool _isLoadingFeed = false;
  int _feedQueryRotation = 0;
  final YoutubeService _youtubeService = YoutubeService();

  // Online Tab dedicated state
  List<OnlineSearchResult> _topTracks = [];
  bool _isTopTracksLoading = false;
  dynamic _topTracksError;

  List<_OnlineMix> _mixes = [];
  bool _isLoadingMoreMixes = false;
  int _mixesSeedCursor = 0;
  // Online Trending infinite side-scroll: extra pages appended as
  // the strip nears its end (same genre-mix rule as the feed).
  List<OnlineSearchResult> _trendingExtra = [];
  bool _isLoadingMoreTrending = false;
  int _trendingCursor = 0;
  DateTime? _lastLoadMoreTrendingAt;
  bool _isMixesLoading = false;
  dynamic _mixesError;

  List<OnlineSearchResult> _singles = [];
  bool _isSinglesLoading = false;
  bool _isSinglesLoadingMore = false;
  dynamic _singlesError;
  String _selectedSinglesGenre = 'All';
  int _singlesPage = 0;
  bool _isShuffling = false;

  // ── Feed freshness rotation ──
  // YouTube returns the same top ~20 videos for the same query, so a plain
  // re-search on refresh only re-shuffles the same songs. Each feed section
  // therefore rotates through result pages 1..3 on every refresh, always
  // picking a page different from the one it showed last time, so every
  // refresh shows genuinely new songs.

  /// IDs of online videos shown by the previous feed refresh / singles
  /// load — the next refresh filters these out so re-ranked repeats
  /// can't sneak back in (see [_dropPreviouslyShown]).
  Set<String> _lastFeedOnlineIds = {};
  Set<String> _lastSinglesIds = {};

  /// Drops same-song variants (every other creator/singer/language
  /// version) of recently played songs from an auto-generated pool.
  /// Not a permanent block: only the recent-play window is
  /// suppressed, the played version itself lives in Jump Back In /
  /// history, and manual search always shows every version.
  List<OnlineSearchResult> _suppressRecentVariants(
      List<OnlineSearchResult> pool) {
    return suppressRecentlyPlayedVariants(
      pool,
      titleOf: (t) => t.title,
      artistOf: (t) => t.artist,
      recentPlayed: AudioPlayerService.instance.recentPlayedSongs,
    );
  }

  // ignore: unused_field
  final CollectionSort _collectionSort = CollectionSort.alphabetical;
  RecommendationBatch _recommendations = const RecommendationBatch();
  List<Track> _recentlyPlayed = [];
  List<String> _userPreferredGenres = [];

  List<Track> get _activeTracks => _localTracks ?? widget.tracks;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadUserPreferredGenres();
    _loadFavoriteKeys();

    // Silent background scan: progress banner rebuilds in isolation via
    // ListenableBuilder; here we only react when scanning starts/stops,
    // never setState on every progress tick (rebuild storm = lag).
    _isScannerActive = AudioScannerService.instance.isScanning;
    _scanProgressSub =
        AudioScannerService.instance.progressStream.listen((progress) {
      if (!mounted) return;
      _scanProgress = progress;
      if (_isScannerActive != progress.isScanning) {
        setState(() => _isScannerActive = progress.isScanning);
      }
      if (!progress.isScanning) {
        _onRepositoryUpdated();
      }
    });

    // Online FIRST, before scan/library work: on first open the
    // library scan runs in the background and home must show online
    // music within seconds, not sit empty; when the scan lands the
    // repository listener rebuilds sections as online+offline mix
    // with no manual refresh (user 28 Dec).
    HiddenTracksService.instance.addListener(_onHiddenTracksChanged);
    HiddenTracksService.instance.ensureLoaded();
    _loadOnlineFeedPool();
    _checkFirstRunAndScan();
    _processDeviceData();
    _loadRecommendations();
    _loadRecentlyPlayed();
    AudioRepository.instance.addListener(_onRepositoryUpdated);
    NotificationService.instance
        .add('System Ready', 'Neural mapping sequence complete.', type: 'system');
    _loadTopTracks();
    // Online tab mixes/singles load on first tab open (priority), NOT
    // preloaded here: searches run one-at-a-time through a single slot,
    // and preloads queued behind the home feed timed out empty, which
    // left the Online tab blank and made refresh wait on zombie jobs.
  }

  Future<void> _loadFavoriteKeys() async {
    try {
      final favs = await AudioRepository.instance.getFavorites();
      final prefs = await SharedPreferences.getInstance();
      final onlineFavs = prefs.getStringList('online_favorites') ?? [];
      final Set<String> keys = {};
      for (final t in favs) {
        if (t.id != null) keys.add('id_${t.id}');
        if (t.filePath != null) keys.add('path_${t.filePath}');
        if (t.onlineId != null) keys.add('online_${t.onlineId}');
      }
      for (final id in onlineFavs) {
        keys.add('online_$id');
      }
      if (mounted) {
        setState(() => _favoriteTrackKeys = keys);
      }
    } catch (_) {}
  }

  static const String _prefKeyLastOnlineFeedRefresh = 'last_online_feed_refresh';
  static const int _onlineFeedRefreshThresholdMs = 16200000; // 4.5 hours in ms

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _wasBackgrounded = true;
    } else if (state == AppLifecycleState.resumed && _wasBackgrounded) {
      _wasBackgrounded = false;
      _refreshOnlineContentOnResume();
      // User may have just granted audio access in system Settings:
      // pick it up without an app restart (check only, never prompt
      // from a resume path).
      if (!_hasPermission) {
        AudioScannerService.instance.checkPermissions().then((granted) {
          if (granted && mounted) {
            setState(() => _hasPermission = true);
            _checkFirstRunAndScan();
          }
        });
      }
    }
  }

  Future<void> _refreshOnlineContentOnResume() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final lastRefresh = prefs.getInt(_prefKeyLastOnlineFeedRefresh) ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      final elapsed = now - lastRefresh;

      if (elapsed >= _onlineFeedRefreshThresholdMs) {
        debugPrint(
            'HomeScreen: App resumed and last refresh was ${(elapsed / 3600000).toStringAsFixed(1)}h ago (>= 4.5h) - refreshing online feeds and tabs');
        _loadOnlineFeedPool();
        _loadTopTracks();
        _loadMixes();
        _loadSingles(refresh: true);
      } else {
        debugPrint(
            'HomeScreen: App resumed but last refresh was only ${(elapsed / 60000).toStringAsFixed(1)}m ago (< 4.5h) - skipping automatic refresh');
      }
    } catch (e) {
      debugPrint('HomeScreen: Error checking refresh timestamp on resume: $e');
    }
  }

  void _loadUserPreferredGenres() {
    final genres = UserPreferencesService.instance.getPreferredGenres();
    if (mounted) {
      setState(() {
        _userPreferredGenres = genres;
      });
    } else {
      _userPreferredGenres = genres;
    }
  }

  void _onHiddenTracksChanged() {
    if (!mounted) return;
    // A hide from any 3-dot menu removes the song from every home
    // section immediately, and local pools rebuild without it.
    setState(() {
      _featuredOnlinePool =
          HiddenTracksService.instance.filterOnline(_featuredOnlinePool);
      _popularOnlinePool =
          HiddenTracksService.instance.filterOnline(_popularOnlinePool);
      _newReleasesPool =
          HiddenTracksService.instance.filterOnline(_newReleasesPool);
      _yourMusicOnlinePool =
          HiddenTracksService.instance.filterOnline(_yourMusicOnlinePool);
      _onlineFeedPool =
          HiddenTracksService.instance.filterOnline(_onlineFeedPool);
      _becausePool = HiddenTracksService.instance.filterOnline(_becausePool);
      _topGenrePool =
          HiddenTracksService.instance.filterOnline(_topGenrePool);
      _moreForYouPool =
          HiddenTracksService.instance.filterOnline(_moreForYouPool);
      _singles = HiddenTracksService.instance.filterOnline(_singles);
      _trendingExtra =
          HiddenTracksService.instance.filterOnline(_trendingExtra);
      _recentlyPlayed =
          HiddenTracksService.instance.filterLocal(_recentlyPlayed);
      _processDeviceData();
    });
  }

  void _onRepositoryUpdated() {
    _loadRecommendations();
    _loadRecentlyPlayed();
    _loadFavoriteKeys();
    AudioRepository.instance.getMusicOnlyTracks().then((tracks) {
      if (!mounted) return;
      setState(() {
        _localTracks = tracks;
        _processDeviceData();
      });
    }).catchError((_) {});
  }

  @override
  void dispose() {
    _scanProgressSub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    AudioRepository.instance.removeListener(_onRepositoryUpdated);
    HiddenTracksService.instance.removeListener(_onHiddenTracksChanged);
    _feedScrolling.dispose();
    _feedTopFade.dispose();
    _homeScrollController.dispose();
    _youtubeService.dispose();
    super.dispose();
  }

  /// Runs a feed search with timeout + error handling so one failed query
  /// never breaks the whole feed refresh.
  Future<List<OnlineSearchResult>> _safeFeedSearch(
    Future<List<OnlineSearchResult>> future,
    String label,
  ) async {
    try {
      // No outer timeout: searches queue in one slot, and a timeout here
      // discarded the result while the queued search still occupied the
      // slot (zombie job) — the next load then waited on it. The search
      // itself already has per-attempt timeouts.
      return await future;
    } catch (e) {
      debugPrint('HomeScreen: $label search error: $e');
      return <OnlineSearchResult>[];
    }
  }

  Future<void> _loadOnlineFeedPool(
      {bool fastRefresh = false, Completer<void>? firstPublish}) async {
    // One feed load at a time; pull-to-refresh supersedes in-flight.
    if (_isLoadingFeed && !fastRefresh) return;
    final generation = ++_feedGeneration;
    _isLoadingFeed = true;
    _trendingExtra = [];
    _trendingCursor = 0;
    if (mounted) setState(() {});
    try {
      final preferred = UserPreferencesService.instance.getPreferredGenres();
      final taste = TasteProfileService.instance;
      await taste.ensureLoaded();
      await AudioPlayerService.instance.ensurePlayedHistoryLoaded();
      final prefs = await SharedPreferences.getInstance();
      // Persist rotation + seen history. Rotation advances ONLY on an
      // explicit refresh: advancing it on every app open changed every
      // genre query variant, so the disk search cache always missed
      // and online music arrived very late behind offline backfill
      // (user 27 Dec: "online kidr gya, bohat late ata"). A normal
      // open reuses the last rotation -> cached online sections show
      // at once; pull-to-refresh still rotates to fresh variants.
      final storedRotation = prefs.getInt('feed_mix_rotation_v1') ?? 0;
      final rotation = fastRefresh ? storedRotation + 1 : storedRotation;
      _feedQueryRotation = rotation;
      if (fastRefresh) {
        await prefs.setInt('feed_mix_rotation_v1', rotation);
      }
      final seenHistory =
          prefs.getStringList('feed_seen_online_ids_v1') ?? const <String>[];
      final seenIds = seenHistory.toSet();

      // THE feed rule (27 Dec, plain): selected genres = the whole
      // feed is a mix of exactly those genres; no selection =
      // universal mix across all genres in rotating windows. No
      // section is one genre, no unselected genre dilutes the mix,
      // and Online's heading is just "Trending".
      final eligible = kBrowseGenres
          .where((g) => g != 'All' && g != 'Trending')
          .toList();
      final effective = effectiveFeedGenres(
        preferredGenres: preferred,
        eligibleGenres: eligible,
      );
      final window = genreWindow(effective, rotation: rotation);
      _trendingLabel = 'Trending';

      final pools = <String, List<OnlineSearchResult>>{};
      Future<void> fetchGenre(String genre, int variantRotation,
          {int page = 1}) async {
        final query = genreQueryForRotation(genre, variantRotation);
        final raw = await _safeFeedSearch(
          _youtubeService.searchVideosPage(query,
              page: page,
              targetGenre: genre,
              priority: true),
          'Feed "$genre" "$query"',
        );
        if (!mounted || generation != _feedGeneration) return;
        var cleaned = _suppressRecentVariants(
            TasteProfileService.filterForGenre(raw, genre));
        // A strict marker filter must never starve a whole section:
        // if it emptied a non-empty result set, keep the raw genre
        // results (the query itself was already genre-scoped).
        if (cleaned.isEmpty && raw.isNotEmpty) {
          cleaned = _suppressRecentVariants(raw);
        }
        final ranked = taste.rankOnline(cleaned, genre: genre);
        final existing = pools[genre] ?? const <OnlineSearchResult>[];
        final ids = existing.map((t) => t.id).toSet();
        pools[genre] = [
          ...existing,
          ...ranked.where((t) => ids.add(t.id)),
        ];
      }

      List<OnlineSearchResult> buildMaster() =>
          HiddenTracksService.instance.filterOnline(interleaveGenrePools(
            poolsByGenre: pools,
            genreOrder: window,
            idOf: (t) => t.id,
            titleOf: (t) => t.title,
            artistOf: (t) => t.artist,
            seenIds: seenIds,
            limit: 120,
            minKeep: 36,
          ));

      // Publish sections as soon as ANY genre pool lands. Waiting for
      // every serial search (4 genres, 8 on a thin refresh) left Home
      // showing only local Recommended/Your Music — the online
      // sections looked deleted (27 Dec screenshot).
      void publishSections() {
        if (!mounted || generation != _feedGeneration) return;
        final partial = buildMaster();
        if (partial.isEmpty) return;
        final slices = allocateSections(partial, const [18, 24, 18, 36]);
        setState(() {
          _featuredOnlinePool = slices[0];
          _popularOnlinePool = slices[1];
          _newReleasesPool = slices[2];
          _yourMusicOnlinePool = slices[3];
          _onlineFeedPool = partial.take(80).toList();
        });
        if (firstPublish != null && !firstPublish.isCompleted) {
          firstPublish.complete();
        }
      }

      // Candidate generation: one pool per genre in the window.
      // Searches stay serial through the existing search slot —
      // playback pacing/cooldown untouched.
      for (var i = 0; i < window.length; i++) {
        await fetchGenre(window[i], rotation + i);
        if (!mounted || generation != _feedGeneration) return;
        publishSections();
      }

      var master = buildMaster();
      // Refresh must bring new songs, but a second full variant round
      // (4 more serial searches) made refresh take 2-3 minutes. Only
      // fetch it when the master is genuinely thin; otherwise the
      // seen-history fallback tops up instantly.
      if (master.where((t) => !seenIds.contains(t.id)).length < 12) {
        for (var i = 0; i < window.length; i++) {
          await fetchGenre(window[i], rotation + i + 1);
          if (!mounted || generation != _feedGeneration) return;
          publishSections();
        }
        master = buildMaster();
      }
      if (master.isEmpty && window.isNotEmpty) {
        // Every genre search came back empty (transient network /
        // bot-check): one calm page-2 retry on the first genre so
        // the online sections do not vanish from Home entirely.
        await fetchGenre(window.first, rotation + 2, page: 2);
        if (!mounted || generation != _feedGeneration) return;
        master = buildMaster();
      }
      if (master.isEmpty) return;

      // Disjoint slices of the interleaved master: every section is
      // the same genre mix, and no song repeats across sections.
      final sections = allocateSections(master, const [18, 24, 18, 36]);
      final updatedSeen = mergeSeenHistory(
          seenHistory, master.map((t) => t.id));
      await prefs.setStringList('feed_seen_online_ids_v1', updatedSeen);
      await prefs.setInt(_prefKeyLastOnlineFeedRefresh,
          DateTime.now().millisecondsSinceEpoch);
      if (!mounted || generation != _feedGeneration) return;
      setState(() {
        _featuredOnlinePool = sections[0];
        _popularOnlinePool = sections[1];
        _newReleasesPool = sections[2];
        _yourMusicOnlinePool = sections[3];
        _onlineFeedPool = master.take(80).toList();
        _moreForYouPool = [];
        _moreForYouPage = 1;
        _moreForYouQueryIndex = 0;
      });
      _lastFeedOnlineIds = updatedSeen.toSet();
      unawaited(AudioPlayerService.instance
          .publishWidgetOnlineSuggestions(_onlineFeedPool));

      // More For You tail right away (unawaited, paced serial slot).
      if (mounted && generation == _feedGeneration) {
        unawaited(_loadMoreForYou());
      }
      // Earned personal shelves load in the BACKGROUND: awaiting them
      // here kept the pull-to-refresh spinner alive for two extra
      // serial searches after the main sections were already new.
      unawaited(() async {
      final becauseArtist = taste.becauseArtist;
      final becauseResults = becauseArtist == null
          ? <OnlineSearchResult>[]
          : await _safeFeedSearch(
              _youtubeService.searchVideosPage(
                  '$becauseArtist songs similar artists',
                  page: 1,
                  targetGenre: 'Trending',
                  priority: true),
              'Because "$becauseArtist"',
            );
      if (!mounted || generation != _feedGeneration) return;
      final topGenre = taste.topGenreLabel;
      final topGenreResults = topGenre == null
          ? <OnlineSearchResult>[]
          : await _safeFeedSearch(
              _youtubeService.searchVideosPage(
                  YoutubeService.queryForGenre(topGenre),
                  page: 1,
                  targetGenre: topGenre,
                  priority: true),
              'Top Genre "$topGenre"',
            );
      if (!mounted || generation != _feedGeneration) return;
      setState(() {
        var seedArtistCount = 0;
        _becausePool = HiddenTracksService.instance.filterOnline(dedupeSameSongs(
          _suppressRecentVariants(taste.rankOnline(becauseResults)),
          titleOf: (t) => t.title,
          artistOf: (t) => t.artist,
        ).where((t) {
          if (becauseArtist != null &&
              t.artist.toLowerCase().contains(becauseArtist.toLowerCase())) {
            return ++seedArtistCount <= 3;
          }
          return true;
        }).take(24).toList());
        _becauseArtist = _becausePool.isEmpty ? null : becauseArtist;
        var topPool = dedupeSameSongs(
          _suppressRecentVariants(taste.rankOnline(
              TasteProfileService.filterForGenre(topGenreResults, topGenre))),
          titleOf: (t) => t.title,
          artistOf: (t) => t.artist,
        );
        if (topPool.isEmpty && topGenreResults.isNotEmpty) {
          topPool = dedupeSameSongs(
            _suppressRecentVariants(taste.rankOnline(topGenreResults)),
            titleOf: (t) => t.title,
            artistOf: (t) => t.artist,
          );
        }
        _topGenrePool =
            HiddenTracksService.instance.filterOnline(topPool.take(24).toList());
        _topGenreLabel = _topGenrePool.isEmpty ? null : topGenre;
      });
      }());
    } catch (e, st) {
      debugPrint('HomeScreen: _loadOnlineFeedPool error: $e\n$st');
    } finally {
      if (firstPublish != null && !firstPublish.isCompleted) {
        firstPublish.complete();
      }
      if (generation == _feedGeneration) {
        _isLoadingFeed = false;
        if (mounted) setState(() {});
      }
    }
  }

  /// Infinite tail: next page of personalized (or general trending)
  /// queries, appended deduped + taste-ranked. Triggered by scroll.
  /// Paced: one query per page, at least 2.5s between pages, and the
  /// search slot already serializes requests — scrolling fast must
  /// never burst YouTube and re-flag the IP.
  Future<void> _loadMoreForYou() async {
    if (_isLoadingMoreForYou || _selectedTabIndex != 0) return;
    final now = DateTime.now();
    if (_lastLoadMoreForYouAt != null &&
        now.difference(_lastLoadMoreForYouAt!) <
            const Duration(milliseconds: 1500)) {
      // Do not drop the request: at the bottom no further scroll
      // events fire, so a dropped load stalled the tail forever.
      // Retry once the pacing window passes if still near bottom.
      final wait = const Duration(milliseconds: 1500) -
          now.difference(_lastLoadMoreForYouAt!);
      _scheduleMoreForYouRetry(wait);
      return;
    }
    _lastLoadMoreForYouAt = now;
    if (mounted) setState(() => _isLoadingMoreForYou = true);
    var addedAny = false;
    try {
      final taste = TasteProfileService.instance;
      await taste.ensureLoaded();
      final preferred = UserPreferencesService.instance.getPreferredGenres();
      // Same rule as the top feed: selected genres only, universal =
      // every genre in rotation. One genre per scroll page, cycling
      // through the whole effective list so the tail stays a mix.
      final effectiveGenres = effectiveFeedGenres(
        preferredGenres: preferred,
        eligibleGenres: kBrowseGenres
            .where((g) => g != 'All' && g != 'Trending')
            .toList(),
      );
      // A page of pure duplicates used to end the tail silently: no new
      // content = no more scroll events = feed stuck (Search kept going
      // because it retries). Walk up to 3 query/page combos, paced.
      for (var attempt = 0; attempt < 3; attempt++) {
        _moreForYouPage++;
        final genre =
            effectiveGenres[_moreForYouQueryIndex % effectiveGenres.length];
        final query = genreQueryForRotation(
            genre, _feedQueryRotation + _moreForYouQueryIndex);
        _moreForYouQueryIndex++;
        final rawResults = await _safeFeedSearch(
          _youtubeService.searchVideosPage(query,
              page: _moreForYouPage,
              targetGenre: genre,
              priority: true),
          'MoreForYou "$genre" "$query"',
        );
        var results =
            TasteProfileService.filterForGenre(rawResults, genre);
        // Same starvation guard as the top feed: a strict marker
        // filter must never empty the tail when the genre-scoped
        // query itself returned songs.
        if (results.isEmpty && rawResults.isNotEmpty) {
          results = rawResults;
        }
        if (!mounted) return;
        final existing = {
          ..._moreForYouPool.map((t) => t.id),
          ..._onlineFeedPool.map((t) => t.id),
          ..._featuredOnlinePool.map((t) => t.id),
          ..._popularOnlinePool.map((t) => t.id),
          ..._yourMusicOnlinePool.map((t) => t.id),
        };
        final fresh = dedupeSameSongs(
          _suppressRecentVariants(taste
              .rankOnline(results, sourceBoost: 3)
              .where((t) => !existing.contains(t.id))
              .toList()),
          titleOf: (t) => t.title, artistOf: (t) => t.artist,
          avoidTitles: [
            ..._moreForYouPool.reversed.take(60).map((t) => t.title),
            ..._onlineFeedPool.take(40).map((t) => t.title),
          ],
        );
        if (fresh.isNotEmpty) {
          addedAny = true;
          _moreForYouEmptyStreak = 0;
          setState(() => _moreForYouPool = HiddenTracksService.instance
              .filterOnline([..._moreForYouPool, ...fresh]));
          break;
        }
        await Future.delayed(const Duration(milliseconds: 600));
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _isLoadingMoreForYou = false);
      if (!addedAny) _moreForYouEmptyStreak++;
      // Infinite tail: if the user is still near the bottom after
      // this page (or the page came back duplicates/empty), chain
      // the next paced page automatically — no extra scroll needed
      // and the list never just ends. Empty pages back off so a
      // dead network is not hammered.
      if (mounted && _selectedTabIndex == 0) {
        final delay = addedAny
            ? const Duration(milliseconds: 1600)
            : Duration(seconds: (4 + _moreForYouEmptyStreak * 3).clamp(4, 20));
        _scheduleMoreForYouRetry(delay);
      }
    }
  }

  /// Loads the next More For You page when the feed is near its
  /// bottom. Called from scroll notifications and from the chained
  /// retry above, so reaching the end always keeps loading.
  void _scheduleMoreForYouRetry(Duration delay) {
    if (_moreForYouRetryScheduled) return;
    _moreForYouRetryScheduled = true;
    Future.delayed(delay, () {
      _moreForYouRetryScheduled = false;
      _maybeLoadMoreForYou();
    });
  }

  void _maybeLoadMoreForYou() {
    if (!mounted || _selectedTabIndex != 0 || _isLoadingMoreForYou) return;
    if (!_homeScrollController.hasClients) return;
    final position = _homeScrollController.position;
    if (position.extentAfter < 2600) {
      _loadMoreForYou();
    }
  }

  Future<void> _recordOnlinePlayHistory(OnlineSearchResult track, {String? genre}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('online_play_history');
      List<Map<String, dynamic>> history = [];
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          history = decoded
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList();
        }
      }
      final entry = {
        'id': track.id,
        'thumbnailUrl': track.thumbnailUrl,
        'title': track.title,
        'artist': track.artist,
        'genre': genre ?? 'Online',
        'timestamp': DateTime.now().toIso8601String(),
      };
      history.insert(0, entry);
      if (history.length > 200) {
        history = history.sublist(0, 200);
      }
      await prefs.setString('online_play_history', jsonEncode(history));
    } catch (e) {
      debugPrint('HomeScreen: Error saving online play history: $e');
    }
  }

  Future<void> _loadTopTracks() async {
    if (!mounted) return;
    setState(() {
      _isTopTracksLoading = true;
      _topTracksError = null;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('online_play_history');
      if (raw == null || raw.isEmpty) {
        if (mounted) {
          setState(() {
            _topTracks = [];
            _isTopTracksLoading = false;
          });
        }
        return;
      }

      final decoded = jsonDecode(raw);
      if (decoded is! List || decoded.isEmpty) {
        if (mounted) {
          setState(() {
            _topTracks = [];
            _isTopTracksLoading = false;
          });
        }
        return;
      }

      final Map<String, int> counts = {};
      final Map<String, Map<String, dynamic>> latestInfo = {};

      for (final item in decoded) {
        if (item is Map) {
          final title = (item['title'] as String?) ?? '';
          final artist = (item['artist'] as String?) ?? '';
          if (title.isEmpty) continue;
          final key = '${title.toLowerCase()}___${artist.toLowerCase()}';
          counts[key] = (counts[key] ?? 0) + 1;
          latestInfo.putIfAbsent(key, () => Map<String, dynamic>.from(item));
        }
      }

      final sortedKeys = counts.keys.toList()
        ..sort((a, b) => counts[b]!.compareTo(counts[a]!));

      final userPreferred = UserPreferencesService.instance.getPreferredGenres();
      final bool isDevotionalPreferred = userPreferred.any((g) => g.toLowerCase() == 'devotional');

      final List<OnlineSearchResult> top = [];
      for (final key in sortedKeys.take(30)) {
        final info = latestInfo[key]!;
        final title = (info['title'] as String?) ?? 'Unknown';
        if (!isDevotionalPreferred && YoutubeService.hasNegativeKeywords(title)) {
          continue;
        }
        final id = (info['id'] as String?) ?? '';
        final artist = (info['artist'] as String?) ?? 'Unknown';
        final thumb = info['thumbnailUrl'] as String?;
        top.add(
          OnlineSearchResult(
            id: id.isNotEmpty ? id : key,
            title: title,
            artist: artist,
            thumbnailUrl: thumb,
            duration: null,
            source: (info['source'] as String?) ?? 'youtube',
          ),
        );
        if (top.length >= 15) break;
      }

      if (mounted) {
        setState(() {
          _topTracks = top;
          _isTopTracksLoading = false;
        });
      }
    } catch (e) {
      debugPrint('HomeScreen: Error loading top tracks: $e');
      if (mounted) {
        setState(() {
          _topTracksError = e;
          _isTopTracksLoading = false;
        });
      }
    }
  }

  Future<void> _loadMixes() async {
    if (!mounted) return;
    await AudioPlayerService.instance.ensurePlayedHistoryLoaded();
    setState(() {
      _isMixesLoading = true;
      _mixesError = null;
    });
    try {
      // YMusic-style Curated Mixes = YouTube Music radio (RDAMVM,
      // ~50 tracks) seeded by songs from DIFFERENT categories —
      // recent plays first, then feed/trending, then genre search
      // (first-time user: universal trending seeds). One seed per
      // category + per artist, so mixes never repeat one singer.
      final seeds = <({OnlineSearchResult track, String label})>[];
      final usedArtists = <String>{};
      final usedCategories = <String>{};
      void addSeed(OnlineSearchResult t, String label) {
        if (seeds.length >= 8 || t.id.isEmpty || t.id.contains('___')) {
          return;
        }
        final artistKey = normalizeArtistName(t.artist);
        final category =
            TasteProfileService.classifyCategories(t.title, t.artist)
                    .firstOrNull ??
                label;
        if (usedArtists.contains(artistKey) ||
            usedCategories.contains(category)) {
          return;
        }
        if (seeds.any((e) =>
            isSameSongTitle(e.track.title, t.title,
                artistA: e.track.artist, artistB: t.artist))) {
          return;
        }
        usedArtists.add(artistKey);
        usedCategories.add(category);
        seeds.add((track: t, label: category));
      }

      // 1) Recently played — only inside the user's genres when
      // genres are selected, so mixes cannot drift outside the mix.
      final preferredForMixes =
          UserPreferencesService.instance.getPreferredGenres();
      bool seedGenreAllowed(String title, String artist, String label) {
        if (preferredForMixes.isEmpty) return true;
        final cats = TasteProfileService.classifyCategories(title, artist)
            .map((c) => c.toLowerCase())
            .toSet();
        return preferredForMixes.any((g) =>
            g.toLowerCase() == label.toLowerCase() ||
            cats.contains(g.toLowerCase()));
      }
      try {
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString('online_play_history');
        if (raw != null && raw.isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is List) {
            for (final e in decoded.take(30)) {
              if (e is Map &&
                  seeds.length < 4 &&
                  seedGenreAllowed('${e['title'] ?? ''}',
                      '${e['artist'] ?? ''}', '${e['genre'] ?? ''}')) {
                addSeed(
                  OnlineSearchResult(
                    id: '${e['id'] ?? ''}',
                    title: '${e['title'] ?? ''}',
                    artist: '${e['artist'] ?? ''}',
                    thumbnailUrl: e['thumbnailUrl'] as String?,
                    source: 'YouTube',
                  ),
                  '${e['genre'] ?? 'Radio'}',
                );
              }
            }
          }
        }
      } catch (_) {}

      // 2) Feed pools already on screen (trending/featured).
      for (final t in [..._popularOnlinePool, ..._featuredOnlinePool]) {
        if (seeds.length >= 8) break;
        addSeed(t, 'Trending');
      }

      // 3) First-time / thin feed: genre search seeds (selected
      // genres, else universal desi mix) — radio expands each.
      if (seeds.length < 8) {
        final genres = genreWindow(_effectiveGenres(),
            rotation: _feedQueryRotation);
        for (final genre in genres) {
          if (seeds.length >= 8) break;
          final results = await _safeFeedSearch(
            _youtubeService.searchVideosPage(
                genreQueryForRotation(genre, _feedQueryRotation),
                page: 1,
                targetGenre: genre),
            'Mix seed "$genre"',
          );
          for (final t in TasteProfileService.filterForGenre(results, genre)) {
            final before = seeds.length;
            addSeed(t, genre);
            if (seeds.length > before) break;
          }
        }
      }

      // Radio-expand each seed serially (search slot paces it),
      // showing each mix as it lands.
      final loaded = <_OnlineMix>[];
      for (final seed in seeds) {
        final tracks = await _youtubeService.getRadioMix(
            seed.track.id, seed.track.title, seed.track.artist);
        final mixTracks = tracks.isEmpty
            ? tracks
            : [tracks.first, ..._suppressRecentVariants(tracks.skip(1).toList())];
        if (mixTracks.length >= 8) {
          final shortTitle = seed.track.title
              .split(RegExp(r'\s+[-|]\s+|\s*\|\s*'))
              .first
              .trim();
          loaded.add(_OnlineMix(
            genre: seed.label,
            title: 'Mix - $shortTitle',
            tracks: HiddenTracksService.instance.filterOnline(mixTracks),
            isRadio: true,
          ));
          if (mounted) setState(() => _mixes = List.of(loaded));
        }
      }

      if (mounted) {
        setState(() {
          _mixes = loaded;
          _isMixesLoading = false;
        });
        if (loaded.isNotEmpty) {
          NotificationService.instance.addRecommendation(
            'Mixes Ready',
            'Fresh 50+ radio mixes are ready.',
            type: 'online',
          );
        }
      }
    } catch (e) {
      debugPrint('HomeScreen: Error loading mixes: $e');
      if (mounted) {
        setState(() {
          _mixesError = e;
          _isMixesLoading = false;
        });
        NotificationService.instance.addError(
          'Mixes Offline',
          'Could not fetch curated mixes. Tap to retry.',
        );
      }
    }
  }

  int _singlesRotation = 0;
  int _singlesGenreCursor = 0;

  List<String> _effectiveGenres() => effectiveFeedGenres(
        preferredGenres:
            UserPreferencesService.instance.getPreferredGenres(),
        eligibleGenres: kBrowseGenres
            .where((g) => g != 'All' && g != 'Trending')
            .toList(),
      );

  Future<List<OnlineSearchResult>> _fetchGenrePool(
    String genre, {
    required int rotation,
    int page = 1,
    bool forceRefresh = false,
  }) async {
    final query = genreQueryForRotation(genre, rotation);
    final raw = await _safeFeedSearch(
      _youtubeService.searchVideosPage(query,
          page: page,
          targetGenre: genre,
          priority: true,
          forceRefresh: forceRefresh),
      'Singles "$genre" "$query" p$page',
    );
    return _suppressRecentVariants(
        TasteProfileService.filterForGenre(raw, genre));
  }

  Future<void> _loadSingles({bool refresh = false}) async {
    if (!mounted) return;
    await AudioPlayerService.instance.ensurePlayedHistoryLoaded();
    final genreAtStart = _selectedSinglesGenre;
    if (refresh) _singlesRotation++;
    setState(() {
      _singlesPage = 0;
      if (refresh) _singles.clear();
      _singlesError = null;
      _isSinglesLoading = true;
    });

    try {
      final seen = {..._lastSinglesIds, ..._lastFeedOnlineIds};
      List<OnlineSearchResult> fresh;
      if (genreAtStart == 'All') {
        // "All" = mix of the user's genres (selected, or universal
        // all-genre window) — never one rotating genre behind an
        // "All" pill.
        final window =
            genreWindow(_effectiveGenres(), rotation: _singlesRotation);
        final pools = <String, List<OnlineSearchResult>>{};
        for (var i = 0; i < window.length; i++) {
          pools[window[i]] = await _fetchGenrePool(window[i],
              rotation: _singlesRotation + i);
          if (!mounted || genreAtStart != _selectedSinglesGenre) return;
        }
        fresh = interleaveGenrePools(
          poolsByGenre: pools,
          genreOrder: window,
          idOf: (t) => t.id,
          titleOf: (t) => t.title,
          artistOf: (t) => t.artist,
          seenIds: seen,
          limit: 60,
          minKeep: 12,
        );
        _singlesGenreCursor = window.length;
      } else {
        // Specific genre pill: keep trying query variants/pages
        // until the list is actually filled. Coke Studio search on
        // YouTube has hundreds of songs — an empty list here is our
        // filtering/query bug, never "no singles available".
        final collected = <OnlineSearchResult>[];
        final ids = <String>{};
        for (var attempt = 0; attempt < 4 && collected.length < 12; attempt++) {
          final page = attempt < 3 ? 1 : 2;
          final results = await _fetchGenrePool(genreAtStart,
              rotation: _singlesRotation + attempt,
              page: page,
              );
          if (!mounted || genreAtStart != _selectedSinglesGenre) return;
          for (final t in results) {
            if (ids.add(t.id)) collected.add(t);
          }
        }
        fresh = interleaveGenrePools(
          poolsByGenre: {genreAtStart: collected},
          genreOrder: [genreAtStart],
          idOf: (t) => t.id,
          titleOf: (t) => t.title,
          artistOf: (t) => t.artist,
          seenIds: seen,
          limit: 60,
          minKeep: 12,
        );
      }

      if (!mounted || genreAtStart != _selectedSinglesGenre) return;
      setState(() {
        _singles = HiddenTracksService.instance.filterOnline(fresh);
        _isSinglesLoading = false;
        _singlesPage = 1;
      });
      _lastSinglesIds = mergeSeenHistory(
              _lastSinglesIds.toList(), fresh.map((t) => t.id),
              cap: 200)
          .toSet();
    } catch (e) {
      debugPrint('HomeScreen: Error loading singles: $e');
      if (mounted) {
        setState(() {
          _singlesError = e;
          _isSinglesLoading = false;
        });
        NotificationService.instance.addError(
          'Singles Offline',
          'Could not load fresh tracks. Please try again.',
        );
      }
    }
  }


  /// Online Trending infinite side-scroll: appends the next
  /// genre-mix page when the strip nears its end. Same rule as the
  /// feed — selected genres interleaved, universal = all genres —
  /// one paced search at a time, throttled, deduped against what
  /// is already in the strip. Playback pacing untouched.
  Future<void> _loadMoreTrending() async {
    if (_isLoadingMoreTrending || _isLoadingFeed) return;
    final now = DateTime.now();
    if (_lastLoadMoreTrendingAt != null &&
        now.difference(_lastLoadMoreTrendingAt!) <
            const Duration(seconds: 2)) {
      return;
    }
    _lastLoadMoreTrendingAt = now;
    setState(() => _isLoadingMoreTrending = true);
    try {
      final effective = _effectiveGenres();
      for (var attempt = 0; attempt < 3; attempt++) {
        final genre = effective[_trendingCursor % effective.length];
        final page = 2 + (_trendingCursor ~/ effective.length);
        _trendingCursor++;
        final more = await _fetchGenrePool(genre,
            rotation: _feedQueryRotation + _trendingCursor + attempt,
            page: page);
        if (!mounted) return;
        final existing = <String>{
          ..._popularOnlinePool.map((t) => t.id),
          ..._trendingExtra.map((t) => t.id),
        };
        final filtered = dedupeSameSongs(
          more.where((t) => !existing.contains(t.id)).toList(),
          titleOf: (t) => t.title,
          artistOf: (t) => t.artist,
          avoidTitles: [
            ..._popularOnlinePool.reversed.take(30).map((t) => t.title),
            ..._trendingExtra.reversed.take(30).map((t) => t.title),
          ],
        );
        if (filtered.isNotEmpty) {
          setState(() => _trendingExtra = HiddenTracksService.instance
              .filterOnline([..._trendingExtra, ...filtered]));
          break;
        }
        await Future.delayed(const Duration(milliseconds: 800));
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _isLoadingMoreTrending = false);
    }
  }

  /// Curated Mixes side-scroll: more radio mixes on demand. Seeds
  /// come from Singles/feed pools and fresh genre searches, never
  /// repeating an artist/category already on a mix card.
  Future<void> _loadMoreMixes() async {
    if (_isLoadingMoreMixes || _isMixesLoading) return;
    setState(() => _isLoadingMoreMixes = true);
    try {
      final usedArtists = <String>{
        for (final m in _mixes)
          if (m.tracks.isNotEmpty) normalizeArtistName(m.tracks.first.artist),
      };
      final usedTitles = <String>{
        for (final m in _mixes)
          if (m.tracks.isNotEmpty) m.tracks.first.title.toLowerCase(),
      };
      final seeds = <({OnlineSearchResult track, String label})>[];
      void addSeed(OnlineSearchResult t, String label) {
        if (seeds.length >= 4 || t.id.isEmpty || t.id.contains('___')) return;
        final artistKey = normalizeArtistName(t.artist);
        if (usedArtists.contains(artistKey) ||
            usedTitles.contains(t.title.toLowerCase())) {
          return;
        }
        if (seeds.any((e) => isSameSongTitle(e.track.title, t.title,
            artistA: e.track.artist, artistB: t.artist))) {
          return;
        }
        usedArtists.add(artistKey);
        seeds.add((track: t, label: label));
      }

      final pool = [..._singles, ..._onlineFeedPool, ..._trendingExtra];
      if (pool.isNotEmpty) {
        final start = (_mixesSeedCursor * 7) % pool.length;
        for (var i = 0; i < pool.length && seeds.length < 4; i++) {
          addSeed(pool[(start + i) % pool.length], 'Radio');
        }
      }
      _mixesSeedCursor++;
      if (seeds.length < 4) {
        final genres = genreWindow(_effectiveGenres(),
            rotation: _feedQueryRotation + _mixesSeedCursor);
        for (final genre in genres) {
          if (seeds.length >= 4) break;
          final results = await _fetchGenrePool(genre,
              rotation: _feedQueryRotation + _mixesSeedCursor,
              page: 1 + (_mixesSeedCursor % 3));
          for (final t in results) {
            final before = seeds.length;
            addSeed(t, genre);
            if (seeds.length > before) break;
          }
        }
      }

      for (final seed in seeds) {
        final tracks = await _youtubeService.getRadioMix(
            seed.track.id, seed.track.title, seed.track.artist);
        if (!mounted) return;
        final mixTracks = tracks.isEmpty
            ? tracks
            : [tracks.first, ..._suppressRecentVariants(tracks.skip(1).toList())];
        if (mixTracks.length >= 8) {
          final shortTitle = seed.track.title
              .split(RegExp(r'\s+[-|]\s+|\s*\|\s*'))
              .first
              .trim();
          setState(() {
            _mixes = [
              ..._mixes,
              _OnlineMix(
                genre: seed.label,
                title: 'Mix - $shortTitle',
                tracks: mixTracks,
                isRadio: true,
              ),
            ];
          });
        }
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _isLoadingMoreMixes = false);
    }
  }

  Future<void> _loadMoreSingles() async {
    if (_isSinglesLoadingMore || _isSinglesLoading) return;
    if (_singles.isEmpty) {
      _loadSingles();
      return;
    }
    final now = DateTime.now();
    if (_lastLoadMoreSinglesAt != null &&
        now.difference(_lastLoadMoreSinglesAt!) <
            const Duration(seconds: 2)) {
      return;
    }
    _lastLoadMoreSinglesAt = now;
    final genreAtStart = _selectedSinglesGenre;
    setState(() => _isSinglesLoadingMore = true);
    try {
      // Continue the same mix: All walks the effective genre list,
      // a specific pill walks its own query variants/pages.
      for (var attempt = 0; attempt < 3; attempt++) {
        final String genre;
        final int page;
        if (genreAtStart == 'All') {
          final effective = _effectiveGenres();
          genre = effective[_singlesGenreCursor % effective.length];
          _singlesGenreCursor++;
          page = 1 + (_singlesGenreCursor ~/ effective.length);
        } else {
          genre = genreAtStart;
          page = _singlesPage + 1;
        }
        final more = await _fetchGenrePool(genre,
            rotation: _singlesRotation + _singlesGenreCursor + attempt,
            page: page);
        if (!mounted || genreAtStart != _selectedSinglesGenre) return;
        final existingIds = _singles.map((s) => s.id).toSet();
        final filtered = dedupeSameSongs(
          more.where((s) => !existingIds.contains(s.id)).toList(),
          titleOf: (t) => t.title,
          artistOf: (t) => t.artist,
          avoidTitles: _singles.reversed.take(60).map((t) => t.title).toList(),
        );
        setState(() {
          _singles.addAll(HiddenTracksService.instance.filterOnline(filtered));
          _singlesPage = page;
        });
        if (filtered.isNotEmpty) break;
        await Future.delayed(const Duration(milliseconds: 800));
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _isSinglesLoadingMore = false);
    }
  }

  Future<void> _handleShuffleAll() async {
    if (_isShuffling) return;
    setState(() => _isShuffling = true);
    try {
      final pool = List<OnlineSearchResult>.from(_onlineFeedPool);
      for (final m in _mixes) {
        pool.addAll(m.tracks);
      }
      pool.addAll(_singles);

      final uniqueMap = <String, OnlineSearchResult>{};
      for (final t in pool) {
        if (t.id.isNotEmpty) uniqueMap[t.id] = t;
      }
      List<OnlineSearchResult> candidates = uniqueMap.values.toList();

      if (candidates.length < 15) {
        try {
          final window = genreWindow(_effectiveGenres(),
              rotation: _feedQueryRotation);
          for (final g in window) {
            final extra = await _fetchGenrePool(g,
                rotation: _feedQueryRotation);
            for (final t in extra) {
              if (t.id.isNotEmpty) uniqueMap[t.id] = t;
            }
          }
          candidates = uniqueMap.values.toList();
        } catch (_) {}
      }

      if (candidates.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('No online tracks available to shuffle.')),
          );
        }
        return;
      }

      candidates = dedupeSameSongs(_suppressRecentVariants(candidates),
          titleOf: (t) => t.title, artistOf: (t) => t.artist);
      candidates.shuffle();
      final first = candidates.first;
      // Spread artists so the queue is a mix, not one singer in a row.
      final remaining = spreadByArtist(
        candidates.skip(1).toList(),
        artistOf: (t) => t.artist,
        avoidFirstArtist: first.artist,
      ).take(14).toList();

      if (mounted) {
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final onlineAccent = OnlineTheme.accent(isDark);
        await OnlinePlaybackHelper.playOnlineTrack(
          context,
          first,
          _youtubeService,
          widget.onPlaySelected,
          onlineAccent,
        );
        _recordOnlinePlayHistory(first);

        // Queue continuation in the background
        Future.microtask(() async {
          // Already-played songs (any channel) never re-enter the queue.
          final fresh = remaining
              .where((item) => !AudioPlayerService.instance
                  .wasPlayedOnline(item.id, item.title, item.artist))
              .take(3);
          for (final item in fresh) {
            try {
              final streamUrl = await _youtubeService
                  .getAudioStreamUrl(item.id, background: true);
              if (streamUrl != null && streamUrl.isNotEmpty) {
                await AudioPlayerService.instance.addToQueue(
                  Track(
                    onlineId: item.id,
                    filePath: streamUrl,
                    title: item.title,
                    artist: item.artist,
                    album: item.album,
                    artUrl: item.thumbnailUrl ?? '',
                    isMusic: true,
                    isResolving: false,
                  ),
                  dedupeSameSong: true,
                );
              }
            } catch (_) {}
          }
        });
      }
    } catch (e) {
      debugPrint('HomeScreen: Error in _handleShuffleAll: $e');
    } finally {
      if (mounted) setState(() => _isShuffling = false);
    }
  }

  void _playMix(_OnlineMix mix) {
    if (mix.tracks.isEmpty) return;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onlineAccent = OnlineTheme.accent(isDark);
    final first = mix.tracks.first;
    final remaining = spreadByArtist(
      dedupeSameSongs(mix.tracks.skip(1).toList(),
          titleOf: (t) => t.title, artistOf: (t) => t.artist, avoidTitles: [first.title]),
      artistOf: (t) => t.artist,
      avoidFirstArtist: first.artist,
    );

    OnlinePlaybackHelper.playOnlineTrack(
      context,
      first,
      _youtubeService,
      widget.onPlaySelected,
      onlineAccent,
    );
    _recordOnlinePlayHistory(first, genre: mix.genre);

    // Whole mix goes into the queue (50 songs visible), streams
    // resolve paced in the background — not just 3 songs.
    Future.microtask(
        () => AudioPlayerService.instance.queueOnlineMixTracks(remaining));
  }

  void _loadOnlineTabIfNeeded() {
    // Re-read preferred genres every time the Online tab opens so a
    // Settings unselect+save shows up without an app restart.
    _loadUserPreferredGenres();
    if (_singles.isEmpty && !_isSinglesLoading) {
      _loadSingles();
    }
    if (_mixes.isEmpty && !_isMixesLoading) {
      _loadMixes();
    }
    if (_topTracks.isEmpty && !_isTopTracksLoading) {
      _loadTopTracks();
    }
  }

  Future<void> _loadRecommendations() async {
    try {
      final recs =
          await LocalRecommendationService.instance.generateRecommendations();
      if (mounted) {
        setState(() => _recommendations = RecommendationBatch(
              dailyMix: HiddenTracksService.instance.filterLocal(recs.dailyMix),
              forgottenGems:
                  HiddenTracksService.instance.filterLocal(recs.forgottenGems),
              heavyRotation:
                  HiddenTracksService.instance.filterLocal(recs.heavyRotation),
              topGenres: recs.topGenres,
              topArtists: recs.topArtists,
            ));
        if (recs.heavyRotation.isNotEmpty) {
          final top = recs.heavyRotation.first;
          NotificationService.instance.addRecommendation(
            'Offline Discovery',
            'Rediscover "${top.title}" from your personal library.',
            type: 'offline',
          );
        }
      }
    } catch (_) {}
  }

  Future<void> _loadRecentlyPlayed() async {
    try {
      final recents = await AudioRepository.instance.getRecentlyPlayed(limit: 15);
      if (mounted) {
        setState(() => _recentlyPlayed =
            HiddenTracksService.instance.filterLocal(recents));
      }
    } catch (_) {}
  }

  @override
  void didUpdateWidget(covariant HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tracks != widget.tracks && _localTracks == null) {
      setState(_processDeviceData);
    }
  }

  Future<void> _checkFirstRunAndScan() async {
    try {
      final scanner = AudioScannerService.instance;
      final prefs = await SharedPreferences.getInstance();

      // Check if permissions are already granted (bounded: a hung
      // permission channel must not stall home init)
      final bool hasPerm = await scanner
          .checkPermissions()
          .timeout(const Duration(seconds: 5), onTimeout: () => false);

      // Check existing tracks in local repository
      final existingTracks = await AudioRepository.instance.getMusicOnlyTracks();

      if (existingTracks.isNotEmpty && hasPerm) {
        // We already have permissions and local tracks populated in repository
        if (mounted) {
          setState(() {
            _hasPermission = true;
            _localTracks = existingTracks;
            _processDeviceData();
          });
        }
        return;
      }

      if (!hasPerm) {
        // Splash already offered Grant/Skip. Never pop a permission
        // dialog unprompted on home — that defeats Skip. The offline
        // tab's Grant Access button requests it on the user's tap.
        if (mounted) setState(() => _hasPermission = false);
        return;
      }

      // Permission granted but library empty: silent background scan ONLY if
      // we haven't already scanned once (prevents rescanning on every hot
      // reload/restart when the device simply has 0 local songs).
      final alreadyScanned = prefs.getBool('has_scanned_library') ?? false;
      if (alreadyScanned) {
        if (mounted) setState(() => _hasPermission = true);
        return;
      }
      await _autoFirstRunScan(prefs);
    } catch (e, st) {
      debugPrint('HomeScreen: Error checking first run scan: $e\n$st');
      await _checkInitialPermission();
    }
  }

  Future<void> _autoFirstRunScan(SharedPreferences prefs) async {
    if (!mounted) return;
    // Silent background scan: never block the home UI waiting for it.
    // Results land via the repository listener when the scan finishes.
    _isFirstRunScanning = true;
    try {
      final scanner = AudioScannerService.instance;
      // Check only — no dialog from a background path (see above).
      final perm = await scanner
          .checkPermissions()
          .timeout(const Duration(seconds: 5), onTimeout: () => false);
      if (mounted) setState(() => _hasPermission = perm);
      if (perm) {
        unawaited(scanner.scan(isRescan: false).then((_) async {
          await prefs.setBool('has_scanned_library', true);
          _isFirstRunScanning = false;
          if (mounted) _onRepositoryUpdated();
        }).catchError((Object e) {
          _isFirstRunScanning = false;
          debugPrint('HomeScreen: background first-run scan error: $e');
        }));
      } else {
        _isFirstRunScanning = false;
      }
    } catch (e, st) {
      _isFirstRunScanning = false;
      debugPrint('HomeScreen: Error during _autoFirstRunScan: $e\n$st');
    }
  }

  Future<void> _checkInitialPermission() async {
    final scanner = AudioScannerService.instance;
    final perm = await scanner.checkPermissions();
    if (mounted) setState(() => _hasPermission = perm);
  }

  Future<void> _handlePullToRefresh() async {
    // Spinner ends as soon as the first fresh genre pool publishes
    // (new music on screen); the rest of the mix keeps loading in
    // the background. Awaiting the whole load kept the spinner for
    // minutes on slow networks (user 27 Dec).
    final firstPublish = Completer<void>();
    unawaited(_loadOnlineFeedPool(
        fastRefresh: true, firstPublish: firstPublish));
    final firstNewMusic = firstPublish.future
        .timeout(const Duration(seconds: 12), onTimeout: () {});
    if (_selectedTabIndex == 1) {
      await Future.wait([
        _refreshLocalIfNewSongs(),
        firstNewMusic,
      ]);
    } else if (_selectedTabIndex == 2) {
      unawaited(_loadSingles(refresh: true));
      await firstNewMusic;
      unawaited(_loadTopTracks());
      unawaited(_loadMixes());
    } else {
      await firstNewMusic;
    }
  }

  Future<void> _refreshLocalIfNewSongs() async {
    try {
      final scanned = await AudioScannerService.instance.scanIfNewSongs();
      if (scanned && mounted) {
        final tracks = await AudioRepository.instance.getMusicOnlyTracks();
        if (mounted) {
          setState(() {
            _localTracks = tracks;
            _processDeviceData();
          });
        }
      }
    } catch (e) {
      debugPrint('HomeScreen: _refreshLocalIfNewSongs error: $e');
    }
  }

  Future<void> _rescanLibrary() async {
    if (!mounted) return;
    setState(() => _isLoading = true);
    try {
      final scanner = AudioScannerService.instance;
      // Explicit Grant/Rescan tap: explain + ask Android again even
      // after a previous denial; Settings fallback if blocked.
      final perm = await ensureAudioPermission(context);
      List<Track> tracks = [];
      if (perm) {
        await scanner.scan(isRescan: true);
        tracks = await AudioRepository.instance.getMusicOnlyTracks();
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('has_scanned_library', true);
      }
      if (!mounted) return;
      setState(() {
        _hasPermission = perm;
        _localTracks = tracks;
        _processDeviceData();
      });
    } catch (e, st) {
      debugPrint('HomeScreen: Error during _rescanLibrary: $e\n$st');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Unable to complete library scan. Please try again.'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _processDeviceData() {
    final tracks = HiddenTracksService.instance.filterLocal(_activeTracks);
    _groupedCollections.clear();

    final List<Track> shortAudio = [];
    final List<Track> generalMix = [];
    final List<Track> recordings = [];
    final Map<String, List<Track>> filteredFolders = {};

    for (var track in tracks) {
      int digitCount =
          track.title.replaceAll(RegExp(r'[^0-9]'), '').length;
      if (digitCount >= 5) {
        recordings.add(track);
        continue;
      }

      String folderPath = track.folderPath != null && track.folderPath!.isNotEmpty
          ? track.folderPath!
          : 'Unknown';
      String folderName = folderPath
          .split('/')
          .lastWhere((part) => part.isNotEmpty, orElse: () => 'Unknown');

      if (track.duration != null && track.duration! < 120000) {
        shortAudio.add(track);
      } else if (track.duration != null && track.duration! >= 180000) {
        bool hasGoodMetadata =
            (track.album != null &&
                    track.album!.isNotEmpty &&
                    track.album != 'Unknown Album') ||
                (track.folderPath != null &&
                    track.folderPath!.isNotEmpty &&
                    track.folderPath != 'Unknown');
        if (!hasGoodMetadata) {
          generalMix.add(track);
        } else {
          filteredFolders.putIfAbsent(folderName, () => []).add(track);
        }
      } else {
        filteredFolders.putIfAbsent(folderName, () => []).add(track);
      }
    }

    _groupedCollections.addAll(filteredFolders);
    if (generalMix.isNotEmpty) _groupedCollections['General Mix'] = generalMix;
    if (shortAudio.isNotEmpty) _groupedCollections['Short Audio'] = shortAudio;
    if (recordings.isNotEmpty) _groupedCollections['Recordings'] = recordings;

    _dynamicCategories = [AppStrings.allCategory];
    if (_groupedCollections.containsKey('General Mix')) {
      _dynamicCategories.add('General Mix');
    }
    if (_groupedCollections.containsKey('Short Audio')) {
      _dynamicCategories.add('Short Audio');
    }
    if (_groupedCollections.containsKey('Recordings')) {
      _dynamicCategories.add('Recordings');
    }

    final otherCategories =
        TrackCollectionHelper.topCategories(_groupedCollections)
          ..remove('General Mix')
          ..remove('Short Audio')
          ..remove('Recordings')
          ..remove(AppStrings.allCategory);

    _dynamicCategories.addAll(otherCategories);

    if (!_dynamicCategories.contains(_selectedCategory)) {
      _selectedCategory = AppStrings.allCategory;
    }

    _updateCategoryData();
  }

  void _updateCategoryData() {
    if (_selectedCategory == AppStrings.allCategory) {
      _filteredTracks = HiddenTracksService.instance
          .filterLocal(_activeTracks)
          .where((t) =>
              t.title.replaceAll(RegExp(r'[^0-9]'), '').length < 5)
          .toList();
    } else {
      _filteredTracks = _groupedCollections[_selectedCategory] ?? [];
    }

    _displayRail =
        TrackCollectionHelper.intelligentRail(_filteredTracks).where((track) {
      bool hasGoodAlbum = track.album != null &&
          track.album!.isNotEmpty &&
          track.album != 'Unknown Album';
      bool hasGoodArtist = track.artist.isNotEmpty &&
          track.artist != 'Unknown Artist';
      return hasGoodAlbum || hasGoodArtist;
    }).toList();

    if (_displayRail.isEmpty && _filteredTracks.isNotEmpty) {
      _displayRail = _filteredTracks.take(10).toList();
    }
  }

  void _scrollHomeToTop() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_homeScrollController.hasClients) {
        _homeScrollController.jumpTo(0);
      }
    });
  }

  void _setCategory(String category) {
    if (_selectedCategory == category) return;
    _scrollHomeToTop();
    setState(() {
      _selectedCategory = category;
      _offlineYourMusicVisible = _offlineYourMusicPageSize;
      _updateCategoryData();
    });
  }

  /// Reveal the next page of Offline "Your Music". Local data, so
  /// no fetch — just grow the visible slice until the whole library
  /// is shown. Scheduled post-frame: scroll notifications can fire
  /// mid-layout, and a synchronous setState there is unsafe.
  void _revealMoreOfflineYourMusic() {
    if (_offlineRevealScheduled ||
        _offlineYourMusicVisible >= _filteredTracks.length) {
      return;
    }
    _offlineRevealScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _offlineRevealScheduled = false;
      if (!mounted ||
          _offlineYourMusicVisible >= _filteredTracks.length) {
        return;
      }
      setState(() {
        _offlineYourMusicVisible = math.min(
          _offlineYourMusicVisible + _offlineYourMusicPageSize,
          _filteredTracks.length,
        );
      });
    });
  }

  // ── Build ──

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return _FavoritesScope(
      favoriteKeys: _favoriteTrackKeys,
      // Each tab its own world, but deep and subtle: near-black base
      // with a faint muted tint (For You plum-violet, Offline teal,
      // Online steel-blue). Not shiny, no blur.
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: ValueListenableBuilder<bool>(
                valueListenable: _feedScrolling,
                builder: (_, scrolling, __) => AnimatedSwitcher(
                  duration: const Duration(milliseconds: 700),
                  child: _TabWorldBackground(
                    key: ValueKey(_selectedTabIndex),
                    tabIndex: _selectedTabIndex,
                    isDark: isDark,
                    animate: !scrolling,
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            top: true,
            bottom: false,
            // Top bar + For You/Offline/Online tabs are PINNED above the
            // scroll view (user request 26 Dec): scrolling the feed must
            // never hide them. Only the tab content below scrolls.
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 8),
                _HomeHeader(
                  accentColor: widget.accentColor,
                  onSearchTap: () => _openSearch(context),
                ),
                const SizedBox(height: 16),
                _ScanProgressBanner(accentColor: widget.accentColor),
                HomeTabBar(
                  selectedIndex: _selectedTabIndex,
                  accentColor: widget.accentColor,
                  isDark: isDark,
                  showOfflineTab: true,
                  onTabChanged: (index) {
                    if (_selectedTabIndex == index) return;
                    HapticFeedback.selectionClick();
                    setState(() => _selectedTabIndex = index);
                    // New section always opens from the top, wherever
                    // the previous section was scrolled to (28 Dec).
                    _scrollHomeToTop();
                    if (index == 2) {
                      _loadOnlineTabIfNeeded();
                    }
                  },
                ),
                // Tight under the tab buttons (user 26 Dec): content
                // starts almost right below them, no dead gap.
                const SizedBox(height: 12),
                Expanded(
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: RefreshIndicator(
                    color: widget.accentColor,
                    backgroundColor:
                        isDark ? const Color(0xFF161B27) : Colors.white,
                    onRefresh: _handlePullToRefresh,
                    child: NotificationListener<ScrollNotification>(
                      onNotification: (notification) {
                        if (notification is ScrollStartNotification) {
                          _feedScrolling.value = true;
                        } else if (notification is ScrollEndNotification) {
                          _feedScrolling.value = false;
                        }
                        // Drive infinite scroll for both tabs from the
                        // outer scroller, early enough that the next page
                        // lands before the user hits the bottom.
                        // depth 0 = the outer feed only; horizontal rails
                        // bubble their notifications up here too and used
                        // to trigger load-more from a sideways swipe.
                        if (notification.depth == 0) {
                          final fade =
                              (notification.metrics.pixels / 28).clamp(0.0, 1.0);
                          if ((fade - _feedTopFade.value).abs() > 0.02) {
                            _feedTopFade.value = fade;
                          }
                        }
                        if (notification.depth == 0 &&
                            notification.metrics.extentAfter < 2600) {
                          if (_selectedTabIndex == 0) {
                            _loadMoreForYou();
                          } else if (_selectedTabIndex == 1) {
                            _revealMoreOfflineYourMusic();
                          } else if (_selectedTabIndex == 2) {
                            _loadMoreSingles();
                          }
                        }
                        return false;
                      },
                      child: CustomScrollView(
                        controller: _homeScrollController,
                        cacheExtent: 1200,
                        physics: const AlwaysScrollableScrollPhysics(
                            parent: BouncingScrollPhysics()),
                        slivers: [
                          SliverToBoxAdapter(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _buildBody(isDark),
                                const SizedBox(height: 190),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                        ),
                      ),
                      // Soft fade edge under the pinned tabs: feed
                      // content melts into the background instead of
                      // being hard-clipped by a straight viewport line
                      // (user 26 Dec: "hard border/edge remove, smooth
                      // edge, border nazar na aaye"). Plain gradient
                      // overlay, no blur/saveLayer, scroll stays cheap.
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        height: 26,
                        child: IgnorePointer(
                          child: ValueListenableBuilder<double>(
                            valueListenable: _feedTopFade,
                            builder: (_, fade, __) => Opacity(
                              opacity: fade,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: [
                                      _tabWorldTopColor(
                                          _selectedTabIndex, isDark),
                                      _tabWorldTopColor(
                                              _selectedTabIndex, isDark)
                                          .withValues(alpha: 0),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Top base colour of the current tab world, for the fade edge
  /// under the pinned tabs. Must match _TabWorldPainter._base[0].
  Color _tabWorldTopColor(int tab, bool isDark) => switch (tab) {
        1 => isDark ? const Color(0xFF071310) : const Color(0xFFE8F1ED),
        2 => isDark ? const Color(0xFF060D18) : const Color(0xFFE6EDF5),
        _ => isDark ? const Color(0xFF0C0817) : const Color(0xFFECE8F5),
      };

  void _openSearch(BuildContext context) {
    HapticFeedback.lightImpact();
    widget.onNavigateToSearch();
  }

  Widget _buildBody(bool isDark) {
    // Scan runs silently in background (subtle banner only); it must
    // never replace/block the home UI.
    if (_isLoading && _activeTracks.isEmpty && !_isScannerActive && !_isFirstRunScanning) {
      return _HomeScanningVisualizer(
        accentColor: widget.accentColor,
        isDark: isDark,
        progress: _scanProgress,
      );
    }

    // Tab bar lives pinned in build(); body is only the tab content.
    return _buildTabContent(isDark);
  }

  Widget _buildTabContent(bool isDark) {
    if (_selectedTabIndex == 2) {
      // Desi-first pills: PK audience sees Bollywood/Punjabi/Coke Studio
      // before Pop/Rock/Classical (which used to lead the row).
      const desiFirst = [
        'Bollywood', 'Punjabi', 'Coke Studio', 'Qawali', 'Sufi',
        'Ghazal', 'Indie', 'Lo-fi', 'Acoustic', 'Folk', 'Pop',
      ];
      // Chips ALWAYS show every genre (user report 26 Dec: after
      // unselecting genres in Settings + save, only the old selected
      // ones — All/Bollywood/Sufi — remained). Preferred genres lead,
      // then desi-first, then the rest; unselecting all = full list.
      final allGenres =
          kBrowseGenres.where((g) => g != 'All' && g != 'Trending').toList();
      final seenPills = <String>{'All'};
      final singlesPills = [
        'All',
        ..._userPreferredGenres.where(
            (g) => allGenres.contains(g) && seenPills.add(g)),
        ...desiFirst.where((g) => allGenres.contains(g) && seenPills.add(g)),
        ...allGenres.where(seenPills.add),
      ];

      // Dedicated Online tab: accessible even if local library is empty
      return _OnlineView(
        isDark: isDark,
        accentColor: widget.accentColor,
        youtubeService: _youtubeService,
        onPlaySelected: widget.onPlaySelected,
        isShuffling: _isShuffling,
        onShuffleAll: _handleShuffleAll,
        // ONLY the pool fetched for the labelled genre. Mixing in
        // Featured/feed pools put other genres' songs under the
        // "Trending in <genre>" heading (27 Dec screenshot).
        trendingTracks: [
          ..._popularOnlinePool.take(24),
          ..._trendingExtra,
        ],
        trendingLabel: _trendingLabel,
        isFeedLoading: _isLoadingFeed,
        mixes: _mixes,
        isMixesLoading: _isMixesLoading,
        mixesError: _mixesError,
        onRetryMixes: _loadMixes,
        onLoadMoreMixes: _loadMoreMixes,
        isLoadingMoreMixes: _isLoadingMoreMixes,
        onLoadMoreTrending: _loadMoreTrending,
        isLoadingMoreTrending: _isLoadingMoreTrending,
        onPlayMix: _playMix,
        singles: _singles,
        isSinglesLoading: _isSinglesLoading,
        singlesError: _singlesError,
        onRetrySingles: () => _loadSingles(refresh: true),
        availableSinglesGenres: singlesPills,
        selectedSinglesGenre: _selectedSinglesGenre,
        onSelectSinglesGenre: (genre) {
          if (_selectedSinglesGenre == genre) return;
          HapticFeedback.selectionClick();
          _scrollHomeToTop();
          setState(() {
            _selectedSinglesGenre = genre;
          });
          _loadSingles(refresh: true);
        },
        onLoadMoreSingles: _loadMoreSingles,
        isSinglesLoadingMore: _isSinglesLoadingMore,
        onTrackPlayed: (t) => _recordOnlinePlayHistory(t, genre: _selectedSinglesGenre),
      );
    }

    if (_selectedTabIndex == 1) {
      if (!_hasPermission) {
        return _EmptyStateCard(
          accentColor: widget.accentColor,
          icon: Icons.security_rounded,
          title: 'Permission Required',
          subtitle: 'Storage access is needed to discover your local audio files.',
          buttonText: 'Grant Access',
          onAction: _rescanLibrary,
        );
      }

      if (_activeTracks.isEmpty) {
        return _EmptyStateCard(
          accentColor: widget.accentColor,
          icon: Icons.audio_file_outlined,
          title: 'Offline Library Empty',
          subtitle: 'No audio files detected on your device storage. Add music files or rescan storage.',
          buttonText: 'Rescan Storage',
          onAction: _rescanLibrary,
        );
      }

      return _OfflineView(
        accentColor: widget.accentColor,
        activeTracks: _activeTracks,
        filteredTracks: _filteredTracks,
        yourMusicVisibleCount: _offlineYourMusicVisible,
        displayRail: _displayRail,
        groupedCollections: _groupedCollections,
        recommendations: _recommendations,
        recentlyPlayed: _recentlyPlayed,
        onPlaySelected: widget.onPlaySelected,
        onNavigateToLibrary: widget.onNavigateToLibrary,
        onRescan: _rescanLibrary,
        onSwitchToOffline: () {
          setState(() => _selectedTabIndex = 1);
        },
        onSwitchToOnline: () {
          setState(() => _selectedTabIndex = 2);
          _loadOnlineTabIfNeeded();
        },
      );
    }

    // Default tab: _selectedTabIndex == 0 ("For You")
    // Renders mixed content when local tracks exist, or pure online content when device has 0 local tracks.
    return _HomeBody(
      accentColor: widget.accentColor,
      activeTracks: _activeTracks,
      filteredTracks: _filteredTracks,
      displayRail: _displayRail,
      groupedCollections: _groupedCollections,
      dynamicCategories: _dynamicCategories,
      selectedCategory: _selectedCategory,
      recommendations: _recommendations,
      recentlyPlayed: _recentlyPlayed,
      onlineFeedPool: _onlineFeedPool,
      featuredOnlinePool: _featuredOnlinePool,
      popularOnlinePool: _popularOnlinePool,
      yourMusicOnlinePool: _yourMusicOnlinePool,
      newReleasesPool: _newReleasesPool,
      becausePool: _becausePool,
      becauseArtist: _becauseArtist,
      topGenrePool: _topGenrePool,
      topGenreLabel: _topGenreLabel,
      moreForYouPool: _moreForYouPool,
      isLoadingMoreForYou: _isLoadingMoreForYou,
      isFeedLoading: _isLoadingFeed,
      youtubeService: _youtubeService,
      onPlaySelected: widget.onPlaySelected,
      onNavigateToLibrary: widget.onNavigateToLibrary,
      onNavigateToSearch: widget.onNavigateToSearch,
      onSetCategory: _setCategory,
      onRescan: _rescanLibrary,
      onSwitchToOffline: () {
        setState(() => _selectedTabIndex = 1);
      },
      onSwitchToOnline: () {
        setState(() => _selectedTabIndex = 2);
        _loadOnlineTabIfNeeded();
      },
    );
  }
}


// ── Distinct animated world per Home tab ──
class _TabWorldBackground extends StatefulWidget {
  const _TabWorldBackground({
    super.key,
    required this.tabIndex,
    required this.isDark,
    this.animate = true,
  });
  final int tabIndex;
  final bool isDark;

  /// False while the feed scrolls: the full-screen gradient/orb/wave
  /// repaint is the single most expensive thing competing with scroll
  /// raster on a low-end GPU, so it freezes during scroll and resumes
  /// the moment the feed settles.
  final bool animate;
  @override
  State<_TabWorldBackground> createState() => _TabWorldBackgroundState();
}

class _TabWorldBackgroundState extends State<_TabWorldBackground>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(seconds: 14));
  void _syncAnimation() {
    final reduce = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (widget.animate && !reduce) {
      if (!_c.isAnimating) _c.repeat(reverse: true);
    } else if (_c.isAnimating) {
      _c.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant _TabWorldBackground old) {
    super.didUpdateWidget(old);
    if (old.animate != widget.animate) _syncAnimation();
  }

  @override
  void dispose() { _c.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: AnimatedBuilder(
          animation: _c,
          // Quantize t to ~10 steps/sec: the drift is slow, so 10fps
          // looks identical but repaints the full-screen gradients a
          // sixth as often (shouldRepaint sees an unchanged t).
          builder: (_, __) => CustomPaint(
            painter: _TabWorldPainter(
              t: (_c.value * 140).round() / 140,
              tab: widget.tabIndex,
              isDark: widget.isDark,
            ),
            size: Size.infinite,
          ),
        ),
      );
}

class _TabWorldPainter extends CustomPainter {
  _TabWorldPainter({required this.t, required this.tab, required this.isDark});
  final double t;
  final int tab;
  final bool isDark;

  // Deep, muted world tints — deliberately desaturated and dark.
  // The previous bright violet/pink/teal/cyan palette stacked on top of
  // the shared AmbientBackground and read as shiny (user report 26 Dec:
  // "colors bohat shine kr rhy, deep look ni aa rhi"). Each tab keeps its
  // own hue family, but only as a faint tint over a near-black base.
  //   For You  — deep plum-violet black
  //   Offline  — deep teal-emerald black
  //   Online   — deep steel-blue black
  List<Color> get _base => switch (tab) {
        1 => isDark
            ? const [Color(0xFF071310), Color(0xFF050E0C), Color(0xFF030807)]
            : const [Color(0xFFE8F1ED), Color(0xFFF2F7F4), Color(0xFFE2EDE8)],
        2 => isDark
            ? const [Color(0xFF060D18), Color(0xFF050A13), Color(0xFF03060C)]
            : const [Color(0xFFE6EDF5), Color(0xFFF1F5FA), Color(0xFFDFE8F2)],
        _ => isDark
            ? const [Color(0xFF0C0817), Color(0xFF090614), Color(0xFF05040C)]
            : const [Color(0xFFECE8F5), Color(0xFFF5F2FA), Color(0xFFE4DEF0)],
      };

  List<Color> get _tints => switch (tab) {
        1 => const [Color(0xFF1E4A42), Color(0xFF27594C), Color(0xFF1C4450)],
        2 => const [Color(0xFF1E3A57), Color(0xFF254A63), Color(0xFF24365C)],
        _ => const [Color(0xFF35265C), Color(0xFF4A3358), Color(0xFF2C2150)],
      };

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final base = _base;
    final tints = _tints;

    // 1. Opaque deep base — covers the brighter shared ambient layer
    // underneath so the two no longer stack into a shiny wash.
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: base,
          stops: const [0, 0.55, 1],
        ).createShader(rect),
    );

    // 2. Very faint drifting tint orbs (dark tints, soft falloff).
    void orb(double fx, double fy, double r, Color c, double ph) {
      final center = Offset(
        size.width * fx + math.sin((t + ph) * math.pi * 2) * size.width * 0.05,
        size.height * fy +
            math.cos((t + ph) * math.pi * 2) * size.height * 0.035,
      );
      final oRect = Rect.fromCircle(center: center, radius: r);
      canvas.drawCircle(
        center,
        r,
        Paint()
          ..shader = RadialGradient(
            colors: [
              c.withValues(alpha: isDark ? 0.55 : 0.30),
              c.withValues(alpha: isDark ? 0.18 : 0.10),
              c.withValues(alpha: 0),
            ],
            stops: const [0, 0.55, 1],
          ).createShader(oRect),
      );
    }

    orb(0.08, 0.04, size.width * 0.62, tints[0], 0);
    orb(0.98, 0.32, size.width * 0.52, tints[1], 0.33);
    orb(0.78, 0.86, size.width * 0.66, tints[2], 0.66);

    // 3. Deep vignette: darker edges/bottom for the premium deep look.
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.black.withValues(alpha: isDark ? 0.18 : 0),
            Colors.transparent,
            Colors.black.withValues(alpha: isDark ? 0.42 : 0.04),
          ],
          stops: const [0, 0.45, 1],
        ).createShader(rect),
    );

    // 4. Barely-there floating notes.
    final notePaint = Paint()
      ..color = Colors.white.withValues(alpha: isDark ? 0.035 : 0.10);
    const notes = [
      (0.86, 0.16, 24.0),
      (0.12, 0.44, 19.0),
      (0.66, 0.58, 16.0),
      (0.30, 0.74, 22.0),
    ];
    for (var i = 0; i < notes.length; i++) {
      final (fx, fy, sz) = notes[i];
      final o = Offset(
        size.width * fx,
        size.height * fy + math.sin((t * 2 + i * 0.37) * math.pi * 2) * 8,
      );
      canvas.save();
      canvas.translate(o.dx, o.dy);
      canvas.rotate(-0.35);
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset.zero,
          width: sz * 0.72,
          height: sz * 0.52,
        ),
        notePaint,
      );
      canvas.restore();
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
              o.dx + sz * 0.30, o.dy - sz * 1.15, sz * 0.11, sz * 1.15),
          const Radius.circular(99),
        ),
        notePaint,
      );
    }

    // 5. Faint equalizer wave along the bottom, in the muted tint.
    const bars = 36;
    final barW = size.width / bars;
    for (var i = 0; i < bars; i++) {
      final wave = (math.sin(i * 0.55 + t * math.pi * 4) + 1) / 2;
      final h = 10 + wave * size.height * 0.04;
      final barRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(i * barW + barW * 0.28, size.height - h, barW * 0.44, h),
        const Radius.circular(99),
      );
      canvas.drawRRect(
        barRect,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [
              tints[1].withValues(alpha: isDark ? 0.35 : 0.18),
              tints[1].withValues(alpha: 0),
            ],
          ).createShader(barRect.outerRect),
      );
    }
  }

  @override
  bool shouldRepaint(_TabWorldPainter old) =>
      old.t != t || old.tab != tab || old.isDark != isDark;
}

// ─────────────────────────── Scanning Visualizer & Feed Preparation ───────────────────────────

class _HomeScanningVisualizer extends StatefulWidget {
  final Color accentColor;
  final bool isDark;
  final ScanProgress? progress;

  const _HomeScanningVisualizer({
    required this.accentColor,
    required this.isDark,
    this.progress,
  });

  @override
  State<_HomeScanningVisualizer> createState() => _HomeScanningVisualizerState();
}

class _HomeScanningVisualizerState extends State<_HomeScanningVisualizer>
    with TickerProviderStateMixin {
  late final AnimationController _waveController;
  late final AnimationController _pulseController;
  late final AnimationController _rotationController;
  Timer? _tipTimer;
  int _tipIndex = 0;

  static const List<String> _scanningTips = [
    '🎧 AI Neural Audio Engine analyzing local directories...',
    '✨ Deep spectrum analysis separating music from voice notes...',
    '🎵 Curating Pakistani, Indian, Sufi & Bollywood soundscapes...',
    '⚡ Pre-generating dynamic waveforms & high-fidelity caching...',
    '🔥 Dual-layer indexing active: offline library & streaming sync...',
    '🚀 Finalizing tailored recommendations for your For You feed...',
  ];

  @override
  void initState() {
    super.initState();
    _waveController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    )..repeat(reverse: true);

    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..repeat(reverse: true);

    _rotationController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 14),
    )..repeat();

    _tipTimer = Timer.periodic(const Duration(milliseconds: 3200), (t) {
      if (mounted) {
        setState(() {
          _tipIndex = (_tipIndex + 1) % _scanningTips.length;
        });
      }
    });
  }

  @override
  void dispose() {
    _waveController.dispose();
    _pulseController.dispose();
    _rotationController.dispose();
    _tipTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.isDark;
    final accentColor = widget.accentColor;
    final prog = widget.progress ?? const ScanProgress();
    final pct = (prog.percentage * 100).toInt().clamp(0, 100);

    return AnimatedBuilder(
      animation: Listenable.merge([_waveController, _pulseController, _rotationController]),
      builder: (context, _) {
        final waveVal = _waveController.value;
        final pulseVal = _pulseController.value;
        final rotVal = _rotationController.value;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Main Engaging Visualizer Showcase Card ──
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(24),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: isDark
                      ? [
                          const Color(0xFF161E33).withValues(alpha: 0.95),
                          const Color(0xFF0F1422).withValues(alpha: 0.95),
                        ]
                      : [
                          Colors.white.withValues(alpha: 0.95),
                          const Color(0xFFF1F5F9).withValues(alpha: 0.90),
                        ],
                ),
                border: Border.all(
                  color: accentColor.withValues(alpha: 0.35 + waveVal * 0.25),
                  width: 1.5,
                ),
                boxShadow: [
                  BoxShadow(
                    color: accentColor.withValues(alpha: 0.18 + pulseVal * 0.12),
                    blurRadius: 24,
                    spreadRadius: 2,
                    offset: const Offset(0, 8),
                  ),
                  BoxShadow(
                    color: const Color(0xFFFF2E7E).withValues(alpha: 0.10 * waveVal),
                    blurRadius: 30,
                    spreadRadius: -4,
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Top Row: Rotating Orb + Title + Percentage
                  Row(
                    children: [
                      // Glowing sound orb with rotating dashes
                      Stack(
                        alignment: Alignment.center,
                        children: [
                          // Outer pulse ripple
                          Container(
                            width: 60 + pulseVal * 8,
                            height: 60 + pulseVal * 8,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: accentColor.withValues(alpha: 0.08 * (1 - pulseVal)),
                            ),
                          ),
                          // Rotating border
                          Transform.rotate(
                            angle: rotVal * 2 * math.pi,
                            child: Container(
                              width: 54,
                              height: 54,
                              decoration: const BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: SweepGradient(
                                  colors: [
                                    Color(0xFF3B82F6),
                                    Color(0xFFFF2E7E),
                                    Color(0xFF9933FF),
                                    Color(0xFF3B82F6),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          // Inner disc
                          Container(
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: isDark ? const Color(0xFF0E1424) : Colors.white,
                              boxShadow: [
                                BoxShadow(
                                  color: accentColor.withValues(alpha: 0.4),
                                  blurRadius: 8,
                                )
                              ],
                            ),
                            child: Center(
                              child: Icon(
                                Icons.graphic_eq_rounded,
                                color: accentColor,
                                size: 24,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(width: 16),
                      // Title & subtitle
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'Curating Your Sound',
                                  style: TextStyle(
                                    fontFamily: AppTypography.uiFont,
                                    fontSize: 17,
                                    fontWeight: FontWeight.w800,
                                    color: _HomeColors.primaryText(isDark),
                                    letterSpacing: -0.3,
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(12),
                                    color: accentColor.withValues(alpha: 0.15),
                                    border: Border.all(
                                      color: accentColor.withValues(alpha: 0.4),
                                      width: 1,
                                    ),
                                  ),
                                  child: Text(
                                    '$pct%',
                                    style: TextStyle(
                                      fontFamily: AppTypography.uiFont,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                      color: accentColor,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Indexing audio library & neural discovery...',
                              style: TextStyle(
                                fontFamily: AppTypography.uiFont,
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: _HomeColors.secondaryText(isDark),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 20),

                  // ── Multi-band Equalizer Waveform Spectrum ──
                  Container(
                    height: 52,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      color: isDark
                          ? Colors.black.withValues(alpha: 0.35)
                          : const Color(0xFFF8FAFC),
                      border: Border.all(
                        color: isDark ? Colors.white10 : Colors.black12,
                        width: 1,
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: List.generate(24, (i) {
                        final phase = (i / 24.0) * math.pi * 2;
                        final h = 10.0 + 28.0 * (0.35 + 0.65 * math.sin(phase + waveVal * math.pi).abs());
                        final Color barColor = i % 3 == 0
                            ? const Color(0xFFFF2E7E)
                            : (i % 2 == 0 ? accentColor : const Color(0xFF9933FF));

                        return Container(
                          width: 4.5,
                          height: h,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(3),
                            gradient: LinearGradient(
                              begin: Alignment.bottomCenter,
                              end: Alignment.topCenter,
                              colors: [
                                barColor.withValues(alpha: 0.6),
                                barColor,
                              ],
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: barColor.withValues(alpha: 0.4),
                                blurRadius: 4,
                                spreadRadius: -1,
                              ),
                            ],
                          ),
                        );
                      }),
                    ),
                  ),

                  const SizedBox(height: 16),

                  // ── Glowing Gradient Progress Bar ──
                  Stack(
                    children: [
                      Container(
                        height: 6,
                        width: double.infinity,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(3),
                          color: isDark ? Colors.white12 : Colors.black12,
                        ),
                      ),
                      FractionallySizedBox(
                        widthFactor: (prog.percentage).clamp(0.04, 1.0),
                        child: Container(
                          height: 6,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(3),
                            gradient: LinearGradient(
                              colors: [
                                accentColor,
                                const Color(0xFFFF2E7E),
                              ],
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: const Color(0xFFFF2E7E).withValues(alpha: 0.6),
                                blurRadius: 8,
                                spreadRadius: 1,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 14),

                  // Stats Row: Scanned Count & Categorized Music Count
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.folder_copy_rounded,
                            size: 14,
                            color: accentColor,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            prog.scannedCount > 0
                                ? '${prog.scannedCount} audio files scanned'
                                : 'Scanning storage...',
                            style: TextStyle(
                              fontFamily: AppTypography.uiFont,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: _HomeColors.primaryText(isDark),
                            ),
                          ),
                        ],
                      ),
                      Row(
                        children: [
                          const Icon(
                            Icons.library_music_rounded,
                            size: 14,
                            color: Color(0xFFFF2E7E),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            prog.classifiedMusicCount > 0
                                ? '${prog.classifiedMusicCount} songs ready'
                                : 'Classifying genres...',
                            style: TextStyle(
                              fontFamily: AppTypography.uiFont,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: const Color(0xFFFF2E7E),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),

                  // Live file ticker if scanning a file
                  if (prog.currentFilePath.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: isDark ? Colors.white.withValues(alpha: 0.05) : Colors.black.withValues(alpha: 0.04),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: accentColor.withValues(alpha: 0.2),
                          width: 1,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.radar_rounded,
                            size: 13,
                            color: accentColor,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Scanning: ${prog.currentFilePath.replaceAll('\\', '/').split('/').last}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: AppTypography.uiFont,
                                fontSize: 11,
                                color: _HomeColors.secondaryText(isDark),
                                fontStyle: FontStyle.italic,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  const SizedBox(height: 14),

                  // Rotating AI Music Insight / Quote
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 500),
                    child: Text(
                      _scanningTips[_tipIndex],
                      key: ValueKey<int>(_tipIndex),
                      style: TextStyle(
                        fontFamily: AppTypography.uiFont,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: isDark ? const Color(0xFFB4C6E7) : const Color(0xFF475569),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 28),

            // ── Skeleton Previews Below ──
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Container(
                    width: 16,
                    height: 16,
                    decoration: BoxDecoration(
                      color: accentColor.withValues(alpha: 0.3),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Preparing Your Daily Soundscape...',
                    style: TextStyle(
                      fontFamily: AppTypography.uiFont,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: _HomeColors.secondaryText(isDark),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Container(
              height: 200,
              margin: const EdgeInsets.symmetric(horizontal: 20),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                gradient: LinearGradient(
                  colors: isDark
                      ? [
                          Colors.white.withValues(alpha: 0.04 + waveVal * 0.04),
                          Colors.white.withValues(alpha: 0.02),
                        ]
                      : [
                          Colors.black.withValues(alpha: 0.03 + waveVal * 0.03),
                          Colors.black.withValues(alpha: 0.01),
                        ],
                ),
                border: Border.all(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.08)
                      : Colors.black.withValues(alpha: 0.05),
                ),
              ),
              child: Center(
                child: Icon(
                  Icons.headphones_rounded,
                  size: 48,
                  color: accentColor.withValues(alpha: 0.2 + waveVal * 0.2),
                ),
              ),
            ),
            const SizedBox(height: 24),
          ],
        );
      },
    );
  }
}

// ─────────────────────────── Body ───────────────────────────

class _HomeBody extends StatelessWidget {
  final Color accentColor;
  final List<Track> activeTracks;
  final List<Track> filteredTracks;
  final List<Track> displayRail;
  final Map<String, List<Track>> groupedCollections;
  final List<String> dynamicCategories;
  final String selectedCategory;
  final RecommendationBatch recommendations;
  final List<Track> recentlyPlayed;
  final List<OnlineSearchResult> onlineFeedPool;
  final List<OnlineSearchResult> featuredOnlinePool;
  final List<OnlineSearchResult> popularOnlinePool;
  final List<OnlineSearchResult> yourMusicOnlinePool;
  final List<OnlineSearchResult> newReleasesPool;
  final List<OnlineSearchResult> becausePool;
  final String? becauseArtist;
  final List<OnlineSearchResult> topGenrePool;
  final String? topGenreLabel;
  final List<OnlineSearchResult> moreForYouPool;
  final bool isLoadingMoreForYou;
  final bool isFeedLoading;
  final YoutubeService youtubeService;
  final void Function(List<Track>, int) onPlaySelected;
  final void Function(String?) onNavigateToLibrary;
  final VoidCallback onNavigateToSearch;
  final Function(String) onSetCategory;
  final VoidCallback onRescan;
  final VoidCallback onSwitchToOffline;
  final VoidCallback onSwitchToOnline;

  const _HomeBody({
    required this.accentColor,
    required this.activeTracks,
    required this.filteredTracks,
    required this.displayRail,
    required this.groupedCollections,
    required this.dynamicCategories,
    required this.selectedCategory,
    required this.recommendations,
    required this.recentlyPlayed,
    required this.onlineFeedPool,
    required this.featuredOnlinePool,
    required this.popularOnlinePool,
    required this.yourMusicOnlinePool,
    this.newReleasesPool = const [],
    this.becausePool = const [],
    this.becauseArtist,
    this.topGenrePool = const [],
    this.topGenreLabel,
    this.moreForYouPool = const [],
    this.isLoadingMoreForYou = false,
    this.isFeedLoading = false,
    required this.youtubeService,
    required this.onPlaySelected,
    required this.onNavigateToLibrary,
    required this.onNavigateToSearch,
    required this.onSetCategory,
    required this.onRescan,
    required this.onSwitchToOffline,
    required this.onSwitchToOnline,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    // No hardcoded seed songs: they showed the same tracks to every
    // user before/without a real genre-mix load.
    final effectivePool = onlineFeedPool;

    final effectiveFeaturedPool = featuredOnlinePool.isNotEmpty
        ? featuredOnlinePool
        : effectivePool;

    final effectivePopularPool = popularOnlinePool.isNotEmpty
        ? popularOnlinePool
        : effectivePool;

    final effectiveYourMusicPool = yourMusicOnlinePool.isNotEmpty
        ? yourMusicOnlinePool
        : effectivePool;

    // Deduplication tracker across For You sections in strict priority order:
    // 1. Featured (first) -> 2. Popular Songs (second) -> 3. Your Music (third)
    final Set<String> alreadyShown = {};

    // Offline + online mix in EVERY main section (user 27 Dec:
    // "enme ab just online q hai offline q ni"). Local candidates
    // lead with the intelligent rail / heavy rotation, then the
    // library; the builder interleaves 1 offline / 1 online and
    // backfills from whichever side has songs, so sections also
    // show instantly from offline while online is still loading.
    final localMixPool = <Track>[];
    final localSeen = <String>{};
    for (final t in [
      ...displayRail,
      ...recommendations.heavyRotation,
      ...recommendations.dailyMix,
      ...(filteredTracks.isNotEmpty ? filteredTracks : activeTracks),
    ]) {
      if (localSeen.add(_trackUniqueKey(t))) localMixPool.add(t);
    }

    // ── Priority 1: Featured (Personalized to user's selected genres) ──
    final featuredItems = _buildDeduplicatedSection(
      localPool: localMixPool,
      onlinePool: effectiveFeaturedPool,
      alreadyShown: alreadyShown,
      targetCount: 6,
      minCount: 4,
    );
    final featuredLocal = featuredItems
        .where((item) => !item.isOnline && item.localTrack != null)
        .map((item) => item.localTrack!)
        .toList();

    // ── Priority 2: Popular Songs (Trending & Latest Pakistani and Indian hits) ──
    final popularItems = _buildDeduplicatedSection(
      localPool: localMixPool,
      onlinePool: effectivePopularPool,
      alreadyShown: alreadyShown,
      targetCount: 15,
      minCount: 6,
    );
    final popularLocal = popularItems
        .where((item) => !item.isOnline && item.localTrack != null)
        .map((item) => item.localTrack!)
        .toList();

    // Section: Recently Played / Jump Back In (replacing Recommended For You)
    final recentTracks = recentlyPlayed.isNotEmpty
        ? recentlyPlayed
        : (activeTracks.isNotEmpty
            ? (recommendations.heavyRotation.isNotEmpty
                ? recommendations.heavyRotation
                : recommendations.dailyMix)
            : const <Track>[]);
    final hasRealRecents = recentlyPlayed.isNotEmpty;

    List<_HomeFeedItem> onlineSection(List<OnlineSearchResult> pool, int n) {
      final items = <_HomeFeedItem>[];
      for (final o in pool) {
        final key = _onlineUniqueKey(o);
        if (alreadyShown.contains(key)) continue;
        alreadyShown.add(key);
        items.add(_HomeFeedItem.online(o));
        if (items.length >= n) break;
      }
      return items;
    }

    final newReleaseItems = _buildDeduplicatedSection(
      localPool: localMixPool,
      onlinePool: newReleasesPool,
      alreadyShown: alreadyShown,
      targetCount: 15,
      minCount: 6,
    );
    final newReleaseLocal = newReleaseItems
        .where((item) => !item.isOnline && item.localTrack != null)
        .map((item) => item.localTrack!)
        .toList();

    // ── Priority 3: Your Music (Top searches across all genres) ──
    final musicItems = _buildDeduplicatedSection(
      localPool: filteredTracks.isNotEmpty ? filteredTracks : activeTracks,
      onlinePool: effectiveYourMusicPool,
      alreadyShown: alreadyShown,
      targetCount: 24,
      minCount: 8,
    );
    final musicLocal = musicItems
        .where((item) => !item.isOnline && item.localTrack != null)
        .map((item) => item.localTrack!)
        .toList();

    final becauseItems = becauseArtist == null
        ? const <_HomeFeedItem>[]
        : onlineSection(becausePool, 15);
    final topGenreItems = topGenreLabel == null
        ? const <_HomeFeedItem>[]
        : onlineSection(topGenrePool, 15);
    final moreForYouItems = onlineSection(moreForYouPool, 2000);

    // Recordings
    final recordings = groupedCollections['Recordings'] ?? [];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Low music quantity card if user has fewer than 5 local tracks
        if (activeTracks.isNotEmpty && activeTracks.length < 5) ...[
          _LowMusicPromptCard(
            accentColor: accentColor,
            isDark: isDark,
            isCompletelyEmpty: false,
            trackCount: activeTracks.length,
            onSwitchToOnline: onSwitchToOnline,
            onRescan: onRescan,
          ),
          const SizedBox(height: 24),
        ],

        // Skeleton first paint: sections never just appear late /
        // look deleted while the genre-mix feed loads.
        if (isFeedLoading && featuredItems.isEmpty) ...[
          _SectionLabel(
            label: 'For You',
            icon: Icons.auto_awesome_rounded,
            accentColor: _sectionForYou,
          ),
          const SizedBox(height: 14),
          SkeletonHero(isDark: isDark),
          const SizedBox(height: 32),
          _SectionLabel(
            label: 'Trending Now',
            icon: Icons.trending_up_rounded,
            accentColor: _sectionTrending,
          ),
          const SizedBox(height: 14),
          SkeletonCardStrip(isDark: isDark),
          const SizedBox(height: 32),
        ],

        // ── 1. Hero Carousel (Featured) ──
        if (featuredItems.isNotEmpty) ...[
          _SectionLabel(
            label: 'For You',
            icon: Icons.auto_awesome_rounded,
            accentColor: _sectionForYou,
            actionLabel: 'Play All',
            actionIcon: Icons.play_arrow_rounded,
            onAction: () => _playSectionItems(
              context,
              featuredItems,
              shuffle: false,
              accentColor: accentColor,
              youtubeService: youtubeService,
              onPlaySelected: onPlaySelected,
            ),
          ),
          const SizedBox(height: 14),
          _HeroCarousel(
            items: featuredItems,
            localTracks: featuredLocal,
            accentColor: accentColor,
            youtubeService: youtubeService,
            onPlaySelected: onPlaySelected,
          ),
          const SizedBox(height: 32),
        ],

        // ── 2. Popular Songs — compact horizontal cards ──
        if (popularItems.isNotEmpty) ...[
          _SectionLabel(
            label: 'Trending Now',
            icon: Icons.trending_up_rounded,
            accentColor: _sectionTrending,
            actionLabel: 'Shuffle All',
            actionIcon: Icons.shuffle_rounded,
            onAction: () => _playSectionItems(
              context,
              popularItems,
              shuffle: true,
              accentColor: accentColor,
              youtubeService: youtubeService,
              onPlaySelected: onPlaySelected,
            ),
          ),
          const SizedBox(height: 14),
          _PopularSongsStrip(
            items: popularItems,
            localTracks: popularLocal,
            accentColor: accentColor,
            youtubeService: youtubeService,
            onPlaySelected: onPlaySelected,
          ),
          const SizedBox(height: 32),
        ],

        // ── New Releases (latest, taste-ranked on top) ──
        if (newReleaseItems.isNotEmpty) ...[
          _SectionLabel(
            label: 'New Releases',
            icon: Icons.new_releases_rounded,
            accentColor: _sectionNewReleases,
            actionLabel: 'Play All',
            actionIcon: Icons.play_arrow_rounded,
            onAction: () => _playSectionItems(
              context,
              newReleaseItems,
              shuffle: false,
              accentColor: accentColor,
              youtubeService: youtubeService,
              onPlaySelected: onPlaySelected,
            ),
          ),
          const SizedBox(height: 14),
          _PopularSongsStrip(
            items: newReleaseItems,
            localTracks: newReleaseLocal,
            accentColor: accentColor,
            youtubeService: youtubeService,
            onPlaySelected: onPlaySelected,
          ),
          const SizedBox(height: 32),
        ],

        // ── 3. Recently Played / Jump Back In ──
        if (recentTracks.isNotEmpty) ...[
          _SectionLabel(
            label: hasRealRecents ? 'Jump Back In' : 'Recommended For You',
            icon: hasRealRecents ? Icons.history_rounded : Icons.recommend_rounded,
            accentColor: _sectionJumpBack,
            onSeeAll: () => onNavigateToLibrary('History'),
          ),
          const SizedBox(height: 14),
          _RecentlyPlayedRow(
            tracks: recentTracks,
            accentColor: accentColor,
            onPlaySelected: onPlaySelected,
          ),
          const SizedBox(height: 32),
        ],

        // ── 4. Music List — Your Music (Offline & Online) ──
        if (musicItems.isNotEmpty) ...[
          _SectionLabel(
            label: 'Your Music',
            icon: Icons.library_music_rounded,
            accentColor: _sectionYourMusic,
            actionLabel: 'Shuffle All',
            actionIcon: Icons.shuffle_rounded,
            onAction: () => _playSectionItems(
              context,
              musicItems,
              shuffle: true,
              accentColor: accentColor,
              youtubeService: youtubeService,
              onPlaySelected: onPlaySelected,
            ),
          ),
          const SizedBox(height: 14),
          _MusicListSection(
            items: musicItems,
            localTracks: musicLocal,
            accentColor: accentColor,
            youtubeService: youtubeService,
            onPlaySelected: onPlaySelected,
          ),
          const SizedBox(height: 32),
        ],

        if (becauseItems.isNotEmpty) ...[
          _SectionLabel(
            label: 'Because you listened to $becauseArtist',
            icon: Icons.favorite_rounded,
            accentColor: _sectionBecause,
            actionLabel: 'Play All',
            actionIcon: Icons.play_arrow_rounded,
            onAction: () => _playSectionItems(
              context,
              becauseItems,
              shuffle: false,
              accentColor: accentColor,
              youtubeService: youtubeService,
              onPlaySelected: onPlaySelected,
            ),
          ),
          const SizedBox(height: 14),
          _PopularSongsStrip(
            items: becauseItems,
            localTracks: const [],
            accentColor: accentColor,
            youtubeService: youtubeService,
            onPlaySelected: onPlaySelected,
          ),
          const SizedBox(height: 32),
        ],

        if (topGenreItems.isNotEmpty) ...[
          _SectionLabel(
            label: 'Your Top Genre · $topGenreLabel',
            icon: Icons.emoji_events_rounded,
            accentColor: _sectionTopGenre,
            actionLabel: 'Shuffle All',
            actionIcon: Icons.shuffle_rounded,
            onAction: () => _playSectionItems(
              context,
              topGenreItems,
              shuffle: true,
              accentColor: accentColor,
              youtubeService: youtubeService,
              onPlaySelected: onPlaySelected,
            ),
          ),
          const SizedBox(height: 14),
          _PopularSongsStrip(
            items: topGenreItems,
            localTracks: const [],
            accentColor: accentColor,
            youtubeService: youtubeService,
            onPlaySelected: onPlaySelected,
          ),
          const SizedBox(height: 32),
        ],

        // ── 5. Recordings — moved exact after Your Music ──
        if (recordings.isNotEmpty) ...[
          _SectionLabel(
            label: 'Recordings',
            icon: Icons.mic_rounded,
            accentColor: _sectionRecordings,
          ),
          const SizedBox(height: 14),
          _RecordingsCard(
            tracks: recordings,
            accentColor: accentColor,
            onPlaySelected: onPlaySelected,
          ),
          const SizedBox(height: 32),
        ],
        // Infinite tail — grows as the user scrolls (see _loadMoreForYou).
        if (moreForYouItems.isNotEmpty || isLoadingMoreForYou) ...[
          _SectionLabel(
            label: 'More For You',
            icon: Icons.all_inclusive_rounded,
            accentColor: _sectionMoreForYou,
            actionLabel: moreForYouItems.isEmpty ? null : 'Play All',
            actionIcon: Icons.play_arrow_rounded,
            onAction: moreForYouItems.isEmpty
                ? null
                : () => _playSectionItems(
                      context,
                      moreForYouItems,
                      shuffle: false,
                      accentColor: accentColor,
                      youtubeService: youtubeService,
                      onPlaySelected: onPlaySelected,
                    ),
          ),
          const SizedBox(height: 14),
          if (moreForYouItems.isNotEmpty)
            _MusicListSection(
              items: moreForYouItems,
              localTracks: const [],
              accentColor: accentColor,
              youtubeService: youtubeService,
              onPlaySelected: onPlaySelected,
            ),
          if (isLoadingMoreForYou)
            SkeletonTrackRows(isDark: isDark, count: 3),
          const SizedBox(height: 32),
        ],

      ],
    );
  }
}

// ─────────────────────────── Offline View ───────────────────────────

class _OfflineView extends StatelessWidget {
  final Color accentColor;
  final List<Track> activeTracks;
  final List<Track> filteredTracks;

  /// How many "Your Music" rows are revealed so far; grows by page
  /// as the user scrolls until every library track is shown.
  final int yourMusicVisibleCount;
  final List<Track> displayRail;
  final Map<String, List<Track>> groupedCollections;
  final RecommendationBatch recommendations;
  final List<Track> recentlyPlayed;
  final void Function(List<Track>, int) onPlaySelected;
  final void Function(String?) onNavigateToLibrary;
  final VoidCallback onRescan;
  final VoidCallback onSwitchToOffline;
  final VoidCallback onSwitchToOnline;

  const _OfflineView({
    required this.accentColor,
    required this.activeTracks,
    required this.filteredTracks,
    required this.yourMusicVisibleCount,
    required this.displayRail,
    required this.groupedCollections,
    required this.recommendations,
    required this.recentlyPlayed,
    required this.onPlaySelected,
    required this.onNavigateToLibrary,
    required this.onRescan,
    required this.onSwitchToOffline,
    required this.onSwitchToOnline,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    // Pure local Popular Songs (no interleaving, no online items)
    final popularLocal = displayRail.take(15).toList();
    final popularItems = popularLocal.map((t) => _HomeFeedItem.local(t)).toList();

    final recentTracks = recentlyPlayed.isNotEmpty
        ? recentlyPlayed
        : (recommendations.heavyRotation.isNotEmpty
            ? recommendations.heavyRotation
            : recommendations.dailyMix);
    final hasRealRecents = recentlyPlayed.isNotEmpty;
    // Whole library, revealed page by page on scroll — no 15 cap.
    final listTracks =
        filteredTracks.take(yourMusicVisibleCount).toList();
    final recordings = groupedCollections['Recordings'] ?? [];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Low music quantity card if user has fewer than 5 local tracks
        if (activeTracks.length < 5) ...[
          _LowMusicPromptCard(
            accentColor: accentColor,
            isDark: isDark,
            isCompletelyEmpty: false,
            trackCount: activeTracks.length,
            onSwitchToOnline: onSwitchToOnline,
            onRescan: onRescan,
          ),
          const SizedBox(height: 24),
        ],

        // 1. Popular Songs (local only, zero violet accents)
        if (popularItems.isNotEmpty) ...[
          _SectionLabel(
            label: 'Popular Songs',
            icon: Icons.trending_up_rounded,
            accentColor: _sectionPopular,
            actionLabel: 'Shuffle All',
            actionIcon: Icons.shuffle_rounded,
            onAction: () => _playSectionItems(
              context,
              popularItems,
              shuffle: true,
              accentColor: accentColor,
              youtubeService: YoutubeService.instance,
              onPlaySelected: onPlaySelected,
            ),
          ),
          const SizedBox(height: 14),
          _PopularSongsStrip(
            items: popularItems,
            localTracks: popularLocal,
            accentColor: accentColor,
            youtubeService: YoutubeService.instance,
            onPlaySelected: onPlaySelected,
          ),
          const SizedBox(height: 32),
        ],


        // 3. Jump Back In / Recently Played
        if (recentTracks.isNotEmpty) ...[
          _SectionLabel(
            label: hasRealRecents ? 'Jump Back In' : 'Recommended For You',
            icon: hasRealRecents ? Icons.history_rounded : Icons.recommend_rounded,
            accentColor: _sectionJumpBack,
            onSeeAll: () => onNavigateToLibrary('History'),
          ),
          const SizedBox(height: 14),
          _RecentlyPlayedRow(
            tracks: recentTracks,
            accentColor: accentColor,
            onPlaySelected: onPlaySelected,
          ),
          const SizedBox(height: 32),
        ],

        // 4. Your Music
        if (listTracks.isNotEmpty) ...[
          _SectionLabel(
            label: 'Your Music',
            icon: Icons.library_music_rounded,
            accentColor: _sectionYourMusic,
            actionLabel: 'Shuffle All',
            actionIcon: Icons.shuffle_rounded,
            onAction: () => _playSectionItems(
              context,
              filteredTracks.map((t) => _HomeFeedItem.local(t)).toList(),
              shuffle: true,
              accentColor: accentColor,
              youtubeService: YoutubeService.instance,
              onPlaySelected: onPlaySelected,
            ),
          ),
          const SizedBox(height: 14),
          _MusicListSection(
            tracks: listTracks,
            // Queue is the whole library even if only the first
            // pages are revealed on screen so far.
            localTracks: filteredTracks,
            accentColor: accentColor,
            onPlaySelected: onPlaySelected,
          ),
          const SizedBox(height: 32),
        ],

        // 5. Recordings
        if (recordings.isNotEmpty) ...[
          _SectionLabel(
            label: 'Recordings',
            icon: Icons.mic_rounded,
            accentColor: _sectionRecordings,
          ),
          const SizedBox(height: 14),
          _RecordingsCard(
            tracks: recordings,
            accentColor: accentColor,
            onPlaySelected: onPlaySelected,
          ),
          const SizedBox(height: 32),
        ],
      ],
    );
  }
}

// ─────────────────────────── Dedicated Online View ───────────────────────────

class _OnlineView extends StatelessWidget {
  final bool isDark;
  final Color accentColor;
  final YoutubeService youtubeService;
  final void Function(List<Track>, int) onPlaySelected;
  final bool isShuffling;
  final VoidCallback onShuffleAll;
  final List<OnlineSearchResult> trendingTracks;
  final String trendingLabel;
  final bool isFeedLoading;
  final List<_OnlineMix> mixes;
  final bool isMixesLoading;
  final dynamic mixesError;
  final VoidCallback onRetryMixes;
  final VoidCallback onLoadMoreMixes;
  final bool isLoadingMoreMixes;
  final VoidCallback onLoadMoreTrending;
  final bool isLoadingMoreTrending;
  final void Function(_OnlineMix) onPlayMix;
  final List<OnlineSearchResult> singles;
  final bool isSinglesLoading;
  final dynamic singlesError;
  final VoidCallback onRetrySingles;
  final List<String> availableSinglesGenres;
  final String selectedSinglesGenre;
  final ValueChanged<String> onSelectSinglesGenre;
  final VoidCallback onLoadMoreSingles;
  final bool isSinglesLoadingMore;
  final ValueChanged<OnlineSearchResult> onTrackPlayed;

  const _OnlineView({
    required this.isDark,
    required this.accentColor,
    required this.youtubeService,
    required this.onPlaySelected,
    required this.isShuffling,
    required this.onShuffleAll,
    this.trendingTracks = const [],
    this.trendingLabel = 'Trending for You',
    this.isFeedLoading = false,
    required this.mixes,
    required this.isMixesLoading,
    required this.mixesError,
    required this.onRetryMixes,
    required this.onLoadMoreMixes,
    this.isLoadingMoreMixes = false,
    required this.onLoadMoreTrending,
    this.isLoadingMoreTrending = false,
    required this.onPlayMix,
    required this.singles,
    required this.isSinglesLoading,
    required this.singlesError,
    required this.onRetrySingles,
    this.availableSinglesGenres = const ['All'],
    required this.selectedSinglesGenre,
    required this.onSelectSinglesGenre,
    required this.onLoadMoreSingles,
    this.isSinglesLoadingMore = false,
    required this.onTrackPlayed,
  });

  @override
  Widget build(BuildContext context) {
    final onlineAccent = OnlineTheme.accent(isDark);
    Widget trackStrip(List<OnlineSearchResult> tracks, {bool loading = false}) =>
        _OnlineTopTracksStrip(
          tracks: tracks,
          isLoading: loading,
          onLoadMore: onLoadMoreTrending,
          isLoadingMore: isLoadingMoreTrending,
          isDark: isDark,
          accentColor: onlineAccent,
          youtubeService: youtubeService,
          onPlaySelected: onPlaySelected,
          onTrackPlayed: onTrackPlayed,
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _OnlineShuffleCard(
          isDark: isDark,
          isShuffling: isShuffling,
          onShuffle: onShuffleAll,
        ),
        const SizedBox(height: 24),

        // Trending first (dynamic label/content from user taste),
        // mixes joined right below it, then Singles. No Recently
        // Played / New Releases on this page.
        _OnlineSectionHeader(
          label: trendingLabel,
          icon: Icons.local_fire_department_rounded,
          accentColor: _sectionTrending,
          isDark: isDark,
          actionLabel: trendingTracks.isEmpty ? null : 'Play All',
          actionIcon: Icons.play_arrow_rounded,
          onAction: trendingTracks.isEmpty
              ? null
              : () => _playSectionItems(
                    context,
                    trendingTracks
                        .map((t) => _HomeFeedItem.online(t))
                        .toList(),
                    shuffle: false,
                    accentColor: onlineAccent,
                    youtubeService: youtubeService,
                    onPlaySelected: onPlaySelected,
                  ),
        ),
        const SizedBox(height: 12),
        if (trendingTracks.isNotEmpty)
          trackStrip(trendingTracks)
        else if (isFeedLoading)
          trackStrip(const [], loading: true)
        else
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Text(
              'Trending tracks will appear here once you are online.',
              style: TextStyle(
                fontFamily: AppTypography.uiFont,
                fontSize: 12.5,
                color: isDark ? Colors.white60 : const Color(0xFF64748B),
              ),
            ),
          ),
        const SizedBox(height: 16),

        // Curated mixes as a 2-column grid (was a horizontal paired row
        // that left half the section empty with a single mix).
        _OnlineSectionHeader(
          label: 'Curated Mixes',
          icon: Icons.album_rounded,
          accentColor: _sectionMixes,
          isDark: isDark,
          actionLabel: 'Shuffle All',
          actionIcon: Icons.shuffle_rounded,
          onAction: onShuffleAll,
        ),
        const SizedBox(height: 12),
        if (mixesError != null)
          OnlineSectionErrorWidget(error: mixesError, onRetry: onRetryMixes)
        else
          _OnlineMixesRow(
            mixes: mixes,
            isLoading: isMixesLoading,
            onLoadMore: onLoadMoreMixes,
            isLoadingMore: isLoadingMoreMixes,
            isDark: isDark,
            accentColor: onlineAccent,
            onTapMix: (mix) {
              _showMixDetailSheet(
                context: context,
                mix: mix,
                accentColor: onlineAccent,
                youtubeService: youtubeService,
                onPlaySelected: onPlaySelected,
                onTrackPlayed: onTrackPlayed,
                onPlayAll: () => onPlayMix(mix),
              );
            },
          ),
        const SizedBox(height: 24),

        _OnlineSectionHeader(
          label: 'Singles & Fresh Tracks',
          icon: Icons.music_note_rounded,
          accentColor: _sectionSingles,
          isDark: isDark,
          actionLabel: singles.isEmpty ? null : 'Shuffle All',
          actionIcon: Icons.shuffle_rounded,
          onAction: singles.isEmpty
              ? null
              : () => _playSectionItems(
                    context,
                    singles.map((t) => _HomeFeedItem.online(t)).toList(),
                    shuffle: true,
                    accentColor: onlineAccent,
                    youtubeService: youtubeService,
                    onPlaySelected: onPlaySelected,
                  ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 44,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            cacheExtent: 420,
            clipBehavior: Clip.none,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            itemCount: availableSinglesGenres.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (context, i) {
              final genre = availableSinglesGenres[i];
              final isSelected = genre == selectedSinglesGenre;
              return PremiumPill(
                label: genre,
                selected: isSelected,
                isDark: isDark,
                accentColor: onlineAccent,
                showCheck: true,
                onTap: () => onSelectSinglesGenre(genre),
              );
            },
          ),
        ),
        const SizedBox(height: 16),
        if (singlesError != null)
          OnlineSectionErrorWidget(error: singlesError, onRetry: onRetrySingles)
        else
          _OnlineSinglesGrid(
            singles: singles,
            isLoading: isSinglesLoading,
            isDark: isDark,
            accentColor: onlineAccent,
            youtubeService: youtubeService,
            onPlaySelected: onPlaySelected,
            onTrackPlayed: onTrackPlayed,
            onLoadMore: onLoadMoreSingles,
            isLoadingMore: isSinglesLoadingMore,
          ),
      ],
    );
  }
}

// ─────────────────────────── Online Shuffle Card ───────────────────────────

class _OnlineShuffleCard extends StatelessWidget {
  final VoidCallback onShuffle;
  final bool isShuffling;
  final bool isDark;

  const _OnlineShuffleCard({
    required this.onShuffle,
    required this.isShuffling,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22),
          gradient: const LinearGradient(
            colors: [Color(0xFF6D28D9), Color(0xFF4F46E5), Color(0xFF2563EB)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF6D28D9).withValues(alpha: 0.35),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(22),
            onTap: isShuffling ? null : onShuffle,
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Row(
                children: [
                  Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white.withValues(alpha: 0.20),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.4),
                        width: 1.5,
                      ),
                    ),
                    child: isShuffling
                        ? const Center(
                            child: SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                                color: Colors.white,
                              ),
                            ),
                          )
                        : const Icon(
                            Icons.shuffle_rounded,
                            color: Colors.white,
                            size: 26,
                          ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Text(
                              'Shuffle All',
                              style: TextStyle(
                                fontFamily: AppTypography.displayFont,
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                                letterSpacing: -0.3,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.22),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: const Text(
                                'Online Mix',
                                style: TextStyle(
                                  fontFamily: AppTypography.uiFont,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'Endless discovery tuned to your vibe',
                          style: TextStyle(
                            fontFamily: AppTypography.uiFont,
                            fontSize: 12,
                            color: Colors.white.withValues(alpha: 0.85),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.15),
                          blurRadius: 8,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: const [
                        Icon(
                          Icons.play_arrow_rounded,
                          color: Color(0xFF6D28D9),
                          size: 18,
                        ),
                        SizedBox(width: 4),
                        Text(
                          'Play',
                          style: TextStyle(
                            fontFamily: AppTypography.uiFont,
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF6D28D9),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────── Online Section Header ───────────────────────────

class _OnlineSectionHeader extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color accentColor;
  final bool isDark;
  final String? actionLabel;
  final IconData? actionIcon;
  final VoidCallback? onAction;

  const _OnlineSectionHeader({
    required this.label,
    required this.icon,
    required this.accentColor,
    required this.isDark,
    this.actionLabel,
    this.actionIcon,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        children: [
          PremiumSectionIcon(icon: icon, accentColor: accentColor),
          const SizedBox(width: 11),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: AppTypography.displayFont,
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: isDark ? Colors.white : const Color(0xFF0F172A),
                letterSpacing: -0.3,
              ),
            ),
          ),
          if (onAction != null && actionLabel != null) ...[
            const SizedBox(width: 10),
            PremiumSectionAction(
              label: actionLabel!,
              icon: actionIcon ?? Icons.arrow_forward_ios_rounded,
              accentColor: accentColor,
              onTap: onAction!,
            ),
          ],
        ],
      ),
    );
  }
}

// ─────────────────────────── Online Top Tracks Strip ───────────────────────────

class _OnlineTopTracksStrip extends StatelessWidget {
  final List<OnlineSearchResult> tracks;
  final bool isLoading;
  final VoidCallback? onLoadMore;
  final bool isLoadingMore;
  final bool isDark;
  final Color accentColor;
  final YoutubeService youtubeService;
  final void Function(List<Track>, int) onPlaySelected;
  final ValueChanged<OnlineSearchResult> onTrackPlayed;

  const _OnlineTopTracksStrip({
    required this.tracks,
    required this.isLoading,
    this.onLoadMore,
    this.isLoadingMore = false,
    required this.isDark,
    required this.accentColor,
    required this.youtubeService,
    required this.onPlaySelected,
    required this.onTrackPlayed,
  });

  @override
  Widget build(BuildContext context) {
    if (isLoading && tracks.isEmpty) {
      return SizedBox(
        height: 168,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            cacheExtent: 420,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          itemCount: 5,
          separatorBuilder: (_, __) => const SizedBox(width: 12),
          itemBuilder: (_, __) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _OnlineSkeletonBox(isDark: isDark, width: 118, height: 118, radius: 16),
              const SizedBox(height: 8),
              _OnlineSkeletonBox(isDark: isDark, width: 96, height: 11, radius: 4),
              const SizedBox(height: 6),
              _OnlineSkeletonBox(isDark: isDark, width: 64, height: 10, radius: 4),
            ],
          ),
        ),
      );
    }

    return SizedBox(
      height: 168,
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          // Infinite side scroll: fetch the next genre-mix page
          // before the strip runs out.
          if (onLoadMore != null &&
              !isLoadingMore &&
              n.metrics.axis == Axis.horizontal &&
              n.metrics.pixels > n.metrics.maxScrollExtent - 420) {
            onLoadMore!();
          }
          return false;
        },
        child: ListView.separated(
        scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            cacheExtent: 420,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        itemCount: tracks.length + (isLoadingMore ? 1 : 0),
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (context, index) {
          if (index >= tracks.length) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _OnlineSkeletonBox(isDark: isDark, width: 118, height: 118, radius: 16),
                const SizedBox(height: 8),
                _OnlineSkeletonBox(isDark: isDark, width: 96, height: 11, radius: 4),
                const SizedBox(height: 6),
                _OnlineSkeletonBox(isDark: isDark, width: 64, height: 10, radius: 4),
              ],
            );
          }
          final track = tracks[index];
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () async {
              final success = await OnlinePlaybackHelper.playOnlineTrack(
                context,
                track,
                youtubeService,
                onPlaySelected,
                accentColor,
              );
              if (success) {
                onTrackPlayed(track);
              }
            },
            child: SizedBox(
              width: 118,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 118,
                    height: 118,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: accentColor.withValues(alpha: isDark ? 0.35 : 0.20),
                        width: 1.0,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: accentColor.withValues(alpha: isDark ? 0.16 : 0.08),
                          blurRadius: 8,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          _OnlineThumb(track: track, accentColor: accentColor, iconSize: 30),
                          // 3-dot options menu button in top-left
                          Positioned(
                            top: 4,
                            left: 4,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                TrackActionMenu.show(
                                  context,
                                  onlineTrack: track,
                                  accentColor: accentColor,
                                );
                              },
                              child: Container(
                                width: 20,
                                height: 20,
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.55),
                                  shape: BoxShape.circle,
                                ),
                                child: const Center(
                                  child: Icon(
                                    Icons.more_vert_rounded,
                                    size: 12,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          // Pink heart badge if favorite
                          if (_FavoritesScope.isFav(context, onlineTrack: track))
                            Positioned(
                              top: 4,
                              right: 4,
                              child: Container(
                                width: 20,
                                height: 20,
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.6),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: const Color(0xFFFF2E7E),
                                    width: 1,
                                  ),
                                ),
                                child: const Center(
                                  child: Icon(
                                    Icons.favorite_rounded,
                                    size: 11,
                                    color: Color(0xFFFF2E7E),
                                  ),
                                ),
                              ),
                            ),
                          // Play button
                          Positioned(
                            bottom: 5,
                            right: 5,
                            child: Container(
                              width: 22,
                              height: 22,
                              decoration: BoxDecoration(
                                color: accentColor,
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: accentColor.withValues(alpha: 0.45),
                                    blurRadius: 5,
                                  )
                                ],
                              ),
                              child: const Icon(
                                Icons.play_arrow_rounded,
                                color: Colors.white,
                                size: 14,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AppTypography.uiFont,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: isDark ? Colors.white : const Color(0xFF0F172A),
                    ),
                  ),
                  Text(
                    track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AppTypography.uiFont,
                      fontSize: 10,
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.6)
                          : const Color(0xFF64748B),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
        ),
      ),
    );
  }
}

// ─────────────────────────── Mix Detail Bottom Sheet ───────────────────────────

void _showMixDetailSheet({
  required BuildContext context,
  required _OnlineMix mix,
  required Color accentColor,
  required YoutubeService youtubeService,
  required void Function(List<Track>, int) onPlaySelected,
  required ValueChanged<OnlineSearchResult> onTrackPlayed,
  required VoidCallback onPlayAll,
}) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  HapticFeedback.lightImpact();

  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    enableDrag: true,
    showDragHandle: false, // custom handle inside; avoid double handle
    builder: (ctx) {
      return DraggableScrollableSheet(
        initialChildSize: 0.74,
        minChildSize: 0.25,
        maxChildSize: 0.90,
        expand: false,
        snap: true,
        builder: (sheetContext, scrollController) {
          return Container(
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF13111C) : Colors.white,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
              border: Border.all(
                color: accentColor.withValues(alpha: isDark ? 0.28 : 0.18),
                width: 1.2,
              ),
              boxShadow: [
                BoxShadow(
                  color: accentColor.withValues(alpha: isDark ? 0.22 : 0.12),
                  blurRadius: 28,
                  offset: const Offset(0, -6),
                ),
              ],
            ),
            child: Column(
              children: [
                Center(
                  child: Container(
                    width: 44,
                    height: 5,
                    margin: const EdgeInsets.only(top: 12, bottom: 12),
                    decoration: BoxDecoration(
                      color: isDark ? Colors.white24 : Colors.black26,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                  child: Row(
                    children: [
                      Container(
                        width: 56,
                        height: 56,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(14),
                          color: accentColor.withValues(alpha: 0.15),
                          boxShadow: [
                            BoxShadow(
                              color: accentColor.withValues(alpha: 0.3),
                              blurRadius: 10,
                              offset: const Offset(0, 3),
                            ),
                          ],
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(14),
                          child: mix.tracks.isNotEmpty
                              ? _OnlineThumb(track: mix.tracks.first, accentColor: accentColor, iconSize: 28)
                              : Icon(Icons.album_rounded, color: accentColor, size: 28),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              mix.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: AppTypography.displayFont,
                                fontSize: 17,
                                fontWeight: FontWeight.bold,
                                color: isDark ? Colors.white : const Color(0xFF0F172A),
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '${mix.tracks.length >= 50 ? '50+' : mix.tracks.length} tracks • ${mix.genre}${mix.isRadio ? ' Radio' : ''}',
                              style: TextStyle(
                                fontFamily: AppTypography.uiFont,
                                fontSize: 12,
                                color: isDark ? Colors.white60 : const Color(0xFF64748B),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton.icon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          onPlayAll();
                        },
                        icon: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 20),
                        label: const Text(
                          'Play All',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: accentColor,
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20),
                          ),
                          elevation: 4,
                          shadowColor: accentColor.withValues(alpha: 0.5),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Divider(
                  height: 1,
                  color: isDark ? Colors.white12 : Colors.black12,
                ),
                // Track list
                Expanded(
                  child: ListView.separated(
                    controller: scrollController,
                    physics: const AlwaysScrollableScrollPhysics(
                      parent: ClampingScrollPhysics(),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    itemCount: mix.tracks.length,
                    separatorBuilder: (_, _) => Divider(
                      height: 1,
                      indent: 64,
                      color: isDark ? Colors.white.withValues(alpha: 0.05) : Colors.black.withValues(alpha: 0.04),
                    ),
                    itemBuilder: (context, idx) {
                      final track = mix.tracks[idx];
                      return Material(
                        type: MaterialType.transparency,
                        child: ListTile(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                        leading: Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(10),
                            color: accentColor.withValues(alpha: 0.12),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: _OnlineThumb(track: track, accentColor: accentColor, iconSize: 20),
                          ),
                        ),
                        title: Text(
                          track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: AppTypography.uiFont,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: isDark ? Colors.white : const Color(0xFF0F172A),
                          ),
                        ),
                        subtitle: Text(
                          '${track.artist}${track.duration != null && track.duration!.isNotEmpty ? " • ${formatDurationString(track.duration)}" : ""}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: AppTypography.uiFont,
                            fontSize: 11.5,
                            color: isDark ? Colors.white60 : const Color(0xFF64748B),
                          ),
                        ),
                        trailing: IconButton(
                          icon: const Icon(Icons.more_vert_rounded, size: 18),
                          color: isDark ? Colors.white60 : Colors.black54,
                          onPressed: () {
                            TrackActionMenu.show(
                              context,
                              onlineTrack: track,
                              accentColor: accentColor,
                            );
                          },
                        ),
                        onTap: () {
                          Navigator.pop(ctx);
                          OnlinePlaybackHelper.playOnlineTrack(
                            context,
                            track,
                            youtubeService,
                            onPlaySelected,
                            accentColor,
                          );
                          onTrackPlayed(track);
                        },
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          );
        },
      );
    },
  );
}

// ─────────────────────────── Online Mixes Row (4-card square view) ───────────────────────────

class _OnlineMixesRow extends StatelessWidget {
  final List<_OnlineMix> mixes;
  final bool isLoading;
  final bool isDark;
  final Color accentColor;
  final void Function(_OnlineMix) onTapMix;
  final VoidCallback? onLoadMore;
  final bool isLoadingMore;

  const _OnlineMixesRow({
    required this.mixes,
    required this.isLoading,
    required this.isDark,
    required this.accentColor,
    required this.onTapMix,
    this.onLoadMore,
    this.isLoadingMore = false,
  });

  @override
  Widget build(BuildContext context) {
    // Side-scroll strip (user 27 Dec): mixes run horizontally and
    // more radio mixes load as the strip nears its end, instead of
    // a fixed 2-column grid of 4.
    if (isLoading && mixes.isEmpty) {
      return SizedBox(
        height: 86,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.symmetric(horizontal: 20),
          itemCount: 3,
          separatorBuilder: (_, __) => const SizedBox(width: 12),
          itemBuilder: (_, __) => SizedBox(
            width: 238,
            child: _OnlineSkeletonBox(isDark: isDark, radius: 16),
          ),
        ),
      );
    }
    if (mixes.isEmpty) {
      return Container(
        height: 86,
        margin: const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(
          color: isDark ? Colors.white.withValues(alpha: 0.04) : Colors.white.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Center(
          child: Text(
            'No mixes available right now.',
            style: TextStyle(
              fontFamily: AppTypography.uiFont,
              color: isDark ? Colors.white60 : Colors.black54,
            ),
          ),
        ),
      );
    }
    return SizedBox(
      height: 86,
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (onLoadMore != null &&
              !isLoadingMore &&
              n.metrics.axis == Axis.horizontal &&
              n.metrics.pixels > n.metrics.maxScrollExtent - 320) {
            onLoadMore!();
          }
          return false;
        },
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          cacheExtent: 520,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          itemCount: mixes.length + (isLoadingMore ? 1 : 0),
          separatorBuilder: (_, __) => const SizedBox(width: 12),
          itemBuilder: (context, i) {
            if (i >= mixes.length) {
              return SizedBox(
                width: 238,
                child: _OnlineSkeletonBox(isDark: isDark, radius: 16),
              );
            }
            final mix = mixes[i];
            return SizedBox(
              width: 238,
              child: _OnlineMixCard(
                mix: mix,
                isDark: isDark,
                accentColor: accentColor,
                onTap: () => onTapMix(mix),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _OnlineMixCard extends StatelessWidget {
  final _OnlineMix mix;
  final bool isDark;
  final Color accentColor;
  final VoidCallback onTap;

  const _OnlineMixCard({
    required this.mix,
    required this.isDark,
    required this.accentColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        height: 86,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: isDark
              ? Colors.white.withValues(alpha: 0.05)
              : Colors.white.withValues(alpha: 0.85),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: accentColor.withValues(alpha: isDark ? 0.28 : 0.16),
            width: 1,
          ),
          boxShadow: [
            BoxShadow(
              color: accentColor.withValues(alpha: isDark ? 0.12 : 0.06),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Row(
          children: [
            // Artwork with mini play icon
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                color: accentColor.withValues(alpha: 0.15),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (mix.tracks.isNotEmpty)
                      _OnlineThumb(track: mix.tracks.first, accentColor: accentColor)
                    else
                      Icon(Icons.album_rounded, color: accentColor, size: 24),
                    Center(
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.45),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.play_arrow_rounded,
                          color: Colors.white,
                          size: 15,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            // Title + track count + genre badge
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    mix.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AppTypography.displayFont,
                      fontSize: 12.5,
                      fontWeight: FontWeight.bold,
                      color: isDark ? Colors.white : const Color(0xFF0F172A),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${mix.tracks.length >= 50 ? '50+' : mix.tracks.length} tracks',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AppTypography.uiFont,
                      fontSize: 10.5,
                      color: isDark ? Colors.white60 : const Color(0xFF64748B),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                    decoration: BoxDecoration(
                      color: accentColor.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      mix.genre,
                      maxLines: 1,
                      style: TextStyle(
                        fontFamily: AppTypography.uiFont,
                        fontSize: 9.5,
                        fontWeight: FontWeight.w700,
                        color: accentColor,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────── Online Singles Grid ───────────────────────────

class _OnlineSinglesGrid extends StatelessWidget {
  final List<OnlineSearchResult> singles;
  final bool isLoading;
  final bool isDark;
  final Color accentColor;
  final YoutubeService youtubeService;
  final void Function(List<Track>, int) onPlaySelected;
  final ValueChanged<OnlineSearchResult> onTrackPlayed;
  final VoidCallback onLoadMore;
  final bool isLoadingMore;

  const _OnlineSinglesGrid({
    required this.singles,
    required this.isLoading,
    required this.isDark,
    required this.accentColor,
    required this.youtubeService,
    required this.onPlaySelected,
    required this.onTrackPlayed,
    required this.onLoadMore,
    this.isLoadingMore = false,
  });

  @override
  Widget build(BuildContext context) {
    if (isLoading && singles.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            childAspectRatio: 0.74,
          ),
          itemCount: 6,
          itemBuilder: (_, __) => _OnlineSkeletonCard(isDark: isDark),
        ),
      );
    }

    if (singles.isEmpty) {
      return Container(
        height: 120,
        margin: const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(
          color: isDark ? Colors.white.withValues(alpha: 0.04) : Colors.white.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Center(
          child: Text(
            'No singles available right now.',
            style: TextStyle(
              fontFamily: AppTypography.uiFont,
              color: isDark ? Colors.white60 : Colors.black54,
            ),
          ),
        ),
      );
    }

    // Load-more is driven by the outer scroll view (see HomeScreen
    // build): this grid is shrink-wrapped/non-scrollable, so a
    // NotificationListener here never fires.
    return Column(
      children: [
        Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            childAspectRatio: 0.74,
          ),
          itemCount: singles.length,
          itemBuilder: (context, index) {
            final track = singles[index];
            return _OnlineSingleCard(
              track: track,
              isDark: isDark,
              accentColor: accentColor,
              onTap: () async {
                final success = await OnlinePlaybackHelper.playOnlineTrack(
                  context,
                  track,
                  youtubeService,
                  onPlaySelected,
                  accentColor,
                );
                if (success) {
                  onTrackPlayed(track);
                }
              },
            );
          },
        ),
        ),
        if (isLoadingMore)
          SkeletonTrackRows(isDark: isDark, count: 2),
      ],
    );
  }
}

class _OnlineSingleCard extends StatelessWidget {
  final OnlineSearchResult track;
  final bool isDark;
  final Color accentColor;
  final VoidCallback onTap;

  const _OnlineSingleCard({
    required this.track,
    required this.isDark,
    required this.accentColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: isDark
              ? Colors.white.withValues(alpha: 0.04)
              : Colors.white.withValues(alpha: 0.85),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: accentColor.withValues(alpha: isDark ? 0.22 : 0.14),
          ),
          boxShadow: isDark
              ? []
              : [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.04),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
        ),
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: _OnlineThumb(track: track, accentColor: accentColor, iconSize: 32),
                  ),
                  // Duration / Online badge
                  Positioned(
                    top: 6,
                    left: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        (track.duration != null && track.duration!.isNotEmpty)
                            ? formatDurationString(track.duration)
                            : 'Online',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  // Pink heart badge if favorite
                  if (_FavoritesScope.isFav(context, onlineTrack: track))
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.6),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: const Color(0xFFFF2E7E),
                            width: 1.2,
                          ),
                        ),
                        child: const Center(
                          child: Icon(
                            Icons.favorite_rounded,
                            size: 12,
                            color: Color(0xFFFF2E7E),
                          ),
                        ),
                      ),
                    ),
                  // Play button
                  Positioned(
                    bottom: 6,
                    right: 6,
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: accentColor,
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: accentColor.withValues(alpha: 0.45),
                            blurRadius: 8,
                          )
                        ],
                      ),
                      child: const Icon(
                        Icons.play_arrow_rounded,
                        color: Colors.white,
                        size: 18,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              track.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: AppTypography.uiFont,
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: isDark ? Colors.white : const Color(0xFF0F172A),
              ),
            ),
            const SizedBox(height: 2),
            Row(
              children: [
                Expanded(
                  child: Text(
                    track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AppTypography.uiFont,
                      fontSize: 11,
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.6)
                          : const Color(0xFF64748B),
                    ),
                  ),
                ),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    TrackActionMenu.show(
                      context,
                      onlineTrack: track,
                      accentColor: accentColor,
                    );
                  },
                  child: Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: Icon(
                      Icons.more_vert_rounded,
                      size: 16,
                      color: isDark ? Colors.white60 : const Color(0xFF64748B),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

}

class _OnlineSkeletonCard extends StatelessWidget {
  final bool isDark;
  const _OnlineSkeletonCard({required this.isDark});

  @override
  Widget build(BuildContext context) {
    final placeholderColor = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.black.withValues(alpha: 0.06);

    return Container(
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.04)
            : Colors.white.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(16),
      ),
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: placeholderColor,
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Container(
            height: 12,
            width: double.infinity,
            decoration: BoxDecoration(
              color: placeholderColor,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          const SizedBox(height: 6),
          Container(
            height: 10,
            width: 70,
            decoration: BoxDecoration(
              color: placeholderColor,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────── Header / Top Navbar ───────────────────────────

class _HomeHeader extends StatelessWidget {
  final Color accentColor;
  final VoidCallback onSearchTap;

  const _HomeHeader({required this.accentColor, required this.onSearchTap});

  void _showNotificationPanel(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    showGeneralDialog(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Dismiss',
      barrierColor: Colors.black26,
      transitionDuration: const Duration(milliseconds: 240),
      transitionBuilder: (ctx, anim, _, child) => FadeTransition(
        opacity: CurvedAnimation(parent: anim, curve: Curves.easeOut),
        child: ScaleTransition(
          alignment: const Alignment(0.85, -0.9),
          scale: CurvedAnimation(
              parent: anim, curve: Curves.easeOutCubic),
          child: child,
        ),
      ),
      pageBuilder: (ctx, _, __) => Align(
        alignment: Alignment.topRight,
        child: Padding(
          padding: const EdgeInsets.only(top: 76, right: 16, left: 24),
          child: Material(
            color: Colors.transparent,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(22),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                child: Container(
                  width: 320,
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(context).size.height * 0.62,
                  ),
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF0F172A).withValues(alpha: 0.96)
                        : Colors.white.withValues(alpha: 0.98),
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(
                      color: isDark
                          ? const Color(0xFF38BDF8).withValues(alpha: 0.5)
                          : const Color(0xFFBAE6FD),
                      width: 1.4,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: isDark
                            ? const Color(0xFF000000).withValues(alpha: 0.70)
                            : Colors.black.withValues(alpha: 0.12),
                        blurRadius: 28,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 28,
                                height: 28,
                                decoration: BoxDecoration(
                                  color: (isDark
                                          ? const Color(0xFF38BDF8)
                                          : const Color(0xFF0284C7))
                                      .withValues(alpha: 0.18),
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  Icons.notifications_rounded,
                                  size: 16,
                                  color: isDark
                                      ? const Color(0xFF38BDF8)
                                      : const Color(0xFF0284C7),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                'Notifications',
                                style: TextStyle(
                                  fontFamily: AppTypography.displayFont,
                                  fontSize: 17,
                                  fontWeight: FontWeight.bold,
                                  color: isDark
                                      ? Colors.white
                                      : const Color(0xFF0C4A6E),
                                ),
                              ),
                            ],
                          ),
                          TextButton(
                            onPressed: () {
                              NotificationService.instance.clearAll();
                              Navigator.pop(ctx);
                            },
                            child: Text(
                              'Clear All',
                              style: TextStyle(
                                fontFamily: AppTypography.uiFont,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: isDark
                                    ? const Color(0xFF38BDF8)
                                    : const Color(0xFF0284C7),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Divider(
                        height: 1,
                        color: isDark ? Colors.white12 : const Color(0xFFE2E8F0),
                      ),
                      const SizedBox(height: 10),
                      Flexible(
                        child: ListenableBuilder(
                          listenable: NotificationService.instance,
                          builder: (context, _) {
                            final notifs =
                                NotificationService.instance.notifications;
                            if (notifs.isEmpty) {
                              return Padding(
                                padding: const EdgeInsets.symmetric(vertical: 32),
                                child: Center(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.notifications_off_outlined,
                                        size: 34,
                                        color: isDark ? Colors.white24 : const Color(0xFF94A3B8),
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        'No notifications yet',
                                        style: TextStyle(
                                          fontFamily: AppTypography.uiFont,
                                          fontSize: 13,
                                          color: isDark
                                              ? Colors.white54
                                              : const Color(0xFF64748B),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            }
                            return ListView.separated(
                              shrinkWrap: true,
                              physics: const BouncingScrollPhysics(),
                              itemCount: notifs.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(height: 8),
                              itemBuilder: (context, i) {
                                final n = notifs[i];
                                final isError = n.type == 'error';
                                final isRecommendation = n.type == 'recommendation' ||
                                    n.type == 'online' ||
                                    n.type == 'offline';
                                final Color typeColor = isError
                                    ? Colors.redAccent
                                    : (isRecommendation
                                        ? const Color(0xFF8B5CF6)
                                        : accentColor);
                                final IconData typeIcon = isError
                                    ? Icons.error_outline_rounded
                                    : (n.type == 'online'
                                        ? Icons.cloud_done_rounded
                                        : (n.type == 'offline'
                                            ? Icons.headset_rounded
                                            : Icons.auto_awesome_rounded));

                                return Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: isDark
                                        ? (n.isRead
                                            ? Colors.white.withValues(alpha: 0.03)
                                            : typeColor.withValues(alpha: 0.08))
                                        : (n.isRead
                                            ? const Color(0xFFF8FAFC)
                                            : typeColor.withValues(alpha: 0.08)),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                      color: isDark
                                          ? (n.isRead
                                              ? Colors.white.withValues(alpha: 0.06)
                                              : typeColor.withValues(alpha: 0.25))
                                          : (n.isRead
                                              ? const Color(0xFFE2E8F0)
                                              : typeColor.withValues(alpha: 0.25)),
                                    ),
                                  ),
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Container(
                                        width: 32,
                                        height: 32,
                                        decoration: BoxDecoration(
                                          color: typeColor.withValues(alpha: 0.15),
                                          shape: BoxShape.circle,
                                        ),
                                        child: Center(
                                          child: Icon(typeIcon,
                                              color: typeColor, size: 16),
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              n.title,
                                              style: TextStyle(
                                                fontFamily: AppTypography.uiFont,
                                                fontSize: 13,
                                                fontWeight: n.isRead
                                                    ? FontWeight.w600
                                                    : FontWeight.bold,
                                                color: isDark
                                                    ? Colors.white
                                                    : const Color(0xFF0F172A),
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              n.message,
                                              style: TextStyle(
                                                fontFamily: AppTypography.uiFont,
                                                fontSize: 11.5,
                                                color: isDark
                                                    ? Colors.white70
                                                    : const Color(0xFF475569),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      if (!n.isRead)
                                        Container(
                                          width: 6,
                                          height: 6,
                                          margin: const EdgeInsets.only(
                                              top: 4, left: 4),
                                          decoration: BoxDecoration(
                                            color: typeColor,
                                            shape: BoxShape.circle,
                                          ),
                                        ),
                                    ],
                                  ),
                                );
                              },
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ).whenComplete(
        () => NotificationService.instance.markAllAsRead());
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // Avatar - dynamic user avatar connected to preferences
          ListenableBuilder(
            listenable: UserPreferencesService.instance,
            builder: (context, _) => UserAvatar(
              size: 40,
              isDark: isDark,
              onTap: () => AvatarPickerSheet.show(context, accentColor: accentColor),
            ),
          ),
          const SizedBox(width: 12),
          // Greeting - tighter vertical rhythm, no sparkle emoji
          Expanded(
            child: ListenableBuilder(
              listenable: UserPreferencesService.instance,
              builder: (context, _) {
                final userName = UserPreferencesService.instance.userName;
                final greeting = GreetingHelper.vibeLine();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Premium eyebrow: letterspaced uppercase, muted
                    // lavender, small gradient dash — deep, not shiny.
                    Row(
                      children: [
                        Container(
                          width: 14,
                          height: 2,
                          decoration: BoxDecoration(
                            gradient: const LinearGradient(
                              colors: [Color(0xFF6D5DFC), Color(0xFF9D7BC8)],
                            ),
                            borderRadius: BorderRadius.circular(99),
                          ),
                        ),
                        const SizedBox(width: 7),
                        Flexible(
                          child: Text(
                            greeting.toUpperCase(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: AppTypography.uiFont,
                              fontSize: 10.5,
                              height: 1.1,
                              letterSpacing: 2.2,
                              fontWeight: FontWeight.w700,
                              color: isDark
                                  ? const Color(0xFFB4A6D6)
                                  : const Color(0xFF5B4B8A),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      userName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: AppTypography.uiFont,
                        fontSize: 21,
                        height: 1.05,
                        letterSpacing: -0.6,
                        fontWeight: FontWeight.w800,
                        color: isDark
                            ? const Color(0xFFF4F1FA)
                            : const Color(0xFF14101F),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          // Search button — deep glass, muted lavender rim, soft shadow.
          _PremiumHeaderButton(
            isDark: isDark,
            margin: const EdgeInsets.only(right: 9),
            onTap: onSearchTap,
            child: Icon(
              Icons.search_rounded,
              size: 20,
              color: isDark
                  ? const Color(0xFFE9E4F5)
                  : const Color(0xFF2A2140),
            ),
          ),
          // Notification bell button - 40x40 subtle circular button with rose accent dot
          ListenableBuilder(
            listenable: NotificationService.instance,
            builder: (context, _) {
              final hasUnread = NotificationService.instance.unreadCount > 0;
              final roseDotColor = SectionAccents.favorites(isDark);
              return _PremiumHeaderButton(
                isDark: isDark,
                onTap: () => _showNotificationPanel(context),
                child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Icon(
                        Icons.notifications_outlined,
                        size: 20,
                        color: isDark
                            ? const Color(0xFFE9E4F5)
                            : const Color(0xFF2A2140),
                      ),
                      if (hasUnread)
                        Positioned(
                          top: 9,
                          right: 9,
                          child: Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: roseDotColor,
                              shape: BoxShape.circle,
                              boxShadow: [
                                BoxShadow(
                                  color: roseDotColor.withValues(alpha: 0.6),
                                  blurRadius: 4,
                                  spreadRadius: 1,
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

/// Premium deep-glass circular header button (search / notification):
/// dark gradient fill, muted lavender rim, soft shadow — no shiny fill.
class _PremiumHeaderButton extends StatelessWidget {
  const _PremiumHeaderButton({
    required this.isDark,
    required this.onTap,
    required this.child,
    this.margin,
  });

  final bool isDark;
  final VoidCallback onTap;
  final Widget child;
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 44,
        height: 44,
        margin: margin,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: isDark
                ? const [Color(0xFF221839), Color(0xFF120C22)]
                : const [Colors.white, Color(0xFFEDE9F7)],
          ),
          shape: BoxShape.circle,
          border: Border.all(
            color: isDark
                ? const Color(0xFF8B7BC0).withValues(alpha: 0.38)
                : const Color(0xFFB9A8DC).withValues(alpha: 0.65),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.38 : 0.10),
              blurRadius: 14,
              offset: const Offset(0, 5),
            ),
          ],
        ),
        child: child,
      ),
    );
  }
}

// ─────────────────────────── Scan Progress Banner ───────────────────────────

class _ScanProgressBanner extends StatelessWidget {
  final Color accentColor;
  const _ScanProgressBanner({required this.accentColor});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AudioScannerService.instance,
      builder: (context, _) {
        final progress = AudioScannerService.instance.currentProgress;
        if (!progress.isScanning) return const SizedBox.shrink();
        final isDark = Theme.of(context).brightness == Brightness.dark;
        return Container(
          margin: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: isDark
                ? Colors.white.withValues(alpha: 0.05)
                : Colors.white.withValues(alpha: 0.7),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: accentColor.withValues(alpha: 0.2)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: accentColor),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Scanning Audio Files…',
                      style: TextStyle(
                          fontFamily: AppTypography.uiFont,
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                          color: _HomeColors.primaryText(isDark)),
                    ),
                  ),
                  Text(
                    '${progress.scannedCount}/${progress.totalCount}',
                    style: TextStyle(
                        color: accentColor,
                        fontWeight: FontWeight.bold,
                        fontSize: 12),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: progress.percentage,
                  backgroundColor: Colors.white12,
                  color: accentColor,
                  minHeight: 4,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

// ─────────────────────────── Section Label ───────────────────────────

/// Play All / Shuffle All for a home section.
///
/// Playback pacing is untouched: the first track plays through the
/// existing path (local queue or OnlinePlaybackHelper) and at most
/// the next 3 online tracks are resolved in the background, one at a
/// time — exactly like the existing mix/shuffle queue continuation.
/// No parallel resolves, no extra bursts.
void _playSectionItems(
  BuildContext context,
  List<_HomeFeedItem> items, {
  required bool shuffle,
  required Color accentColor,
  required YoutubeService youtubeService,
  required void Function(List<Track>, int) onPlaySelected,
}) {
  if (items.isEmpty) return;
  final ordered = List<_HomeFeedItem>.from(items);
  if (shuffle) ordered.shuffle();

  // Pure local section: hand the whole list over as one queue.
  if (ordered.every((item) => !item.isOnline && item.localTrack != null)) {
    onPlaySelected(ordered.map((item) => item.localTrack!).toList(), 0);
    return;
  }

  final first = ordered.first;
  if (first.isOnline && first.onlineTrack != null) {
    OnlinePlaybackHelper.playOnlineTrack(
      context,
      first.onlineTrack!,
      youtubeService,
      onPlaySelected,
      accentColor,
    );
  } else if (first.localTrack != null) {
    onPlaySelected([first.localTrack!], 0);
  } else {
    return;
  }

  // Queue continuation: locals go straight in, online tracks resolve
  // sequentially in the background (max 3, paced like mixes).
  Future.microtask(() async {
    var onlineQueued = 0;
    for (final item in ordered.skip(1)) {
      try {
        if (!item.isOnline && item.localTrack != null) {
          await AudioPlayerService.instance.addToQueue(item.localTrack!);
        } else if (item.onlineTrack != null && onlineQueued < 3) {
          final online = item.onlineTrack!;
          // Played already (any channel) or same song as queued:
          // skip without burning a resolve or a queue slot.
          if (AudioPlayerService.instance
              .wasPlayedOnline(online.id, online.title, online.artist)) {
            continue;
          }
          onlineQueued++;
          final streamUrl = await youtubeService.getAudioStreamUrl(
            online.id,
            background: true,
          );
          if (streamUrl != null && streamUrl.isNotEmpty) {
            await AudioPlayerService.instance.addToQueue(
              Track(
                onlineId: online.id,
                filePath: streamUrl,
                title: online.title,
                artist: online.artist,
                album: online.album,
                artUrl: online.thumbnailUrl ?? '',
                isMusic: true,
                isResolving: false,
              ),
              dedupeSameSong: true,
            );
          }
        }
      } catch (_) {}
    }
  });
}

class _SectionLabel extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color accentColor;

  /// Per-section action: Play All / Shuffle All where the section is a
  /// playable list, See All only where it leads to a full page
  /// (e.g. Jump Back In -> History).
  final String? actionLabel;
  final IconData? actionIcon;
  final VoidCallback? onAction;
  final VoidCallback? onSeeAll;

  const _SectionLabel({
    required this.label,
    required this.icon,
    required this.accentColor,
    this.actionLabel,
    this.actionIcon,
    this.onAction,
    this.onSeeAll,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final action = onAction ?? onSeeAll;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        children: [
          PremiumSectionIcon(icon: icon, accentColor: accentColor),
          const SizedBox(width: 11),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: AppTypography.displayFont,
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: _HomeColors.primaryText(isDark),
                letterSpacing: -0.3,
              ),
            ),
          ),
          if (action != null) ...[
            const SizedBox(width: 10),
            PremiumSectionAction(
              label: actionLabel ?? 'See All',
              icon: actionIcon ?? Icons.arrow_forward_ios_rounded,
              accentColor: accentColor,
              onTap: action,
            ),
          ],
        ],
      ),
    );
  }
}

// ─────────────────────────── Home 3-Tab Bar ───────────────────────────

class HomeTabBar extends StatelessWidget {
  final int selectedIndex;
  final Color accentColor;
  final bool isDark;
  final bool showOfflineTab;
  final ValueChanged<int> onTabChanged;

  const HomeTabBar({
    super.key,
    required this.selectedIndex,
    required this.accentColor,
    required this.isDark,
    this.showOfflineTab = true,
    required this.onTabChanged,
  });

  @override
  Widget build(BuildContext context) {
    final onlineAccent = OnlineTheme.accent(isDark);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Container(
        height: 50,
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: isDark
                ? const [Color(0xFF241547), Color(0xFF150C30), Color(0xFF1E103F)]
                : const [Color(0xFFFFFFFF), Color(0xFFEDE9FE), Color(0xFFFDF2F8)],
          ),
          borderRadius: BorderRadius.circular(26),
          border: Border.all(
            color: isDark
                ? const Color(0xFFA78BFA).withValues(alpha: 0.32)
                : const Color(0xFF8B5CF6).withValues(alpha: 0.28),
            width: 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: isDark
                  ? Colors.black.withValues(alpha: 0.45)
                  : Colors.black.withValues(alpha: 0.08),
              blurRadius: 16,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _HomeTabItem(
              label: 'For You',
              icon: Icons.auto_awesome_rounded,
              isSelected: selectedIndex == 0,
              activeColor: accentColor,
              activeGradient: const LinearGradient(
                colors: [Color(0xFF6D5DFC), Color(0xFF8B5CF6), Color(0xFFEC4899)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              onTap: () => onTabChanged(0),
            ),
            if (showOfflineTab) ...[
              const SizedBox(width: 4),
              _HomeTabItem(
                label: 'Offline',
                icon: Icons.cloud_off_rounded,
                isSelected: selectedIndex == 1,
                activeColor: accentColor,
                activeGradient: const LinearGradient(
                  colors: [Color(0xFF5B4BDB), Color(0xFF7C5CFC), Color(0xFFA78BFA)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                onTap: () => onTabChanged(1),
              ),
            ],
            const SizedBox(width: 4),
            _HomeTabItem(
              label: 'Online',
              icon: Icons.language_rounded,
              isSelected: selectedIndex == 2,
              activeColor: onlineAccent,
              activeGradient: const LinearGradient(
                colors: [Color(0xFF6D5DFC), Color(0xFF8B5CF6), Color(0xFF22D3EE)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              onTap: () => onTabChanged(2),
            ),
          ],
        ),
      ),
    );
  }
}

class _HomeTabItem extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool isSelected;
  final Color activeColor;
  final Gradient? activeGradient;
  final VoidCallback onTap;

  const _HomeTabItem({
    required this.label,
    required this.icon,
    required this.isSelected,
    required this.activeColor,
    this.activeGradient,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          decoration: BoxDecoration(
            gradient: isSelected ? activeGradient : null,
            color: isSelected ? (activeGradient == null ? activeColor : null) : Colors.transparent,
            borderRadius: BorderRadius.circular(20),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: (activeGradient != null ? const Color(0xFF8B5CF6) : activeColor)
                          .withValues(alpha: 0.38),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    )
                  ]
                : [],
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 15,
                color: isSelected
                    ? Colors.white
                    : (isDark
                        ? Colors.white.withValues(alpha: 0.55)
                        : const Color(0xFF64748B)),
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontFamily: AppTypography.uiFont,
                  fontSize: 13,
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
                  color: isSelected
                      ? Colors.white
                      : (isDark
                          ? Colors.white.withValues(alpha: 0.6)
                          : const Color(0xFF64748B)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────── Hero Carousel ───────────────────────────

class _HeroCarousel extends StatefulWidget {
  final List<_HomeFeedItem> items;
  final List<Track> localTracks;
  final Color accentColor;
  final YoutubeService youtubeService;
  final void Function(List<Track>, int) onPlaySelected;

  const _HeroCarousel({
    required this.items,
    required this.localTracks,
    required this.accentColor,
    required this.youtubeService,
    required this.onPlaySelected,
  });

  @override
  State<_HeroCarousel> createState() => _HeroCarouselState();
}

class _HeroCarouselState extends State<_HeroCarousel> {
  late final PageController _pageController;
  int _currentPage = 0;
  Timer? _autoScrollTimer;
  bool _isUserTouching = false;

  @override
  void initState() {
    super.initState();
    _pageController = PageController(viewportFraction: 0.88);
    _scheduleNextAutoScroll(delay: const Duration(seconds: 4));
  }

  void _scheduleNextAutoScroll({Duration delay = const Duration(seconds: 4)}) {
    _autoScrollTimer?.cancel();
    if (!mounted || widget.items.length <= 1) return;
    _autoScrollTimer = Timer(delay, _advancePage);
  }

  void _advancePage() {
    if (!mounted || _isUserTouching || widget.items.length <= 1) return;
    if (!_pageController.hasClients) return;
    final next = (_currentPage + 1) % widget.items.length;
    _pageController
        .animateToPage(
      next,
      duration: const Duration(milliseconds: 650),
      curve: Curves.easeInOutCubic,
    )
        .then((_) {
      if (mounted && !_isUserTouching) {
        _scheduleNextAutoScroll(delay: const Duration(seconds: 4));
      }
    });
  }

  void _onUserTouchStart() {
    _isUserTouching = true;
    _autoScrollTimer?.cancel();
  }

  void _onUserTouchEnd() {
    _isUserTouching = false;
    // As soon as user releases finger, wait 2.5 seconds on the landed card and resume auto-scroll
    _scheduleNextAutoScroll(delay: const Duration(milliseconds: 2500));
  }

  @override
  void dispose() {
    _autoScrollTimer?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fallbackGifs = [
      'assets/gif/headphones.gif',
      'assets/gif/pianist.gif',
    ];

    return Column(
      children: [
        SizedBox(
          height: 220,
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) => _onUserTouchStart(),
            onPointerUp: (_) => _onUserTouchEnd(),
            onPointerCancel: (_) => _onUserTouchEnd(),
            child: NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                if (notification is UserScrollNotification) {
                  if (notification.direction != ScrollDirection.idle) {
                    _onUserTouchStart();
                  } else if (!_isUserTouching) {
                    _onUserTouchEnd();
                  }
                } else if (notification is ScrollEndNotification) {
                  if (!_isUserTouching) {
                    _onUserTouchEnd();
                  }
                }
                return false;
              },
              child: PageView.builder(
                controller: _pageController,
                itemCount: widget.items.length,
                onPageChanged: (i) {
                  setState(() => _currentPage = i);
                  if (!_isUserTouching) {
                    _scheduleNextAutoScroll(delay: const Duration(milliseconds: 2500));
                  }
                },
              itemBuilder: (context, index) {
                final item = widget.items[index];
                final gif = fallbackGifs[index % fallbackGifs.length];
                final isActive = index == _currentPage;
                final isOnline = item.isOnline;
                final onlineAccent = OnlineTheme.accent(isDark);
                final cardBorderColor = isOnline
                    ? onlineAccent.withValues(alpha: isDark ? 0.70 : 0.50)
                    : widget.accentColor.withValues(alpha: isDark ? 0.25 : 0.15);

                return AnimatedScale(
                  scale: isActive ? 1.0 : 0.93,
                  duration: const Duration(milliseconds: 350),
                  curve: Curves.easeOutCubic,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      if (isOnline) {
                        OnlinePlaybackHelper.playOnlineTrack(
                          context,
                          item.onlineTrack!,
                          widget.youtubeService,
                          widget.onPlaySelected,
                          onlineAccent,
                        );
                      } else {
                        final localIdx = widget.localTracks.indexOf(item.localTrack!);
                        widget.onPlaySelected(
                          widget.localTracks,
                          localIdx != -1 ? localIdx : 0,
                        );
                      }
                    },
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 6),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(
                          color: cardBorderColor,
                          width: isOnline ? 1.5 : 1.0,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: isOnline
                                ? onlineAccent.withValues(alpha: isDark ? 0.25 : 0.12)
                                : Colors.black.withValues(alpha: isDark ? 0.4 : 0.15),
                            blurRadius: 24,
                            offset: const Offset(0, 8),
                          ),
                        ],
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(24),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            // Artwork / gif fallback / online image
                            if (isOnline && item.onlineTrack != null)
                              // mq-first fallback chain + gradient/icon
                              // placeholder: raw thumbnailUrl with no
                              // loadingBuilder left this hero blank.
                              _OnlineThumb(
                                track: item.onlineTrack!,
                                accentColor: onlineAccent,
                                iconSize: 48,
                              )
                            else if (isOnline)
                              Image.asset(gif, fit: BoxFit.cover)
                            else
                              TrackArtwork(
                                track: item.localTrack!,
                                width: double.infinity,
                                height: 220,
                                borderRadius: 24,
                                showShadow: false,
                                customFallback: Image.asset(gif, fit: BoxFit.cover),
                              ),
                            // Gradient overlay
                            Container(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  colors: [
                                    Colors.transparent,
                                    _HomeColors.heroOverlay(isDark),
                                  ],
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                ),
                              ),
                            ),
                            // Source badge (top-right corner)
                            Positioned(
                              top: 12,
                              right: 12,
                              child: Container(
                                width: 26,
                                height: 26,
                                decoration: BoxDecoration(
                                  color: isOnline
                                      ? (isDark
                                          ? _onlineCloudTag.withValues(alpha: 0.35)
                                          : _onlineCloudTag.withValues(alpha: 0.20))
                                      : _offlineTagPurple.withValues(alpha: 0.35),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: isOnline
                                        ? _onlineCloudTag.withValues(alpha: 0.7)
                                        : _offlineTagPurple.withValues(alpha: 0.7),
                                    width: 1,
                                  ),
                                ),
                                child: Center(
                                  child: AnimatedHomeIcon(
                                    isOnline
                                        ? Icons.cloud_rounded
                                        : Icons.phone_android_rounded,
                                    size: 14,
                                    color: isOnline
                                        ? (isDark
                                            ? _onlineCloudTagIcon
                                            : _onlineCloudTag)
                                        : const Color(0xFFC4B5FD),
                                  ),
                                ),
                              ),
                            ),
                            // Text + play button
                            Positioned(
                              left: 18,
                              right: 18,
                              bottom: 18,
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          item.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontFamily: AppTypography.displayFont,
                                            fontSize: 17,
                                            fontWeight: FontWeight.bold,
                                            shadows: [
                                              Shadow(
                                                blurRadius: 8,
                                                color: Colors.black54,
                                              )
                                            ],
                                          ),
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          item.artist,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: Colors.white70,
                                            fontFamily: AppTypography.uiFont,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () {
                                      TrackActionMenu.show(
                                        context,
                                        localTrack: item.localTrack,
                                        onlineTrack: item.onlineTrack,
                                        accentColor: isOnline ? onlineAccent : widget.accentColor,
                                      );
                                    },
                                    child: Container(
                                      width: 36,
                                      height: 36,
                                      decoration: BoxDecoration(
                                        color: Colors.black.withValues(alpha: 0.45),
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: Colors.white.withValues(alpha: 0.30),
                                          width: 1,
                                        ),
                                      ),
                                      child: const Center(
                                        child: Icon(
                                          Icons.more_vert_rounded,
                                          color: Colors.white,
                                          size: 18,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Container(
                                    width: 44,
                                    height: 44,
                                    decoration: BoxDecoration(
                                      color: isOnline ? onlineAccent : widget.accentColor,
                                      shape: BoxShape.circle,
                                      boxShadow: [
                                        BoxShadow(
                                          color: (isOnline ? onlineAccent : widget.accentColor)
                                              .withValues(alpha: 0.5),
                                          blurRadius: 12,
                                          offset: const Offset(0, 3),
                                        )
                                      ],
                                    ),
                                    child: const AnimatedHomeIcon(
                                      Icons.play_arrow_rounded,
                                      color: Colors.white,
                                      size: 26,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          ),
        ),
        // Dot indicators
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(
            widget.items.length,
            (i) => AnimatedContainer(
              duration: const Duration(milliseconds: 250),
              margin: const EdgeInsets.symmetric(horizontal: 3),
              width: i == _currentPage ? 20 : 6,
              height: 6,
              decoration: BoxDecoration(
                color: i == _currentPage
                    ? widget.accentColor
                    : _HomeColors.secondaryText(isDark).withValues(alpha: 0.3),
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────── Popular Songs Strip ───────────────────────────

class _PopularSongsStrip extends StatelessWidget {
  final List<_HomeFeedItem> items;
  final List<Track> localTracks;
  final Color accentColor;
  final YoutubeService youtubeService;
  final void Function(List<Track>, int) onPlaySelected;

  const _PopularSongsStrip({
    required this.items,
    required this.localTracks,
    required this.accentColor,
    required this.youtubeService,
    required this.onPlaySelected,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fallbackGifs = [
      'assets/gif/headphones.gif',
      'assets/gif/pianist.gif',
    ];

    return SizedBox(
      height: 170,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            cacheExtent: 420,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(width: 14),
        itemBuilder: (context, index) {
          final item = items[index];
          final gif = fallbackGifs[index % fallbackGifs.length];
          return _PopSongCard(
            item: item,
            localTracks: localTracks,
            accentColor: accentColor,
            isDark: isDark,
            fallbackGif: gif,
            youtubeService: youtubeService,
            onPlaySelected: onPlaySelected,
          );
        },
      ),
    );
  }
}

class _PopSongCard extends StatefulWidget {
  final _HomeFeedItem item;
  final List<Track> localTracks;
  final Color accentColor;
  final bool isDark;
  final String fallbackGif;
  final YoutubeService youtubeService;
  final void Function(List<Track>, int) onPlaySelected;

  const _PopSongCard({
    required this.item,
    required this.localTracks,
    required this.accentColor,
    required this.isDark,
    required this.fallbackGif,
    required this.youtubeService,
    required this.onPlaySelected,
  });

  @override
  State<_PopSongCard> createState() => _PopSongCardState();
}

class _PopSongCardState extends State<_PopSongCard> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final isOnline = widget.item.isOnline;
    final onlineAccent = OnlineTheme.accent(widget.isDark);
    final cardBorderColor = isOnline
        ? onlineAccent.withValues(alpha: widget.isDark ? 0.65 : 0.45)
        : widget.accentColor.withValues(alpha: widget.isDark ? 0.25 : 0.15);

    return RepaintBoundary(
      child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) {
        setState(() => _pressed = false);
        if (isOnline) {
          OnlinePlaybackHelper.playOnlineTrack(
            context,
            widget.item.onlineTrack!,
            widget.youtubeService,
            widget.onPlaySelected,
            onlineAccent,
          );
        } else {
          final localIdx = widget.localTracks.indexOf(widget.item.localTrack!);
          widget.onPlaySelected(widget.localTracks, localIdx != -1 ? localIdx : 0);
        }
      },
      onTapCancel: () => setState(() => _pressed = false),
      child: AnimatedScale(
        scale: _pressed ? 0.95 : 1.0,
        duration: const Duration(milliseconds: 100),
        child: SizedBox(
          width: 118,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 118,
                height: 118,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: cardBorderColor,
                    width: isOnline ? 1.5 : 1.0,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: isOnline
                          ? onlineAccent.withValues(alpha: widget.isDark ? 0.22 : 0.12)
                          : Colors.black.withValues(alpha: widget.isDark ? 0.35 : 0.12),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (isOnline && widget.item.onlineTrack != null)
                        _OnlineThumb(
                          track: widget.item.onlineTrack!,
                          accentColor: onlineAccent,
                          iconSize: 32,
                        )
                      else if (isOnline)
                        Image.asset(widget.fallbackGif, fit: BoxFit.cover)
                      else
                        TrackArtwork(
                          track: widget.item.localTrack!,
                          width: 118,
                          height: 118,
                          borderRadius: 18,
                          showShadow: false,
                          customFallback:
                              Image.asset(widget.fallbackGif, fit: BoxFit.cover),
                        ),
                      // 3-dot options menu button (top-left)
                      Positioned(
                        top: 6,
                        left: 6,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            TrackActionMenu.show(
                              context,
                              localTrack: widget.item.localTrack,
                              onlineTrack: widget.item.onlineTrack,
                              accentColor: widget.accentColor,
                            );
                          },
                          child: Container(
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.55),
                              shape: BoxShape.circle,
                            ),
                            child: const Center(
                              child: Icon(
                                Icons.more_vert_rounded,
                                size: 13,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ),
                      // Pink heart badge if favorite
                      if (_FavoritesScope.isFav(context, feedItem: widget.item))
                        Positioned(
                          top: 6,
                          right: 32,
                          child: Container(
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.6),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: const Color(0xFFFF2E7E),
                                width: 1.2,
                              ),
                            ),
                            child: const Center(
                              child: Icon(
                                Icons.favorite_rounded,
                                size: 12,
                                color: Color(0xFFFF2E7E),
                              ),
                            ),
                          ),
                        ),
                      // Top-right corner source badge
                      Positioned(
                        top: 6,
                        right: 6,
                        child: Container(
                          width: 22,
                          height: 22,
                          decoration: BoxDecoration(
                            color: isOnline
                                ? (widget.isDark
                                    ? _onlineCloudTag.withValues(alpha: 0.35)
                                    : _onlineCloudTag.withValues(alpha: 0.20))
                                : _offlineTagPurple.withValues(alpha: 0.35),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: isOnline
                                  ? _onlineCloudTag.withValues(alpha: 0.7)
                                  : _offlineTagPurple.withValues(alpha: 0.7),
                              width: 1,
                            ),
                          ),
                          child: Center(
                            child: AnimatedHomeIcon(
                              isOnline
                                  ? Icons.cloud_rounded
                                  : Icons.phone_android_rounded,
                              size: 12,
                              color: isOnline
                                  ? (widget.isDark
                                      ? _onlineCloudTagIcon
                                      : _onlineCloudTag)
                                  : const Color(0xFFC4B5FD),
                            ),
                          ),
                        ),
                      ),
                      // Duration badge
                      Positioned(
                        bottom: 6,
                        left: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.6),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            widget.item.formattedDuration,
                            style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                      // Play button
                      Positioned(
                        bottom: 6,
                        right: 6,
                        child: Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: isOnline ? onlineAccent : widget.accentColor,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: (isOnline ? onlineAccent : widget.accentColor)
                                    .withValues(alpha: 0.5),
                                blurRadius: 8,
                              )
                            ],
                          ),
                          child: const AnimatedHomeIcon(Icons.play_arrow_rounded,
                              color: Colors.white, size: 16),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                widget.item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AppTypography.uiFont,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: _HomeColors.primaryText(widget.isDark),
                ),
              ),
              Text(
                widget.item.artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AppTypography.uiFont,
                  fontSize: 11,
                  color: _HomeColors.secondaryText(widget.isDark),
                ),
              ),
            ],
          ),
        ),
      ),
      ),
    );
  }
}


// ─────────────────────────── Recently Played / Jump Back In ───────────────────────────

class _RecentlyPlayedRow extends StatelessWidget {
  final List<Track> tracks;
  final Color accentColor;
  final void Function(List<Track>, int) onPlaySelected;

  const _RecentlyPlayedRow({
    required this.tracks,
    required this.accentColor,
    required this.onPlaySelected,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final display = tracks.take(10).toList();

    return SizedBox(
      height: 94,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            cacheExtent: 420,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        itemCount: display.length,
        separatorBuilder: (_, __) => const SizedBox(width: 14),
        itemBuilder: (context, index) {
          final track = display[index];
          return GestureDetector(
            onTap: () => onPlaySelected(display, index),
            child: Container(
              width: 265,
              decoration: BoxDecoration(
                color: isDark
                    ? _HomeColors.card(isDark).withValues(alpha: 0.65)
                    : Colors.white.withValues(alpha: 0.90),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: isDark
                      ? accentColor.withValues(alpha: 0.20)
                      : accentColor.withValues(alpha: 0.12),
                  width: 1.1,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.06),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: const BorderRadius.horizontal(
                        left: Radius.circular(18)),
                    child: TrackArtwork(
                      track: track,
                      width: 94,
                      height: 94,
                      borderRadius: 18,
                      showShadow: false,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: AppTypography.uiFont,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: _HomeColors.primaryText(isDark),
                            height: 1.2,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          track.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: AppTypography.uiFont,
                            fontSize: 11,
                            color: _HomeColors.secondaryText(isDark),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: accentColor.withValues(alpha: isDark ? 0.18 : 0.12),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  AnimatedHomeIcon(
                                    Icons.history_rounded,
                                    size: 10,
                                    color: accentColor,
                                  ),
                                  const SizedBox(width: 3),
                                  Text(
                                    'Resume',
                                    style: TextStyle(
                                      fontFamily: AppTypography.uiFont,
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w700,
                                      color: accentColor,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_FavoritesScope.isFav(context, localTrack: track)) ...[
                          const Icon(
                            Icons.favorite_rounded,
                            size: 16,
                            color: Color(0xFFFF2E7E),
                          ),
                          const SizedBox(width: 4),
                        ],
                        Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: accentColor.withValues(alpha: isDark ? 0.22 : 0.14),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: accentColor.withValues(alpha: 0.4),
                              width: 1,
                            ),
                          ),
                          child: Center(
                            child: AnimatedHomeIcon(
                              Icons.play_arrow_rounded,
                              color: accentColor,
                              size: 20,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            TrackActionMenu.show(
                              context,
                              localTrack: track,
                              accentColor: accentColor,
                            );
                          },
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Icon(
                              Icons.more_vert_rounded,
                              size: 18,
                              color: _HomeColors.secondaryText(isDark),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

// ─────────────────────────── Music List ───────────────────────────

class _MusicListSection extends StatelessWidget {
  final List<Track>? tracks;
  final List<_HomeFeedItem>? items;
  final List<Track>? localTracks;
  final YoutubeService? youtubeService;
  final Color accentColor;
  final void Function(List<Track>, int) onPlaySelected;

  const _MusicListSection({
    this.tracks,
    this.items,
    this.localTracks,
    this.youtubeService,
    required this.accentColor,
    required this.onPlaySelected,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final int count = items?.length ?? tracks?.length ?? 0;
    if (count == 0) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Container(
        decoration: BoxDecoration(
          color: isDark
              ? Colors.white.withValues(alpha: 0.04)
              : Colors.white.withValues(alpha: 0.75),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: _HomeColors.cardBorder(isDark)),
        ),
        child: ListView.separated(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.symmetric(vertical: 6),
          itemCount: count,
          separatorBuilder: (_, __) => Divider(
            indent: 72,
            endIndent: 16,
            height: 1,
            color: _HomeColors.divider(isDark),
          ),
          itemBuilder: (context, index) {
            final feedItem = items != null ? items![index] : null;
            final isOnline = feedItem?.isOnline ?? false;
            final onlineAccent = OnlineTheme.accent(isDark);
            final Track? localTrack = feedItem != null ? feedItem.localTrack : (tracks != null ? tracks![index] : null);
            final onlineTrack = feedItem?.onlineTrack;

            final title = isOnline ? (onlineTrack?.title ?? '') : (localTrack?.title ?? '');
            final artist = isOnline ? (onlineTrack?.artist ?? '') : (localTrack?.artist ?? '');
            final durationStr = isOnline ? (onlineTrack?.duration ?? '') : _formatDuration(localTrack?.duration ?? 0);
            final itemAccent = isOnline ? onlineAccent : accentColor;

            return RepaintBoundary(
              child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () {
                  if (isOnline && onlineTrack != null && youtubeService != null) {
                    OnlinePlaybackHelper.playOnlineTrack(
                      context,
                      onlineTrack,
                      youtubeService!,
                      onPlaySelected,
                      onlineAccent,
                    );
                  } else if (localTrack != null) {
                    final allLocals = localTracks ?? (tracks ?? [localTrack]);
                    final idx = allLocals.indexOf(localTrack);
                    onPlaySelected(allLocals, idx != -1 ? idx : 0);
                  }
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 14, vertical: 10),
                  child: Row(
                    children: [
                      // Number badge
                      SizedBox(
                        width: 24,
                        child: Text(
                          '${index + 1}',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontFamily: AppTypography.displayFont,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: index < 3
                                ? itemAccent
                                : _HomeColors.secondaryText(isDark)
                                    .withValues(alpha: 0.5),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      // Artwork with source badge (cloud for online, phone for offline)
                      SizedBox(
                        width: 46,
                        height: 46,
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: isOnline
                                    ? (onlineTrack != null
                                        ? _OnlineThumb(
                                            track: onlineTrack,
                                            accentColor: onlineAccent,
                                            iconSize: 20,
                                            cacheWidth: 160,
                                          )
                                        : Container(
                                            color: onlineAccent.withValues(alpha: 0.18),
                                            child: Icon(Icons.cloud_rounded, color: onlineAccent, size: 20),
                                          ))
                                    : (localTrack != null
                                        ? TrackArtwork(
                                            track: localTrack,
                                            width: 46,
                                            height: 46,
                                            borderRadius: 10,
                                            showShadow: false,
                                          )
                                        : Container(
                                            color: accentColor.withValues(alpha: 0.15),
                                            child: const Icon(Icons.music_note_rounded, size: 20),
                                          )),
                              ),
                            ),
                            // Corner source badge exactly like Popular & Featured
                            Positioned(
                              top: 2,
                              right: 2,
                              child: Container(
                                width: 18,
                                height: 18,
                                decoration: BoxDecoration(
                                  color: isOnline
                                      ? (isDark
                                          ? _onlineCloudTag.withValues(alpha: 0.35)
                                          : _onlineCloudTag.withValues(alpha: 0.20))
                                      : _offlineTagPurple.withValues(alpha: 0.35),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: isOnline
                                        ? _onlineCloudTag.withValues(alpha: 0.7)
                                        : _offlineTagPurple.withValues(alpha: 0.7),
                                    width: 1,
                                  ),
                                ),
                                child: Center(
                                  child: AnimatedHomeIcon(
                                    isOnline
                                        ? Icons.cloud_rounded
                                        : Icons.phone_android_rounded,
                                    size: 10,
                                    color: isOnline
                                        ? (isDark
                                            ? _onlineCloudTagIcon
                                            : _onlineCloudTag)
                                        : const Color(0xFFC4B5FD),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      // Title / artist with source tag
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: AppTypography.uiFont,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: _HomeColors.primaryText(isDark),
                              ),
                            ),
                            const SizedBox(height: 3),
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                  margin: const EdgeInsets.only(right: 6),
                                  decoration: BoxDecoration(
                                    color: isOnline
                                        ? _onlineCloudTag.withValues(alpha: isDark ? 0.22 : 0.12)
                                        : _offlineTagPurple.withValues(alpha: isDark ? 0.22 : 0.12),
                                    borderRadius: BorderRadius.circular(4),
                                    border: Border.all(
                                      color: isOnline
                                          ? _onlineCloudTag.withValues(alpha: 0.4)
                                          : _offlineTagPurple.withValues(alpha: 0.45),
                                      width: 0.8,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        isOnline ? Icons.cloud_rounded : Icons.phone_android_rounded,
                                        size: 9.5,
                                        color: isOnline ? _onlineCloudTag : _offlineTagPurple,
                                      ),
                                      const SizedBox(width: 3),
                                      Text(
                                        isOnline ? 'Online' : 'Offline',
                                        style: TextStyle(
                                          fontFamily: AppTypography.uiFont,
                                          fontSize: 9.5,
                                          fontWeight: FontWeight.w700,
                                          color: isOnline ? _onlineCloudTag : _offlineTagPurple,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Expanded(
                                  child: Text(
                                    artist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontFamily: AppTypography.uiFont,
                                      fontSize: 12,
                                      color: _HomeColors.secondaryText(isDark),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      // Duration
                      if (durationStr.isNotEmpty) ...[
                        Text(
                          durationStr,
                          style: TextStyle(
                            fontFamily: AppTypography.uiFont,
                            fontSize: 12,
                            color: _HomeColors.secondaryText(isDark),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      AnimatedHomeIcon(Icons.play_circle_fill_rounded,
                          color: itemAccent, size: 24),
                      const SizedBox(width: 4),
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          TrackActionMenu.show(
                            context,
                            localTrack: localTrack,
                            onlineTrack: onlineTrack,
                            accentColor: itemAccent,
                          );
                        },
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            Icons.more_vert_rounded,
                            size: 18,
                            color: _HomeColors.secondaryText(isDark),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              ),
            );
          },
        ),
      ),
    );
  }
}

// ─────────────────────────── Recordings Card ───────────────────────────

class _RecordingsCard extends StatefulWidget {
  final List<Track> tracks;
  final Color accentColor;
  final void Function(List<Track>, int) onPlaySelected;

  const _RecordingsCard({
    required this.tracks,
    required this.accentColor,
    required this.onPlaySelected,
  });

  @override
  State<_RecordingsCard> createState() => _RecordingsCardState();
}

class _RecordingsCardState extends State<_RecordingsCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final shown = _expanded ? widget.tracks.take(8).toList() : [];

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Container(
        decoration: BoxDecoration(
          color: isDark
              ? Colors.white.withValues(alpha: 0.04)
              : Colors.white.withValues(alpha: 0.75),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: _HomeColors.cardBorder(isDark)),
        ),
        child: Column(
          children: [
            GestureDetector(
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: 16, vertical: 14),
                child: Row(
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color:
                            widget.accentColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: AnimatedHomeIcon(Icons.mic_rounded,
                          color: widget.accentColor, size: 18),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Recordings',
                            style: TextStyle(
                              fontFamily: AppTypography.uiFont,
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: _HomeColors.primaryText(isDark),
                            ),
                          ),
                          Text(
                            '${widget.tracks.length} files',
                            style: TextStyle(
                              fontFamily: AppTypography.uiFont,
                              fontSize: 12,
                              color: _HomeColors.secondaryText(isDark),
                            ),
                          ),
                        ],
                      ),
                    ),
                    AnimatedRotation(
                      turns: _expanded ? 0.5 : 0,
                      duration: const Duration(milliseconds: 250),
                      child: AnimatedHomeIcon(Icons.keyboard_arrow_down_rounded,
                          color: _HomeColors.secondaryText(isDark),
                          size: 22),
                    ),
                  ],
                ),
              ),
            ),
            if (_expanded)
              ...shown.asMap().entries.map((entry) {
                final i = entry.key;
                final track = entry.value;
                final isLast = i == shown.length - 1;
                return Column(
                  children: [
                    if (i == 0) Divider(height: 1, color: _HomeColors.divider(isDark)),
                    Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: () =>
                            widget.onPlaySelected(widget.tracks, i),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 10),
                          child: Row(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: TrackArtwork(
                                  track: track,
                                  width: 40,
                                  height: 40,
                                  borderRadius: 8,
                                  showShadow: false,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      track.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontFamily:
                                            AppTypography.uiFont,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: _HomeColors
                                            .primaryText(isDark),
                                      ),
                                    ),
                                    Text(
                                      _formatDuration(track.duration),
                                      style: TextStyle(
                                        fontFamily:
                                            AppTypography.uiFont,
                                        fontSize: 11,
                                        color: _HomeColors
                                            .secondaryText(isDark),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              AnimatedHomeIcon(
                                Icons.play_circle_outline_rounded,
                                color: widget.accentColor,
                                size: 22,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (!isLast)
                      Divider(
                          height: 1,
                          indent: 68,
                          endIndent: 16,
                          color: _HomeColors.divider(isDark)),
                  ],
                );
              }),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────── Library Summary Panel ───────────────────────────

// ignore: unused_element
class _LibrarySummaryPanel extends StatelessWidget {
  final List<Track> tracks;
  final Color accentColor;
  final VoidCallback onRescan;

  const _LibrarySummaryPanel({
    required this.tracks,
    required this.accentColor,
    required this.onRescan,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final artistsCount =
        tracks.map((t) => t.artist).toSet().length;
    final albumsCount = tracks
        .map((t) => t.album)
        .where((a) => a != null && a.isNotEmpty && a != 'Unknown Album')
        .toSet()
        .length;
    final totalDurationMs =
        tracks.fold<int>(0, (sum, t) => sum + (t.duration ?? 0));
    final hours = (totalDurationMs / (1000 * 60 * 60)).toStringAsFixed(1);
    final shortCount =
        tracks.where((t) => (t.duration ?? 0) < 60000).length;
    final totalMb = tracks.length * 4.2;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Container(
        padding: const EdgeInsets.all(22),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: isDark
                ? [
                    accentColor.withValues(alpha: 0.20),
                    _HomeColors.card(isDark).withValues(alpha: 0.72),
                    _HomeColors.surface(isDark).withValues(alpha: 0.90),
                  ]
                : [
                    accentColor.withValues(alpha: 0.12),
                    Colors.white.withValues(alpha: 0.92),
                    Colors.white.withValues(alpha: 0.85),
                  ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: accentColor.withValues(alpha: isDark ? 0.32 : 0.22),
            width: 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: accentColor.withValues(alpha: isDark ? 0.16 : 0.08),
              blurRadius: 24,
              offset: const Offset(0, 8),
            ),
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.28 : 0.05),
              blurRadius: 16,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Title
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: accentColor.withValues(alpha: isDark ? 0.22 : 0.14),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: accentColor.withValues(alpha: isDark ? 0.40 : 0.28),
                      width: 1,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: accentColor.withValues(alpha: isDark ? 0.25 : 0.12),
                        blurRadius: 10,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: AnimatedHomeIcon(Icons.auto_graph_rounded,
                      color: accentColor, size: 18),
                ),
                const SizedBox(width: 12),
                Text(
                  'Library Summary',
                  style: TextStyle(
                    fontFamily: AppTypography.displayFont,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: _HomeColors.primaryText(isDark),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            // Cohesive glowing stat chips
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                _StatChip(
                  value: '${tracks.length}',
                  label: 'Songs',
                  icon: Icons.music_note_rounded,
                  iconColor: accentColor,
                  isDark: isDark,
                ),
                _StatChip(
                  value: '$shortCount',
                  label: 'Short',
                  icon: Icons.timelapse_rounded,
                  iconColor: const Color(0xFF10B981),
                  isDark: isDark,
                ),
                _StatChip(
                  value: '${hours}h',
                  label: 'Playtime',
                  icon: Icons.headphones_rounded,
                  iconColor: const Color(0xFF8B5CF6),
                  isDark: isDark,
                ),
                _StatChip(
                  value: '${totalMb.toStringAsFixed(0)}MB',
                  label: 'Storage',
                  icon: Icons.cloud_done_rounded,
                  iconColor: const Color(0xFF0EA5E9),
                  isDark: isDark,
                ),
              ],
            ),
            const SizedBox(height: 18),
            Divider(color: _HomeColors.divider(isDark)),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                _miniLabel(
                  Icons.person_rounded,
                  '$artistsCount Artists',
                  accentColor,
                  isDark,
                ),
                _miniLabel(
                  Icons.album_rounded,
                  '$albumsCount Albums',
                  const Color(0xFF8B5CF6),
                  isDark,
                ),
              ],
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: () {
                  HapticFeedback.mediumImpact();
                  onRescan();
                },
                icon: const AnimatedHomeIcon(Icons.refresh_rounded, size: 18),
                label: const Text('Rescan Library'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: accentColor,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  elevation: 4,
                  shadowColor: accentColor.withValues(alpha: 0.4),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  textStyle: const TextStyle(
                    fontFamily: AppTypography.uiFont,
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _miniLabel(
      IconData icon, String text, Color iconColor, bool isDark) {
    return Row(
      children: [
        Container(
          width: 26,
          height: 26,
          decoration: BoxDecoration(
            color: iconColor.withValues(alpha: isDark ? 0.18 : 0.10),
            shape: BoxShape.circle,
            border: Border.all(
              color: iconColor.withValues(alpha: isDark ? 0.30 : 0.18),
              width: 1,
            ),
          ),
          child: Center(
            child: AnimatedHomeIcon(icon, size: 14, color: iconColor),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          text,
          style: TextStyle(
            fontFamily: AppTypography.uiFont,
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: _HomeColors.primaryText(isDark),
          ),
        ),
      ],
    );
  }
}

class _StatChip extends StatelessWidget {
  final String value;
  final String label;
  final IconData icon;
  final Color iconColor;
  final bool isDark;

  const _StatChip({
    required this.value,
    required this.label,
    required this.icon,
    required this.iconColor,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Container(
          width: 42,
          height: 42,
          decoration: PremiumPill.decoration(
            selected: false,
            isDark: isDark,
            accentColor: iconColor,
            radius: 999,
          ),
          child: Center(
            child: AnimatedHomeIcon(icon, color: iconColor, size: 19),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          value,
          style: TextStyle(
            fontFamily: AppTypography.uiFont,
            fontSize: 16,
            fontWeight: FontWeight.w800,
            color: _HomeColors.primaryText(isDark),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: TextStyle(
            fontFamily: AppTypography.uiFont,
            fontSize: 11,
            fontWeight: FontWeight.w500,
            color: _HomeColors.secondaryText(isDark),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────── Low / Empty Music Prompt Card ───────────────────────────

class _LowMusicPromptCard extends StatelessWidget {
  final Color accentColor;
  final bool isDark;
  final bool isCompletelyEmpty;
  final int trackCount;
  final VoidCallback onSwitchToOnline;
  final VoidCallback? onRescan;

  const _LowMusicPromptCard({
    required this.accentColor,
    required this.isDark,
    required this.isCompletelyEmpty,
    this.trackCount = 0,
    required this.onSwitchToOnline,
    this.onRescan,
  });

  @override
  Widget build(BuildContext context) {
    final onlineColor = OnlineTheme.accent(isDark);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: isDark
                ? [
                    onlineColor.withValues(alpha: 0.18),
                    const Color(0xFF141724),
                    const Color(0xFF0F111A),
                  ]
                : [
                    onlineColor.withValues(alpha: 0.12),
                    const Color(0xFFF3F0FF),
                    Colors.white,
                  ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: onlineColor.withValues(alpha: isDark ? 0.35 : 0.25),
            width: 1.3,
          ),
          boxShadow: [
            BoxShadow(
              color: onlineColor.withValues(alpha: isDark ? 0.18 : 0.08),
              blurRadius: 20,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: onlineColor.withValues(alpha: isDark ? 0.22 : 0.14),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: onlineColor.withValues(alpha: 0.35),
                      width: 1.2,
                    ),
                  ),
                  child: Center(
                    child: Icon(
                      Icons.language_rounded,
                      color: onlineColor,
                      size: 24,
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isCompletelyEmpty
                            ? 'No Local Songs Found'
                            : 'Expand Your Music World',
                        style: TextStyle(
                          fontFamily: AppTypography.displayFont,
                          fontSize: 16.5,
                          fontWeight: FontWeight.bold,
                          color: _HomeColors.primaryText(isDark),
                          letterSpacing: -0.3,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        isCompletelyEmpty
                            ? 'Your device storage has no audio tracks. Explore unlimited trending tracks, curated mixes, and genres online!'
                            : 'You only have $trackCount local track${trackCount == 1 ? '' : 's'}. Switch to the Online tab to discover curated mixes, top hits, and new releases.',
                        style: TextStyle(
                          fontFamily: AppTypography.uiFont,
                          fontSize: 12.5,
                          height: 1.4,
                          color: _HomeColors.secondaryText(isDark),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: () {
                      HapticFeedback.lightImpact();
                      onSwitchToOnline();
                    },
                    icon: const Icon(Icons.stream_rounded, size: 18, color: Colors.white),
                    label: const Text(
                      'Explore Online Music',
                      style: TextStyle(
                        fontFamily: AppTypography.uiFont,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: onlineColor,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      elevation: 3,
                      shadowColor: onlineColor.withValues(alpha: 0.4),
                    ),
                  ),
                ),
                if (onRescan != null) ...[
                  const SizedBox(width: 10),
                  OutlinedButton.icon(
                    onPressed: () {
                      HapticFeedback.lightImpact();
                      onRescan!();
                    },
                    icon: Icon(
                      Icons.refresh_rounded,
                      size: 16,
                      color: _HomeColors.primaryText(isDark),
                    ),
                    label: Text(
                      'Rescan',
                      style: TextStyle(
                        fontFamily: AppTypography.uiFont,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: _HomeColors.primaryText(isDark),
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      side: BorderSide(
                        color: isDark ? Colors.white12 : Colors.black12,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────── Empty State ───────────────────────────

class _EmptyStateCard extends StatelessWidget {
  final Color accentColor;
  final IconData icon;
  final String title;
  final String subtitle;
  final String buttonText;
  final VoidCallback onAction;

  const _EmptyStateCard({
    required this.accentColor,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.buttonText,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
      child: Container(
        padding: const EdgeInsets.all(36),
        decoration: BoxDecoration(
          color: isDark
              ? Colors.white.withValues(alpha: 0.04)
              : Colors.white.withValues(alpha: 0.8),
          borderRadius: BorderRadius.circular(28),
          border: Border.all(color: _HomeColors.cardBorder(isDark)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedHomeIcon(icon, size: 56, color: accentColor),
            const SizedBox(height: 20),
            Text(
              title,
              style: TextStyle(
                fontFamily: AppTypography.displayFont,
                fontSize: 22,
                fontWeight: FontWeight.bold,
                color: _HomeColors.primaryText(isDark),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: AppTypography.uiFont,
                fontSize: 14,
                color: _HomeColors.secondaryText(isDark),
              ),
            ),
            const SizedBox(height: 28),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: onAction,
                style: ElevatedButton.styleFrom(
                  backgroundColor: accentColor,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)),
                ),
                child: Text(
                  buttonText,
                  style: const TextStyle(
                    fontFamily: AppTypography.uiFont,
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────── Helpers ───────────────────────────

String _formatDuration(int? ms) {
  return formatDurationMs(ms);
}
