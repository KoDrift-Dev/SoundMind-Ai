import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/constants/app_typography.dart';
import '../core/widgets/themed_icon.dart';
import '../services/audio_scanner_service.dart';
import '../services/user_preferences_service.dart';
import 'genre_onboarding_screen.dart';
import 'main_navigation.dart';
import 'welcome_onboarding_screen.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with TickerProviderStateMixin {
  late final AnimationController _pulseController;
  late final AnimationController _rotationController;
  late final AnimationController _fadeController;

  late final Animation<double> _scaleAnimation;
  late final Animation<double> _glowAnimation;
  late final Animation<double> _fadeAnimation;

  bool _navigated = false;
  bool _checkCompleted = false;
  Timer? _watchdog;

  @override
  void initState() {
    super.initState();

    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat(reverse: true);

    _rotationController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 12),
    )..repeat();

    _fadeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    );

    _scaleAnimation = Tween<double>(begin: 0.92, end: 1.05).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOutSine),
    );

    _glowAnimation = Tween<double>(begin: 0.35, end: 0.85).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOutSine),
    );

    _fadeAnimation = CurvedAnimation(
      parent: _fadeController,
      curve: Curves.easeIn,
    );

    _fadeController.forward();
    // Watchdog: splash must never hang on the logo. If the init/permission
    // check below has not completed in 8s (hung platform channel), go to
    // the next screen anyway; scan can start later from the library.
    _watchdog = Timer(const Duration(seconds: 8), () {
      if (!mounted || _navigated || _checkCompleted) return;
      debugPrint('SplashScreen watchdog: init check hung, navigating anyway');
      _navigateToNextScreen();
    });
    _checkInitialAccessAndInit();
  }

  Future<void> _checkInitialAccessAndInit() async {
    try {
      await UserPreferencesService.instance
          .init()
          .timeout(const Duration(seconds: 5));

      // Check if permission is already granted
      final hasPermission = await AudioScannerService.instance
          .checkPermissions()
          .timeout(const Duration(seconds: 5));

      if (!hasPermission) {
        // First-ever open: ask the Android audio permission right
        // away (user's explicit spec). Exactly once — after a
        // denial we never auto-ask again; the Offline tab's Grant
        // Access button re-asks on tap.
        final askedBefore = await AudioScannerService.instance
            .hasRequestedPermissionBefore()
            .timeout(const Duration(seconds: 5), onTimeout: () => true);
        if (!askedBefore) {
          // The system prompt can stay up longer than the watchdog;
          // navigating under it put the dialog over Home and crashed
          // before. Wait for the user's answer on the splash.
          _watchdog?.cancel();
          final granted =
              await AudioScannerService.instance.requestPermissions();
          await AudioScannerService.instance.markPermissionRequested();
          _checkCompleted = true;
          if (granted) {
            // Background scan only: navigate immediately, the scan
            // runs silently behind Home (small banner, no hang).
            unawaited(Future<void>.delayed(
                const Duration(milliseconds: 600),
                () => AudioScannerService.instance
                        .scanIfNewSongs()
                        .catchError((Object e) {
                      debugPrint('SplashScreen first-grant scan error: $e');
                      return false;
                    })));
          }
          if (!mounted) return;
          _navigateToNextScreen();
          return;
        }
        _checkCompleted = true;
        await Future.delayed(const Duration(milliseconds: 2200));
        if (!mounted) return;
        _navigateToNextScreen();
      } else {
        _checkCompleted = true;
        // Permission already granted: only scan if new songs exist on device
        // (avoids full library scan on every hot restart / app launch).
        unawaited(Future<void>.delayed(
            const Duration(seconds: 4),
            () => AudioScannerService.instance
                    .scanIfNewSongs()
                    .catchError((Object e) {
                  debugPrint('SplashScreen background scan error: $e');
                  return false;
                })));
        await Future.delayed(const Duration(milliseconds: 2200));
        if (!mounted) return;
        _navigateToNextScreen();
      }
    } catch (e, st) {
      // Never leave the user on the logo because init/permission failed.
      debugPrint('SplashScreen _checkInitialAccessAndInit error: $e\n$st');
      _checkCompleted = true;
      if (!mounted) return;
      _navigateToNextScreen();
    }
  }

  void _navigateToNextScreen() {
    if (_navigated || !mounted) return;
    _navigated = true;
    _watchdog?.cancel();
    final isOnboarded =
        UserPreferencesService.instance.isOnboardingCompleted;
    final isGenreOnboarded =
        UserPreferencesService.instance.hasCompletedGenreOnboarding;

    final Widget targetScreen;
    if (!isOnboarded) {
      targetScreen = const WelcomeOnboardingScreen();
    } else if (!isGenreOnboarded) {
      targetScreen = const GenreOnboardingScreen();
    } else {
      targetScreen = MainNavigation(key: MainNavigation.navKey);
    }

    Navigator.of(context).pushReplacement(
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 700),
        pageBuilder: (context, animation, secondaryAnimation) => targetScreen,
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          return FadeTransition(
            opacity: CurvedAnimation(
              parent: animation,
              curve: Curves.easeOutCubic,
            ),
            child: child,
          );
        },
      ),
    );
  }

  @override
  void dispose() {
    _watchdog?.cancel();
    _pulseController.dispose();
    _rotationController.dispose();
    _fadeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF07070C),
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Background ambient gradient
          Container(
            decoration: const BoxDecoration(
              gradient: RadialGradient(
                center: Alignment(0, -0.1),
                radius: 1.2,
                colors: [
                  Color(0xFF151828),
                  Color(0xFF090A10),
                  Color(0xFF040407),
                ],
              ),
            ),
          ),

          // Glowing animated rings & logo
          Center(
            child: FadeTransition(
              opacity: _fadeAnimation,
              child: AnimatedBuilder(
                animation: Listenable.merge([
                  _pulseController,
                  _rotationController,
                ]),
                builder: (context, child) {
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Logo container with rotating soundwave halo & glow
                      Stack(
                        alignment: Alignment.center,
                        children: [
                          // Outer rotating halo ring
                          Transform.rotate(
                            angle: _rotationController.value * 2 * math.pi,
                            child: Container(
                              width: 170,
                              height: 170,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: const Color(0xFF3898FF)
                                      .withValues(alpha: 0.15 * _glowAnimation.value),
                                  width: 2,
                                ),
                              ),
                            ),
                          ),

                          // Glowing outer pulse aura
                          Container(
                            width: 140 * _scaleAnimation.value,
                            height: 140 * _scaleAnimation.value,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              boxShadow: [
                                BoxShadow(
                                  color: const Color(0xFF3898FF)
                                      .withValues(alpha: 0.45 * _glowAnimation.value),
                                  blurRadius: 50,
                                  spreadRadius: 15,
                                ),
                                BoxShadow(
                                  color: const Color(0xFF8B7FFF)
                                      .withValues(alpha: 0.3 * _glowAnimation.value),
                                  blurRadius: 70,
                                  spreadRadius: 20,
                                ),
                              ],
                            ),
                          ),

                          // Inner glowing logo badge
                          Transform.scale(
                              scale: _scaleAnimation.value,
                              child: Container(
                                width: 110,
                                height: 110,
                                padding: const EdgeInsets.all(18),
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  gradient: const LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: [
                                      Color(0xFF1B2236),
                                      Color(0xFF0E1220),
                                    ],
                                  ),
                                  border: Border.all(
                                    color: const Color(0xFF4FA0FF)
                                        .withValues(alpha: 0.5),
                                    width: 2,
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black.withValues(alpha: 0.6),
                                      blurRadius: 20,
                                      offset: const Offset(0, 8),
                                    ),
                                  ],
                                ),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(50),
                                  child: const ThemedIcon(
                                    size: 74,
                                    showBorder: false,
                                  ),
                                ),
                              ),
                          ),
                        ],
                      ),

                      const SizedBox(height: 36),

                      // App Title Branding
                      ShaderMask(
                        shaderCallback: (bounds) => const LinearGradient(
                          colors: [
                            Colors.white,
                            Color(0xFF8DC5FF),
                            Color(0xFF3898FF),
                          ],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ).createShader(bounds),
                        child: const Text(
                          'SOUNDMIND',
                          style: TextStyle(
                            fontFamily: AppTypography.displayFont,
                            fontSize: 32,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 4.0,
                            color: Colors.white,
                          ),
                        ),
                      ),

                      const SizedBox(height: 8),

                      // Sub-tagline with sound wave dots
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: const BoxDecoration(
                              color: Color(0xFF3898FF),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'AI AUDIO INTELLIGENCE',
                            style: TextStyle(
                              fontFamily: AppTypography.uiFont,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 3.0,
                              color: Colors.white.withValues(alpha: 0.65),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            width: 6,
                            height: 6,
                            decoration: const BoxDecoration(
                              color: Color(0xFF3898FF),
                              shape: BoxShape.circle,
                            ),
                          ),
                        ],
                      ),
                    ],
                  );
                },
              ),
            ),
          ),

          Positioned(
            bottom: 48,
            left: 0,
            right: 0,
            child: FadeTransition(
              opacity: _fadeAnimation,
              child: Center(
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      const Color(0xFF3898FF).withValues(alpha: 0.7),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
