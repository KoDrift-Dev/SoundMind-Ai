import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soundmindai/widgets/music_avatar_painter.dart';
import 'package:soundmindai/widgets/premium_pill.dart';

void main() {
  testWidgets('PremiumPill selected shows check and fires tap',
      (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PremiumPill(
            label: 'Bollywood',
            selected: true,
            isDark: true,
            accentColor: const Color(0xFF8B5CF6),
            showCheck: true,
            onTap: () => taps++,
          ),
        ),
      ),
    );
    expect(find.text('Bollywood'), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    await tester.tap(find.text('Bollywood'));
    expect(taps, 1);
  });

  testWidgets('PremiumPill remove affordance fires separately',
      (tester) async {
    var removed = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PremiumPill(
            label: 'Atif Aslam',
            selected: false,
            isDark: true,
            accentColor: const Color(0xFF8B5CF6),
            icon: Icons.history_rounded,
            onTap: () {},
            onRemove: () => removed++,
          ),
        ),
      ),
    );
    await tester.tap(find.byIcon(Icons.close_rounded));
    expect(removed, 1);
  });

  test('avatar presets: 20 unique, new styles and accessories present', () {
    expect(kMusicAvatarPresets.length, 20);
    expect(kMusicAvatarPresets.map((p) => p.id).toSet().length, 20);
    final silhouettes = kMusicAvatarPresets.map((p) => p.silhouette).toSet();
    expect(silhouettes, containsAll(AvatarSilhouette.values));
    final accessories = kMusicAvatarPresets.map((p) => p.accessory).toSet();
    expect(accessories, containsAll(AvatarAccessory.values));
    // Legacy IDs still resolve.
    expect(resolveAvatarConfig('headphones').id, 'music_cyber_blue');
    expect(resolveAvatarConfig('music_dj_shades').label, 'DJ Shades');
  });

  testWidgets('new avatar styles paint without error', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Wrap(
            children: [
              for (final preset in kMusicAvatarPresets.skip(12))
                MusicAvatar.fromConfig(preset, size: 60),
            ],
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });
}
