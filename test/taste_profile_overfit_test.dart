import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:soundmindai/online/models/online_search_result.dart';
import 'package:soundmindai/services/taste_profile_service.dart';

OnlineSearchResult _song(String id, String artist) => OnlineSearchResult(
      id: id,
      title: 'Song $id',
      artist: artist,
      source: 'youtube',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Singleton profile: tests run in order and build on each other,
  // exactly like a real user's listening history.
  final taste = TasteProfileService.instance;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await taste.ensureLoaded();
  });

  test('one finished play does not own the feed', () async {
    await taste.recordPlay(
      title: 'Kahani Suno',
      artist: 'Kaifi Khalil',
      completion: 1.0,
      listenedSeconds: 200,
    );

    // No "Because you listened to Kaifi Khalil" section, and no
    // artist-driven queries — home stays on the general mix.
    expect(taste.becauseArtist, isNull);
    expect(taste.personalizedQueries(), isEmpty);

    final pool = [
      for (var i = 0; i < 8; i++) _song('k$i', 'Kaifi Khalil'),
      _song('a1', 'Atif Aslam'),
      _song('a2', 'Arijit Singh'),
      _song('a3', 'Shreya Ghoshal'),
      _song('a4', 'Ali Zafar'),
      _song('a5', 'Rahat Fateh Ali Khan'),
      _song('a6', 'Momina Mustehsan'),
      _song('a7', 'Asim Azhar'),
      _song('a8', 'Young Stunners'),
    ];
    final ranked = taste.rankOnline(pool, sourceBoost: 6, random: math.Random(42));
    final topKaifi =
        ranked.take(8).where((t) => t.artist == 'Kaifi Khalil').length;
    expect(topKaifi, lessThanOrEqualTo(2),
        reason: 'top of feed must be a mix of singers, not one artist');
  });

  test('repeated listening still does not make artist-driven feed',
      () async {
    for (var i = 0; i < 4; i++) {
      await taste.recordPlay(
        title: 'Kahani Suno',
        artist: 'Kaifi Khalil',
        completion: 1.0,
        listenedSeconds: 200,
      );
    }

    // Category-first algorithm: 5 plays of one song earn neither a
    // Because section nor artist queries. No category signal in the
    // title = feed stays universal.
    expect(taste.becauseArtist, isNull);
    expect(taste.topArtists.first.value, lessThanOrEqualTo(2.0));
    expect(taste.personalizedQueries(), isEmpty);
    final trending = taste.trendingSection(const []);
    expect(trending.label, 'Trending in Pakistan & Bollywood');
    // A Hollywood pick renames and re-aims the section.
    final hollywood = taste.trendingSection(const ['Hollywood']);
    expect(hollywood.label, 'Trending in Hollywood');
    expect(hollywood.queries.first, contains('English'));
  });

  test('strong profile still cannot flood a section with one singer',
      () async {
    final pool = [
      for (var i = 0; i < 8; i++) _song('k$i', 'Kaifi Khalil'),
      _song('a1', 'Atif Aslam'),
      _song('a2', 'Arijit Singh'),
      _song('a3', 'Shreya Ghoshal'),
      _song('a4', 'Ali Zafar'),
      _song('a5', 'Rahat Fateh Ali Khan'),
      _song('a6', 'Momina Mustehsan'),
      _song('a7', 'Asim Azhar'),
      _song('a8', 'Young Stunners'),
    ];
    final ranked = taste.rankOnline(pool, random: math.Random(7));
    expect(ranked.length, pool.length, reason: 'nothing is dropped');
    final topKaifi =
        ranked.take(8).where((t) => t.artist == 'Kaifi Khalil').length;
    expect(topKaifi, lessThanOrEqualTo(3));
  });
}
