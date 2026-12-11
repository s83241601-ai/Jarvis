import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/gemini_model_service.dart';

void main() {
  group('Gemini model filtering', () {
    test('keeps chat models and drops media and embedding models', () {
      expect(GeminiModelService.isChatModel('gemini-2.5-flash'), isTrue);
      expect(GeminiModelService.isChatModel('models/gemini-3-pro'), isTrue);
      expect(GeminiModelService.isChatModel('gemini-embedding-001'), isFalse);
      expect(GeminiModelService.isChatModel('imagen-4.0-generate'), isFalse);
      expect(GeminiModelService.isChatModel('veo-3.0-generate'), isFalse);
      expect(
        GeminiModelService.isChatModel('gemini-2.5-flash-preview-tts'),
        isFalse,
      );
      expect(GeminiModelService.isChatModel('gemma-3-27b-it'), isFalse);
    });

    test('strips the models/ prefix', () {
      expect(
        GeminiModelService.cleanName('models/gemini-2.5-flash'),
        'gemini-2.5-flash',
      );
      expect(
        GeminiModelService.cleanName('gemini-2.5-flash'),
        'gemini-2.5-flash',
      );
    });
  });

  group('Gemini newest model choice', () {
    test('picks the newest stable flash', () {
      final best = GeminiModelService.pickBestModel([
        'gemini-2.0-flash',
        'gemini-2.5-flash',
        'gemini-2.5-pro',
        'text-embedding-004',
      ]);
      expect(best, 'gemini-2.5-flash');
    });

    test('picks a newer version even when it is preview', () {
      final best = GeminiModelService.pickBestModel([
        'gemini-2.5-flash',
        'gemini-3.0-flash-preview',
      ]);
      expect(best, 'gemini-3.0-flash-preview');
    });

    test('stable flash beats flash-lite of the same version', () {
      final best = GeminiModelService.pickBestModel([
        'gemini-2.5-flash-lite',
        'gemini-2.5-flash',
      ]);
      expect(best, 'gemini-2.5-flash');
    });

    test('versioned snapshot loses to the alias', () {
      final best = GeminiModelService.pickBestModel([
        'gemini-2.5-flash-001',
        'gemini-2.5-flash',
      ]);
      expect(best, 'gemini-2.5-flash');
    });

    test('falls back when the list is empty or unusable', () {
      expect(
        GeminiModelService.pickBestModel([]),
        GeminiModelService.fallbackModel,
      );
      expect(
        GeminiModelService.pickBestModel(['gemini-embedding-001']),
        GeminiModelService.fallbackModel,
      );
    });
  });

  group('Provider error messages', () {
    test('bad key and busy server have clear words', () {
      expect(AiService.friendlyError(401, ''), contains('API key'));
      expect(AiService.friendlyError(429, ''), contains('busy'));
      expect(AiService.friendlyError(503, ''), contains('backup'));
      expect(AiService.friendlyError(null, ''), contains('Network'));
    });
  });
}
