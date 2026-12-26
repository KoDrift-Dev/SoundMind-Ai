import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soundmindai/core/widgets/section_header.dart';

void main() {
  testWidgets('SectionHeader shows Play All action and premium icon',
      (tester) async {
    var tapped = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: SectionHeader(
            title: 'Trending Now',
            icon: Icons.trending_up_rounded,
            accentColor: const Color(0xFF8B5CF6),
            actionLabel: 'Shuffle All',
            actionIcon: Icons.shuffle_rounded,
            onAction: () => tapped = true,
          ),
        ),
      ),
    );

    expect(find.text('Trending Now'), findsOneWidget);
    expect(find.text('Shuffle All'), findsOneWidget);
    expect(find.text('See All'), findsNothing);
    expect(find.byType(PremiumSectionIcon), findsOneWidget);

    await tester.tap(find.text('Shuffle All'));
    expect(tapped, isTrue);
  });

  testWidgets('SectionHeader falls back to See All only when asked',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: SectionHeader(
            title: 'Jump Back In',
            icon: Icons.history_rounded,
            accentColor: const Color(0xFF8B5CF6),
            onSeeAll: () {},
          ),
        ),
      ),
    );

    expect(find.text('See All'), findsOneWidget);
  });
}
