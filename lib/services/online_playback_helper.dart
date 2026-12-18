import 'package:flutter/material.dart';

import 'audio_player_service.dart';
import 'notification_service.dart';
import '../models/track.dart';
import '../online/models/online_search_result.dart';
import '../utils/duration_formatter.dart';
import 'youtube_service.dart';

export '../core/theme/online_theme.dart';

class OnlinePlaybackHelper {
  /// Instantly transitions to the PlayerScreen with a pending resolving track,
  /// resolving the YouTube audio stream URL in the background.
  static Future<bool> playOnlineTrack(
    BuildContext context,
    OnlineSearchResult track,
    YoutubeService youtubeService,
    void Function(List<Track> playlist, int index) onPlaySelected,
    Color snackbarColor, {
    VoidCallback? onSuccess,
  }) async {
    // 1. Build a pending Track with isResolving: true so the Player screen can render immediately
    final durationMs = parseDurationStringToMs(track.duration);
    final pendingTrack = Track(
      onlineId: track.id,
      filePath: null,
      title: track.title,
      artist: track.artist,
      album: track.album,
      artUrl: track.thumbnailUrl ?? '',
      duration: durationMs,
      isMusic: true,
      isResolving: true,
    );

    // 2. Dispatch immediately to player engine & trigger tab navigation
    onPlaySelected([pendingTrack], 0);
    onSuccess?.call();

    // 3. Resolve audio stream URL asynchronously in the background.
    // If YouTube bot-checks this exact upload (VideoUnavailable on a
    // public video), don't dead-end: search the same title/artist and
    // play an alternate upload of the same song instead.
    debugPrint('OnlinePlaybackHelper: Resolving stream URL for video ${track.id} in background');
    _resolveWithAlternate(track, youtubeService).then((streamUrl) {
      if (streamUrl != null && streamUrl.isNotEmpty) {
        AudioPlayerService.instance.hydratePendingTrack(streamUrl);
      } else {
        final reason = youtubeService.lastStreamFailureMessage ??
            'Could not stream "${track.title}". Please try another track.';
        AudioPlayerService.instance.markPendingTrackFailed(reason);
        NotificationService.instance.addError('Streaming Unavailable', reason);
      }
    }).catchError((e) {
      debugPrint('OnlinePlaybackHelper: Error resolving stream: $e');
      AudioPlayerService.instance.markPendingTrackFailed('Failed to load stream');
      NotificationService.instance.addError(
        'Streaming Error',
        'Network error while streaming "${track.title}".',
      );
    });

    return true;
  }

  static Future<String?> _resolveWithAlternate(
      OnlineSearchResult track, YoutubeService youtubeService) async {
    final direct = await youtubeService.getAudioStreamUrl(track.id);
    if (direct != null && direct.isNotEmpty) return direct;
    // Bot-check is IP-level: alternate uploads hit the same flag and
    // only add burst requests. One alternate max, none in cooldown.
    if (youtubeService.inBotCooldown) return null;

    debugPrint(
        'OnlinePlaybackHelper: ${track.id} unavailable, searching alternate upload for "${track.title}"');
    try {
      final query = '${track.title} ${track.artist}'.trim();
      final results = await youtubeService
          .searchVideos(query)
          .timeout(const Duration(seconds: 10));
      var tried = 0;
      for (final alt in results) {
        if (alt.id == track.id || alt.id.isEmpty) continue;
        if (++tried > 1) break;
        debugPrint(
            'OnlinePlaybackHelper: trying alternate ${alt.id} "${alt.title}"');
        final url = await youtubeService.getAudioStreamUrl(alt.id);
        if (url != null && url.isNotEmpty) return url;
      }
    } catch (e) {
      debugPrint('OnlinePlaybackHelper: alternate search failed: $e');
    }
    return null;
  }
}
