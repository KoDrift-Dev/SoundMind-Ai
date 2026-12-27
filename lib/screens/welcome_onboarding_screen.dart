import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/constants/app_colors.dart';
import '../core/constants/app_radius.dart';
import '../core/constants/app_typography.dart';
import '../core/theme/online_theme.dart';
import '../core/widgets/ambient_background.dart';
import '../core/widgets/section_header.dart';
import '../core/widgets/themed_icon.dart';
import '../services/taste_profile_service.dart';
import '../services/user_preferences_service.dart';
import '../widgets/genre_selector_grid.dart';
import '../widgets/premium_pill.dart';
import 'main_navigation.dart';

/// One-page premium onboarding (27 Dec): name, theme and genres all on
/// a single scrollable page — no separate step pages any more. The
/// background is the same deep ambient world as Home/Search/Library
/// (faint artwork so its headline text never mixes with the form),
/// and picking Abyss/Frost re-skins the whole page live.
class WelcomeOnboardingScreen extends StatefulWidget {
  const WelcomeOnboardingScreen({super.key});

  @override
  State<WelcomeOnboardingScreen> createState() =>
      _WelcomeOnboardingScreenState();
}

class _WelcomeOnboardingScreenState extends State<WelcomeOnboardingScreen> {
  bool _isDarkTheme = true; // Default: Dark Mode (Abyss)
  bool _isSaving = false;
  final TextEditingController _nameController = TextEditingController();
  final Set<String> _selectedGenres = {};
  Set<String> _savedGenres = {};

  static const List<String> _nameSuggestions = [
    'Audiophile',
    'Vibe Master',
    'Maestro',
    'Sonic',
  ];

  @override
  void initState() {
    super.initState();
    final prefs = UserPreferencesService.instance;
    _isDarkTheme = prefs.isDarkTheme;
    final savedName = prefs.userName;
    if (savedName.isNotEmpty && savedName != 'Music Lover') {
      _nameController.text = savedName;
    }
    // Replay from Settings shows the current picks, not a blank form.
    _savedGenres = prefs.getPreferredGenres().toSet();
    _selectedGenres.addAll(
      _savedGenres.where(GenreSelectorGrid.eligibleGenres.contains),
    );
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  int get _genreCount => _selectedGenres.length;

  /// 0 genres = universal mix (valid), 3+ = personalised (valid).
  /// 1–2 is neither, so the CTA waits for one more pick or a clear.
  bool get _canContinue => _genreCount == 0 || _genreCount >= 3;

  Future<void> _completeOnboarding() async {
    if (_isSaving || !_canContinue) return;
    HapticFeedback.mediumImpact();
    setState(() => _isSaving = true);

    final prefs = UserPreferencesService.instance;
    final name = _nameController.text.trim();
    if (name.isNotEmpty) {
      await prefs.setUserName(name);
    }
    await prefs.setTheme(_isDarkTheme);
    await prefs.setPreferredGenres(_selectedGenres.toList());
    await prefs.setGenreOnboardingCompleted(true);
    await prefs.setOnboardingCompleted(true);
    // Seed the taste profile only when the picks actually changed —
    // replaying the intro must not double-weight the same genres.
    // No genres = universal feed, seeds nothing.
    final changed =
        _selectedGenres.length != _savedGenres.length ||
        !_selectedGenres.containsAll(_savedGenres);
    if (changed && _selectedGenres.isNotEmpty) {
      await TasteProfileService.instance.seedGenres(_selectedGenres.toList());
    }

    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 700),
        pageBuilder: (context, animation, secondaryAnimation) =>
            MainNavigation(key: MainNavigation.navKey),
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          return FadeTransition(
            opacity: CurvedAnimation(
              parent: animation,
              curve: Curves.easeOutCubic,
            ),
            child: child,
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = _isDarkTheme;
    final accent = OnlineTheme.accent(isDark);
    final primary = isDark ? Colors.white : const Color(0xFF0F172A);
    final secondary = isDark
        ? Colors.white.withValues(alpha: 0.70)
        : const Color(0xFF334155).withValues(alpha: 0.85);

    // Theme override so nested premium widgets (section icon tiles,
    // themed logo) follow the Abyss/Frost pick live, before saving.
    return Theme(
      data: Theme.of(
        context,
      ).copyWith(brightness: isDark ? Brightness.dark : Brightness.light),
      child: Scaffold(
        backgroundColor: isDark ? AppColors.abyssBase : const Color(0xFFF1F5F9),
        body: AmbientBackground(
          isThemeOne: isDark,
          faintArtwork: true,
          child: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildHeader(isDark, accent, primary, secondary),
                      const SizedBox(height: 26),
                      _buildSectionCard(
                        isDark: isDark,
                        step: '01',
                        icon: Icons.badge_outlined,
                        accent: accent,
                        title: 'What should we call you?',
                        subtitle: 'Your name shows across SoundMind.',
                        primary: primary,
                        secondary: secondary,
                        child: _buildNameField(
                          isDark,
                          accent,
                          primary,
                          secondary,
                        ),
                      ),
                      const SizedBox(height: 16),
                      _buildSectionCard(
                        isDark: isDark,
                        step: '02',
                        icon: Icons.palette_outlined,
                        accent: accent,
                        title: 'Choose your vibe',
                        subtitle: 'Watch the whole page adapt instantly.',
                        primary: primary,
                        secondary: secondary,
                        child: _buildThemePicker(
                          isDark,
                          accent,
                          primary,
                          secondary,
                        ),
                      ),
                      const SizedBox(height: 16),
                      _buildSectionCard(
                        isDark: isDark,
                        step: '03',
                        icon: Icons.library_music_outlined,
                        accent: accent,
                        title: 'What do you love listening to?',
                        subtitle:
                            'Pick at least 3 — or none for a universal mix.',
                        primary: primary,
                        secondary: secondary,
                        trailing: _genreCount > 0
                            ? PremiumPill(
                                label: '$_genreCount selected',
                                selected: true,
                                isDark: isDark,
                                accentColor: accent,
                                showCheck: true,
                                height: 32,
                                fontSize: 12,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                              )
                            : null,
                        child: GenreSelectorGrid(
                          selectedGenres: _selectedGenres,
                          onGenreToggled: (genre) {
                            setState(() {
                              if (!_selectedGenres.remove(genre)) {
                                _selectedGenres.add(genre);
                              }
                            });
                          },
                          isDark: isDark,
                          accentColor: accent,
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          padding: EdgeInsets.zero,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              _buildBottomBar(isDark, accent, primary, secondary),
            ],
          ),
        ),
      ),
    );
  }

  // ── Header: logo badge + eyebrow + gradient headline ────────────────
  Widget _buildHeader(
    bool isDark,
    Color accent,
    Color primary,
    Color secondary,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 44,
              height: 44,
              padding: const EdgeInsets.all(7),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: isDark
                      ? const [Color(0xFF241447), Color(0xFF120B2E)]
                      : const [Colors.white, Color(0xFFE9E4FB)],
                ),
                border: Border.all(
                  color: AppColors.lavender.withValues(
                    alpha: isDark ? 0.35 : 0.45,
                  ),
                ),
                boxShadow: [
                  BoxShadow(
                    color: accent.withValues(alpha: isDark ? 0.35 : 0.18),
                    blurRadius: 14,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: const ThemedIcon(size: 28, showBorder: false),
            ),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'SOUNDMIND',
                  style: TextStyle(
                    fontFamily: AppTypography.uiFont,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 2.6,
                    color: isDark ? AppColors.lavender : AppColors.frostAccent,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Set up in one go',
                  style: TextStyle(
                    fontFamily: AppTypography.uiFont,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: secondary,
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 22),
        RichText(
          text: TextSpan(
            style: TextStyle(
              fontFamily: AppTypography.displayFont,
              fontSize: 36,
              fontWeight: FontWeight.w900,
              height: 1.12,
              letterSpacing: -0.5,
              color: primary,
            ),
            children: const [
              TextSpan(text: 'Feel Every '),
              TextSpan(
                text: 'Beat.',
                style: TextStyle(color: AppColors.lavender),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Name, theme and your music taste — everything on this one page.',
          style: TextStyle(
            fontFamily: AppTypography.uiFont,
            fontSize: 14,
            height: 1.45,
            color: secondary,
          ),
        ),
      ],
    );
  }

  // ── Premium deep-glass section card ─────────────────────────────────
  Widget _buildSectionCard({
    required bool isDark,
    required String step,
    required IconData icon,
    required Color accent,
    required String title,
    required String subtitle,
    required Color primary,
    required Color secondary,
    required Widget child,
    Widget? trailing,
  }) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: isDark
              ? const [Color(0xFF1D1738), Color(0xFF120E26), Color(0xFF0B0A1C)]
              : const [Color(0xFFFFFFFF), Color(0xFFF4F1FD), Color(0xFFE9E3F9)],
        ),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: AppColors.lavender.withValues(alpha: isDark ? 0.20 : 0.30),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.07),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PremiumSectionIcon(icon: icon, accentColor: accent, size: 38),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'STEP $step',
                      style: TextStyle(
                        fontFamily: AppTypography.uiFont,
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 2.2,
                        color: isDark
                            ? AppColors.lavender
                            : AppColors.frostAccent,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      title,
                      style: TextStyle(
                        fontFamily: AppTypography.uiFont,
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                        color: primary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontFamily: AppTypography.uiFont,
                        fontSize: 12.5,
                        height: 1.35,
                        color: secondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: 8), trailing],
            ],
          ),
          const SizedBox(height: 16),
          child,
        ],
      ),
    );
  }

  // ── 01 Name ──────────────────────────────────────────────────────────
  Widget _buildNameField(
    bool isDark,
    Color accent,
    Color primary,
    Color secondary,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          decoration: PremiumPill.decoration(
            selected: false,
            isDark: isDark,
            accentColor: accent,
            radius: 18,
          ),
          child: TextField(
            controller: _nameController,
            textInputAction: TextInputAction.done,
            style: TextStyle(
              fontFamily: AppTypography.uiFont,
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: primary,
            ),
            decoration: InputDecoration(
              hintText: 'e.g. Audiophile',
              hintStyle: TextStyle(
                fontFamily: AppTypography.uiFont,
                color: secondary.withValues(alpha: 0.55),
                fontSize: 15,
              ),
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 4,
                vertical: 15,
              ),
              prefixIcon: Icon(
                Icons.person_outline_rounded,
                color: accent,
                size: 21,
              ),
              suffixIcon: _nameController.text.isNotEmpty
                  ? IconButton(
                      icon: Icon(
                        Icons.close_rounded,
                        color: secondary,
                        size: 18,
                      ),
                      onPressed: () => setState(_nameController.clear),
                    )
                  : null,
            ),
            onChanged: (_) => setState(() {}),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: _nameSuggestions.map((suggestion) {
            final selected = _nameController.text == suggestion;
            return PremiumPill(
              label: suggestion,
              selected: selected,
              isDark: isDark,
              accentColor: accent,
              showCheck: selected,
              height: 34,
              fontSize: 12.5,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              onTap: () {
                HapticFeedback.selectionClick();
                setState(() => _nameController.text = suggestion);
              },
            );
          }).toList(),
        ),
      ],
    );
  }

  // ── 02 Theme: Abyss / Frost side by side with mini previews ─────────
  Widget _buildThemePicker(
    bool isDark,
    Color accent,
    Color primary,
    Color secondary,
  ) {
    return Row(
      children: [
        Expanded(
          child: _buildThemeCard(
            isDark: isDark,
            accent: accent,
            primary: primary,
            secondary: secondary,
            title: 'Abyss',
            subtitle: 'Deep dark',
            icon: Icons.nightlight_round,
            selected: _isDarkTheme,
            previewColors: AppColors.darkBgGradient,
            previewAccent: AppColors.abyssAccentSoft,
            onTap: () => _pickTheme(true),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _buildThemeCard(
            isDark: isDark,
            accent: accent,
            primary: primary,
            secondary: secondary,
            title: 'Frost',
            subtitle: 'Clean light',
            icon: Icons.wb_sunny_rounded,
            selected: !_isDarkTheme,
            previewColors: AppColors.lightBgGradient,
            previewAccent: AppColors.frostAccent,
            onTap: () => _pickTheme(false),
          ),
        ),
      ],
    );
  }

  void _pickTheme(bool dark) {
    if (_isDarkTheme == dark) return;
    HapticFeedback.selectionClick();
    setState(() => _isDarkTheme = dark);
  }

  Widget _buildThemeCard({
    required bool isDark,
    required Color accent,
    required Color primary,
    required Color secondary,
    required String title,
    required String subtitle,
    required IconData icon,
    required bool selected,
    required List<Color> previewColors,
    required Color previewAccent,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.all(12),
        decoration: PremiumPill.decoration(
          selected: selected,
          isDark: isDark,
          accentColor: accent,
          radius: 20,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Mini phone preview in that theme's own colours.
            Container(
              height: 64,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: previewColors,
                ),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
              ),
              child: Stack(
                children: [
                  Positioned(
                    left: 10,
                    top: 10,
                    child: Container(
                      width: 26,
                      height: 6,
                      decoration: BoxDecoration(
                        color: previewAccent,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 10,
                    top: 22,
                    right: 26,
                    child: Container(
                      height: 5,
                      decoration: BoxDecoration(
                        color: previewAccent.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 10,
                    bottom: 10,
                    child: Row(
                      children: List.generate(
                        5,
                        (i) => Container(
                          width: 4,
                          height: 6.0 + (i % 3) * 5,
                          margin: const EdgeInsets.only(right: 3),
                          decoration: BoxDecoration(
                            color: previewAccent.withValues(
                              alpha: 0.55 + i * 0.09,
                            ),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (selected)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: Container(
                        width: 20,
                        height: 20,
                        decoration: const BoxDecoration(
                          color: Colors.white,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.check_rounded,
                          size: 14,
                          color: accent,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Icon(
                  icon,
                  size: 18,
                  color: selected ? Colors.white : secondary,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontFamily: AppTypography.uiFont,
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: selected ? Colors.white : primary,
                        ),
                      ),
                      Text(
                        subtitle,
                        style: TextStyle(
                          fontFamily: AppTypography.uiFont,
                          fontSize: 11.5,
                          color: selected
                              ? Colors.white.withValues(alpha: 0.85)
                              : secondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ── Sticky bottom CTA ────────────────────────────────────────────────
  Widget _buildBottomBar(
    bool isDark,
    Color accent,
    Color primary,
    Color secondary,
  ) {
    final helper = _genreCount == 0
        ? 'No genres picked — universal Bollywood + Pakistani mix'
        : _canContinue
        ? '$_genreCount genres — your feed will follow your taste'
        : 'Pick ${3 - _genreCount} more, or clear for universal mix';

    return Container(
      padding: EdgeInsets.fromLTRB(
        20,
        12,
        20,
        12 + MediaQuery.of(context).padding.bottom,
      ),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: isDark
              ? [
                  const Color(0xFF0B0718).withValues(alpha: 0.55),
                  const Color(0xFF07040F).withValues(alpha: 0.92),
                ]
              : [
                  Colors.white.withValues(alpha: 0.55),
                  const Color(0xFFF5F3FF).withValues(alpha: 0.94),
                ],
        ),
        border: Border(
          top: BorderSide(
            color: AppColors.lavender.withValues(alpha: isDark ? 0.16 : 0.28),
          ),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                _canContinue
                    ? Icons.check_circle_rounded
                    : Icons.info_outline_rounded,
                size: 15,
                color: _canContinue ? accent : secondary,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  helper,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: AppTypography.uiFont,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: _canContinue ? primary : secondary,
                  ),
                ),
              ),
              if (_genreCount > 0 && !_canContinue) ...[
                const SizedBox(width: 8),
                GestureDetector(
                  onTap: () => setState(_selectedGenres.clear),
                  child: Text(
                    'Clear',
                    style: TextStyle(
                      fontFamily: AppTypography.uiFont,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: accent,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          AnimatedOpacity(
            duration: const Duration(milliseconds: 200),
            opacity: _canContinue ? 1 : 0.45,
            child: Container(
              width: double.infinity,
              height: 56,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppRadius.full),
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: AppColors.primaryGradient,
                ),
                boxShadow: [
                  BoxShadow(
                    color: accent.withValues(alpha: isDark ? 0.45 : 0.30),
                    blurRadius: 20,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(AppRadius.full),
                  onTap: _canContinue ? _completeOnboarding : null,
                  splashColor: Colors.white.withValues(alpha: 0.2),
                  highlightColor: Colors.white.withValues(alpha: 0.1),
                  child: Center(
                    child: _isSaving
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                "Let's Get Started",
                                style: TextStyle(
                                  fontFamily: AppTypography.uiFont,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.3,
                                  color: Colors.white,
                                ),
                              ),
                              SizedBox(width: 8),
                              Icon(
                                Icons.rocket_launch_rounded,
                                color: Colors.white,
                                size: 20,
                              ),
                            ],
                          ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
