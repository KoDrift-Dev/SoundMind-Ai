// playlist_m3u_service.dart
// Playlist export/import as standard M3U (works with other players too).
// Online tracks keep their video id in a #SOUNDMIND-ID comment so a
// re-import restores them as playable online tracks, not dead paths.
import '../models/track.dart';
import '../repositories/audio_repository.dart';

class M3uEntry {
  final String title;
  final String artist;
  final String location; // file path or online id marker
  final String? onlineId;
  final int? durationSeconds;
  const M3uEntry({
    required this.title,
    required this.artist,
    required this.location,
    this.onlineId,
    this.durationSeconds,
  });
}

class PlaylistM3uService {
  PlaylistM3uService._();
  static final PlaylistM3uService instance = PlaylistM3uService._();

  String exportPlaylist(String name, List<Track> tracks) {
    final b = StringBuffer()
      ..writeln('#EXTM3U')
      ..writeln('#PLAYLIST:$name');
    for (final t in tracks) {
      final durSec = (t.duration ?? 0) ~/ 1000;
      b.writeln('#EXTINF:$durSec,${t.artist} - ${t.title}');
      if (t.onlineId != null && t.onlineId!.isNotEmpty) {
        b.writeln('#SOUNDMIND-ID:${t.onlineId}');
        b.writeln('soundmind://online/${t.onlineId}');
      } else if (t.filePath != null && t.filePath!.isNotEmpty) {
        b.writeln(t.filePath);
      }
    }
    return b.toString();
  }

  Future<String> exportAllPlaylists() async {
    final repo = AudioRepository.instance;
    final playlists = await repo.getPlaylists();
    final parts = <String>[];
    for (final pl in playlists) {
      if (pl.id == null) continue;
      final tracks = await repo.getPlaylistTracks(pl.id!, musicOnly: false);
      parts.add(exportPlaylist(pl.name, tracks));
    }
    return parts.join('\n');
  }

  static List<M3uEntry> parse(String content) {
    final entries = <M3uEntry>[];
    String? pendingTitle;
    String? pendingArtist;
    int? pendingDur;
    String? pendingOnlineId;

    for (final raw in content.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXTINF:')) {
        final rest = line.substring(8);
        final comma = rest.indexOf(',');
        if (comma >= 0) {
          pendingDur = int.tryParse(rest.substring(0, comma).trim());
          final label = rest.substring(comma + 1).trim();
          if (label.contains(' - ')) {
            final parts = label.split(' - ');
            pendingArtist = parts.first.trim();
            pendingTitle = parts.sublist(1).join(' - ').trim();
          } else {
            pendingTitle = label;
            pendingArtist = 'Unknown artist';
          }
        }
      } else if (line.startsWith('#SOUNDMIND-ID:')) {
        pendingOnlineId = line.substring(14).trim();
      } else if (line.startsWith('#')) {
        continue;
      } else {
        var onlineId = pendingOnlineId;
        if (line.startsWith('soundmind://online/')) {
          onlineId = line.substring('soundmind://online/'.length).trim();
        }
        entries.add(M3uEntry(
          title: pendingTitle ?? line.split('/').last,
          artist: pendingArtist ?? 'Unknown artist',
          location: line,
          onlineId: onlineId,
          durationSeconds: pendingDur,
        ));
        pendingTitle = null;
        pendingArtist = null;
        pendingDur = null;
        pendingOnlineId = null;
      }
    }
    return entries;
  }

  /// Imports M3U content as a new playlist. Local entries match existing
  /// library tracks by path; online entries are restored as online tracks.
  /// Returns (playlistName, addedCount, skippedCount).
  Future<(String, int, int)> importM3u(String content, {String? name}) async {
    final entries = parse(content);
    var playlistName = name?.trim() ?? '';
    if (playlistName.isEmpty) {
      for (final raw in content.split('\n')) {
        final line = raw.trim();
        if (line.startsWith('#PLAYLIST:')) {
          playlistName = line.substring(10).trim();
          break;
        }
      }
    }
    if (playlistName.isEmpty) playlistName = 'Imported Playlist';

    final repo = AudioRepository.instance;
    final playlist = await repo.createPlaylist(playlistName);
    final existing = await repo.getExistingTrackMap();

    var added = 0;
    var skipped = 0;
    for (final e in entries) {
      Track? track = existing[e.location];
      if (track == null && e.onlineId != null && e.onlineId!.isNotEmpty) {
        // Restore as an online track row so it can stream again.
        final onlineTrack = Track(
          onlineId: e.onlineId,
          filePath: 'online://${e.onlineId}',
          title: e.title,
          artist: e.artist,
          duration: e.durationSeconds == null ? null : e.durationSeconds! * 1000,
          isMusic: true,
        );
        await repo.batchUpsertTracks([onlineTrack], notify: false);
        final refreshed = await repo.getExistingTrackMap();
        track = refreshed[onlineTrack.filePath];
      }
      if (track?.id != null) {
        await repo.addTrackToPlaylist(playlist.id!, track!.id!);
        added++;
      } else {
        skipped++;
      }
    }
    return (playlistName, added, skipped);
  }
}
