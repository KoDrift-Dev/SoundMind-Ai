/// Centralized border radius values — systematic scale.
abstract final class AppRadius {
  // ──────────────────────── Systematic Scale ────────────────────────
  static const double xs = 8;
  static const double sm = 14;
  static const double md = 20;
  static const double lg = 28;
  static const double xl = 36;
  static const double xxl = 44;
  static const double full = 999; // Pill / circle

  // ──────────────────────── Legacy aliases (backward compat) ────────────────────────
  static const double bottomNav = xl;
  static const double pill = xl;
  static const double pillSmall = lg;
  static const double glassCard = lg;
  static const double glassIcon = sm;
  static const double artwork = md;
  static const double appIcon = sm;
  static const double modalTop = xl;
  static const double actionPill = full;
  static const double trackTileArt = sm;
  static const double aiCollectionTile = md;
}
