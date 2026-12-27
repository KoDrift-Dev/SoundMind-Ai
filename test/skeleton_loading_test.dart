import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soundmindai/widgets/skeleton_loading.dart';

void main() {
  testWidgets('skeleton pieces render without overflow', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [
                SkeletonHero(isDark: true),
                SkeletonCardStrip(isDark: true),
                SkeletonTrackRows(isDark: false, count: 3),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(SkeletonBox), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
