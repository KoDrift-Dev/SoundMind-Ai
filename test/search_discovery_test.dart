import 'package:flutter_test/flutter_test.dart';
import 'package:soundmindai/screens/search_screen.dart'
    show kBrowseGenres, kSearchSuggestions;
import 'package:soundmindai/services/youtube_service.dart';

void main() {
  group('Search discovery design', () {
    test('genre chips are desi-first', () {
      expect(kBrowseGenres.take(6).toList(), [
        'All',
        'Trending',
        'Bollywood',
        'Punjabi',
        'Coke Studio',
        'Qawali',
      ]);
      expect(
        kBrowseGenres.indexOf('Bollywood'),
        lessThan(kBrowseGenres.indexOf('Hollywood')),
      );
      expect(
        kBrowseGenres.indexOf('Punjabi'),
        lessThan(kBrowseGenres.indexOf('Pop')),
      );
    });

    test('focused search suggestions lead with desi terms', () {
      expect(kSearchSuggestions.first, contains('Bollywood'));
      expect(kSearchSuggestions[1], contains('Pakistani'));
      expect(kSearchSuggestions.any((t) => t.contains('Coke Studio')), isTrue);
    });

    test('compilation and long-mix videos are filtered', () {
      expect(
        YoutubeService.isCompilation(
            'ALL TRENDING PAKISTANI SONGS [That You Will Love]', 19 * 60 + 38),
        isTrue,
      );
      expect(
        YoutubeService.isCompilation(
            'All Trending Song Of 2026 In One Playlist', 12 * 60),
        isTrue,
      );
      expect(
        YoutubeService.isCompilation('Bollywood Jukebox 2026', 30 * 60),
        isTrue,
      );
      expect(
        YoutubeService.isCompilation('Some Very Long Mix', 16 * 60),
        isTrue,
      );
    });

    test('normal songs and long-form genres pass', () {
      expect(
        YoutubeService.isCompilation(
            'Chaand Baaliyan - Aditya A.', 2 * 60 + 2),
        isFalse,
      );
      expect(
        YoutubeService.isCompilation('Afreen Afreen - Coke Studio', 6 * 60),
        isFalse,
      );
      // A long qawali is a real single track in its genre.
      expect(
        YoutubeService.isCompilation(
          'Nusrat Fateh Ali Khan - Dum Mast Qalandar',
          18 * 60,
          targetGenre: 'Qawali',
        ),
        isFalse,
      );
    });

    test('explicit playlist search is honoured', () {
      expect(
        YoutubeService.isCompilation(
          'Bollywood Playlist 2026',
          40 * 60,
          query: 'bollywood playlist',
        ),
        isFalse,
      );
    });
  });
}
