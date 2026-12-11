import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_app_handoff_service.dart';

void main() {
  group('Best AI app choice', () {
    test('image ranking prefers Gemini, then ChatGPT', () {
      final ranked = AiAppHandoffService.rankInstalled(AiMediaKind.image, [
        'Instagram',
        'ChatGPT',
        'Gemini',
        'Copilot',
      ]);
      expect(ranked, ['Gemini', 'ChatGPT', 'Copilot']);
    });

    test('video ranking prefers video apps', () {
      final ranked = AiAppHandoffService.rankInstalled(AiMediaKind.video, [
        'Copilot',
        'Kling AI',
        'ChatGPT',
        'Pika',
      ]);
      expect(ranked.first, 'ChatGPT');
      expect(ranked, contains('Kling AI'));
      expect(ranked, contains('Pika'));
      expect(ranked, isNot(contains('Copilot')));
    });

    test('empty list when no AI app is installed', () {
      final ranked = AiAppHandoffService.rankInstalled(AiMediaKind.image, [
        'WhatsApp',
        'Instagram',
        'Chrome',
      ]);
      expect(ranked, isEmpty);
    });

    test('app name matching ignores case and extra words', () {
      final ranked = AiAppHandoffService.rankInstalled(AiMediaKind.image, [
        'meta ai',
        'chatgpt go',
      ]);
      expect(ranked, contains('chatgpt go'));
      expect(ranked, contains('meta ai'));
    });
  });

  group('Preferred app parsing', () {
    test('reads the app from the sentence', () {
      expect(
        AiAppHandoffService.extractPreferredApp(
          'create an image of a lion in Gemini',
        ),
        'Gemini',
      );
      expect(
        AiAppHandoffService.extractPreferredApp(
          'make a video of a river using chatgpt',
        ),
        'ChatGPT',
      );
      expect(
        AiAppHandoffService.extractPreferredApp(
          'create a picture with meta ai',
        ),
        'Meta AI',
      );
      expect(
        AiAppHandoffService.extractPreferredApp('create an image of a lion'),
        isNull,
      );
    });
  });

  group('Request text', () {
    test('image request asks for one image', () {
      final text = AiAppHandoffService.buildRequest(
        AiMediaKind.image,
        'a red fox',
      );
      expect(text, contains('Create an image of a red fox'));
      expect(text.toLowerCase(), contains('square format'));
    });

    test('video request asks for a short video', () {
      final text = AiAppHandoffService.buildRequest(
        AiMediaKind.video,
        'a rainy street',
      );
      expect(text, contains('Create a short video of a rainy street'));
      expect(text, contains('9:16'));
    });
  });
}
