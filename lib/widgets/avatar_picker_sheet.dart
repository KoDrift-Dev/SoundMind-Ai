import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../core/constants/app_typography.dart';
import '../core/widgets/user_avatar.dart';
import '../services/user_preferences_service.dart';
import 'premium_pill.dart';

/// Premium avatar picker: gradient deep-glass sheet, current-avatar
/// preview, 20 preset avatars and a real system photo picker for
/// storage photos (scoped-storage safe — direct folder scanning does
/// not work on modern Android, which is why the old button found
/// nothing). The picked photo is copied into app storage so the
/// avatar survives cache clears and gallery deletions.
class AvatarPickerSheet extends StatefulWidget {
  final Color accentColor;

  const AvatarPickerSheet({super.key, required this.accentColor});

  static Future<void> show(BuildContext context,
      {required Color accentColor}) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      enableDrag: true,
      isDismissible: true,
      // Own premium handle below; the theme handle on top of it was
      // the double-line in the old popup.
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      builder: (ctx) => AvatarPickerSheet(accentColor: accentColor),
    );
  }

  @override
  State<AvatarPickerSheet> createState() => _AvatarPickerSheetState();
}

class _AvatarPickerSheetState extends State<AvatarPickerSheet> {
  bool _picking = false;

  Future<void> _pickFromStorage() async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final picked = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 1024,
        maxHeight: 1024,
        imageQuality: 92,
      );
      if (picked == null) return; // user cancelled — stay on sheet
      // Copy into app documents: the picker hands back a cache path
      // that Android may purge, which would blank the avatar later.
      final docs = await getApplicationDocumentsDirectory();
      final ext = picked.path.contains('.')
          ? picked.path.split('.').last.toLowerCase()
          : 'jpg';
      final dest = File('${docs.path}/soundmind_avatar.$ext');
      await File(picked.path).copy(dest.path);
      await UserPreferencesService.instance.setFileAvatar(dest.path);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Photo select nahi ho saki, dobara try karo.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = widget.accentColor;
    final prefs = UserPreferencesService.instance;
    final currentType = prefs.avatarType;
    final currentValue = prefs.avatarValue;
    final currentConfig = resolveAvatarConfig(currentValue);
    final primaryText = isDark ? Colors.white : const Color(0xFF171233);
    final secondaryText =
        isDark ? const Color(0xFFB9B2D9) : const Color(0xFF5B5480);

    return SafeArea(
      top: false,
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.88,
        ),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: isDark
                ? const [
                    Color(0xFF1E1745),
                    Color(0xFF120E2B),
                    Color(0xFF0A0819),
                  ]
                : const [
                    Color(0xFFFFFFFF),
                    Color(0xFFF3F0FE),
                    Color(0xFFE9E3FB),
                  ],
          ),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
          border: Border(
            top: BorderSide(color: accent.withValues(alpha: 0.35), width: 1),
          ),
          boxShadow: [
            BoxShadow(
              color: accent.withValues(alpha: isDark ? 0.35 : 0.22),
              blurRadius: 28,
              offset: const Offset(0, -6),
            ),
          ],
        ),
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 44,
                height: 5,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      accent.withValues(alpha: 0.55),
                      const Color(0xFFEC4899).withValues(alpha: 0.55),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: PremiumPill.decoration(
                    selected: true,
                    isDark: isDark,
                    accentColor: accent,
                    radius: 14,
                  ),
                  child: const Icon(Icons.face_rounded,
                      color: Colors.white, size: 22),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Choose Your Avatar',
                        style: TextStyle(
                          fontFamily: AppTypography.uiFont,
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.3,
                          color: primaryText,
                        ),
                      ),
                      Text(
                        currentType == 'file'
                            ? 'Current: your photo'
                            : 'Current: ${currentConfig.label}',
                        style: TextStyle(
                          fontFamily: AppTypography.uiFont,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: secondaryText,
                        ),
                      ),
                    ],
                  ),
                ),
                UserAvatar(size: 46, isDark: isDark),
              ],
            ),
            const SizedBox(height: 16),
            Flexible(
              child: GridView.builder(
                shrinkWrap: true,
                physics: const BouncingScrollPhysics(),
                gridDelegate:
                    const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 4,
                  mainAxisSpacing: 14,
                  crossAxisSpacing: 12,
                  childAspectRatio: 0.78,
                ),
                itemCount: kMusicAvatarPresets.length,
                itemBuilder: (context, index) {
                  final preset = kMusicAvatarPresets[index];
                  final isSelected = currentType == 'preset' &&
                      currentConfig.id == preset.id;
                  return GestureDetector(
                    onTap: () async {
                      HapticFeedback.selectionClick();
                      await prefs.setPresetAvatar(preset.id);
                      if (context.mounted) Navigator.pop(context);
                    },
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOutCubic,
                          width: 62,
                          height: 62,
                          padding: const EdgeInsets.all(2.5),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: isSelected
                                ? LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: [
                                      preset.gradientColors.first,
                                      preset.gradientColors.last,
                                      const Color(0xFFEC4899),
                                    ],
                                  )
                                : null,
                            color: isSelected
                                ? null
                                : (isDark
                                    ? Colors.white.withValues(alpha: 0.10)
                                    : Colors.black.withValues(alpha: 0.08)),
                            boxShadow: isSelected
                                ? [
                                    BoxShadow(
                                      color: preset.gradientColors.last
                                          .withValues(alpha: 0.55),
                                      blurRadius: 16,
                                      offset: const Offset(0, 4),
                                    ),
                                  ]
                                : null,
                          ),
                          child: Stack(
                            children: [
                              Container(
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  gradient: RadialGradient(
                                    colors: isDark
                                        ? const [
                                            Color(0xFF241B4D),
                                            Color(0xFF0D0A21),
                                          ]
                                        : const [
                                            Color(0xFF3B2E6E),
                                            Color(0xFF171233),
                                          ],
                                    center: Alignment.topCenter,
                                    radius: 0.95,
                                  ),
                                ),
                                child: ClipOval(
                                  child: MusicAvatar.fromConfig(preset,
                                      size: 57),
                                ),
                              ),
                              if (isSelected)
                                Positioned(
                                  right: 0,
                                  bottom: 0,
                                  child: Container(
                                    padding: const EdgeInsets.all(3),
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        colors: [
                                          accent,
                                          const Color(0xFFEC4899),
                                        ],
                                      ),
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: isDark
                                            ? const Color(0xFF120E2B)
                                            : Colors.white,
                                        width: 1.6,
                                      ),
                                    ),
                                    child: const Icon(Icons.check_rounded,
                                        size: 11, color: Colors.white),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          preset.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontFamily: AppTypography.uiFont,
                            fontSize: 10.5,
                            fontWeight:
                                isSelected ? FontWeight.w800 : FontWeight.w600,
                            color: isSelected ? accent : secondaryText,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              height: 52,
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: _picking ? null : _pickFromStorage,
                  borderRadius: BorderRadius.circular(999),
                  child: Ink(
                    decoration: PremiumPill.decoration(
                      selected: true,
                      isDark: isDark,
                      accentColor: accent,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (_picking)
                          const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: Colors.white,
                            ),
                          )
                        else
                          const Icon(Icons.photo_library_rounded,
                              size: 19, color: Colors.white),
                        const SizedBox(width: 9),
                        Text(
                          _picking
                              ? 'Opening gallery…'
                              : 'Select Photo from Storage',
                          style: const TextStyle(
                            fontFamily: AppTypography.uiFont,
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
