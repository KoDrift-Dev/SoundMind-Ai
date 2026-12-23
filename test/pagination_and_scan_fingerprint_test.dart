import 'package:flutter_test/flutter_test.dart';
import 'package:soundmindai/services/audio_scanner_service.dart';
import 'package:soundmindai/services/innertube_search.dart';

Map<String, dynamic> videoItem(String id) => {
      'videoRenderer': {
        'videoId': id,
        'title': {'runs': [{'text': 'Song $id'}]},
        'ownerText': {
          'runs': [
            {
              'text': 'Artist',
              'navigationEndpoint': {
                'browseEndpoint': {'browseId': 'UC1234567890123456789012'}
              }
            }
          ]
        },
        'lengthText': {'simpleText': '3:30'},
      }
    };

void main() {
  group('scan fingerprint (no rescan every open)', () {
    test('same paths -> no new songs', () {
      expect(
        AudioScannerService.hasUnseenPaths(
            {'/a.mp3', '/b.mp3'}, {'/a.mp3', '/b.mp3'}, {'/a.mp3'}),
        isFalse,
      );
    });
    test('excluded-folder file already seen -> no rescan', () {
      // /excluded/voice.mp3 is never inserted into the DB, but the
      // fingerprint saw it last scan, so it must not retrigger.
      expect(
        AudioScannerService.hasUnseenPaths(
            {'/a.mp3', '/excluded/voice.mp3'},
            {'/a.mp3', '/excluded/voice.mp3'},
            {'/a.mp3'}),
        isFalse,
      );
    });
    test('genuinely new file -> scan', () {
      expect(
        AudioScannerService.hasUnseenPaths(
            {'/a.mp3'}, {'/a.mp3', '/new.mp3'}, {'/a.mp3'}),
        isTrue,
      );
    });
    test('new path already in DB (manual scan) -> no rescan', () {
      expect(
        AudioScannerService.hasUnseenPaths(
            {'/a.mp3'}, {'/a.mp3', '/b.mp3'}, {'/a.mp3', '/b.mp3'}),
        isFalse,
      );
    });
  });

  group('innertube continuation parsing (infinite scroll)', () {
    test('token nested inside itemSectionRenderer is found', () {
      final data = {
        'contents': {
          'twoColumnSearchResultsRenderer': {
            'primaryContents': {
              'sectionListRenderer': {
                'contents': [
                  {
                    'itemSectionRenderer': {
                      'contents': [
                        videoItem('aaaaaaaaaaa'),
                        {
                          'continuationItemRenderer': {
                            'continuationEndpoint': {
                              'continuationCommand': {'token': 'TOK123'}
                            }
                          }
                        },
                      ]
                    }
                  },
                ]
              }
            }
          }
        }
      };
      final parsed = InnertubeSearchClient.parseSearchResponseForTest(data);
      expect((parsed['videos'] as List).length, 1);
      expect(parsed['token'], 'TOK123');
    });

    test('continuation page with reload command still yields token', () {
      final data = {
        'onResponseReceivedCommands': [
          {
            'reloadContinuationItemsCommand': {
              'continuationItems': [
                videoItem('bbbbbbbbbbb'),
                {
                  'continuationItemRenderer': {
                    'continuationEndpoint': {
                      'continuationCommand': {'token': 'TOK456'}
                    }
                  }
                },
              ]
            }
          }
        ]
      };
      final parsed =
          InnertubeSearchClient.parseContinuationResponseForTest(data);
      expect((parsed['videos'] as List).length, 1);
      expect(parsed['token'], 'TOK456');
    });
  });
}
