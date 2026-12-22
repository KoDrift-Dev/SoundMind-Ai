// audio_permission_flow.dart
//
// Re-request flow for the audio/files permission. Denying once must
// not dead-end the library: the next explicit Grant/Rescan tap
// explains why access is needed and asks Android again. If Android
// will no longer prompt (permanently denied), the user is offered
// App Settings instead, and returning from Settings re-checks.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../services/audio_scanner_service.dart';

/// Ensures audio permission for an explicit user action (Grant
/// Access, Rescan, splash Grant). Returns true when granted.
///
/// The Grant/Rescan tap goes straight to the Android system prompt
/// (READ_MEDIA_AUDIO) — no rationale dialog and no notification in
/// between. [explainFirst] exists only for callers that explicitly
/// want the rationale dialog first. Settings is offered only when
/// Android has permanently locked the prompt.
bool _permissionFlowActive = false;

Future<bool> ensureAudioPermission(
  BuildContext context, {
  bool explainFirst = false,
}) async {
  // One flow at a time: a second tap / stray caller while a dialog
  // or system prompt is up must not stack another dialog (stacked
  // permission dialogs are a crash trigger on some OEM builds).
  if (_permissionFlowActive) return false;
  _permissionFlowActive = true;
  try {
    return await _ensureAudioPermission(context,
        explainFirst: explainFirst);
  } catch (e) {
    debugPrint('ensureAudioPermission error: $e');
    return false;
  } finally {
    _permissionFlowActive = false;
  }
}

Future<bool> _ensureAudioPermission(
  BuildContext context, {
  bool explainFirst = false,
}) async {
  final scanner = AudioScannerService.instance;
  if (await scanner.checkPermissions()) return true;
  if (!context.mounted) return false;

  var state = await scanner.permissionState();
  if (!context.mounted) return false;
  if (state == AudioPermissionState.permanentlyDenied ||
      state == AudioPermissionState.restricted) {
    return _settingsFallback(context, scanner);
  }

  if (explainFirst) {
    if (!context.mounted) return false;
    final proceed = await _showExplainDialog(context);
    if (proceed != true || !context.mounted) return false;
  }

  final granted = await scanner.requestPermissions();
  if (granted) return true;
  if (!context.mounted) return false;

  // Denied again. If Android has now locked the prompt, offer
  // Settings; if it can still prompt, say so plainly — the next
  // Grant tap will ask again, this is not a dead end.
  state = await scanner.permissionState();
  if (!context.mounted) return false;
  if (state == AudioPermissionState.permanentlyDenied ||
      state == AudioPermissionState.restricted) {
    return _settingsFallback(context, scanner);
  }
  ScaffoldMessenger.of(context).showSnackBar(
    const SnackBar(
      content: Text(
          'Permission denied. Tap Grant Access anytime to allow your local songs.'),
    ),
  );
  return false;
}

Future<bool?> _showExplainDialog(BuildContext context) {
  return showDialog<bool>(
    context: context,
    useRootNavigator: true,
    builder: (ctx) => AlertDialog(
      title: const Text('Allow access to your music?'),
      content: const Text(
        'SoundMind needs audio access to find and play the songs '
        'stored on your phone. Your files stay on your device — '
        'nothing is uploaded.\n\n'
        'Without it, only online music will work.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('Not now'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('Allow'),
        ),
      ],
    ),
  );
}

/// Android will not show the prompt again: explain and offer App
/// Settings. After returning from Settings, re-check once so a
/// grant there takes effect immediately.
Future<bool> _settingsFallback(
  BuildContext context,
  AudioScannerService scanner,
) async {
  if (!context.mounted) return false;
  final openSettings = await showDialog<bool>(
    context: context,
    useRootNavigator: true,
    builder: (ctx) => AlertDialog(
      title: const Text('Permission blocked'),
      content: const Text(
        'Audio access was denied, so Android will not ask again '
        'inside the app.\n\n'
        'Open Settings → Permissions → Music and audio, allow it, '
        'then come back — your local songs will load.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('Not now'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('Open Settings'),
        ),
      ],
    ),
  );
  if (openSettings != true) return false;

  final resumed = Completer<void>();
  final observer = _ResumeObserver(() {
    if (!resumed.isCompleted) resumed.complete();
  });
  WidgetsBinding.instance.addObserver(observer);
  try {
    await openAppSettings();
    // Wait until the user comes back from Settings (bounded, so a
    // settings screen that never backgrounds us cannot hang here).
    await resumed.future.timeout(const Duration(minutes: 5),
        onTimeout: () {});
  } finally {
    WidgetsBinding.instance.removeObserver(observer);
  }
  return scanner.checkPermissions();
}

class _ResumeObserver extends WidgetsBindingObserver {
  _ResumeObserver(this.onResumed);
  final void Function() onResumed;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) onResumed();
  }
}
