// main_navigation.dart
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/constants/app_durations.dart';
import '../core/constants/app_blur.dart';
import '../core/constants/app_radius.dart';
import '../core/constants/app_spacing.dart';
import '../core/constants/app_typography.dart';
import '../core/navigation/app_navigation.dart';
import '../core/theme/soundmind_theme.dart';
import '../core/widgets/ambient_background.dart';
import '../models/track.dart';
import '../repositories/audio_repository.dart';
import '../services/audio_player_service.dart';
import 'ai_collections_screen.dart';
import 'home_screen.dart';
import 'player_screen.dart';
import 'search_screen.dart';
import 'settings_screen.dart';
import '../widgets/mini_player.dart';
import '../widgets/floating_music_bubble.dart';
import '../core/theme/section_accents.dart';

import '../services/user_preferences_service.dart';

class MainNavigation extends StatefulWidget {
  const MainNavigation({super.key});

  static final GlobalKey<MainNavigationState> navKey =
      GlobalKey<MainNavigationState>();

  static void navigateToDownloads({int subTab = 0}) {
    final state = navKey.currentState ?? MainNavigationState.instance;
    if (state != null) {
      state.navigateToLibraryDownloads(subTab: subTab);
    } else {
      debugPrint(
        'MainNavigation: state is null, cannot navigate to library downloads',
      );
    }
  }

  @override
  State<MainNavigation> createState() => MainNavigationState();
}

class MainNavigationState extends State<MainNavigation>
    with SingleTickerProviderStateMixin {
  static MainNavigationState? instance;

  int _currentIndex = AppNavigation.homeTab;
  int _previousIndex = AppNavigation.homeTab;
  late bool _isThemeOne;
  bool _isMiniPlayerFloating = false;

  /// True after the user explicitly stops playback (bubble dropped on
  /// the cross, or mini-bar ✕). While true, NEITHER the bubble NOR
  /// the mini bar is shown — previously bubble-dismiss only flipped
  /// [_isMiniPlayerFloating] off, so the mini bar instantly
  /// reappeared, and closing that left a blank-looking screen.
  /// Cleared when a different track starts playing.
  bool _playbackDismissed = false;
  String? _dismissedTrackKey;

  static String _trackKey(Track t) =>
      t.onlineId ?? t.id?.toString() ?? t.filePath ?? t.title;

  void _dismissPlaybackUi() {
    final track = AudioPlayerService.instance.currentTrack;
    setState(() {
      _dismissedTrackKey = track == null ? null : _trackKey(track);
      _playbackDismissed = true;
      _isMiniPlayerFloating = false;
      // Never leave the user staring at the (now empty) player tab.
      if (_currentIndex == AppNavigation.playerTab) {
        _currentIndex = _previousIndex == AppNavigation.playerTab
            ? AppNavigation.homeTab
            : _previousIndex;
      }
    });
  }

  void _onPlayerServiceChanged() {
    if (!_playbackDismissed || !mounted) return;
    final service = AudioPlayerService.instance;
    final track = service.currentTrack;
    if (service.hasUserStartedPlayback &&
        track != null &&
        _trackKey(track) != _dismissedTrackKey) {
      setState(() {
        _playbackDismissed = false;
        _dismissedTrackKey = null;
      });
    }
  }

  List<Track> _deviceLibrary = [];

  /// One key per main page so opening a page can reset its scroll
  /// to the top (user 28 Dec: new section/page top se show ho,
  /// chahe pichla page top/middle/bottom kahin bhi ho). IndexedStack
  /// keeps every page alive, so without this each page reopened at
  /// its old scroll position.
  final List<GlobalKey> _pageKeys = List.generate(5, (_) => GlobalKey());

  void _scrollPageToTop(int index) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final context = _pageKeys[index].currentContext;
      if (context == null) return;
      void visit(Element element) {
        if (element is StatefulElement && element.state is ScrollableState) {
          final position = (element.state as ScrollableState).position;
          if (position.axis == Axis.vertical &&
              position.pixels != position.minScrollExtent) {
            position.jumpTo(position.minScrollExtent);
          }
        }
        element.visitChildren(visit);
      }

      (context as Element).visitChildren(visit);
    });
  }

  void _openPage(int index) {
    if (_currentIndex == index) {
      _scrollPageToTop(index);
      return;
    }
    setState(() {
      if (index == AppNavigation.playerTab &&
          _currentIndex != AppNavigation.playerTab) {
        _previousIndex = _currentIndex;
      }
      _currentIndex = index;
    });
    _scrollPageToTop(index);
  }

  String? _libraryCategory;

  @override
  void initState() {
    super.initState();
    instance = this;

    _isThemeOne = UserPreferencesService.instance.isThemeOne;
    UserPreferencesService.instance.addListener(_onPreferencesChanged);
    AudioRepository.instance.addListener(_loadAudioLibrary);
    AudioPlayerService.instance.addListener(_onPlayerServiceChanged);
    // Non-blocking background library scan
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadAudioLibrary();
    });
  }

  @override
  void dispose() {
    if (instance == this) instance = null;
    UserPreferencesService.instance.removeListener(_onPreferencesChanged);
    AudioRepository.instance.removeListener(_loadAudioLibrary);
    AudioPlayerService.instance.removeListener(_onPlayerServiceChanged);
    super.dispose();
  }

  void _onPreferencesChanged() {
    if (mounted && _isThemeOne != UserPreferencesService.instance.isThemeOne) {
      setState(() {
        _isThemeOne = UserPreferencesService.instance.isThemeOne;
      });
    }
  }

  Future<void> _loadAudioLibrary() async {
    try {
      final tracks = await AudioRepository.instance.getMusicOnlyTracks();
      if (mounted) {
        setState(() {
          _deviceLibrary = tracks;
        });
      }
    } catch (e, st) {
      debugPrint('MainNavigation: Failed to load audio library: $e\n$st');
    }
  }

  void playTrack(List<Track> playlist, int index) {
    AudioPlayerService.instance.loadPlaylist(playlist, index);
    setState(() {
      _isMiniPlayerFloating = false;
      _playbackDismissed = false;
      _dismissedTrackKey = null;
      if (_currentIndex != AppNavigation.playerTab) {
        _previousIndex = _currentIndex;
      }
      _currentIndex = AppNavigation.playerTab;
    });
  }

  void goBackFromPlayer() {
    setState(() {
      // _previousIndex can equal the player tab itself (song started
      // while already on Player) — back must still leave the player.
      _currentIndex = _previousIndex == AppNavigation.playerTab
          ? AppNavigation.homeTab
          : _previousIndex;
    });
  }

  void navigateToLibraryDownloads({int subTab = 0}) {
    setState(() {
      _libraryCategory = null;
      _previousIndex = _currentIndex;
      _currentIndex = AppNavigation.libraryTab;
    });
    _scrollPageToTop(AppNavigation.libraryTab);

    void trySwitch() {
      final collections =
          AiCollectionsScreen.globalKey.currentState ??
          AiCollectionsScreenState.instance;
      collections?.switchToDownloadTab(subTab: subTab);
    }

    trySwitch();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      trySwitch();
    });
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = _isThemeOne;
    final Color accentColor = SoundMindTheme.accent(isDark);

    // Apply system UI overlay
    SystemChrome.setSystemUIOverlayStyle(SoundMindTheme.overlayStyle(isDark));

    final List<Widget> screens = [
      HomeScreen(
        accentColor: accentColor,
        isThemeOne: isDark,
        tracks: _deviceLibrary,
        onPlaySelected: playTrack,
        onNavigateToLibrary: (category) {
          setState(() {
            _libraryCategory = category;
            _currentIndex = AppNavigation.libraryTab;
          });
          _scrollPageToTop(AppNavigation.libraryTab);
        },
        onNavigateToSearch: () {
          setState(() {
            _currentIndex = AppNavigation.searchTab;
          });
          _scrollPageToTop(AppNavigation.searchTab);
        },
      ),
      SearchScreen(
        accentColor: accentColor,
        isThemeOne: isDark,
        localTracks: _deviceLibrary,
        onPlaySelected: playTrack,
      ),
      const PlayerScreen(),
      AiCollectionsScreen(
        key: _libraryCategory == null
            ? AiCollectionsScreen.globalKey
            : ValueKey(_libraryCategory),
        initialCategory: _libraryCategory,
        allTracks: _deviceLibrary,
        onPlaySelected: playTrack,
      ),
      SettingsScreen(
        accentColor: SectionAccents.settings(isDark),
        isThemeOne: isDark,
        onThemeToggle: (value) {
          UserPreferencesService.instance.setTheme(value);
          setState(() => _isThemeOne = value);
        },
      ),
    ];

    return Theme(
      data: SoundMindTheme.data(isThemeOne: isDark),
      child: Scaffold(
        // No AppBar — each screen has its own PageHeader
        extendBody: true,
        // Solid bg: transparent scaffold flashed black for a frame
        // when the bubble dismiss rebuilt the tree.
        backgroundColor: isDark
            ? const Color(0xFF020712)
            : const Color(0xFFF1F5F9),
        body: Stack(
          children: [
            // Ambient background — base layer
            Positioned.fill(
              child: AmbientBackground(
                isThemeOne: isDark,
                // Home paints its own opaque tab-world background over
                // this; animating underneath only burns scroll raster.
                animate: _currentIndex != AppNavigation.homeTab,
                // Library: bg artwork text mixed with Library text.
                faintArtwork: _currentIndex == AppNavigation.libraryTab,
              ),
            ),

            // Screens
            Positioned.fill(
              child: IndexedStack(
                index: _currentIndex,
                children: [
                  for (var i = 0; i < screens.length; i++)
                    KeyedSubtree(key: _pageKeys[i], child: screens[i]),
                ],
              ),
            ),

            // Floating Circle Bubble when mini player is collapsed
            if (_isMiniPlayerFloating &&
                !_playbackDismissed &&
                _currentIndex != AppNavigation.playerTab)
              FloatingMusicBubble(
                accentColor: accentColor,
                onOpenPlayer: () {
                  setState(() {
                    _previousIndex = _currentIndex;
                    _currentIndex = AppNavigation.playerTab;
                  });
                },
                // Cross-drop = stop: hide bubble AND mini bar.
                onDismiss: _dismissPlaybackUi,
                onRestoreMiniPlayer: () {
                  setState(() {
                    _isMiniPlayerFloating = false;
                    _playbackDismissed = false;
                    _dismissedTrackKey = null;
                  });
                },
              ),
          ],
        ),
        bottomNavigationBar: SafeArea(
          bottom: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Mini player above nav (hidden when in floating mode)
              if (_currentIndex != AppNavigation.playerTab &&
                  !_isMiniPlayerFloating &&
                  !_playbackDismissed)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: MiniPlayer(
                    accentColor: accentColor,
                    onTap: () {
                      setState(() {
                        _previousIndex = _currentIndex;
                        _currentIndex = AppNavigation.playerTab;
                      });
                    },
                    onConvertToFloating: () {
                      setState(() {
                        _isMiniPlayerFloating = true;
                        _playbackDismissed = false;
                        _dismissedTrackKey = null;
                      });
                    },
                    onDismiss: _dismissPlaybackUi,
                  ),
                ),

              // Bottom nav — floating glass pill
              _BottomNav(
                currentIndex: _currentIndex,
                accentColor: accentColor,
                isThemeOne: isDark,
                onTabSelected: (index) {
                  HapticFeedback.selectionClick();
                  _openPage(index);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ──────────────────────── Bottom Nav ────────────────────────

class _BottomNav extends StatelessWidget {
  const _BottomNav({
    required this.currentIndex,
    required this.accentColor,
    required this.isThemeOne,
    required this.onTabSelected,
  });

  final int currentIndex;
  final Color accentColor;
  final bool isThemeOne;
  final ValueChanged<int> onTabSelected;

  static const List<_NavItem> _items = [
    _NavItem(icon: Icons.home_rounded, label: 'Home'),
    _NavItem(icon: Icons.search_rounded, label: 'Search'),
    _NavItem(icon: Icons.play_circle_fill_rounded, label: 'Player'),
    _NavItem(icon: Icons.grid_view_rounded, label: 'Library'),
    _NavItem(icon: Icons.settings_outlined, label: 'Settings'),
  ];

  @override
  Widget build(BuildContext context) {
    // Ensure active element color has strong contrast in both dark and light modes
    final effectiveAccent = isThemeOne
        ? accentColor
        : (accentColor == const Color(0xFF38BDF8)
              ? const Color(0xFF0284C7)
              : accentColor);

    return Padding(
      padding: AppSpacing.bottomNavOuter,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.xl),
        child: BackdropFilter(
          filter: ImageFilter.blur(
            sigmaX: AppBlur.glass2,
            sigmaY: AppBlur.glass2,
          ),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: isThemeOne
                    ? [
                        const Color(0xFF241547).withValues(alpha: 0.88),
                        const Color(0xFF150C30).withValues(alpha: 0.88),
                        const Color(0xFF1E103F).withValues(alpha: 0.88),
                      ]
                    : [
                        Colors.white.withValues(alpha: 0.94),
                        const Color(0xFFEDE9FE).withValues(alpha: 0.94),
                      ],
              ),
              borderRadius: BorderRadius.circular(AppRadius.xl),
              border: Border.all(
                color: isThemeOne
                    ? const Color(0xFFA78BFA).withValues(alpha: 0.30)
                    : const Color(0xFF8B5CF6).withValues(alpha: 0.28),
                width: 1.0,
              ),
              boxShadow: [
                BoxShadow(
                  color: isThemeOne
                      ? Colors.black.withValues(alpha: 0.40)
                      : const Color(0xFF0F172A).withValues(alpha: 0.08),
                  blurRadius: 20,
                  offset: const Offset(0, 6),
                  spreadRadius: -2,
                ),
              ],
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: List.generate(
                _items.length,
                (i) => Expanded(
                  child: _NavTab(
                    item: _items[i],
                    isSelected: currentIndex == i,
                    accentColor: effectiveAccent,
                    isThemeOne: isThemeOne,
                    onTap: () => onTabSelected(i),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NavItem {
  const _NavItem({required this.icon, required this.label});
  final IconData icon;
  final String label;
}

class _NavTab extends StatelessWidget {
  const _NavTab({
    required this.item,
    required this.isSelected,
    required this.accentColor,
    required this.isThemeOne,
    required this.onTap,
  });

  final _NavItem item;
  final bool isSelected;
  final Color accentColor;
  final bool isThemeOne;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final inactiveColor = isThemeOne
        ? Colors.white.withValues(alpha: 0.60)
        : const Color(0xFF475569);

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: AppDurations.pillTab,
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        decoration: BoxDecoration(
          gradient: isSelected
              ? const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Color(0xFF6D5DFC),
                    Color(0xFF8B5CF6),
                    Color(0xFFEC4899),
                  ],
                )
              : null,
          color: isSelected ? null : Colors.transparent,
          borderRadius: BorderRadius.circular(22),
          boxShadow: isSelected
              ? [
                  BoxShadow(
                    color: const Color(0xFF8B5CF6).withValues(alpha: 0.40),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ]
              : null,
          border: isSelected
              ? Border.all(
                  color: accentColor.withValues(
                    alpha: isThemeOne ? 0.45 : 0.35,
                  ),
                  width: 1,
                )
              : null,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AnimatedSwitcher(
              duration: AppDurations.fast,
              child: Icon(
                item.icon,
                key: ValueKey('${item.label}_$isSelected'),
                size: 22,
                color: isSelected ? Colors.white : inactiveColor,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              item.label,
              maxLines: 1,
              overflow: TextOverflow.visible,
              style: TextStyle(
                color: isSelected ? Colors.white : inactiveColor,
                fontFamily: AppTypography.uiFont,
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                fontSize: 10,
                letterSpacing: -0.2,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
