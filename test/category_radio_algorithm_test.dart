import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:soundmindai/services/innertube_search.dart';
import 'package:soundmindai/services/queue_mix.dart';
import 'package:soundmindai/services/taste_profile_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('classifyCategories reads genre/mood, not the song', () {
    expect(
      TasteProfileService.classifyCategories(
          'Chan Kithan Guzari | Punjabi Romantic Song', 'Some Channel'),
      containsAll(['Punjabi', 'Romantic']),
    );
    expect(
      TasteProfileService.classifyCategories(
          'Afreen Afreen | Coke Studio', 'Coke Studio Pakistan'),
      contains('Coke Studio'),
    );
  });

  test('one play teaches category queries, never artist queries', () async {
    SharedPreferences.setMockInitialValues({});
    final taste = TasteProfileService.instance;
    await taste.ensureLoaded();
    await taste.resetProfile();
    await taste.recordPlay(
      title: 'Chan Kithan Guzari Punjabi Romantic Song',
      artist: 'Attaullah Khan',
      completion: 1.0,
      listenedSeconds: 240,
    );
    final queries = taste.personalizedQueries();
    expect(queries, isNotEmpty);
    expect(queries.any((q) => q.contains('Attaullah')), isFalse);
    expect(queries.any((q) => q.contains('Chan Kithan')), isFalse);
    expect(
        queries.any((q) => q.toLowerCase().contains('punjabi')), isTrue);
    expect(taste.becauseArtist, isNull);
  });

  test('Chan Kitha variants collapse across channels/languages', () {
    final titles = [
      ('چن کتھاں گزاری رات | Slow and Reverb', 'Rohi Sur'),
      ('Chana Kithan Guzari Aasyi Raat', 'Shaheen Dance'),
      ('Chan Kita guzari hey', 'sad heart'),
      ('Tere Bina Zindagi Se', 'Lata Mangeshkar'),
    ];
    final kept = dedupeSameSongs(
      titles,
      titleOf: (t) => t.$1,
      artistOf: (t) => t.$2,
    );
    expect(kept.length, 2,
        reason: 'three Chan Kitha variants = one song + one other');
  });

  test('recent play suppresses other versions in feed, not forever', () {
    // User played ONE creator's version — that play is fine. The
    // auto feed must not then fill with every other version.
    final feed = [
      ('Chana Kithan Guzari Aasyi Raat', 'Shaheen Dance'),
      ('Chan Kita guzari hey', 'sad heart'),
      ('چن کتھاں گزاری رات', 'Rohi Sur'),
      ('Tere Bina Zindagi Se', 'Lata Mangeshkar'),
      ('Pasoori | Coke Studio', 'Ali Sethi'),
    ];
    final recent = [
      (title: 'Chan Kithan Guzari | Attaullah Khan', artist: 'Attaullah Khan'),
    ];
    final kept = suppressRecentlyPlayedVariants(
      feed,
      titleOf: (t) => t.$1,
      artistOf: (t) => t.$2,
      recentPlayed: recent,
    );
    expect(kept.map((t) => t.$1),
        ['Tere Bina Zindagi Se', 'Pasoori | Coke Studio']);

    // Not a permanent block: once the song falls out of the recent
    // window, a version can naturally resurface in the feed.
    final laterRecent = [
      for (var i = 0; i < recentPlayedFeedSuppressionCount; i++)
        (title: 'Some Other Song $i', artist: 'Singer $i'),
      ...recent,
    ];
    final resurfaced = suppressRecentlyPlayedVariants(
      feed,
      titleOf: (t) => t.$1,
      artistOf: (t) => t.$2,
      recentPlayed: laterRecent,
    );
    expect(resurfaced.length, feed.length);

    // No recent play = nothing suppressed; a new user still
    // discovers the song (one version via dedupeSameSongs).
    expect(
      suppressRecentlyPlayedVariants(feed,
              titleOf: (t) => t.$1, artistOf: (t) => t.$2, recentPlayed: [])
          .length,
      feed.length,
    );
  });

  test('Coke Studio series words do not collapse different songs', () {
    expect(
      isSameSongTitle('Pasoori | Coke Studio Season 14',
          'Tu Jhoom | Coke Studio Season 14'),
      isFalse,
    );
  });

  test('radio parser reads playlistPanelVideoRenderer rows', () {
    Map<String, dynamic> row(String id, String title, String artist) => {
          'playlistPanelVideoRenderer': {
            'videoId': id,
            'title': {
              'runs': [
                {'text': title}
              ]
            },
            'shortBylineText': {
              'runs': [
                {'text': artist}
              ]
            },
            'lengthText': {
              'runs': [
                {'text': '3:24'}
              ]
            },
          }
        };
    final parsed = InnertubeSearchClient.parseRadioResponseForTest({
      'contents': [
        row('aaaaaaaaaaa', 'Seed Song', 'Singer A'),
        row('bbbbbbbbbbb', 'Next Song', 'Singer B'),
        row('aaaaaaaaaaa', 'Seed Song', 'Singer A'),
      ]
    });
    expect(parsed.length, 2);
    expect(parsed.first['title'], 'Seed Song');
    expect(parsed.first['durationSec'], 204);
  });

  test('trending label and queries rotate through all 7 selected genres',
      () {
    final taste = TasteProfileService.instance;
    const seven = [
      'Coke Studio', 'Punjabi', 'Bollywood', 'Qawali',
      'Sufi', 'Ghazal', 'Lo-fi',
    ];
    final labels = <String>{};
    for (var rotation = 0; rotation < seven.length; rotation++) {
      final section = taste.trendingSection(seven, rotation: rotation);
      // Label genre == query genre, every rotation.
      expect(section.genre, seven[rotation]);
      expect(section.label, 'Trending in ${seven[rotation]}');
      expect(
          section.queries.first.toLowerCase().replaceAll('-', ''),
          contains(seven[rotation]
              .toLowerCase()
              .split(' ')
              .first
              .replaceAll('-', '')));
      labels.add(section.label);
    }
    expect(labels.length, 7, reason: 'every selected genre gets a turn');
  });

  test('Coke Studio section only keeps verifiable Coke Studio songs', () {
    // Screenshot 27 Dec: "Trending in Coke Studio" full of general
    // trending songs. Marker genres must filter those out.
    expect(
        TasteProfileService.matchesGenre(
            'Majboor | Sheheryar Rehan', 'Sheheryar Rehan', 'Coke Studio'),
        isFalse);
    expect(
        TasteProfileService.matchesGenre(
            'Pasoori | Coke Studio Season 14', 'Ali Sethi', 'Coke Studio'),
        isTrue);
    expect(
        TasteProfileService.matchesGenre(
            'Afreen Afreen', 'Coke Studio Pakistan', 'Coke Studio'),
        isTrue);
    // Broad genres are query-bound, never title-filtered away.
    expect(
        TasteProfileService.matchesGenre(
            'Majboor', 'Sheheryar Rehan', 'Bollywood'),
        isTrue);
  });
}
