import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/build_studio_service.dart';

void main() {
  group('Build Studio task detection', () {
    test('accepts development tasks', () {
      expect(
        BuildStudioService.isDevelopmentTask(
          'build a website of many mini games to play free',
        ),
        isTrue,
      );
      expect(
        BuildStudioService.isDevelopmentTask(
          'develop an android app for notes',
        ),
        isTrue,
      );
      expect(
        BuildStudioService.isDevelopmentTask(
          'create a landing page for my shop',
        ),
        isTrue,
      );
      expect(
        BuildStudioService.isDevelopmentTask('make me a game like snake'),
        isTrue,
      );
    });

    test('rejects device actions and questions', () {
      expect(
        BuildStudioService.isDevelopmentTask('make a call to mom'),
        isFalse,
      );
      expect(
        BuildStudioService.isDevelopmentTask('install instagram'),
        isFalse,
      );
      expect(
        BuildStudioService.isDevelopmentTask('create a reminder at 5pm'),
        isFalse,
      );
      expect(
        BuildStudioService.isDevelopmentTask("Jarvis let's play together"),
        isFalse,
      );
      expect(
        BuildStudioService.isDevelopmentTask('what is a web app'),
        isFalse,
      );
      expect(
        BuildStudioService.isDevelopmentTask('turn on the light'),
        isFalse,
      );
    });

    test('extractTask removes wake word and build verb', () {
      expect(
        BuildStudioService.extractTask(
          'Jarvis build a website of many mini games',
        ),
        'Website of many mini games',
      );
      expect(
        BuildStudioService.extractTask('create an app for chess puzzles'),
        'App for chess puzzles',
      );
    });

    test('detectProjectType names the project', () {
      expect(
        BuildStudioService.detectProjectType('a website with mini games'),
        'game website',
      );
      expect(
        BuildStudioService.detectProjectType('an android app for notes'),
        'mobile app',
      );
      expect(BuildStudioService.detectProjectType('a game like snake'), 'game');
      expect(
        BuildStudioService.detectProjectType('a backend api for a shop'),
        'backend service',
      );
    });
  });

  group('Build Studio prompts', () {
    test('ChatGPT request carries the task and asks for a master prompt', () {
      final request = BuildStudioService.buildChatGptRequest(
        task: 'a website of mini games',
        projectType: 'game website',
      );
      expect(request, contains('a website of mini games'));
      expect(request.toLowerCase(), contains('master prompt'));
      expect(request, contains('10 concrete content ideas'));
    });

    test('ChatGPT link is encoded and points to chatgpt.com', () {
      final uri = BuildStudioService.chatGptUri('build a game & test it');
      expect(uri.host, 'chatgpt.com');
      expect(uri.queryParameters['q'], 'build a game & test it');
      expect(uri.toString(), isNot(contains(' ')));
    });

    test('local prompt is complete and includes the task', () {
      final prompt = BuildStudioService.buildLocalPrompt(
        task: 'a website of mini games',
        projectType: 'game website',
      );
      expect(prompt, contains('a website of mini games'));
      expect(prompt, contains('Acceptance checks'));
      expect(prompt, contains('Tap Rush'));
      expect(prompt, contains('index.html'));
    });

    test('normalizeMasterPrompt strips code fences', () {
      const raw = '```markdown\n# Master Prompt\nBuild the site.\n```';
      final clean = BuildStudioService.normalizeMasterPrompt(raw);
      expect(clean.startsWith('# Master Prompt'), isTrue);
      expect(clean.contains('```'), isFalse);
      expect(clean, contains('Build the site.'));
    });

    test('game idea list has ten named games', () {
      expect(BuildStudioService.gameIdeas.length, 10);
    });
  });

  group('Build Studio intent routing', () {
    test('development commands route to buildStudio', () {
      expect(
        JarvisIntent.fallback('build a website of many mini games').type,
        JarvisIntentType.buildStudio,
      );
      expect(
        JarvisIntent.fallback('make me an android app for notes').type,
        JarvisIntentType.buildStudio,
      );
    });

    test('other commands keep their own intents', () {
      expect(
        JarvisIntent.fallback('install instagram').type,
        isNot(JarvisIntentType.buildStudio),
      );
      expect(
        JarvisIntent.fallback("Jarvis let's play together").type,
        JarvisIntentType.gameMate,
      );
    });
  });
}
