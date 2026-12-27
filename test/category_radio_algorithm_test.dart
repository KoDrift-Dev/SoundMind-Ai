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
}
