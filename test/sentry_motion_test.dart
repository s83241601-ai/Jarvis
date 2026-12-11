import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/sentry_service.dart';

void main() {
  group('Sentry motion alert parsing', () {
    test('reads front and back photos from the native payload', () {
      final alert = SentryAlert.fromArgs({
        'type': 'sentry_breach',
        'timestamp': 1735678900000,
        'delta': 3.4,
        'frontBase64': 'FRONT',
        'frontPath': '/data/cache/sentry_front_1.jpg',
        'backBase64': 'BACK',
        'backPath': '/data/cache/sentry_back_1.jpg',
        'gallerySaved': true,
      });

      expect(alert.hasFront, isTrue);
      expect(alert.hasBack, isTrue);
      expect(alert.gallerySaved, isTrue);
      expect(alert.frontPath, contains('front'));
      expect(alert.backPath, contains('back'));
      expect(alert.photoPaths.length, 2);
      expect(alert.cameraSummary, 'front and back photos');
      expect(alert.time.millisecondsSinceEpoch, 1735678900000);
    });

    test('accepts the legacy single-photo payload', () {
      final alert = SentryAlert.fromArgs({
        'base64': 'OLD',
        'path': '/data/cache/old.jpg',
      });
      expect(alert.hasFront, isTrue);
      expect(alert.hasBack, isFalse);
      expect(alert.cameraSummary, 'front photo only');
      expect(alert.photoPaths, ['/data/cache/old.jpg']);
    });

    test('handles a blocked camera', () {
      final alert = SentryAlert.fromArgs({'timestamp': 0});
      expect(alert.hasFront, isFalse);
      expect(alert.hasBack, isFalse);
      expect(alert.cameraSummary, contains('no photo'));
      expect(alert.photoPaths, isEmpty);
    });
  });

  group('Sentry voice routing', () {
    test('phone safety requests arm Sentry', () {
      for (final phrase in [
        'jarvis keep my phone safe',
        'keep an eye on my phone',
        'watch my phone',
        'protect my phone',
        'activate sentry protocol',
        'turn on the motion detector',
      ]) {
        final intent = JarvisIntent.fallback(phrase);
        expect(intent.type, JarvisIntentType.workflow, reason: phrase);
        expect(intent.toolArg, 'sentry_arm', reason: phrase);
      }
    });

    test('disarm words still disarm Sentry', () {
      final intent = JarvisIntent.fallback('jarvis disarm sentry');
      expect(intent.type, JarvisIntentType.workflow);
      expect(intent.toolArg, 'sentry_disarm');
    });

    test('questions about security do not arm anything', () {
      expect(
        JarvisIntent.fallback('what is a motion detector').type,
        isNot(JarvisIntentType.workflow),
      );
    });
  });
}
