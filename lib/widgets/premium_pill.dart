import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/constants/app_typography.dart';

/// Shared premium pill for every filter / genre / sort / option selector.
///
/// Deep-glass diagonal gradient when idle (never flat solid), accent
/// gradient + soft glow when selected, soft pill edges and a hairline
/// lavender rim — matching the section headers, tabs and buttons.
/// No blur and no continuous animation, so horizontal rails stay
/// butter-smooth while scrolling.
class PremiumPill extends StatelessWidget {
  final String label;
  final bool selected;
  final bool isDark;
  final Color accentColor;
  final VoidCallback? onTap;
  final VoidCallback? onRemove;
  final IconData? icon;
  final String? trailingLabel;
  final bool showCheck;
  final double height;
  final double fontSize;
  final EdgeInsetsGeometry padding;

  const PremiumPill({
    super.key,
    required this.label,
    required this.selected,
    required this.isDark,
    required this.accentColor,
    this.onTap,
    this.onRemove,
    this.icon,
    this.trailingLabel,
    this.showCheck = false,
    this.height = 38,
    this.fontSize = 13,
    this.padding = const EdgeInsets.symmetric(horizontal: 16),
  });

  /// Decoration shared with non-pill selectors (quality cards, genre
  /// tiles, sort button) so every option surface matches.
  static BoxDecoration decoration({
    required bool selected,
    required bool isDark,
    required Color accentColor,
    double radius = 999,
  }) {
    final deepAccent = Color.lerp(accentColor, const Color(0xFF1B1035), 0.38)!;
    final brightAccent = Color.lerp(
      accentColor,
      const Color(0xFFEC4899),
      0.32,
    )!;
    return BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: selected
            ? [deepAccent, accentColor, brightAccent]
            : isDark
            ? const [Color(0xFF1D1738), Color(0xFF120E26), Color(0xFF0B0A1C)]
            : const [Color(0xFFFFFFFF), Color(0xFFF1EEFC), Color(0xFFE6E0F7)],
      ),
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(
        color: selected
            ? Colors.white.withValues(alpha: 0.28)
            : isDark
            ? const Color(0xFFA78BFA).withValues(alpha: 0.22)
            : const Color(0xFF8B5CF6).withValues(alpha: 0.20),
        width: 1,
      ),
      boxShadow: [
        if (selected)
          BoxShadow(
            color: accentColor.withValues(alpha: isDark ? 0.38 : 0.28),
            blurRadius: 14,
            offset: const Offset(0, 4),
          )
        else
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.28 : 0.06),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final foreground = selected
        ? Colors.white
        : isDark
        ? const Color(0xFFCFC8EA)
        : const Color(0xFF4C4470);
    final radius = BorderRadius.circular(999);
    return Semantics(
      button: onTap != null,
      selected: selected,
      label: label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap == null
              ? null
              : () {
                  HapticFeedback.selectionClick();
                  onTap!();
                },
          borderRadius: radius,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            height: height,
            padding: padding,
            decoration: decoration(
              selected: selected,
              isDark: isDark,
              accentColor: accentColor,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (showCheck && selected) ...[
                  const Icon(
                    Icons.check_rounded,
                    size: 15,
                    color: Colors.white,
                  ),
                  const SizedBox(width: 5),
                ] else if (icon != null) ...[
                  Icon(
                    icon,
                    size: 15,
                    color: selected ? Colors.white : accentColor,
                  ),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AppTypography.uiFont,
                      fontSize: fontSize,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                      letterSpacing: 0.1,
                      color: foreground,
                    ),
                  ),
                ),
                if (onRemove != null) ...[
                  const SizedBox(width: 6),
                  GestureDetector(
                    onTap: onRemove,
                    behavior: HitTestBehavior.opaque,
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(
                        Icons.close_rounded,
                        size: 14,
                        color: foreground.withValues(alpha: 0.75),
                      ),
                    ),
                  ),
                ],
                if (trailingLabel != null) ...[
                  const SizedBox(width: 7),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: selected
                          ? Colors.white.withValues(alpha: 0.22)
                          : accentColor.withValues(alpha: isDark ? 0.18 : 0.12),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      trailingLabel!,
                      style: TextStyle(
                        fontFamily: AppTypography.uiFont,
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        color: selected ? Colors.white : accentColor,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Premium popup-menu row for sort/filter menus: selected option gets a
/// gradient check badge, idle options a muted icon — same language as
/// [PremiumPill] instead of plain text rows.
class PremiumMenuRow extends StatelessWidget {
  final String label;
  final bool selected;
  final bool isDark;
  final Color accentColor;
  final IconData icon;

  const PremiumMenuRow({
    super.key,
    required this.label,
    required this.selected,
    required this.isDark,
    required this.accentColor,
    this.icon = Icons.music_note_rounded,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 30,
          height: 30,
          decoration: PremiumPill.decoration(
            selected: selected,
            isDark: isDark,
            accentColor: accentColor,
            radius: 10,
          ),
          child: Icon(
            selected ? Icons.check_rounded : icon,
            size: 16,
            color: selected ? Colors.white : accentColor,
          ),
        ),
        const SizedBox(width: 11),
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              fontFamily: AppTypography.uiFont,
              fontSize: 13.5,
              fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
              color: selected
                  ? accentColor
                  : isDark
                  ? const Color(0xFFE7E2F7)
                  : const Color(0xFF241B45),
            ),
          ),
        ),
      ],
    );
  }
}
