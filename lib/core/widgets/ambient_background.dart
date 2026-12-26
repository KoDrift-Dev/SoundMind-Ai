import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../constants/app_assets.dart';
import '../constants/app_colors.dart';

/// Premium animated music background (KoDrift / Apna Gharana style):
/// never a flat solid colour — a deep-purple gradient base, slowly drifting
/// violet / pink / cyan glow orbs, floating music notes and a soft animated
/// equalizer wave along the bottom, over faint artwork.
///
/// Performance: no full-screen blur (that caused scroll jank before). The
/// artwork is shown un-blurred at low opacity, the animation is one slow
/// controller inside a [RepaintBoundary], and it honours
/// [MediaQueryData.disableAnimations].
class AmbientBackground extends StatefulWidget {
  const AmbientBackground({
    super.key,
    required this.isThemeOne,
    this.child,
    this.animate = true,
    this.faintArtwork = false,
  });

  final bool isThemeOne;
  final Widget? child;

  /// False when another opaque background covers this one (Home's
  /// tab-world layer): repainting full-screen gradients nobody can
  /// see was stealing raster budget from home scroll (26 Dec).
  final bool animate;

  /// Library tab: the bg artwork carries its own headline text
  /// ("Feel Every Beat...") which mixed with the Library text on
  /// empty areas (user report 26 Dec). Blur + faint the artwork and
  /// strengthen the veil there so foreground text stays clear.
  /// Search keeps the full-strength artwork the user liked.
  final bool faintArtwork;

  @override
  State<AmbientBackground> createState() => _AmbientBackgroundState();
}

class _AmbientBackgroundState extends State<AmbientBackground>
    with SingleTickerProviderStateMixin {
  late final AnimationController _drift = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 16),
  );

  void _syncAnimation() {
    final reduceMotion =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (widget.animate && !reduceMotion) {
      if (!_drift.isAnimating) _drift.repeat(reverse: true);
    } else if (_drift.isAnimating) {
      _drift.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant AmbientBackground old) {
    super.didUpdateWidget(old);
    if (old.animate != widget.animate) _syncAnimation();
  }

  @override
  void dispose() {
    _drift.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.isThemeOne;
    return Stack(
      fit: StackFit.expand,
      children: [
        // Animated gradient + orbs + notes + equalizer (isolated repaint).
        Positioned.fill(
          child: RepaintBoundary(
            child: AnimatedBuilder(
              animation: _drift,
              // Quantized to ~10fps: slow drift, far fewer full-screen repaints.
              builder: (context, _) => CustomPaint(
                painter: _MusicBgPainter(
                  t: (_drift.value * 160).round() / 160,
                  isDark: isDark,
                ),
                size: Size.infinite,
              ),
            ),
          ),
        ),
        // Faint artwork. Normally no blur filter (smooth-scroll
        // safe); faintArtwork (Library) blurs it inside its own
        // RepaintBoundary — the image is static, so the blur raster
        // is cached and scroll never re-blurs.
        Positioned.fill(
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 350),
            opacity: widget.faintArtwork
                ? (isDark ? 0.05 : 0.035)
                : (isDark ? 0.16 : 0.10),
            child: RepaintBoundary(
              child: widget.faintArtwork
                  ? ImageFiltered(
                      imageFilter: ui.ImageFilter.blur(
                        sigmaX: 24,
                        sigmaY: 24,
                        tileMode: TileMode.clamp,
                      ),
                      child: _artwork(isDark),
                    )
                  : _artwork(isDark),
            ),
          ),
        ),
        // Soft readability veil — gradient, not solid.
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: isDark
                    ? widget.faintArtwork
                        ? [
                            const Color(0xFF0B0718).withValues(alpha: 0.55),
                            const Color(0xFF0B0718).withValues(alpha: 0.38),
                            const Color(0xFF07040F).withValues(alpha: 0.68),
                          ]
                        : [
                            const Color(0xFF0B0718).withValues(alpha: 0.25),
                            Colors.transparent,
                            const Color(0xFF07040F).withValues(alpha: 0.45),
                          ]
                    : widget.faintArtwork
                        ? [
                            Colors.white.withValues(alpha: 0.55),
                            Colors.white.withValues(alpha: 0.40),
                            const Color(0xFFEDE9FE).withValues(alpha: 0.65),
                          ]
                        : [
                            Colors.white.withValues(alpha: 0.20),
                            Colors.transparent,
                            const Color(0xFFEDE9FE).withValues(alpha: 0.35),
                          ],
              ),
            ),
          ),
        ),
        if (widget.child != null)
          Positioned.fill(
            child: SafeArea(top: true, bottom: false, child: widget.child!),
          ),
      ],
    );
  }
}

Widget _artwork(bool isDark) => Image.asset(
      isDark ? AppAssets.darkBg : AppAssets.lightBg,
      fit: BoxFit.cover,
      alignment: Alignment.center,
      errorBuilder: (context, error, stackTrace) => const SizedBox.shrink(),
    );

class _MusicBgPainter extends CustomPainter {
  _MusicBgPainter({required this.t, required this.isDark});

  /// 0..1 ping-pong drift phase.
  final double t;
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    // 1. Gradient base.
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: isDark ? AppColors.darkBgGradient : AppColors.lightBgGradient,
          stops: const [0, 0.45, 0.75, 1],
        ).createShader(rect),
    );

    // 2. Drifting glow orbs.
    void orb(double fx, double fy, double r, Color c, double phase) {
      final dx = math.sin((t + phase) * math.pi * 2) * size.width * 0.06;
      final dy = math.cos((t + phase) * math.pi * 2) * size.height * 0.04;
      final center = Offset(size.width * fx + dx, size.height * fy + dy);
      final orbRect = Rect.fromCircle(center: center, radius: r);
      canvas.drawCircle(
        center,
        r,
        Paint()
          ..shader = RadialGradient(
            colors: [
              c.withValues(alpha: isDark ? 0.34 : 0.22),
              c.withValues(alpha: 0),
            ],
          ).createShader(orbRect),
      );
    }

    final w = size.width;
    orb(0.12, 0.10, w * 0.55, AppColors.violet, 0.0);
    orb(0.92, 0.28, w * 0.48, AppColors.pink, 0.33);
    orb(0.75, 0.78, w * 0.60, AppColors.purple, 0.66);
    orb(0.08, 0.88, w * 0.42, AppColors.cyanGlow, 0.5);

    // 3. Floating music notes (drawn, low opacity).
    final notePaint = Paint()
      ..color = (isDark ? Colors.white : AppColors.violet).withValues(
        alpha: isDark ? 0.07 : 0.10,
      );
    const notes = [
      (0.84, 0.14, 26.0),
      (0.10, 0.42, 20.0),
      (0.68, 0.55, 17.0),
      (0.28, 0.72, 23.0),
      (0.92, 0.66, 15.0),
    ];
    for (var i = 0; i < notes.length; i++) {
      final (fx, fy, s) = notes[i];
      final bob = math.sin((t * 2 + i * 0.37) * math.pi * 2) * 8;
      _drawNote(
        canvas,
        Offset(size.width * fx, size.height * fy + bob),
        s,
        notePaint,
      );
    }

    // 4. Equalizer wave bars along the bottom.
    const bars = 36;
    final barW = size.width / bars;
    for (var i = 0; i < bars; i++) {
      final wave = (math.sin(i * 0.55 + t * math.pi * 4) + 1) / 2;
      final wave2 = (math.sin(i * 0.23 - t * math.pi * 2) + 1) / 2;
      final h = 14 + (wave * 0.65 + wave2 * 0.35) * size.height * 0.07;
      final x = i * barW + barW * 0.28;
      final barRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(x, size.height - h, barW * 0.44, h),
        const Radius.circular(99),
      );
      canvas.drawRRect(
        barRect,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [
              AppColors.violet.withValues(alpha: isDark ? 0.20 : 0.14),
              AppColors.pink.withValues(alpha: isDark ? 0.05 : 0.04),
            ],
          ).createShader(barRect.outerRect),
      );
    }
  }

  void _drawNote(Canvas canvas, Offset o, double s, Paint paint) {
    // Note head (tilted oval) + stem + flag.
    canvas.save();
    canvas.translate(o.dx, o.dy);
    canvas.rotate(-0.35);
    canvas.drawOval(
      Rect.fromCenter(center: Offset.zero, width: s * 0.72, height: s * 0.52),
      paint,
    );
    canvas.restore();
    final stemX = o.dx + s * 0.30;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(stemX, o.dy - s * 1.15, s * 0.11, s * 1.15),
        const Radius.circular(99),
      ),
      paint,
    );
    final flag = Path()
      ..moveTo(stemX + s * 0.11, o.dy - s * 1.15)
      ..quadraticBezierTo(
        stemX + s * 0.62,
        o.dy - s * 0.95,
        stemX + s * 0.50,
        o.dy - s * 0.55,
      )
      ..quadraticBezierTo(
        stemX + s * 0.30,
        o.dy - s * 0.78,
        stemX + s * 0.11,
        o.dy - s * 0.82,
      )
      ..close();
    canvas.drawPath(flag, paint);
  }

  @override
  bool shouldRepaint(_MusicBgPainter old) => old.t != t || old.isDark != isDark;
}
