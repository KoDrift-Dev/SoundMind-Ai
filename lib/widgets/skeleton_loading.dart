import 'package:flutter/material.dart';

/// Shared shimmering skeleton pieces used across the app (Home,
/// Online, Search, Library-adjacent screens) so every loading state
/// shows the shape of what's coming instead of a spinner or a
/// blank gap (user ask 27 Dec: skeleton loading poori app mein).
class SkeletonBox extends StatefulWidget {
  final bool isDark;
  final double? width;
  final double? height;
  final double radius;
  const SkeletonBox({
    super.key,
    required this.isDark,
    this.width,
    this.height,
    this.radius = 14,
  });

  @override
  State<SkeletonBox> createState() => _SkeletonBoxState();
}

class _SkeletonBoxState extends State<SkeletonBox>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (reduce) {
      return _box(0.5);
    }
    return AnimatedBuilder(
      animation: _c,
      // Quantised alpha: repaint in steps, not every frame, so a
      // screen full of skeletons never fights scroll raster.
      builder: (_, __) => _box((_c.value * 8).round() / 8),
    );
  }

  Widget _box(double t) => Container(
        width: widget.width,
        height: widget.height,
        decoration: BoxDecoration(
          color: (widget.isDark ? Colors.white : Colors.black)
              .withValues(alpha: 0.04 + t * 0.05),
          borderRadius: BorderRadius.circular(widget.radius),
        ),
      );
}

/// Horizontal strip of card skeletons (Trending / mixes shape).
class SkeletonCardStrip extends StatelessWidget {
  final bool isDark;
  final int count;
  final double cardWidth;
  final double cardHeight;
  const SkeletonCardStrip({
    super.key,
    required this.isDark,
    this.count = 5,
    this.cardWidth = 118,
    this.cardHeight = 118,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: cardHeight + 50,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        itemCount: count,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (_, __) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SkeletonBox(
                isDark: isDark,
                width: cardWidth,
                height: cardHeight,
                radius: 16),
            const SizedBox(height: 8),
            SkeletonBox(isDark: isDark, width: cardWidth * 0.8, height: 11, radius: 4),
            const SizedBox(height: 6),
            SkeletonBox(isDark: isDark, width: cardWidth * 0.55, height: 10, radius: 4),
          ],
        ),
      ),
    );
  }
}

/// Vertical track-row skeletons (list screens: history, playlist,
/// library rows).
class SkeletonTrackRows extends StatelessWidget {
  final bool isDark;
  final int count;
  const SkeletonTrackRows({super.key, required this.isDark, this.count = 8});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      child: Column(
        children: [
          for (var i = 0; i < count; i++) ...[
            Row(
              children: [
                SkeletonBox(isDark: isDark, width: 52, height: 52, radius: 12),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SkeletonBox(
                          isDark: isDark,
                          width: 150.0 + (i % 3) * 40,
                          height: 12,
                          radius: 4),
                      const SizedBox(height: 7),
                      SkeletonBox(isDark: isDark, width: 90, height: 10, radius: 4),
                    ],
                  ),
                ),
                SkeletonBox(isDark: isDark, width: 34, height: 34, radius: 17),
              ],
            ),
            const SizedBox(height: 16),
          ],
        ],
      ),
    );
  }
}

/// Big hero-card skeleton (Home For You carousel shape).
class SkeletonHero extends StatelessWidget {
  final bool isDark;
  const SkeletonHero({super.key, required this.isDark});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: SkeletonBox(isDark: isDark, height: 190, radius: 24),
    );
  }
}
