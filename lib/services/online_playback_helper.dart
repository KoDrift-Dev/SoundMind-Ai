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

    onPlaySelected([pendingTrack], 0);
    onSuccess?.call();

    debugPrint(
        'OnlinePlaybackHelper: Resolving stream URL for video ${track.id} in background');
    _resolveSingleOrAlternate(track, youtubeService).then((streamUrl) {
      if (streamUrl != null && streamUrl.isNotEmpty) {
        AudioPlayerService.instance.hydratePendingTrack(streamUrl);
      } else {
        final reason = youtubeService.lastStreamFailureMessage ??
            'Could not stream "${track.title}". Please try another track.';
        AudioPlayerService.instance.markPendingTrackFailed(reason);
        NotificationService.instance.addError(
            youtubeService.lastStreamFailureIsCoolPeriod
                ? 'Taking a short break'
                : 'Streaming Unavailable',
            reason);
      }
    }).catchError((e) {
      debugPrint('OnlinePlaybackHelper: Error resolving stream: $e');
      AudioPlayerService.instance.markPendingTrackFailed(
          'Failed to load stream. Check your connection and retry.');
      NotificationService.instance.addError(
        'Streaming Error',
        'Network error while streaming "${track.title}".',
      );
    });

    return true;
  }

  static Future<String?> _resolveSingleOrAlternate(
      OnlineSearchResult track, YoutubeService youtubeService) async {
    final direct = await youtubeService.getAudioStreamUrl(track.id);
    if (direct != null && direct.isNotEmpty) return direct;

    // Never cascade into an extra search + manifest fetch if the failure was
    // a network timeout, connection issue, or rate-limit cooldown.
    if (youtubeService.inBotCooldown ||
        youtubeService.lastStreamFailureIsNetwork) {
      return null;
    }

    debugPrint(
        'OnlinePlaybackHelper: ${track.id} unavailable, trying 1 alternate upload for "${track.title}"');
    try {
      final query = '${track.title} ${track.artist}'.trim();
      final results = await youtubeService
          .searchVideos(query)
          .timeout(const Duration(seconds: 12));
      for (final alt in results) {
        if (alt.id == track.id || alt.id.isEmpty) continue;
        debugPrint(
            'OnlinePlaybackHelper: trying alternate ${alt.id} "${alt.title}"');
        return await youtubeService.getAudioStreamUrl(alt.id);
      }
    } catch (e) {
      debugPrint('OnlinePlaybackHelper: alternate search failed: $e');
    }
    return null;
  }
}
