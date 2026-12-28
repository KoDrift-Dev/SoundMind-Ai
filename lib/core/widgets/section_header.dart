import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../constants/app_spacing.dart';
import '../constants/app_strings.dart';
import '../constants/app_typography.dart';

/// Premium section-header icon tile used across the whole app
/// (Home worlds, Search, Library, Settings).
///
/// Deep glass gradient — not the old flat accent-tinted square and not
/// shiny: a near-black base tinted by the section accent, a soft
/// gradient rim, a faint top highlight and a white glyph, so every
/// section reads as part of the same premium family while keeping its
/// own accent colour.
class PremiumSectionIcon extends StatelessWidget {
  const PremiumSectionIcon({
    super.key,
    required this.icon,
    required this.accentColor,
    this.size = 36,
  });

  final IconData icon;
  final Color accentColor;
  final double size;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final radius = size * 0.36;
    // Section hue stays pure (user 28 Dec: har section icon +
    // Play/Shuffle button ka apna color theme — Trending orange,
    // Mixes fuchsia, Singles sky...). The old dusky-rose second
    // stop pulled every section back toward purple; now both stops
    // are shades of the section colour itself, deep not shiny.
    final start = Color.lerp(
      accentColor,
      const Color(0xFF05070F),
      isDark ? 0.30 : 0.05,
    )!;
    final end = Color.lerp(accentColor, Colors.white, isDark ? 0.18 : 0.10)!;

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [start, end],
        ),
        border: Border.all(
          color: Colors.white.withValues(alpha: isDark ? 0.16 : 0.35),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: accentColor.withValues(alpha: isDark ? 0.28 : 0.18),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.08),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Stack(
        children: [
          // Soft top highlight so the tile feels like glass, not flat.
          Positioned(
            top: 0,
            left: size * 0.14,
            right: size * 0.14,
            height: size * 0.42,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.vertical(
                  top: Radius.circular(radius),
                  bottom: Radius.circular(size * 0.5),
                ),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.white.withValues(alpha: 0.20),
                    Colors.white.withValues(alpha: 0),
                  ],
                ),
              ),
            ),
          ),
          Center(
            child: Icon(icon, color: Colors.white, size: size * 0.5),
          ),
        ],
      ),
    );
  }
}

/// Premium action pill for a section header — Play All / Shuffle All /
/// See All / New Playlist, chosen per section instead of See All
/// everywhere. Deep gradient fill, soft pill edges, icon + label.
class PremiumSectionAction extends StatelessWidget {
  const PremiumSectionAction({
    super.key,
    required this.label,
    required this.icon,
    required this.accentColor,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final Color accentColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    // Same pure section hue as the icon tile beside it, so icon +
    // Play All/Shuffle All read as one colour theme per section.
    final start = Color.lerp(
      accentColor,
      const Color(0xFF05070F),
      isDark ? 0.22 : 0.04,
    )!;
    final end = Color.lerp(accentColor, Colors.white, isDark ? 0.16 : 0.08)!;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          HapticFeedback.lightImpact();
          onTap();
        },
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [start, end],
            ),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: Colors.white.withValues(alpha: isDark ? 0.18 : 0.30),
              width: 1,
            ),
            boxShadow: [
              BoxShadow(
                color: accentColor.withValues(alpha: isDark ? 0.30 : 0.18),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: Colors.white),
              const SizedBox(width: 6),
              Text(
                label,
                style: const TextStyle(
                  fontFamily: AppTypography.uiFont,
                  fontWeight: FontWeight.w700,
                  fontSize: AppTypography.seeAll,
                  color: Colors.white,
                  letterSpacing: 0.1,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Section title row: premium icon tile + title, with an optional
/// per-section action (Play All / Shuffle All / See All).
class SectionHeader extends StatelessWidget {
  const SectionHeader({
    super.key,
    required this.title,
    required this.accentColor,
    this.icon = Icons.music_note_rounded,
    this.subtitle,
    this.actionLabel,
    this.actionIcon,
    this.onAction,
    this.onSeeAll,
    this.horizontalPadding = true,
  });

  final String title;
  final Color accentColor;
  final IconData icon;
  final String? subtitle;

  /// Action pill label, e.g. 'Play All' or 'Shuffle All'. When null
  /// and [onSeeAll] is set, falls back to the See All pill.
  final String? actionLabel;
  final IconData? actionIcon;
  final VoidCallback? onAction;
  final VoidCallback? onSeeAll;
  final bool horizontalPadding;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final titleColor = isDark ? Colors.white : const Color(0xFF0F172A);
    final subtitleColor = isDark
        ? const Color(0xFF94A3B8)
        : const Color(0xFF475569);
    final action = onAction ?? onSeeAll;

    final row = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        PremiumSectionIcon(icon: icon, accentColor: accentColor),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AppTypography.displayFont,
                  fontSize: AppTypography.sectionTitle,
                  fontWeight: FontWeight.w800,
                  color: titleColor,
                  letterSpacing: -0.3,
                ),
              ),
              if (subtitle != null)
                Text(
                  subtitle!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: AppTypography.uiFont,
                    fontSize: AppTypography.labelM,
                    fontWeight: FontWeight.w600,
                    color: subtitleColor,
                  ),
                ),
            ],
          ),
        ),
        if (action != null) ...[
          const SizedBox(width: 10),
          PremiumSectionAction(
            label: actionLabel ?? AppStrings.seeAll,
            icon: actionIcon ?? Icons.arrow_forward_ios_rounded,
            accentColor: accentColor,
            onTap: action,
          ),
        ],
      ],
    );

    if (!horizontalPadding) return row;
    return Padding(padding: AppSpacing.screenHorizontal, child: row);
  }
}
