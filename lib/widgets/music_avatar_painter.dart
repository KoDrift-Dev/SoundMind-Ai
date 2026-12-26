import 'package:flutter/material.dart';

/// Distinct silhouette styles for the music avatar bust.
enum AvatarSilhouette {
  /// Rounder, shorter hair silhouette outline with clean geometric curves.
  styleA,

  /// More voluminous, longer flowing hair silhouette outline.
  styleB,

  /// Cap-wearing silhouette (flat cap + brim).
  styleC,

  /// Top-bun silhouette.
  styleD,

  /// Spiky-hair silhouette.
  styleE,

  /// Long straight hair falling to the shoulders.
  styleF,
}

/// Extra flair drawn with the bust so presets feel genuinely different,
/// not just recolours of the same silhouette.
enum AvatarAccessory {
  none,

  /// Sunglasses across the face.
  shades,

  /// Vinyl disc halo behind the head.
  vinyl,

  /// Equalizer bars behind the shoulders.
  eqBars,

  /// Sparkle stars around the head.
  sparkles,
}

/// Configuration object representing a curated music avatar preset.
class MusicAvatarConfig {
  final String id;
  final String label;
  final AvatarSilhouette silhouette;
  final List<Color> gradientColors;
  final bool showHeadphones;
  final AvatarAccessory accessory;

  const MusicAvatarConfig({
    required this.id,
    required this.label,
    required this.silhouette,
    required this.gradientColors,
    this.showHeadphones = true,
    this.accessory = AvatarAccessory.none,
  });
}

/// Curated set of 20 distinct music-themed avatar presets.
///
/// Hand-picked configurations alternating between Style A and Style B,
/// paired with SoundMind AI multi-accent gradients, and headphones on for all.
const List<MusicAvatarConfig> kMusicAvatarPresets = [
  // 1. Cyber Beat (Core Blue -> Electric Indigo) - Style A
  MusicAvatarConfig(
    id: 'music_cyber_blue',
    label: 'Cyber Beat',
    silhouette: AvatarSilhouette.styleA,
    gradientColors: [Color(0xFF38BDF8), Color(0xFF6366F1)],
    showHeadphones: true,
  ),

  // 2. Synth Wave (Online Violet -> Deep Purple) - Style B
  MusicAvatarConfig(
    id: 'music_synth_violet',
    label: 'Synth Wave',
    silhouette: AvatarSilhouette.styleB,
    gradientColors: [Color(0xFFA78BFA), Color(0xFF7C3AED)],
    showHeadphones: true,
  ),

  // 3. Sunset Vibe (Favorites Rose -> Downloads Amber) - Style A
  MusicAvatarConfig(
    id: 'music_rose_sunset',
    label: 'Sunset Vibe',
    silhouette: AvatarSilhouette.styleA,
    gradientColors: [Color(0xFFE85D75), Color(0xFFF59E0B)],
    showHeadphones: true,
  ),

  // 4. Teal Groove (Playlists Teal -> Core Blue) - Style B
  MusicAvatarConfig(
    id: 'music_teal_groove',
    label: 'Teal Groove',
    silhouette: AvatarSilhouette.styleB,
    gradientColors: [Color(0xFF2DD4BF), Color(0xFF0284C7)],
    showHeadphones: true,
  ),

  // 5. Amber Fire (Downloads Amber -> Fire Red) - Style A
  MusicAvatarConfig(
    id: 'music_amber_fire',
    label: 'Amber Fire',
    silhouette: AvatarSilhouette.styleA,
    gradientColors: [Color(0xFFF5B84C), Color(0xFFEF4444)],
    showHeadphones: true,
  ),

  // 6. Neon Pulse (Fuchsia Pink -> Violet) - Style B
  MusicAvatarConfig(
    id: 'music_neon_pulse',
    label: 'Neon Pulse',
    silhouette: AvatarSilhouette.styleB,
    gradientColors: [Color(0xFFF472B6), Color(0xFF8B5CF6)],
    showHeadphones: true,
  ),

  // 7. Emerald Chill (Mint Emerald -> Deep Teal) - Style A
  MusicAvatarConfig(
    id: 'music_emerald_chill',
    label: 'Emerald Chill',
    silhouette: AvatarSilhouette.styleA,
    gradientColors: [Color(0xFF34D399), Color(0xFF0D9488)],
    showHeadphones: true,
  ),

  // 8. Midnight Bass (Soft Indigo -> Sky Blue) - Style B
  MusicAvatarConfig(
    id: 'music_midnight_bass',
    label: 'Midnight Bass',
    silhouette: AvatarSilhouette.styleB,
    gradientColors: [Color(0xFF818CF8), Color(0xFF0EA5E9)],
    showHeadphones: true,
  ),

  // 9. Acoustic Gold (Warm Amber -> Golden Honey) - Style A
  MusicAvatarConfig(
    id: 'music_acoustic_gold',
    label: 'Acoustic Gold',
    silhouette: AvatarSilhouette.styleA,
    gradientColors: [Color(0xFFFBBF24), Color(0xFFD97706)],
    showHeadphones: true,
  ),

  // 10. Cosmic Drift (Purple Orchid -> Bright Cyan) - Style B
  MusicAvatarConfig(
    id: 'music_cosmic_drift',
    label: 'Cosmic Drift',
    silhouette: AvatarSilhouette.styleB,
    gradientColors: [Color(0xFFC084FC), Color(0xFF38BDF8)],
    showHeadphones: true,
  ),

  // 11. Crimson Beat (Rose Petal -> Deep Crimson) - Style A
  MusicAvatarConfig(
    id: 'music_crimson_beat',
    label: 'Crimson Beat',
    silhouette: AvatarSilhouette.styleA,
    gradientColors: [Color(0xFFFB7185), Color(0xFFBE123C)],
    showHeadphones: true,
  ),

  // 12. Deep Abyss (Ocean Blue -> Midnight Slate) - Style B
  MusicAvatarConfig(
    id: 'music_deep_abyss',
    label: 'Deep Abyss',
    silhouette: AvatarSilhouette.styleB,
    gradientColors: [Color(0xFF60A5FA), Color(0xFF1E293B)],
    showHeadphones: true,
  ),

  // 13. Street Cap (cap silhouette, lime -> teal)
  MusicAvatarConfig(
    id: 'music_street_cap',
    label: 'Street Cap',
    silhouette: AvatarSilhouette.styleC,
    gradientColors: [Color(0xFFA3E635), Color(0xFF0D9488)],
    showHeadphones: true,
  ),

  // 14. DJ Shades (spiky + sunglasses, violet -> pink)
  MusicAvatarConfig(
    id: 'music_dj_shades',
    label: 'DJ Shades',
    silhouette: AvatarSilhouette.styleE,
    gradientColors: [Color(0xFF8B5CF6), Color(0xFFEC4899)],
    showHeadphones: true,
    accessory: AvatarAccessory.shades,
  ),

  // 15. Vinyl Soul (bun + vinyl halo, amber -> violet)
  MusicAvatarConfig(
    id: 'music_vinyl_soul',
    label: 'Vinyl Soul',
    silhouette: AvatarSilhouette.styleD,
    gradientColors: [Color(0xFFF59E0B), Color(0xFF7C3AED)],
    showHeadphones: true,
    accessory: AvatarAccessory.vinyl,
  ),

  // 16. Beat Bars (short hair + EQ bars, cyan -> blue)
  MusicAvatarConfig(
    id: 'music_beat_bars',
    label: 'Beat Bars',
    silhouette: AvatarSilhouette.styleA,
    gradientColors: [Color(0xFF22D3EE), Color(0xFF2563EB)],
    showHeadphones: true,
    accessory: AvatarAccessory.eqBars,
  ),

  // 17. Starlight (long hair + sparkles, pink -> indigo)
  MusicAvatarConfig(
    id: 'music_starlight',
    label: 'Starlight',
    silhouette: AvatarSilhouette.styleF,
    gradientColors: [Color(0xFFF9A8D4), Color(0xFF6366F1)],
    showHeadphones: true,
    accessory: AvatarAccessory.sparkles,
  ),

  // 18. Rap Flow (cap + shades, orange -> red)
  MusicAvatarConfig(
    id: 'music_rap_flow',
    label: 'Rap Flow',
    silhouette: AvatarSilhouette.styleC,
    gradientColors: [Color(0xFFFB923C), Color(0xFFDC2626)],
    showHeadphones: false,
    accessory: AvatarAccessory.shades,
  ),

  // 19. Lo-fi Girl (bun + sparkles, peach -> rose)
  MusicAvatarConfig(
    id: 'music_lofi_bun',
    label: 'Lo-fi Bun',
    silhouette: AvatarSilhouette.styleD,
    gradientColors: [Color(0xFFFDBA74), Color(0xFFF43F5E)],
    showHeadphones: true,
    accessory: AvatarAccessory.sparkles,
  ),

  // 20. Bass King (spiky + vinyl halo, emerald -> slate)
  MusicAvatarConfig(
    id: 'music_bass_king',
    label: 'Bass King',
    silhouette: AvatarSilhouette.styleE,
    gradientColors: [Color(0xFF10B981), Color(0xFF334155)],
    showHeadphones: true,
    accessory: AvatarAccessory.vinyl,
  ),
];

/// Fallback resolver for previous icon-based preset IDs.
MusicAvatarConfig resolveAvatarConfig(String presetId) {
  // Direct match
  for (final config in kMusicAvatarPresets) {
    if (config.id == presetId) return config;
  }

  // Graceful legacy icon ID mappings
  switch (presetId) {
    case 'headphones':
      return kMusicAvatarPresets[0]; // music_cyber_blue
    case 'music':
      return kMusicAvatarPresets[1]; // music_synth_violet
    case 'mic':
      return kMusicAvatarPresets[2]; // music_rose_sunset
    case 'wave':
      return kMusicAvatarPresets[3]; // music_teal_groove
    case 'fire':
      return kMusicAvatarPresets[4]; // music_amber_fire
    case 'dj':
      return kMusicAvatarPresets[5]; // music_neon_pulse
    case 'star':
      return kMusicAvatarPresets[8]; // music_acoustic_gold
    case 'ai':
      return kMusicAvatarPresets[11]; // music_deep_abyss
    default:
      return kMusicAvatarPresets[0];
  }
}

/// CustomPainter that renders a flat bust silhouette with transparent background,
/// gradient fill, and headphone iconography at a fixed 200x200 logical coordinate space.
class MusicAvatarPainter extends CustomPainter {
  final AvatarSilhouette silhouette;
  final List<Color> gradientColors;
  final bool showHeadphones;
  final Color? headphonesColor;
  final AvatarAccessory accessory;

  const MusicAvatarPainter({
    required this.silhouette,
    required this.gradientColors,
    this.showHeadphones = true,
    this.headphonesColor,
    this.accessory = AvatarAccessory.none,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    // Scale from logical 200x200 canvas to requested display size
    final scaleX = size.width / 200.0;
    final scaleY = size.height / 200.0;
    canvas.save();
    canvas.scale(scaleX, scaleY);

    // 1. Prepare gradient fill for silhouette
    final Rect bounds = const Rect.fromLTWH(0, 0, 200, 200);
    final effectiveColors = gradientColors.length >= 2
        ? gradientColors
        : [const Color(0xFF38BDF8), const Color(0xFF1D4ED8)];

    final Paint silhouettePaint = Paint()
      ..shader = LinearGradient(
        colors: effectiveColors,
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ).createShader(bounds)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    // 2. Background accessory (vinyl halo / EQ bars / sparkles)
    _drawBackgroundAccessory(canvas, effectiveColors);

    // 3. Build the bust silhouette path (head, hair, neck, shoulders)
    final Path silhouettePath = switch (silhouette) {
      AvatarSilhouette.styleA => _buildStyleAPath(),
      AvatarSilhouette.styleB => _buildStyleBPath(),
      AvatarSilhouette.styleC => _buildStyleCPath(),
      AvatarSilhouette.styleD => _buildStyleDPath(),
      AvatarSilhouette.styleE => _buildStyleEPath(),
      AvatarSilhouette.styleF => _buildStyleFPath(),
    };

    // Draw the silhouette (fully transparent background, no rect behind)
    canvas.drawPath(silhouettePath, silhouettePaint);

    // 4. Draw headphones if enabled
    if (showHeadphones) {
      _drawHeadphones(canvas);
    }

    // 5. Foreground accessory (sunglasses)
    if (accessory == AvatarAccessory.shades) {
      _drawShades(canvas);
    }

    canvas.restore();
  }

  /// Style A: Clean, rounded shorter hair silhouette with neck and shoulders.
  Path _buildStyleAPath() {
    // Shoulders and neck base
    final torsoPath = Path()
      ..moveTo(22, 200)
      ..cubicTo(26, 170, 54, 146, 76, 138) // Left shoulder up to neck
      ..lineTo(78, 116)                    // Left neck up
      ..lineTo(122, 116)                   // Across neck
      ..lineTo(124, 138)                   // Right neck down
      ..cubicTo(146, 146, 174, 170, 178, 200) // Right shoulder down
      ..close();

    // Head + Short cropped round hair outline
    final headPath = Path()
      ..moveTo(100, 136) // Chin center
      ..cubicTo(82, 136, 68, 122, 66, 100) // Left jaw to ear
      ..cubicTo(64, 64, 80, 42, 100, 42)   // Left temple over crown
      ..cubicTo(120, 42, 136, 64, 134, 100) // Right crown down to ear
      ..cubicTo(132, 122, 118, 136, 100, 136) // Right jaw to chin
      ..close();

    return Path.combine(PathOperation.union, torsoPath, headPath);
  }

  /// Style B: Voluminous, fuller flowing hair silhouette with shoulders.
  Path _buildStyleBPath() {
    // Shoulders and torso base
    final torsoPath = Path()
      ..moveTo(22, 200)
      ..cubicTo(26, 170, 54, 146, 76, 138)
      ..lineTo(78, 116)
      ..lineTo(122, 116)
      ..lineTo(124, 138)
      ..cubicTo(146, 146, 174, 170, 178, 200)
      ..close();

    // Voluminous, stylish flowing hair outline
    final hairPath = Path()
      ..moveTo(100, 136) // Chin
      ..cubicTo(82, 136, 70, 122, 68, 104) // Inner jaw
      ..cubicTo(50, 108, 48, 76, 52, 54)   // Left hair volume swelling out
      ..cubicTo(56, 32, 78, 28, 100, 28)   // Crown volume
      ..cubicTo(122, 28, 144, 32, 148, 54) // Right crown volume
      ..cubicTo(152, 76, 150, 108, 132, 104) // Right hair volume swelling out
      ..cubicTo(130, 122, 118, 136, 100, 136) // Down to chin
      ..close();

    return Path.combine(PathOperation.union, torsoPath, hairPath);
  }


  Path _torsoPath() {
    return Path()
      ..moveTo(22, 200)
      ..cubicTo(26, 170, 54, 146, 76, 138)
      ..lineTo(78, 116)
      ..lineTo(122, 116)
      ..lineTo(124, 138)
      ..cubicTo(146, 146, 174, 170, 178, 200)
      ..close();
  }

  Path _headPath() {
    return Path()
      ..moveTo(100, 136)
      ..cubicTo(82, 136, 68, 122, 66, 100)
      ..cubicTo(64, 64, 80, 42, 100, 42)
      ..cubicTo(120, 42, 136, 64, 134, 100)
      ..cubicTo(132, 122, 118, 136, 100, 136)
      ..close();
  }

  /// Style C: flat cap with a forward brim over the head.
  Path _buildStyleCPath() {
    final capPath = Path()
      ..moveTo(58, 74)
      ..cubicTo(60, 44, 78, 30, 100, 30)
      ..cubicTo(122, 30, 140, 44, 142, 74)
      ..lineTo(158, 82)
      ..cubicTo(160, 88, 154, 92, 146, 90)
      ..lineTo(54, 90)
      ..cubicTo(46, 92, 42, 84, 50, 79)
      ..close();
    return Path.combine(
      PathOperation.union,
      Path.combine(PathOperation.union, _torsoPath(), _headPath()),
      capPath,
    );
  }

  /// Style D: top bun.
  Path _buildStyleDPath() {
    final bunPath = Path()
      ..addOval(Rect.fromCircle(center: const Offset(100, 30), radius: 17));
    return Path.combine(
      PathOperation.union,
      Path.combine(PathOperation.union, _torsoPath(), _headPath()),
      bunPath,
    );
  }

  /// Style E: spiky crown.
  Path _buildStyleEPath() {
    final spikes = Path()
      ..moveTo(64, 92)
      ..lineTo(58, 52)
      ..lineTo(76, 66)
      ..lineTo(80, 34)
      ..lineTo(94, 58)
      ..lineTo(106, 30)
      ..lineTo(114, 58)
      ..lineTo(130, 38)
      ..lineTo(130, 66)
      ..lineTo(144, 54)
      ..lineTo(136, 92)
      ..cubicTo(124, 76, 76, 76, 64, 92)
      ..close();
    return Path.combine(
      PathOperation.union,
      Path.combine(PathOperation.union, _torsoPath(), _headPath()),
      spikes,
    );
  }

  /// Style F: long straight hair to the shoulders.
  Path _buildStyleFPath() {
    final hairPath = Path()
      ..moveTo(100, 136)
      ..cubicTo(84, 136, 74, 126, 72, 108)
      ..lineTo(58, 168)
      ..cubicTo(56, 178, 64, 182, 72, 178)
      ..lineTo(80, 150)
      ..lineTo(120, 150)
      ..lineTo(128, 178)
      ..cubicTo(136, 182, 144, 178, 142, 168)
      ..lineTo(128, 108)
      ..cubicTo(126, 126, 116, 136, 100, 136)
      ..close();
    final crownPath = Path()
      ..moveTo(62, 104)
      ..cubicTo(58, 58, 76, 34, 100, 34)
      ..cubicTo(124, 34, 142, 58, 138, 104)
      ..cubicTo(128, 78, 72, 78, 62, 104)
      ..close();
    return Path.combine(
      PathOperation.union,
      Path.combine(
        PathOperation.union,
        Path.combine(PathOperation.union, _torsoPath(), _headPath()),
        hairPath,
      ),
      crownPath,
    );
  }

  void _drawBackgroundAccessory(Canvas canvas, List<Color> colors) {
    switch (accessory) {
      case AvatarAccessory.vinyl:
        final discPaint = Paint()
          ..color = const Color(0xFF111827).withValues(alpha: 0.92)
          ..style = PaintingStyle.fill;
        canvas.drawCircle(const Offset(100, 92), 74, discPaint);
        final groovePaint = Paint()
          ..color = Colors.white.withValues(alpha: 0.16)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6;
        for (final r in [62.0, 52.0, 42.0]) {
          canvas.drawCircle(const Offset(100, 92), r, groovePaint);
        }
        final labelPaint = Paint()..color = colors.last;
        canvas.drawCircle(const Offset(100, 92), 17, labelPaint);
      case AvatarAccessory.eqBars:
        const heights = [34.0, 58.0, 82.0, 64.0, 92.0, 52.0, 38.0];
        for (var i = 0; i < heights.length; i++) {
          final x = 24.0 + i * 25.0;
          final barPaint = Paint()
            ..color = colors.first.withValues(alpha: 0.34)
            ..style = PaintingStyle.fill;
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x, 178 - heights[i], 13, heights[i]),
              const Radius.circular(6),
            ),
            barPaint,
          );
        }
      case AvatarAccessory.sparkles:
        final starPaint = Paint()
          ..color = Colors.white.withValues(alpha: 0.92)
          ..style = PaintingStyle.fill;
        for (final (cx, cy, r) in [
          (34.0, 52.0, 9.0),
          (166.0, 44.0, 11.0),
          (158.0, 122.0, 7.0),
          (40.0, 128.0, 6.0),
        ]) {
          final star = Path()
            ..moveTo(cx, cy - r)
            ..quadraticBezierTo(cx, cy, cx + r, cy)
            ..quadraticBezierTo(cx, cy, cx, cy + r)
            ..quadraticBezierTo(cx, cy, cx - r, cy)
            ..quadraticBezierTo(cx, cy, cx, cy - r)
            ..close();
          canvas.drawPath(star, starPaint);
        }
      case AvatarAccessory.none:
      case AvatarAccessory.shades:
        break;
    }
  }

  void _drawShades(Canvas canvas) {
    final lensPaint = Paint()
      ..color = const Color(0xFF0B0F19)
      ..style = PaintingStyle.fill;
    final shinePaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.55)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round;
    for (final cx in [82.0, 118.0]) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(cx, 94), width: 34, height: 22),
          const Radius.circular(9),
        ),
        lensPaint,
      );
      canvas.drawLine(
        Offset(cx - 9, 100),
        Offset(cx + 3, 88),
        shinePaint,
      );
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: const Offset(100, 90), width: 14, height: 5),
        const Radius.circular(2.5),
      ),
      lensPaint,
    );
  }

  /// Draws modern, clean studio headphones (arc band + ear cups).
  void _drawHeadphones(Canvas canvas) {
    final hpDarkColor = headphonesColor ?? const Color(0xFF334155);
    const hpLightAccent = Colors.white;

    // Headband arc peak height depends slightly on hair volume
    final double bandTopY = silhouette == AvatarSilhouette.styleA ? 32.0 : 20.0;
    const double leftCupX = 58.0;
    const double rightCupX = 142.0;
    const double cupCenterY = 92.0;

    // 1. Headband Arc
    final Path bandPath = Path()
      ..moveTo(leftCupX, cupCenterY - 14)
      ..cubicTo(leftCupX - 2, bandTopY, 78, bandTopY - 2, 100, bandTopY - 2)
      ..cubicTo(122, bandTopY - 2, rightCupX + 2, bandTopY, rightCupX, cupCenterY - 14);

    // Outer headband cushion
    final Paint bandOuterPaint = Paint()
      ..color = hpDarkColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 7.5
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;

    // Inner headband metallic highlight
    final Paint bandInnerPaint = Paint()
      ..color = hpLightAccent.withValues(alpha: 0.35)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;

    canvas.drawPath(bandPath, bandOuterPaint);
    canvas.drawPath(bandPath, bandInnerPaint);

    // 2. Ear Cups (Rounded-rectangles on left & right sides)
    final RRect leftCup = RRect.fromRectAndRadius(
      Rect.fromCenter(center: const Offset(leftCupX, cupCenterY), width: 15, height: 32),
      const Radius.circular(7),
    );

    final RRect rightCup = RRect.fromRectAndRadius(
      Rect.fromCenter(center: const Offset(rightCupX, cupCenterY), width: 15, height: 32),
      const Radius.circular(7),
    );

    final Paint cupFillPaint = Paint()
      ..color = hpDarkColor
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    final Paint cupBorderPaint = Paint()
      ..color = hpLightAccent.withValues(alpha: 0.45)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..isAntiAlias = true;

    // Draw Left Cup
    canvas.drawRRect(leftCup, cupFillPaint);
    canvas.drawRRect(leftCup, cupBorderPaint);

    // Draw Right Cup
    canvas.drawRRect(rightCup, cupFillPaint);
    canvas.drawRRect(rightCup, cupBorderPaint);

    // 3. Inner cushion accents
    final Paint cushionPaint = Paint()
      ..color = hpLightAccent.withValues(alpha: 0.70)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    // Small metallic pivot pins
    canvas.drawCircle(const Offset(leftCupX, cupCenterY - 10), 2.2, cushionPaint);
    canvas.drawCircle(const Offset(rightCupX, cupCenterY - 10), 2.2, cushionPaint);
  }

  @override
  bool shouldRepaint(covariant MusicAvatarPainter oldDelegate) {
    return oldDelegate.silhouette != silhouette ||
        oldDelegate.gradientColors != gradientColors ||
        oldDelegate.showHeadphones != showHeadphones ||
        oldDelegate.headphonesColor != headphonesColor ||
        oldDelegate.accessory != accessory;
  }
}

/// Widget wrapper for [MusicAvatarPainter] that scales cleanly at any display size.
class MusicAvatar extends StatelessWidget {
  final AvatarSilhouette silhouette;
  final List<Color> gradientColors;
  final bool showHeadphones;
  final Color? headphonesColor;
  final AvatarAccessory accessory;
  final double size;

  const MusicAvatar({
    super.key,
    required this.silhouette,
    required this.gradientColors,
    this.showHeadphones = true,
    this.headphonesColor,
    this.accessory = AvatarAccessory.none,
    this.size = 60,
  });

  /// Convenience constructor from a [MusicAvatarConfig].
  factory MusicAvatar.fromConfig(
    MusicAvatarConfig config, {
    Key? key,
    double size = 60,
    Color? headphonesColor,
  }) {
    return MusicAvatar(
      key: key,
      silhouette: config.silhouette,
      gradientColors: config.gradientColors,
      showHeadphones: config.showHeadphones,
      headphonesColor: headphonesColor,
      accessory: config.accessory,
      size: size,
    );
  }

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size(size, size),
      painter: MusicAvatarPainter(
        silhouette: silhouette,
        gradientColors: gradientColors,
        showHeadphones: showHeadphones,
        headphonesColor: headphonesColor,
        accessory: accessory,
      ),
    );
  }
}
