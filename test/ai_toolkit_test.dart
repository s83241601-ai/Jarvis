import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/ai_toolkit_service.dart';

void main() {
  group('AI toolkit request detection', () {
    test('detects image requests', () {
      expect(
        AiToolkitService.detectKind('create an image of a lion'),
        AiToolKind.image,
      );
      expect(
        AiToolkitService.detectKind(
          'generate a picture of a sunset over Delhi',
        ),
        AiToolKind.image,
      );
      expect(
        AiToolkitService.detectKind('design a logo for my coffee shop'),
        AiToolKind.image,
      );
    });

    test('detects video, prompt and help requests', () {
      expect(
        AiToolkitService.detectKind('create a video of a rainy street'),
        AiToolKind.video,
      );
      expect(
        AiToolkitService.detectKind('write an image prompt for a robot'),
        AiToolKind.prompt,
      );
      expect(
        AiToolkitService.detectKind('ask chatgpt how to fix a slow phone'),
        AiToolKind.help,
      );
      expect(
        AiToolkitService.detectKind('ask gemini about my battery'),
        AiToolKind.help,
      );
      expect(
        AiToolkitService.detectKind('get help from another ai'),
        AiToolKind.help,
      );
    });

    test('ignores normal commands, calls and questions', () {
      expect(AiToolkitService.detectKind('make a video call to mom'), isNull);
      expect(AiToolkitService.detectKind('play a video on youtube'), isNull);
      expect(AiToolkitService.detectKind('open the camera'), isNull);
      expect(AiToolkitService.detectKind('what is an image'), isNull);
      expect(AiToolkitService.detectKind('turn on the light'), isNull);
    });
  });

  group('AI toolkit prompt building', () {
    test('extractIdea removes request words', () {
      expect(
        AiToolkitService.extractIdea('create an image of a red fox'),
        'a red fox',
      );
      expect(
        AiToolkitService.extractIdea('generate a picture showing a mountain'),
        'a mountain',
      );
    });

    test('image prompt keeps an existing style', () {
      final prompt = AiToolkitService.buildImagePrompt(
        'a photo of a lion in the rain',
      );
      expect(prompt, contains('lion'));
      expect(prompt, isNot(contains('cinematic light')));
    });

    test('image prompt adds a style when missing', () {
      final prompt = AiToolkitService.buildImagePrompt('a red fox');
      expect(prompt, contains('cinematic light'));
      expect(prompt, contains('high detail'));
    });

    test('image link is encoded and points to the image service', () {
      final uri = AiToolkitService.imageUri('a red fox, high detail');
      expect(uri.host, 'image.pollinations.ai');
      expect(uri.toString(), isNot(contains(' ')));
      expect(uri.queryParameters['width'], '1024');
      expect(uri.queryParameters['nologo'], 'true');
    });

    test('video plan asks for shots and a video prompt', () {
      final request = AiToolkitService.buildVideoPlanPrompt(
        'a rainy street in Mumbai',
      );
      expect(request, contains('rainy street in Mumbai'));
      expect(request, contains('shot list'));
      expect(request.toLowerCase(), contains('text-to-video prompt'));
    });

    test('prompt request names the kind and the idea', () {
      final request = AiToolkitService.buildPromptRequest(
        'image',
        'a robot reading a book',
      );
      expect(request, contains('image prompt'));
      expect(request, contains('a robot reading a book'));
    });
  });

  group('AI toolkit intent routing', () {
    test('creation commands use the aiTool intent', () {
      expect(
        JarvisIntent.fallback('create an image of a lion').type,
        JarvisIntentType.aiTool,
      );
      expect(
        JarvisIntent.fallback('ask chatgpt how to fix a slow phone').type,
        JarvisIntentType.aiTool,
      );
    });

    test('normal phone commands keep their own intents', () {
      expect(
        JarvisIntent.fallback('make a video call to mom').type,
        isNot(JarvisIntentType.aiTool),
      );
    });
  });
}
