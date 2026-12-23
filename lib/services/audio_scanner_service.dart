// audio_scanner_service.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:on_audio_query/on_audio_query.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../classifier/audio_classifier.dart';
import '../classifier/classification_result.dart';
import '../classifier/hybrid_audio_classifier.dart';
import '../models/audio_category.dart';
import '../models/track.dart';
import '../repositories/audio_repository.dart';
import '../utils/song_heuristics.dart';
import 'notification_service.dart';

/// Where the audio/files permission stands, so the UI can choose
/// between asking again and sending the user to system Settings.
enum AudioPermissionState {
  granted,

  /// Never asked, or denied once — Android will still show the
  /// system prompt, so an explicit Grant tap must re-request it.
  denied,

  /// Denied with "don't ask again" (or denied repeatedly): Android
  /// will NOT show the prompt again; only App Settings can grant it.
  permanentlyDenied,
  restricted,
}

/// Progress state emitted during device audio scanning.
class ScanProgress {
  final int totalCount;
  final int scannedCount;
  final int classifiedMusicCount;
  final int classifiedOtherCount;
  final String currentFilePath;
  final bool isScanning;
  final String? error;

  const ScanProgress({
    this.totalCount = 0,
    this.scannedCount = 0,
    this.classifiedMusicCount = 0,
    this.classifiedOtherCount = 0,
    this.currentFilePath = '',
    this.isScanning = false,
    this.error,
  });

  double get percentage => totalCount > 0 ? (scannedCount / totalCount).clamp(0.0, 1.0) : 0.0;
}

/// Standalone candidate model passed into background isolate for batch classification.
class _CandidateData {
  final int? id;
  final String filePath;
  final String fileName;
  final String title;
  final String artist;
  final String? album;
  final String? genre;
  final int? duration;
  final int? fileSize;
  final int? dateAdded;
  final int? dateModified;
  final bool userOverride;
  final AudioCategory audioCategory;
  final bool isFavorite;
  final int playCount;
  final DateTime? lastPlayed;

  const _CandidateData({
    this.id,
    required this.filePath,
    required this.fileName,
    required this.title,
    required this.artist,
    this.album,
    this.genre,
    this.duration,
    this.fileSize,
    this.dateAdded,
    this.dateModified,
    required this.userOverride,
    required this.audioCategory,
    required this.isFavorite,
    required this.playCount,
    this.lastPlayed,
  });

  Track toTrack() {
    return Track(
      id: id,
      filePath: filePath,
      fileName: fileName,
      title: title,
      artist: artist,
      album: album,
      genre: genre,
      duration: duration,
      fileSize: fileSize,
      dateAdded: dateAdded,
      dateModified: dateModified,
      lastScanned: DateTime.now().millisecondsSinceEpoch,
      isDownloaded: false,
      userOverride: userOverride,
      audioCategory: audioCategory,
      isFavorite: isFavorite,
      playCount: playCount,
      lastPlayed: lastPlayed,
    );
  }
}

/// Top-level isolate worker for batch audio classification.
/// Running this in an isolate keeps the UI thread buttery smooth and bounds memory usage.
Future<List<Map<String, dynamic>>> _classifyBatchIsolateWorker(List<Map<String, dynamic>> rawBatch) async {
  final classifier = HybridAudioClassifier();
  final results = <Map<String, dynamic>>[];

  for (final raw in rawBatch) {
    try {
      final candidate = _CandidateData(
        id: raw['id'] as int?,
        filePath: raw['filePath'] as String,
        fileName: raw['fileName'] as String,
        title: raw['title'] as String,
        artist: raw['artist'] as String,
        album: raw['album'] as String?,
        genre: raw['genre'] as String?,
        duration: raw['duration'] as int?,
        fileSize: raw['fileSize'] as int?,
        dateAdded: raw['dateAdded'] as int?,
        dateModified: raw['dateModified'] as int?,
        userOverride: (raw['userOverride'] as bool?) ?? false,
        audioCategory: AudioCategory.fromDbValue(raw['audioCategory'] as String?),
        isFavorite: (raw['isFavorite'] as bool?) ?? false,
        playCount: (raw['playCount'] as int?) ?? 0,
        lastPlayed: raw['lastPlayed'] != null ? DateTime.fromMillisecondsSinceEpoch(raw['lastPlayed'] as int) : null,
      );

      final trackCandidate = candidate.toTrack();

      // Classify deterministically
      final classification = await classifier.classify(trackCandidate);

      // Layered junk heuristic filter
      final bool isJunk = !trackCandidate.userOverride && isJunkTrack(trackCandidate);
      final bool effectiveIsMusic = classification.isMusic && !isJunk;
      final effectiveCategory = (isJunk && classification.category == AudioCategory.music)
          ? AudioCategory.recording
          : classification.category;

      final classifiedTrack = trackCandidate.copyWith(
        audioCategory: effectiveCategory,
        confidence: isJunk ? 0.90 : classification.confidence,
        classificationSource: isJunk ? ClassificationSource.heuristic : classification.source,
        isMusic: effectiveIsMusic,
      );

      results.add(classifiedTrack.toMap());
    } catch (e) {
      // Safe isolation: single corrupt file metadata never terminates isolate or scan
      debugPrint('IsolateWorker: Skipped corrupt file during classification: $e');
    }
  }

  return results;
}


/// Top-level isolate worker: recursive storage crawl.
/// MUST run off the main isolate — listSync over Download/Music on a
/// low-end phone blocks the UI thread for seconds and triggers ANR.
List<String> _crawlStorageIsolate(Map<String, dynamic> args) {
  final roots = (args['roots'] as List).cast<String>();
  final known = (args['knownPaths'] as List).cast<String>().toSet();
  const audioExtensions = {
    '.mp3', '.m4a', '.aac', '.flac', '.wav', '.ogg', '.opus', '.wma'
  };
  const scanFolders = [
    'Music', 'Download', 'Downloads', 'Audio', 'Podcasts',
    'Audiobooks', 'Recordings', 'Ringtones', 'Notifications',
  ];
  final result = <String>[];

  void crawl(Directory dir, int depth) {
    if (depth > 4 || result.length >= 20000) return;
    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } catch (_) {
      return;
    }
    for (final entry in entries) {
      if (result.length >= 20000) return;
      try {
        if (entry is File) {
          final ext = p.extension(entry.path).toLowerCase();
          if (audioExtensions.contains(ext)) {
            final norm = entry.path.replaceAll('\\', '/');
            if (!known.contains(norm)) {
              result.add(entry.path);
              known.add(norm);
            }
          }
        } else if (entry is Directory) {
          final name = p.basename(entry.path);
          if (!name.startsWith('.') && name != 'Android') {
            crawl(entry, depth + 1);
          }
        }
      } catch (_) {}
    }
  }

  for (final root in roots) {
    for (final folder in scanFolders) {
      final dir = Directory(p.join(root, folder));
      try {
        if (dir.existsSync()) crawl(dir, 0);
      } catch (_) {}
    }
  }
  return result;
}

/// Smart incremental scanner that discovers, classifies, and persists local audio files.
/// Features:
/// - Full multi-storage coverage (Internal storage, SD cards, and Download directories).
/// - Memory-bounded batching (100 items per batch committed directly to SQLite).
/// - Heavy classification offloaded to a background isolate via `compute()`.
/// - Individual file try/catch protection against corrupt files and out-of-bounds tags.
/// - Persistent scan checkpoints in SharedPreferences to safely recover from interruptions.
/// - Single UI notification upon completion to eliminate UI query churn during scanning.
class AudioScannerService extends ChangeNotifier {
  AudioScannerService._internal();
  static final AudioScannerService instance = AudioScannerService._internal();

  static const String _prefKeyCheckpoint = 'sm_scan_checkpoint';
  static const String _prefKeySeenPaths = 'sm_scan_seen_paths_v1';
  static const String _prefKeyPermissionRequested =
      'sm_audio_permission_requested';

  /// True when the audio permission has been asked at least once
  /// (first-open prompt or a Grant tap). Used so the first-open
  /// prompt happens exactly once; after a denial the Offline tab's
  /// Grant Access button is the way back in.
  Future<bool> hasRequestedPermissionBefore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_prefKeyPermissionRequested) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> markPermissionRequested() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefKeyPermissionRequested, true);
    } catch (_) {}
  }

  /// A path counts as new only when the last completed scan/check
  /// never saw it AND it is not already in the library database.
  /// (The old check compared MediaStore against the DB only, so
  /// files in excluded folders — never inserted — looked "new" on
  /// every launch and triggered a full scan every time.)
  static bool hasUnseenPaths(
    Set<String> seenPaths,
    Set<String> currentPaths,
    Set<String> knownInDb,
  ) =>
      currentPaths.any(
          (p) => !seenPaths.contains(p) && !knownInDb.contains(p));
  static const int _batchSize = 100;

  final OnAudioQuery _audioQuery = OnAudioQuery();
  final AudioClassifier _classifier = HybridAudioClassifier();
  final AudioRepository _repository = AudioRepository.instance;

  ScanProgress _currentProgress = const ScanProgress();
  ScanProgress get currentProgress => _currentProgress;

  final StreamController<ScanProgress> _progressController = StreamController<ScanProgress>.broadcast();
  Stream<ScanProgress> get progressStream => _progressController.stream;

  bool get isScanning => _currentProgress.isScanning;

  /// Checks whether required audio/media permissions are already granted without prompting dialogs.
  Future<bool> checkPermissions() async {
    try {
      if (await Permission.audio.isGranted) return true;
    } catch (_) {}
    try {
      if (await Permission.storage.isGranted) return true;
    } catch (_) {}
    try {
      if (await _audioQuery.permissionsStatus()) return true;
    } catch (_) {}
    return false;
  }

  /// Current permission state without prompting.
  ///
  /// Permission.audio is the requestable permission on every Android
  /// version we support (READ_MEDIA_AUDIO on 13+, mapped to storage
  /// below). Its status alone decides: permission_handler reports
  /// permanentlyDenied only after Android has locked the prompt
  /// (denied with "don't ask again" / repeated denial), never after
  /// a single denial. The old code also required Permission.storage
  /// to be permanentlyDenied — storage is not even declared above
  /// API 32 and never reached that state, so a locked prompt was
  /// misread as a plain denial: Grant tap -> request() returned
  /// instantly with no system prompt -> a "grant in App Settings"
  /// notification instead of either the prompt or the Settings
  /// explanation. That notification is gone; the explicit-tap flow
  /// (audio_permission_flow) owns all user-facing messaging.
  Future<AudioPermissionState> permissionState() async {
    if (await checkPermissions()) return AudioPermissionState.granted;
    PermissionStatus? audio;
    try {
      audio = await Permission.audio.status;
    } catch (_) {}
    if (audio == PermissionStatus.restricted) {
      return AudioPermissionState.restricted;
    }
    if (audio == PermissionStatus.permanentlyDenied) {
      return AudioPermissionState.permanentlyDenied;
    }
    return AudioPermissionState.denied;
  }

  Future<bool>? _permissionRequestInFlight;

  /// Requests the audio/files permission. Single-flight and ONE
  /// prompt only: the old chain (audio -> storage -> on_audio_query)
  /// popped dialog after dialog on modern Android — storage is not
  /// even declared above API 32 — and overlapping permission
  /// requests are a known native-crash trigger. Callers must only
  /// invoke this from an explicit user tap (Grant / Rescan).
  Future<bool> requestPermissions() {
    return _permissionRequestInFlight ??= _requestPermissionsOnce()
        .whenComplete(() => _permissionRequestInFlight = null);
  }

  Future<bool> _requestPermissionsOnce() async {
    if (await checkPermissions()) return true;
    if (await permissionState() ==
        AudioPermissionState.permanentlyDenied) {
      return false;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefKeyPermissionRequested, true);
    } catch (_) {}

    bool hasPermission = false;
    try {
      // Android 13+ (API 33+): READ_MEDIA_AUDIO. On older Android
      // permission_handler maps this to the storage permission.
      final audioStatus = await Permission.audio.request();
      hasPermission = audioStatus.isGranted || audioStatus.isLimited;
    } catch (e) {
      debugPrint('AudioScannerService: permission request error: $e');
    }
    if (!hasPermission) {
      // Check-only fallback (never a second prompt).
      try {
        hasPermission = await _audioQuery.permissionsStatus();
      } catch (_) {}
    }
    // No notification/banner here: a denied request is handled by
    // the explicit-tap flow (snackbar, or Settings explanation when
    // permanently denied). An OS heads-up "Permission Required"
    // banner over Home is exactly what the user objected to.
    return hasPermission;
  }

  /// Discovers audio files across all mounted storage volumes (SD card, Internal, Downloads)
  /// that may not yet be indexed by MediaStore.
  Future<List<File>> _discoverAdditionalStorageFiles(Set<String> knownPaths) async {
    final extraFiles = <File>[];
    if (!Platform.isAndroid) return extraFiles;

    final volumeRoots = <String>{};

    // 1. Primary internal storage root
    const internalPath = '/storage/emulated/0';
    if (await Directory(internalPath).exists()) {
      volumeRoots.add(internalPath);
    }

    // 2. Discover removable SD card volumes from getExternalStorageDirectories()
    try {
      final appDirs = await getExternalStorageDirectories();
      if (appDirs != null) {
        for (final dir in appDirs) {
          final pNorm = dir.path.replaceAll('\\', '/');
          final androidIdx = pNorm.indexOf('/Android/');
          if (androidIdx != -1) {
            volumeRoots.add(pNorm.substring(0, androidIdx));
          }
        }
      }
    } catch (_) {}

    // 3. Inspect /storage directory entries for mounted SD cards (e.g. /storage/XXXX-XXXX)
    try {
      final storageDir = Directory('/storage');
      if (await storageDir.exists()) {
        final entries = storageDir.listSync(followLinks: false);
        for (final entry in entries) {
          if (entry is Directory) {
            final name = p.basename(entry.path);
            if (name != 'self' && name != 'emulated' && name != 'knox' && !name.startsWith('.')) {
              volumeRoots.add(entry.path);
            }
          }
        }
      }
    } catch (_) {}

    // Recursive crawl runs in a background isolate: listSync on the main
    // isolate was blocking the UI thread and causing ANR dialogs.
    try {
      final paths = await compute<Map<String, dynamic>, List<String>>(
        _crawlStorageIsolate,
        {
          'roots': volumeRoots.toList(),
          'knownPaths': knownPaths.toList(),
        },
      );
      for (final path in paths) {
        extraFiles.add(File(path));
        knownPaths.add(path.replaceAll('\\', '/'));
      }
    } catch (e) {
      debugPrint('AudioScannerService: storage crawl isolate failed: $e');
    }

    return extraFiles;
  }

  Future<void>? _activeScanFuture;

  /// Runs the full smart incremental audio scan.
  /// If a scan is already running, returns the existing active scan Future.
  Future<void> scan({bool isRescan = false}) {
    if (_activeScanFuture != null) {
      return _activeScanFuture!;
    }
    final future = _performScan(isRescan: isRescan).whenComplete(() {
      _activeScanFuture = null;
    });
    _activeScanFuture = future;
    return future;
  }

  /// Fast check against MediaStore to see if any new audio file exists
  /// that the last scan never saw. Runs the full [scan] only when a
  /// genuinely new file appeared — opening the app must not rescan
  /// the library every time. Manual Rescan always scans.
  Future<bool> scanIfNewSongs() async {
    if (isScanning) return false;
    final hasPerm = await checkPermissions()
        .timeout(const Duration(seconds: 5), onTimeout: () => false);
    if (!hasPerm) return false;

    try {
      final songs = await _audioQuery
          .querySongs(
            ignoreCase: true,
            orderType: OrderType.ASC_OR_SMALLER,
            sortType: null,
            uriType: UriType.EXTERNAL,
          )
          .timeout(const Duration(seconds: 15));

      final currentPaths = songs
          .map((s) => s.data.replaceAll('\\', '/'))
          .where((p) => p.isNotEmpty)
          .toSet();
      if (currentPaths.isEmpty) return false;

      final prefs = await SharedPreferences.getInstance();
      final seenList = prefs.getStringList(_prefKeySeenPaths);
      final existingMap = await AudioRepository.instance.getExistingTrackMap();
      final knownInDb = existingMap.keys
          .map((p) => p.replaceAll('\\', '/'))
          .toSet();

      if (seenList == null) {
        // First check with the fingerprint (fresh install or upgrade).
        // Record what exists now; only scan when the library was
        // never scanned and is still empty.
        await prefs.setStringList(_prefKeySeenPaths, currentPaths.toList());
        final alreadyScanned = prefs.getBool('has_scanned_library') ?? false;
        if (alreadyScanned || knownInDb.isNotEmpty) {
          debugPrint(
              'AudioScannerService: scan fingerprint recorded; skipping scan.');
          return false;
        }
      } else if (!hasUnseenPaths(seenList.toSet(), currentPaths, knownInDb)) {
        // Nothing new (deletions just refresh the fingerprint).
        if (seenList.length != currentPaths.length) {
          await prefs.setStringList(_prefKeySeenPaths, currentPaths.toList());
        }
        debugPrint('AudioScannerService: No new songs detected; skipping scan.');
        return false;
      }

      debugPrint('AudioScannerService: New songs detected; scanning.');
      await scan(isRescan: false);
      return true;
    } catch (e) {
      debugPrint('AudioScannerService: scanIfNewSongs error: $e');
      return false;
    }
  }

  Future<void> _performScan({bool isRescan = false}) async {
    // Silent background scan: never prompt from here. Every user-facing
    // caller (splash grant, home rescan, settings, search) requests
    // permission before calling scan(); prompting again here could pop a
    // dialog seconds after launch, and a hung permission channel would
    // wedge _activeScanFuture for the whole session. Check only, bounded.
    final hasPerm = await checkPermissions()
        .timeout(const Duration(seconds: 5), onTimeout: () => false);
    if (!hasPerm) {
      _updateProgress(const ScanProgress(isScanning: false, error: 'Permission denied'));
      return;
    }

    _updateProgress(const ScanProgress(isScanning: true));

    final prefs = await SharedPreferences.getInstance();

    // Check for previous interrupted scan checkpoint
    int checkpointStartIndex = 0;
    try {
      final checkpointJson = prefs.getString(_prefKeyCheckpoint);
      if (checkpointJson != null && !isRescan) {
        final Map<String, dynamic> cp = jsonDecode(checkpointJson);
        checkpointStartIndex = (cp['scannedCount'] as num?)?.toInt() ?? 0;
        debugPrint('AudioScannerService: Detected previous incomplete scan at index $checkpointStartIndex. Resuming...');
      }
    } catch (_) {
      checkpointStartIndex = 0;
    }

    try {
      // 1. Query Android MediaStore songs via OnAudioQuery
      List<SongModel> songs = [];
      try {
        // Bounded: a hung MediaStore channel must not wedge the scan (and
        // every later scan via _activeScanFuture) for the whole session.
        // On timeout songs stays empty and the deletion guard below
        // protects the existing library.
        songs = await _audioQuery
            .querySongs(
              ignoreCase: true,
              orderType: OrderType.ASC_OR_SMALLER,
              sortType: null,
              uriType: UriType.EXTERNAL,
            )
            .timeout(const Duration(seconds: 60));
      } catch (e) {
        debugPrint('AudioScannerService: querySongs returned error: $e');
        songs = [];
      }

      final activePathsOnDevice = <String>{};
      final Set<String> knownPaths = {};

      for (final s in songs) {
        if (s.data.isNotEmpty) {
          final norm = s.data.replaceAll('\\', '/');
          activePathsOnDevice.add(norm);
          knownPaths.add(norm);
        }
      }

      // 2. Discover physical storage files across all volumes (SD card + Download folder)
      // that MediaStore may not have indexed
      final additionalFiles = await _discoverAdditionalStorageFiles(knownPaths);
      for (final f in additionalFiles) {
        activePathsOnDevice.add(f.path.replaceAll('\\', '/'));
      }

      final totalDiscovered = songs.length + additionalFiles.length;
      _updateProgress(ScanProgress(
        totalCount: totalDiscovered,
        scannedCount: 0,
        isScanning: true,
      ));
      await Future<void>.delayed(Duration.zero);
      final existingTrackMap = await _repository.getExistingTrackMap();
      final excludedFolders = await _repository.getExcludedFolders();

      int scannedCount = 0;
      int musicCount = 0;
      int otherCount = 0;

      final pendingBatchCandidates = <Map<String, dynamic>>[];
      final directUpsertBatch = <Track>[];

      // Helper to flush direct (already classified/cached) tracks
      Future<void> flushDirectBatch() async {
        if (directUpsertBatch.isNotEmpty) {
          await _repository.batchUpsertTracks(List.from(directUpsertBatch), notify: false);
          directUpsertBatch.clear();
          // Yield to event loop to allow UI read queries to run without lock starvation
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      }

      // Helper to process and flush candidate batch through background isolate
      Future<void> flushIsolateBatch() async {
        if (pendingBatchCandidates.isEmpty) return;

        List<Map<String, dynamic>> classifiedMaps = [];
        try {
          classifiedMaps = await compute<List<Map<String, dynamic>>, List<Map<String, dynamic>>>(
            _classifyBatchIsolateWorker,
            List<Map<String, dynamic>>.from(pendingBatchCandidates),
          );
        } catch (e) {
          debugPrint('AudioScannerService: compute isolate batch failed, falling back inline: $e');
          // Inline fallback if isolate instantiation fails
          for (final raw in pendingBatchCandidates) {
            try {
              final track = Track(
                id: raw['id'] as int?,
                filePath: raw['filePath'] as String,
                fileName: raw['fileName'] as String,
                title: raw['title'] as String,
                artist: raw['artist'] as String,
                album: raw['album'] as String?,
                genre: raw['genre'] as String?,
                duration: raw['duration'] as int?,
                fileSize: raw['fileSize'] as int?,
                dateAdded: raw['dateAdded'] as int?,
                dateModified: raw['dateModified'] as int?,
                userOverride: (raw['userOverride'] as bool?) ?? false,
                audioCategory: AudioCategory.fromDbValue(raw['audioCategory'] as String?),
              );
              final classification = await _classifier.classify(track);
              final bool isJunk = !track.userOverride && isJunkTrack(track);
              final bool effectiveIsMusic = classification.isMusic && !isJunk;
              final effectiveCategory = (isJunk && classification.category == AudioCategory.music)
                  ? AudioCategory.recording
                  : classification.category;

              final classified = track.copyWith(
                audioCategory: effectiveCategory,
                confidence: isJunk ? 0.90 : classification.confidence,
                classificationSource: isJunk ? ClassificationSource.heuristic : classification.source,
                isMusic: effectiveIsMusic,
              );
              classifiedMaps.add(classified.toMap());
            } catch (_) {}
          }
        }

        final tracksToSave = classifiedMaps.map((m) => Track.fromMap(m)).toList();
        for (final t in tracksToSave) {
          if (t.isMusic) {
            musicCount++;
          } else {
            otherCount++;
          }
        }

        await _repository.batchUpsertTracks(tracksToSave, notify: false);
        pendingBatchCandidates.clear();
        // Yield to event loop to allow UI read queries to run without lock starvation
        await Future<void>.delayed(const Duration(milliseconds: 10));

        // Save progress checkpoint to SharedPreferences
        await prefs.setString(_prefKeyCheckpoint, jsonEncode({
          'scannedCount': scannedCount,
          'musicCount': musicCount,
          'otherCount': otherCount,
          'totalDiscovered': totalDiscovered,
          'timestamp': DateTime.now().millisecondsSinceEpoch,
        }));

        _updateProgress(ScanProgress(
          totalCount: totalDiscovered,
          scannedCount: scannedCount,
          classifiedMusicCount: musicCount,
          classifiedOtherCount: otherCount,
          isScanning: true,
        ));
      }

      // ─── Process MediaStore songs ───
      int sinceYield = 0;
      for (final song in songs) {
        // Yield regularly: the incremental (unchanged-file) path has no
        // awaits, so a large library would otherwise block the UI thread
        // for the whole loop and trigger ANR.
        if (++sinceYield >= 200) {
          sinceYield = 0;
          _updateProgress(ScanProgress(
            totalCount: totalDiscovered,
            scannedCount: scannedCount,
            classifiedMusicCount: musicCount,
            classifiedOtherCount: otherCount,
            isScanning: true,
          ));
          await Future<void>.delayed(Duration.zero);
        }
        try {
          final filePath = song.data.replaceAll('\\', '/');

          // Check if folder is excluded
          final folder = _extractFolder(filePath);
          if (excludedFolders.contains(folder)) {
            scannedCount++;
            continue;
          }

          final existing = existingTrackMap[filePath];
          final fileModified = song.dateModified;
          final fileSize = song.size;

          // INCREMENTAL CHECK:
          // If file is already in DB and unchanged, bypass re-classification
          if (existing != null &&
              existing.dateModified != null &&
              fileModified != null &&
              existing.dateModified == fileModified &&
              existing.fileSize == fileSize) {
            if (existing.isMusic && !existing.userOverride && isJunkTrack(existing)) {
              final corrected = existing.copyWith(
                isMusic: false,
                audioCategory: AudioCategory.recording,
                classificationSource: ClassificationSource.heuristic,
              );
              directUpsertBatch.add(corrected);
              otherCount++;
            } else {
              if (existing.isMusic) {
                musicCount++;
              } else {
                otherCount++;
              }
            }
            scannedCount++;

            if (directUpsertBatch.length >= _batchSize) {
              await flushDirectBatch();
            }
            continue;
          }

          // Queue candidate for isolate batch classification
          pendingBatchCandidates.add({
            'id': song.id,
            'filePath': filePath,
            'fileName': song.displayName,
            'title': song.title.isNotEmpty
                ? song.title
                : (song.displayNameWOExt.isNotEmpty ? song.displayNameWOExt : 'Unknown Title'),
            'artist': (song.artist != null && song.artist!.isNotEmpty) ? song.artist! : 'Unknown Artist',
            'album': song.album,
            'genre': song.genre,
            'duration': song.duration,
            'fileSize': song.size,
            'dateAdded': song.dateAdded,
            'dateModified': song.dateModified,
            'userOverride': existing?.userOverride ?? false,
            'audioCategory': existing?.userOverride == true ? existing!.audioCategory.dbValue : null,
            'isFavorite': existing?.isFavorite ?? false,
            'playCount': existing?.playCount ?? 0,
            'lastPlayed': existing?.lastPlayed?.millisecondsSinceEpoch,
          });

          scannedCount++;

          if (pendingBatchCandidates.length >= _batchSize) {
            await flushDirectBatch();
            await flushIsolateBatch();
          }
        } catch (e) {
          debugPrint('AudioScanner: Error queueing MediaStore song ${song.data}: $e');
          scannedCount++;
        }
      }

      // ─── Process additional physical files (SD card, Download folder) ───
      // Pre-stat in parallel chunks; one awaited stat() per file made the
      // scan crawl on slow storage.
      final statByPath = <String, FileStat>{};
      for (int i = 0; i < additionalFiles.length; i += 64) {
        final chunk = additionalFiles.skip(i).take(64).toList();
        final stats = await Future.wait(
          chunk.map((f) => f.stat().then<FileStat?>((v) => v).catchError((_) => null)),
        );
        for (int j = 0; j < chunk.length; j++) {
          final st = stats[j];
          if (st != null) statByPath[chunk[j].path] = st;
        }
        await Future<void>.delayed(Duration.zero);
      }
      sinceYield = 0;
      for (final file in additionalFiles) {
        if (++sinceYield >= 200) {
          sinceYield = 0;
          await Future<void>.delayed(Duration.zero);
        }
        try {
          final filePath = file.path.replaceAll('\\', '/');

          final folder = _extractFolder(filePath);
          if (excludedFolders.contains(folder)) {
            scannedCount++;
            continue;
          }

          final stat = statByPath[file.path] ?? await file.stat();
          final fileSize = stat.size;
          final dateModified = stat.modified.millisecondsSinceEpoch;
          final fileName = p.basename(filePath);
          final title = p.basenameWithoutExtension(filePath);

          final existing = existingTrackMap[filePath];
          if (existing != null &&
              existing.fileSize == fileSize &&
              existing.dateModified != null &&
              (existing.dateModified! - dateModified).abs() < 5000) {
            if (existing.isMusic) {
              musicCount++;
            } else {
              otherCount++;
            }
            scannedCount++;
            continue;
          }

          pendingBatchCandidates.add({
            'id': null,
            'filePath': filePath,
            'fileName': fileName,
            'title': title.isNotEmpty ? title : 'Unknown Title',
            'artist': 'Unknown Artist',
            'album': null,
            'genre': null,
            'duration': null,
            'fileSize': fileSize,
            'dateAdded': stat.changed.millisecondsSinceEpoch,
            'dateModified': dateModified,
            'userOverride': existing?.userOverride ?? false,
            'audioCategory': existing?.userOverride == true ? existing!.audioCategory.dbValue : null,
            'isFavorite': existing?.isFavorite ?? false,
            'playCount': existing?.playCount ?? 0,
            'lastPlayed': existing?.lastPlayed?.millisecondsSinceEpoch,
          });

          scannedCount++;

          if (pendingBatchCandidates.length >= _batchSize) {
            await flushDirectBatch();
            await flushIsolateBatch();
          }
        } catch (e) {
          debugPrint('AudioScanner: Error queueing physical file ${file.path}: $e');
          scannedCount++;
        }
      }

      // Flush any remaining tracks
      await flushDirectBatch();
      await flushIsolateBatch();

      // Clean up deleted files from database.
      // SAFETY: if MediaStore returned nothing (permission hiccup / empty
      // query), never wipe the existing library — that made scans look
      // like they deleted everything.
      final deletedPaths = (songs.isEmpty || totalDiscovered == 0)
          ? <String>[]
          : existingTrackMap.keys.where((p) => !activePathsOnDevice.contains(p)).toList();
      if (songs.isEmpty && existingTrackMap.isNotEmpty) {
        debugPrint('AudioScannerService: MediaStore returned 0 songs; skipping deletion cleanup to protect library.');
      }
      if (deletedPaths.isNotEmpty) {
        await _repository.batchDeleteByPaths(deletedPaths);
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      // Clear checkpoint on successful completion
      await prefs.remove(_prefKeyCheckpoint);
      // Fingerprint everything this scan saw (including excluded /
      // non-music files) so the next launch does not rescan.
      if (activePathsOnDevice.isNotEmpty) {
        await prefs.setStringList(
            _prefKeySeenPaths, activePathsOnDevice.toList());
      }
      await prefs.setBool('has_scanned_library', true);

      // Single UI notification when scan completes to prevent query churn
      _repository.notifyListeners();

      _updateProgress(ScanProgress(
        totalCount: totalDiscovered,
        scannedCount: scannedCount,
        classifiedMusicCount: musicCount,
        classifiedOtherCount: otherCount,
        isScanning: false,
      ));

      NotificationService.instance.add(
        'Library Scan Complete',
        'Discovered $totalDiscovered files across all storage: $musicCount Music, $otherCount Other.',
        type: 'system',
      );
    } catch (e) {
      debugPrint('AudioScannerService: Scan error: $e');
      _updateProgress(ScanProgress(isScanning: false, error: e.toString()));
    }
  }

  DateTime _lastProgressEmit = DateTime.fromMillisecondsSinceEpoch(0);

  void _updateProgress(ScanProgress progress) {
    _currentProgress = progress;
    // Silent background scan: throttle intermediate progress to max
    // 2 emits/sec so listeners never cause rebuild storms / UI lag.
    // Start, finish and error states always emit immediately.
    final isIntermediate = progress.isScanning && progress.scannedCount > 0;
    final now = DateTime.now();
    if (isIntermediate &&
        now.difference(_lastProgressEmit) <
            const Duration(milliseconds: 500)) {
      return;
    }
    _lastProgressEmit = now;
    _progressController.add(progress);
    notifyListeners();
  }

  String _extractFolder(String? path) {
    if (path == null || path.isEmpty) return '';
    final normalized = path.replaceAll('\\', '/');
    final parts = normalized.split('/');
    if (parts.length > 1) {
      return parts.sublist(0, parts.length - 1).join('/');
    }
    return '';
  }

  @override
  void dispose() {
    _progressController.close();
    super.dispose();
  }
}
