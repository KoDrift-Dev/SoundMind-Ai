import 'package:flutter_test/flutter_test.dart';
import 'package:soundmindai/models/track.dart';
import 'package:soundmindai/online/models/online_search_result.dart';
import 'package:soundmindai/services/hidden_tracks_service.dart';

void main() {
  final service = HiddenTracksService.instance;

  OnlineSearchResult online(String id, String title, String artist) =>
      OnlineSearchResult(
        id: id,
        title: title,
        artist: artist,
        source: 'YouTube',
      );

  test('hidden online song filtered, other version of same song too', () {
    service.debugSeed({
      HiddenTracksService.onlineKey('abc'),
      HiddenTracksService.songKey('Pasoori', 'Ali Sethi'),
    });
    final pool = [
      online('abc', 'Pasoori', 'Ali Sethi'),
      online('xyz', 'Pasoori!', 'Ali Sethi'),
      online('pqr', 'Kesariya', 'Arijit Singh'),
    ];
    expect(service.filterOnline(pool).map((t) => t.id), ['pqr']);
  });

  test('hidden local track filtered by path and song key', () {
    service.debugSeed({
      HiddenTracksService.songKey('Tum Hi Ho', 'Arijit Singh'),
    });
    final tracks = [
      Track(title: 'Tum Hi Ho', artist: 'Arijit Singh', filePath: '/a.mp3'),
      Track(title: 'Chaleya', artist: 'Arijit Singh', filePath: '/b.mp3'),
    ];
    expect(service.filterLocal(tracks).map((t) => t.title), ['Chaleya']);
  });

  test('no hides = pools unchanged', () {
    service.debugSeed({});
    final pool = [online('abc', 'Pasoori', 'Ali Sethi')];
    expect(service.filterOnline(pool), pool);
  });
}
