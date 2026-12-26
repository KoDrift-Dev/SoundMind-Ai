import 'package:flutter/material.dart';

/// Centralized color palette — values must not change without design approval.
///
/// Two premium themes:
///   Abyss  — ultra-deep dark, warm gold accent, violet secondary (isThemeOne = true)
///   Frost  — cool light-neutral, indigo accent, violet secondary (isThemeOne = false)
abstract final class AppColors {
  // ──────────────────────── Abyss (Dark Theme - from dark-bg.png) ───────────
  static const Color abyssBase = Color(0xFF0B0718); // Deep purple obsidian
  static const Color abyssSurface = Color(0xFF17102E); // Cards, sheets
  static const Color abyssCard = Color(0xFF1D1438); // Elevated cards
  static const Color abyssElevated = Color(0xFF281B4D); // Floating elements
  static const Color abyssAccent = Color(
    0xFF7C5CFC,
  ); // Premium violet (app purple theme)
  static const Color abyssAccentSoft = Color(0xFFA78BFA); // Soft lavender
  static const Color abyssBottomBar = Color(0xFF140C2B); // Nav surface

  // ──────────────────────── Frost (Light Theme - from light-bg.png) ──────────
  static const Color frostBase = Color(
    0xFFD0D7E1,
  ); // Noticeably dimmed cool grey
  static const Color frostSurface = Color(0xFFF8FAFC); // Cards, sheets
  static const Color frostCard = Color(0xFFF8FAFC); // Elevated cards
  static const Color frostElevated = Color(0xFFB0BBD1); // Floating elements
  static const Color frostAccent = Color(0xFF6D28D9); // Premium violet
  static const Color frostAccentSoft = Color(0xFF8B5CF6); // Soft purple
  static const Color frostBottomBar = Color(0xFFF8FAFC); // Nav surface

  // ──────────────────────── Legacy aliases (isThemeOne) ────────────────────────
  static const Color themeOneBackground = abyssBase;
  static const Color themeOneAccent = abyssAccent;
  static const Color themeOneBottomBar = abyssBottomBar;

  static const Color themeTwoBackground = frostBase;
  static const Color themeTwoAccent = frostAccent;
  static const Color themeTwoBottomBar = frostBottomBar;

  // ──────────────────────── Premium Purple Gradients (KoDrift-style soft UI) ──
  static const Color violet = Color(0xFF6D5DFC);
  static const Color purple = Color(0xFF8B5CF6);
  static const Color lavender = Color(0xFFA78BFA);
  static const Color pink = Color(0xFFEC4899);
  static const Color cyanGlow = Color(0xFF22D3EE);
  static const List<Color> primaryGradient = [violet, purple, pink];
  static const List<Color> violetGradient = [
    Color(0xFF5B4BDB),
    violet,
    lavender,
  ];
  static const List<Color> darkBgGradient = [
    Color(0xFF160B33),
    Color(0xFF0B0718),
    Color(0xFF1B0F3A),
    Color(0xFF07040F),
  ];
  static const List<Color> lightBgGradient = [
    Color(0xFFEDE9FE),
    Color(0xFFF5F3FF),
    Color(0xFFE0E7FF),
    Color(0xFFFDF2F8),
  ];

  // ──────────────────────── Semantic System Colors ────────────────────────
  static const Color success = Color(0xFF34D399);
  static const Color warning = Color(0xFFFBBF24);
  static const Color error = Color(0xFFF87171);
  static const Color info = Color(0xFF60A5FA);

  // ──────────────────────── Shared Void Surfaces (Player) ────────────────────────
  static const Color playerBackground = Color(0xFF050508);
  static const Color voidOverlay = Color(0xFF05050A);
  static const Color voidDeep = Color(0xFF030307);
  static const Color radialOverlay = Color(0xE6020205);

  // ──────────────────────── Vinyl Colors (Player) ────────────────────────
  static const Color vinylInnerDark = Color(0xFF141418);
  static const Color vinylOuterDark = Color(0xFF030307);

  // ──────────────────────── Void Wave Palette (Player) ────────────────────────
  static const List<Color> voidWavePalette = [
    Color(0xFF1E1030),
    Color(0xFF0F1E30),
    Color(0xFF151030),
    Color(0xFF251020),
  ];

  // ──────────────────────── Semantic shorthands ────────────────────────
  static const Color selectedForeground = Colors.black87;
  static const Color white = Colors.white;
  static const Color white70 = Colors.white70;
  static const Color white54 = Colors.white54;
  static const Color white60 = Colors.white60;
  static const Color white10 = Colors.white10;
  static const Color white24 = Colors.white24;
  static const Color black12 = Colors.black12;
  static const Color transparent = Colors.transparent;
}
