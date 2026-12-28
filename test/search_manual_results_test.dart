import 'package:flutter_test/flutter_test.dart';
import 'package:soundmindai/services/innertube_search.dart';
import 'package:soundmindai/services/youtube_service.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

Video _video(String id, String title, String author, int? seconds) => Video(
  VideoId(id),
  title,
  author,
  ChannelId('UC0000000000000000000000'),
  null,
  null,
  null,
  '',
  seconds == null ? null : Duration(seconds: seconds),
  ThumbnailSet(id),
  null,
  Engagement(0, null, null),
  false,
);

void main() {
  group('Manual search shows every YouTube result', () {
    test('long full version over 15 minutes is not filtered', () {
      final results = YoutubeService.mapManualSearchResults([
        _video(
          'aaaaaaaaaaa',
          'Song | Complete Full Version',
          'OSA',
          18 * 60 + 36,
        ),
        _video('bbbbbbbbbbb', 'Song', 'Other', 6 * 60 + 14),
      ]);
      expect(results.map((r) => r.id), ['aaaaaaaaaaa', 'bbbbbbbbbbb']);
    });

    test('compilations, trailers, shorts and live all show in order', () {
      final results = YoutubeService.mapManualSearchResults([
        _video('aaaaaaaaaaa', 'Bollywood Jukebox Playlist', 'X', 3600),
        _video('bbbbbbbbbbb', 'Official Trailer', 'Y', 120),
        _video('ccccccccccc', 'Short clip', 'Z', 9),
        _video('ddddddddddd', 'Live now', 'W', null),
        _video('aaaaaaaaaaa', 'Duplicate id dropped only', 'X', 3600),
      ]);
      expect(results.map((r) => r.id), [
        'aaaaaaaaaaa',
        'bbbbbbbbbbb',
        'ccccccccccc',
        'ddddddddddd',
      ]);
      expect(results.last.duration, isNull);
    });

    test('suggest response parses YouTube suggestions', () {
      const body =
          'func(["jani door gaye",[["jani door gaye",0],["jani door gaye nusrat",0],["jani door gaye lyrics",0]],{"k":1}])';
      expect(YoutubeService.parseSuggestResponse(body), [
        'jani door gaye',
        'jani door gaye nusrat',
        'jani door gaye lyrics',
      ]);
      expect(YoutubeService.parseSuggestResponse('garbage'), isEmpty);
    });

    test('shelf videos and missing channel id are not dropped', () {
      Map<String, dynamic> renderer(
        String id,
        String title, {
        bool withChannel = true,
      }) => {
        'videoRenderer': {
          'videoId': id,
          'title': {
            'runs': [
              {'text': title},
            ],
          },
          'ownerText': {
            'runs': [
              {
                'text': 'Channel',
                if (withChannel)
                  'navigationEndpoint': {
                    'browseEndpoint': {'browseId': 'UC0000000000000000000000'},
                  },
              },
            ],
          },
          'lengthText': {'simpleText': '18:36'},
        },
      };
      final data = <String, dynamic>{
        'contents': {
          'twoColumnSearchResultsRenderer': {
            'primaryContents': {
              'sectionListRenderer': {
                'contents': [
                  {
                    'itemSectionRenderer': {
                      'contents': [renderer('aaaaaaaaaaa', 'Main')],
                    },
                  },
                  {
                    'shelfRenderer': {
                      'content': {
                        'verticalListRenderer': {
                          'items': [
                            renderer(
                              'bbbbbbbbbbb',
                              'Shelf full version',
                              withChannel: false,
                            ),
                          ],
                        },
                      },
                    },
                  },
                  {
                    'continuationItemRenderer': {
                      'continuationEndpoint': {
                        'continuationCommand': {'token': 'tok'},
                      },
                    },
                  },
                ],
              },
            },
          },
        },
      };
      final parsed = InnertubeSearchClient.parseSearchResponseForTest(data);
      final videos = (parsed['videos'] as List).cast<Map<String, dynamic>>();
      expect(videos.map((v) => v['id']), ['aaaaaaaaaaa', 'bbbbbbbbbbb']);
      expect(parsed['token'], 'tok');
    });
  });
}
