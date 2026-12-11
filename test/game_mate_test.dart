import 'package:flutter_test/flutter_test.dart';

import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/game_mate_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Game Mate command routing', () {
    test('start words open analysis, play words start the loop', () {
      expect(
        GameMateService.decideCommand("Jarvis let's play together"),
        GameMateCommand.analyze,
      );
      expect(
        GameMateService.decideCommand('learn this game'),
        GameMateCommand.analyze,
      );
      expect(
        GameMateService.decideCommand('now you play'),
        GameMateCommand.play,
      );
      expect(GameMateService.decideCommand('your turn'), GameMateCommand.play);
      expect(
        GameMateService.decideCommand('stop playing'),
        GameMateCommand.stop,
      );
      expect(
        GameMateService.decideCommand('are you ready'),
        GameMateCommand.status,
      );
    });

    test('chat about a game is not routed to Game Mate', () {
      expect(
        JarvisIntent.fallback('tell me about the game of thrones').type,
        isNot(JarvisIntentType.gameMate),
      );
      expect(
        JarvisIntent.fallback('play some music').type,
        isNot(JarvisIntentType.gameMate),
      );
      expect(
        JarvisIntent.fallback("Jarvis let's play together").type,
        JarvisIntentType.gameMate,
      );
    });
  });

  group('Game Mate parsing and safety', () {
    test('parses a game profile from a noisy model reply', () {
      final profile = GameMateService.parseProfile(
        'Sure sir. ```json\n'
        '{"game":"2048","genre":"puzzle","goal":"merge tiles to 2048",'
        '"controls":["swipe: move tiles"],"strategy":"keep big tile in a corner",'
        '"confidence":78}\n```',
        packageName: 'com.example.game',
        appName: 'Game',
      );
      expect(profile, isNotNull);
      expect(profile!.game, '2048');
      expect(profile.controls, ['swipe: move tiles']);
      expect(profile.confidence, 78);
    });

    test('rejects broken or unknown actions', () {
      expect(GameMateService.parseAction('I think you should tap'), isNull);
      expect(
        GameMateService.parseAction('{"action":"teleport","x":1,"y":2}'),
        isNull,
      );
      final action = GameMateService.parseAction(
        '{"action":"hold","x":120,"y":480,"durationMs":9999,"won":true}',
      );
      expect(action, isNotNull);
      expect(action!.type, 'hold');
      expect(action.x, 120);
      expect(action.durationMs, 3000);
      expect(action.won, isTrue);
    });

    test('refuses real-money games and keeps payment words blocked', () {
      expect(GameMateService.isBlockedApp('com.rummycircle'), isTrue);
      expect(
        GameMateService.isBlockedApp('com.supercell.clashofclans'),
        isFalse,
      );
      expect(GameMateService.isBlockedApp('Dream11 Fantasy'), isTrue);
    });
  });
}
