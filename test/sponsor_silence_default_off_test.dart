import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:soundmindai/services/user_preferences_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('SponsorBlock and Skip Silence are forced off once on existing '
      'installs, then manual choice is respected', () async {
    // Existing install where both ended up enabled (SponsorBlock used to
    // default ON and cut into the music).
    SharedPreferences.setMockInitialValues({
      'sm_sponsorblock_enabled': true,
      'sm_skip_silence_enabled': true,
    });

    final prefs = UserPreferencesService.instance;
    await prefs.init();
    expect(prefs.sponsorBlockEnabled, isFalse);
    expect(prefs.skipSilenceEnabled, isFalse);

    // User turns one back on manually: it must stay on after re-init.
    await prefs.setSponsorBlockEnabled(true);
    await prefs.init();
    expect(prefs.sponsorBlockEnabled, isTrue);
    expect(prefs.skipSilenceEnabled, isFalse);
  });
}
