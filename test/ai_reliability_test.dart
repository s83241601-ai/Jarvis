import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';

void main() {
  group('Secret scrubbing', () {
    test('hides a Google API key', () {
      final out = scrubSecrets('bad key AIzaSyD1a2b3c4d5e6f7g8h9 for project');
      expect(out.contains('AIzaSyD1a2b3c4d5e6f7g8h9'), isFalse);
      expect(out.contains('[key hidden]'), isTrue);
    });

    test('hides an OpenRouter style key', () {
      final out = scrubSecrets('401 for sk-or-v1-abcdef1234567890');
      expect(out.contains('sk-or-v1-abcdef1234567890'), isFalse);
    });

    test('hides key=value pairs', () {
      final out = scrubSecrets('GET /v1?key=SECRETVALUE&x=1');
      expect(out.contains('SECRETVALUE'), isFalse);
      expect(out.contains('[key hidden]'), isTrue);
    });

    test('keeps ordinary text', () {
      expect(scrubSecrets('The model name is not available.'),
          'The model name is not available.');
    });
  });

  group('Friendly errors', () {
    test('401 says the key was rejected and hides the key', () {
      final msg = AiService.friendlyError(401, 'API key AIzaSyABCDEFGH12345');
      expect(msg, contains('rejected the API key'));
      expect(msg.contains('AIzaSyABCDEFGH12345'), isFalse);
    });

    test('429 explains the quota', () {
      expect(AiService.friendlyError(429, ''), contains('quota'));
    });

    test('503 explains a temporary outage', () {
      expect(AiService.friendlyError(503, ''), contains('backup'));
    });

    test('404 explains the model choice', () {
      expect(AiService.friendlyError(404, ''), contains('newest'));
    });

    test('no status means a network error', () {
      expect(AiService.friendlyError(null, ''), contains('Network'));
    });
  });

  group('Connection health check', () {
    test('a missing key fails with a clear message, not a fake success',
        () async {
      final result = await AiService.instance.testConnection();
      expect(result.ok, isFalse);
      expect(result.detail.toLowerCase(), contains('api key'));
      expect(AiService.instance.lastError, isNotNull);
    });
  });
}
