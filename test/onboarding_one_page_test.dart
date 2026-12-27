import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soundmindai/screens/welcome_onboarding_screen.dart';

void main() {
  testWidgets('onboarding: name, theme and genres on one page',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: const WelcomeOnboardingScreen(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    // All three questions live on the same page, no step pages.
    expect(find.text('What should we call you?'), findsOneWidget);
    expect(find.text('Choose your vibe'), findsOneWidget);
    expect(find.text('Abyss'), findsOneWidget);
    expect(find.text('Frost'), findsOneWidget);
    expect(find.text("Let's Get Started"), findsOneWidget);
    // Zero genres = universal mix, CTA available.
    expect(find.textContaining('universal Bollywood'), findsOneWidget);

    // Genres section is further down the same scroll page.
    await tester.scrollUntilVisible(
      find.text('What do you love listening to?'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Bollywood'), findsOneWidget);

    // One genre is neither universal nor personalised: helper asks
    // for more, with a Clear escape back to universal.
    await tester.tap(find.text('Bollywood'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('Pick 2 more'), findsOneWidget);
    expect(find.text('Clear'), findsOneWidget);

    await tester.tap(find.text('Clear'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('universal Bollywood'), findsOneWidget);
  });
}
