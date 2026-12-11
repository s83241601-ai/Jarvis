import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/play_store_install_service.dart';

void main() {
  group('Play Store app name cleanup', () {
    test('removes the verb and store words', () {
      expect(
        PlayStoreInstallService.normalizeAppName('install whatsapp'),
        'whatsapp',
      );
      expect(
        PlayStoreInstallService.normalizeAppName('download spotify app'),
        'spotify',
      );
      expect(
        PlayStoreInstallService.normalizeAppName(
          'install instagram from play store',
        ),
        'instagram',
      );
      expect(
        PlayStoreInstallService.normalizeAppName(
          'get google maps on the play store please',
        ),
        'google maps',
      );
      expect(PlayStoreInstallService.normalizeAppName('install  '), '');
    });
  });

  group('Play Store search parsing', () {
    test('finds package ids in page order without duplicates', () {
      const html = '''
<a href="/store/apps/details?id=com.whatsapp&hl=en">WhatsApp</a>
<a href="/store/apps/details?id=com.whatsapp&hl=en">WhatsApp again</a>
<a href="/store/apps/details?id=com.instagram.android&hl=en">Instagram</a>
''';
      final ids = PlayStoreInstallService.parsePackagesFromSearchHtml(html);
      expect(ids, ['com.whatsapp', 'com.instagram.android']);
    });

    test('picks the package that matches the name', () {
      final ids = ['com.example.notes', 'com.spotify.music'];
      expect(
        PlayStoreInstallService.pickBestPackage(ids, 'spotify'),
        'com.spotify.music',
      );
      expect(
        PlayStoreInstallService.pickBestPackage(ids, 'unknown app'),
        'com.example.notes',
      );
      expect(PlayStoreInstallService.pickBestPackage([], 'x'), isNull);
    });
  });

  group('Play Store button labels', () {
    test('detects install and update buttons', () {
      expect(PlayStoreInstallService.isInstallLabel('Install'), isTrue);
      expect(PlayStoreInstallService.isInstallLabel('Install now'), isTrue);
      expect(PlayStoreInstallService.isInstallLabel('update'), isTrue);
      expect(PlayStoreInstallService.isInstallLabel('Open'), isFalse);
      expect(PlayStoreInstallService.isInstallLabel('Uninstall'), isFalse);
    });

    test('detects paid apps and never installs them', () {
      expect(PlayStoreInstallService.isPaidLabel('Buy'), isTrue);
      expect(PlayStoreInstallService.isPaidLabel('₹ 99'), isTrue);
      expect(PlayStoreInstallService.isPaidLabel(r'$4.99'), isTrue);
      expect(PlayStoreInstallService.isPaidLabel('Free'), isFalse);
      expect(PlayStoreInstallService.isInstallLabel('₹ 99'), isFalse);
    });
  });
}
