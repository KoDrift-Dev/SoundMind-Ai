import 'dart:async';
import 'dart:io';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:audio_service/audio_service.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'core/theme/soundmind_theme.dart';
import 'screens/main_navigation.dart';
import 'screens/splash_screen.dart';
import 'services/audio_handler.dart';
import 'services/audio_player_service.dart';
import 'services/download/download_notification_service.dart';
import 'services/equalizer_service.dart';
import 'services/notification_service.dart';
import 'services/po_token_service.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'services/user_preferences_service.dart';

/// The single AudioHandler instance for the whole app.
late final SoundMindAudioHandler audioHandler;

/// Global navigator key for notification action routing.
final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();

/// Errors that are not app crashes: failed thumbnail/network loads,
/// framework assertions, and a plugin channel with no native handler on
/// that device (MissingPluginException — e.g. the 28 Dec 2026
/// MethodChannel_invokeMethod event from a second user's phone, where the
/// app kept running but Crashlytics showed a "crash" and crash-free
/// dropped to 50%). Recording these as fatal made Crashlytics report
/// 188 "crashes" on 26 Dec 2026 when the app never crashed.
bool _isNonFatalError(Object error, {String? library}) {
  if (error is HttpException ||
      error is SocketException ||
      error is TimeoutException ||
      error is AssertionError ||
      error is MissingPluginException) {
    return true;
  }
  return library?.contains('image resource') ?? false;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Initialize Firebase and Firebase Crashlytics
  try {
    await Firebase.initializeApp();
    FlutterError.onError = (details) {
      if (kDebugMode) FlutterError.presentError(details);
      if (_isNonFatalError(details.exception, library: details.library)) {
        FirebaseCrashlytics.instance
            .recordFlutterError(details, fatal: false);
      } else {
        FirebaseCrashlytics.instance.recordFlutterFatalError(details);
      }
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      FirebaseCrashlytics.instance
          .recordError(error, stack, fatal: !_isNonFatalError(error));
      return true;
    };
  } catch (e) {
    debugPrint('Firebase / Crashlytics init error: $e');
  }

  // Configure in-memory image cache limits (Flutter relies on memory cache, no unbounded disk cache)
  PaintingBinding.instance.imageCache.maximumSizeBytes = 100 * 1024 * 1024; // 100 MB
  PaintingBinding.instance.imageCache.maximumSize = 250; // max 250 images

  // Initialize notifications and persistent user preferences before first frame
  try {
    await NotificationService.instance.init();
    await DownloadNotificationService.instance.init();
    DownloadNotificationService.onViewDownloadsRequested = () {
      appNavigatorKey.currentState?.popUntil((route) => route.isFirst);
      MainNavigation.navigateToDownloads(subTab: 0);
    };
  } catch (e) {
    debugPrint('NotificationService init error: $e');
  }

  try {
    await UserPreferencesService.instance.init();
    await AudioPlayerService.instance.applySkipSilencePreference();
  } catch (e) {
    debugPrint('UserPreferencesService init error: $e');
  }

  try {
    await EqualizerService.instance.init();
  } catch (e) {
    debugPrint('EqualizerService init error: $e');
  }

  // Register AudioService with native OS
  try {
    audioHandler = await AudioService.init(
      builder: () => SoundMindAudioHandler(),
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.soundmindai.audio.channel',
        androidNotificationChannelName: 'SoundMind AI Playback',
        androidNotificationOngoing: false,
        androidStopForegroundOnPause: true,
      ),
    );
  } catch (e) {
    debugPrint('AudioService init error: $e');
    audioHandler = SoundMindAudioHandler();
  }

  // Restore persisted queue from previous session
  try {
    await AudioPlayerService.instance.restorePersistedQueue();
  } catch (e) {
    debugPrint('Queue restoration error: $e');
  }

  // If a home-screen widget tap cold-started the app, run that action
  // (play/pause/next/suggestion) now that playback state is restored.
  unawaited(AudioPlayerService.instance.handleInitialWidgetAction());
  unawaited(AudioPlayerService.instance.restoreSleepTimer());

  runApp(const SoundMindApp());
}

class SoundMindApp extends StatefulWidget {
  const SoundMindApp({super.key});

  @override
  State<SoundMindApp> createState() => _SoundMindAppState();
}

class _SoundMindAppState extends State<SoundMindApp>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Timers can be frozen while backgrounded overnight: on return,
      // an expired cool period must not still show "Taking a break".
      AudioPlayerService.instance.clearStaleCoolPeriodErrors();
    }
    if (state == AppLifecycleState.detached) {
      try {
        audioHandler.stop();
      } catch (_) {}
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: UserPreferencesService.instance,
      builder: (context, _) {
        final isDark = UserPreferencesService.instance.isDarkTheme;
        return MaterialApp(
          // Smooth scrolling everywhere (26 Dec): iOS-style bouncing
          // physics on every page/section, no overscroll glow stutter.
          scrollBehavior: const _SmoothScrollBehavior(),
          navigatorKey: appNavigatorKey,
          title: 'SoundMind AI',
          debugShowCheckedModeBanner: false,
          theme: SoundMindTheme.data(isThemeOne: isDark),
          darkTheme: SoundMindTheme.data(isThemeOne: true),
          themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
          home: const SplashScreen(),
          builder: (context, child) => Stack(
            children: [
              ?child,
              // Hidden BotGuard WebView for PO-token minting (1x1, invisible).
              Positioned(
                left: 0,
                top: 0,
                width: 1,
                height: 1,
                child: IgnorePointer(
                  child: Opacity(
                    opacity: 0,
                    child: WebViewWidget(
                        controller: PoTokenService.instance.controller),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// App-wide smooth scroll: bouncing physics for every scrollable
/// (vertical lists, horizontal rails, grids, sheets) and no Android
/// overscroll glow, which reads as a hitch at list edges.
class _SmoothScrollBehavior extends MaterialScrollBehavior {
  const _SmoothScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics());

  @override
  Widget buildOverscrollIndicator(
          BuildContext context, Widget child, ScrollableDetails details) =>
      child;
}
