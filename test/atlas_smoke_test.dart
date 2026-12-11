import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:private_agent/services/airspace_radar_service.dart';
import 'package:private_agent/services/phone_atlas_service.dart';
import 'package:private_agent/services/sentinel_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('Settings Atlas ranks exact settings first', () {
    final atlas = PhoneAtlasService.instance;
    expect(atlas.searchSettings('wifi').first.key, 'wifi');
    expect(atlas.searchSettings('hotspot').first.key, 'hotspot');
    expect(atlas.searchSettings('battery saver').first.key, 'battery_saver');
    expect(atlas.searchSettings('keyboard').first.key, 'keyboard');
    expect(atlas.searchSettings('zzzz').isEmpty, isTrue);
  });

  test('Airspace radar never invents flights without a location', () async {
    final radar = AirspaceRadarService.instance;
    final flights = await radar.scanAirspace();
    expect(flights, isEmpty);
    expect(radar.radarError, isNotNull);
  });

  test('SENTINEL finds phishing links and clears real domains', () async {
    final sentinel = SentinelService.instance;
    final bad = await sentinel.checkWebsite(
      'https://paypal-login-verify.xyz/account/verify',
    );
    expect(bad.isRisky, isTrue);
    expect(bad.riskScore, greaterThanOrEqualTo(45));

    final good = await sentinel.checkWebsite('https://www.google.com');
    expect(good.isRisky, isFalse);

    expect(
      SentinelService.extractUrl('is this safe https://a.b.com/x ok'),
      'https://a.b.com/x',
    );
  });
}
