import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/screen_node.dart';
import 'ai_service.dart';
import 'phone_atlas_service.dart';
import 'screen_automation_service.dart';
import 'voice_service.dart';

enum GameMateState { idle, analyzing, ready, playing, stopped, error }

enum GameMateCommand { analyze, play, stop, status }

/// What JARVIS learned about the game on screen.
class GameProfile {
  final String packageName;
  final String appName;
  final String game;
  final String genre;
  final String goal;
  final List<String> controls;
  final String strategy;
  final int confidence;
  final DateTime analyzedAt;

  const GameProfile({
    required this.packageName,
    required this.appName,
    required this.game,
    required this.genre,
    required this.goal,
    required this.controls,
    required this.strategy,
    required this.confidence,
    required this.analyzedAt,
  });

  String get shortSummary {
    final parts = <String>[
      if (genre.isNotEmpty) genre,
      if (goal.isNotEmpty) goal,
    ];
    return parts.join('. ');
  }
}

/// One action chosen by the vision model for the game screen.
class GameAction {
  final String type; // tap, swipe, hold, wait, stop
  final int x;
  final int y;
  final int startX;
  final int startY;
  final int endX;
  final int endY;
  final int durationMs;
  final String reason;
  final bool won;
  final String message;

  const GameAction({
    required this.type,
    this.x = 0,
    this.y = 0,
    this.startX = 0,
    this.startY = 0,
    this.endX = 0,
    this.endY = 0,
    this.durationMs = 300,
    this.reason = '',
    this.won = false,
    this.message = '',
  });
}

/// JARVIS GAME MATE.
///
/// Flow:
///  1. "Jarvis, let's play together" -> JARVIS reads the game screen and asks a
///     vision model what the game is and how it is played.
///  2. JARVIS says it is ready.
///  3. "Now you play" -> a loop captures the screen, asks for one action, taps
///     or swipes, and repeats until it stops, wins, or a safety limit is hit.
///
/// Limits are real and stated to the user:
///  - Each turn costs one screenshot and one AI request, so reactions are slow.
///  - Turn-based, puzzle and card games work best. Fast action games are hard.
///  - Secure screens cannot be captured, and then the session stops.
///  - It never taps a payment button. Real-money games are refused.
class GameMateService extends ChangeNotifier {
  GameMateService._();
  static final GameMateService instance = GameMateService._();

  static const int maxActions = 40;
  static const int maxSessionMinutes = 8;
  static const int _maxAiFailures = 3;

  final ScreenAutomationService _automation = ScreenAutomationService.instance;
  final AiService _ai = AiService.instance;
  final VoiceService _voice = VoiceService.instance;

  GameMateState _state = GameMateState.idle;
  GameProfile? _profile;
  bool _stopRequested = false;
  bool _loopRunning = false;
  final List<String> _log = [];
  final List<String> _recentActions = [];
  int _actionsPlayed = 0;
  String? _lastResult;

  GameMateState get state => _state;
  GameProfile? get profile => _profile;
  List<String> get log => List.unmodifiable(_log);
  int get actionsPlayed => _actionsPlayed;
  String? get lastResult => _lastResult;
  bool get isReady => _state == GameMateState.ready && _profile != null;
  bool get isPlaying => _state == GameMateState.playing;

  static const List<String> _blockedTokens = [
    'casino',
    'betting',
    'bet ',
    'rummy',
    'poker',
    'lottery',
    'gambl',
    'slot machine',
    'dream11',
    'mpl',
    'real money',
  ];

  static const List<String> _forbiddenTouchWords = [
    'buy',
    'purchase',
    'pay now',
    'pay ',
    'top up',
    'top-up',
    'add coins',
    'add money',
    'deposit',
    'checkout',
    'subscribe',
    'recharge',
  ];

  /// Real-money games are refused. This is a safety rule, not a failure.
  static bool isBlockedApp(String packageOrLabel) {
    final value = packageOrLabel.toLowerCase();
    return _blockedTokens.any(value.contains);
  }

  /// Decides what a voice command means for Game Mate.
  static GameMateCommand decideCommand(String text) {
    final lower = text.toLowerCase();
    if (lower.contains('stop playing') ||
        lower.contains('stop the game') ||
        lower.contains('quit the game') ||
        lower.contains('quit game') ||
        lower.contains('stop game')) {
      return GameMateCommand.stop;
    }
    if (lower.contains('you play') ||
        lower.contains('your turn') ||
        lower.contains('play now') ||
        lower.contains('start playing') ||
        lower.contains('go ahead and play') ||
        lower.contains('now play')) {
      return GameMateCommand.play;
    }
    if (lower == 'game status' ||
        lower.contains('are you ready') ||
        lower.contains('game mate status')) {
      return GameMateCommand.status;
    }
    return GameMateCommand.analyze;
  }

  static Map<String, dynamic>? _extractJson(String raw) {
    final start = raw.indexOf('{');
    final end = raw.lastIndexOf('}');
    if (start < 0 || end <= start) return null;
    try {
      final decoded = jsonDecode(raw.substring(start, end + 1));
      if (decoded is Map) return decoded.cast<String, dynamic>();
    } catch (_) {}
    return null;
  }

  /// Parses the analysis reply. Returns null when the reply is not JSON.
  static GameProfile? parseProfile(
    String raw, {
    required String packageName,
    required String appName,
  }) {
    final map = _extractJson(raw);
    if (map == null) return null;
    final controls = ((map['controls'] as List?) ?? const [])
        .map((c) => '$c'.trim())
        .where((c) => c.isNotEmpty)
        .take(8)
        .toList();
    return GameProfile(
      packageName: packageName,
      appName: appName,
      game: '${map['game'] ?? appName}'.trim(),
      genre: '${map['genre'] ?? ''}'.trim(),
      goal: '${map['goal'] ?? ''}'.trim(),
      controls: controls,
      strategy: '${map['strategy'] ?? ''}'.trim(),
      confidence: (((map['confidence'] as num?)?.toInt() ?? 0).clamp(
        0,
        100,
      )).toInt(),
      analyzedAt: DateTime.now(),
    );
  }

  /// Parses one action reply. Returns null when the reply is not usable.
  static GameAction? parseAction(String raw) {
    final map = _extractJson(raw);
    if (map == null) return null;
    final type = '${map['action'] ?? map['type'] ?? ''}'.toLowerCase().trim();
    const allowed = {'tap', 'swipe', 'hold', 'wait', 'stop'};
    if (!allowed.contains(type)) return null;
    int asInt(Object? value) => value is num
        ? value.toInt()
        : int.tryParse('${value ?? ''}'.replaceAll(RegExp(r'[^0-9-]'), '')) ??
              0;
    return GameAction(
      type: type,
      x: asInt(map['x']),
      y: asInt(map['y']),
      startX: asInt(map['startX']),
      startY: asInt(map['startY']),
      endX: asInt(map['endX']),
      endY: asInt(map['endY']),
      durationMs: asInt(map['durationMs']).clamp(100, 3000).toInt(),
      reason: '${map['reason'] ?? ''}'.trim(),
      won: map['won'] == true,
      message: '${map['message'] ?? ''}'.trim(),
    );
  }

  void _setState(GameMateState value) {
    _state = value;
    notifyListeners();
  }

  void _addLog(String line) {
    _log.insert(0, line);
    if (_log.length > 40) _log.removeRange(40, _log.length);
    notifyListeners();
  }

  /// Reads the game screen and learns how to play it.
  Future<String> prepareGame() async {
    if (_state == GameMateState.analyzing || _loopRunning) {
      return 'I am still analysing the game, sir.';
    }
    _setState(GameMateState.analyzing);
    _profile = null;
    _lastResult = null;
    _actionsPlayed = 0;
    _recentActions.clear();

    final atlas = PhoneAtlasService.instance;
    await atlas.init();
    final packageName = await atlas.foregroundPackage() ?? '';
    final appName = await atlas.appLabelFor(packageName);

    if (isBlockedApp('$packageName $appName')) {
      _setState(GameMateState.error);
      return 'I will not play a game with real money betting, sir. That is a hard safety limit.';
    }

    final nodes = await _automation.dumpScreen();
    final shot = await _automation.takeScreenshotBase64();
    if (shot == null) {
      _setState(GameMateState.error);
      return 'I cannot capture this screen, sir. The game may block screenshots, or the accessibility service is off. Without a screenshot I cannot learn the game.';
    }

    final size = await _automation.getScreenSize();
    final dump = nodes.isEmpty
        ? '(No readable controls. Use the screenshot only.)'
        : _automation.formatNodes(nodes, maxNodes: 50);

    final prompt =
        '''
You are JARVIS GAME MATE. You look at the phone screen of a game and learn it.
App: $appName ($packageName)
Screen size: ${size.width} x ${size.height}
Visible controls and text:
$dump

Look at the image and the controls. Work out:
- the game name,
- the genre,
- the goal needed to win,
- the important controls and what they do,
- a short plan to win.

Reply with ONLY one JSON object and no other text:
{"game":"name","genre":"puzzle/action/card/runner/other","goal":"how to win","controls":["control: what it does"],"strategy":"short plan","confidence":0}
confidence is 0 to 100 and says how sure you are from this screen.
''';

    try {
      final analysis = await _ai.completeMultimodal(
        prompt: prompt,
        base64Image: shot,
      );
      final parsed = parseProfile(
        analysis,
        packageName: packageName,
        appName: appName,
      );
      if (parsed == null) {
        _setState(GameMateState.error);
        return 'I can see the game, sir, but my vision model did not return a usable plan. Check the AI model and try again.';
      }
      _profile = parsed;
      _setState(GameMateState.ready);
      _addLog('Analysed ${parsed.game} (${parsed.confidence}% confident).');
      final plan = parsed.goal.isNotEmpty
          ? parsed.goal
          : 'I will learn more as I play.';
      final caution = parsed.confidence < 50
          ? ' My confidence is low, so I may need a few turns to learn.'
          : '';
      return 'Sir, I am ready to play ${parsed.game}. $plan$caution Say "now you play" and I will start.';
    } catch (error) {
      _setState(GameMateState.error);
      _addLog('Analysis failed: $error');
      return 'I could not analyse the game, sir. My vision model failed or has no vision support. Check the AI provider and try again.';
    }
  }

  /// Starts the play loop and returns a short spoken acknowledgement.
  Future<String> beginPlay() async {
    if (_loopRunning) return 'I am already playing, sir.';
    if (!isReady) {
      return 'Analyse the game first, sir. Say "let\'s play together" while the game is open.';
    }
    _stopRequested = false;
    _loopRunning = true;
    _actionsPlayed = 0;
    _recentActions.clear();
    _setState(GameMateState.playing);
    _addLog('Play session started.');
    unawaited(_playLoop());
    return 'Starting now, sir. I will play ${_profile!.game}. Say "stop playing" when you want me to stop.';
  }

  Future<String> stopPlaying() async {
    if (!_loopRunning) {
      if (_state == GameMateState.ready) {
        _setState(GameMateState.idle);
        return 'I will wait, sir. Say "now you play" when you want me to start.';
      }
      return 'I am not playing a game, sir.';
    }
    _stopRequested = true;
    return 'Stopping the game session, sir.';
  }

  Future<String> handleVoiceCommand(String text) async {
    switch (decideCommand(text)) {
      case GameMateCommand.stop:
        return stopPlaying();
      case GameMateCommand.status:
        if (isPlaying) {
          return 'I am playing ${_profile?.game ?? 'the game'}, sir. '
              'I have made $_actionsPlayed moves.';
        }
        if (isReady) {
          return 'I am ready to play ${_profile?.game ?? 'the game'}, sir. Say "now you play".';
        }
        return 'I am not in a game session, sir. Open a game and say "let\'s play together".';
      case GameMateCommand.play:
        if (!isReady) {
          final prepared = await prepareGame();
          if (!isReady) return prepared;
        }
        return beginPlay();
      case GameMateCommand.analyze:
        return prepareGame();
    }
  }

  Future<void> _playLoop() async {
    final started = DateTime.now();
    var aiFailures = 0;
    var lastKey = '';

    try {
      while (!_stopRequested) {
        if (_actionsPlayed >= maxActions) {
          await _finish(
            'I reached my move limit, sir, so I stopped. '
            'Say "now you play" to continue.',
          );
          return;
        }
        if (DateTime.now().difference(started).inMinutes >= maxSessionMinutes) {
          await _finish(
            'I played for $maxSessionMinutes minutes, sir. '
            'Say "now you play" to continue.',
          );
          return;
        }

        final profile = _profile;
        if (profile == null) {
          await _finish('I lost the game plan, sir, so I stopped.');
          return;
        }

        final currentPackage = await PhoneAtlasService.instance
            .foregroundPackage();
        if (currentPackage != null &&
            profile.packageName.isNotEmpty &&
            currentPackage != profile.packageName) {
          await _finish('You left the game, sir, so I stopped playing.');
          return;
        }

        final shot = await _automation.takeScreenshotBase64();
        if (shot == null) {
          await _finish(
            'I cannot capture this screen any more, sir. '
            'The game may block screenshots, so I stopped.',
          );
          return;
        }

        final nodes = await _automation.dumpScreen();
        final size = await _automation.getScreenSize();
        final dump = nodes.isEmpty
            ? '(No readable controls. Use the screenshot only.)'
            : _automation.formatNodes(nodes, maxNodes: 40);

        final prompt =
            '''
You are JARVIS GAME MATE and you are playing to win.
Game: ${profile.game}
Genre: ${profile.genre}
Goal: ${profile.goal}
Plan: ${profile.strategy}
Screen size: ${size.width} x ${size.height}
Recent moves: ${_recentActions.isEmpty ? 'none' : _recentActions.join(' | ')}
Visible controls:
$dump

Choose exactly ONE next action that moves toward winning.
Rules:
- Never choose a payment, buy, top-up or subscription button.
- Coordinates must be inside the screen.
- Use "tap" with x,y. Use "swipe" with startX,startY,endX,endY. Use "hold" with x,y,durationMs. Use "wait" when nothing should change.
- Use "stop" only when the game is over or no useful move exists.

Reply with ONLY one JSON object:
{"action":"tap","x":0,"y":0,"reason":"why","won":false,"message":""}
''';

        String raw;
        try {
          raw = await _ai.completeMultimodal(prompt: prompt, base64Image: shot);
        } catch (_) {
          aiFailures++;
          if (aiFailures >= _maxAiFailures) {
            await _finish('My vision model keeps failing, sir, so I stopped.');
            return;
          }
          await Future.delayed(const Duration(milliseconds: 1500));
          continue;
        }

        final action = parseAction(raw);
        if (action == null) {
          aiFailures++;
          if (aiFailures >= _maxAiFailures) {
            await _finish('I cannot read the game moves, sir, so I stopped.');
            return;
          }
          await Future.delayed(const Duration(milliseconds: 1200));
          continue;
        }
        aiFailures = 0;

        if (action.type == 'stop') {
          final message = action.message.isNotEmpty
              ? action.message
              : action.won
              ? 'The game is over and it looks like a win, sir.'
              : 'I reached the end of this game, sir.';
          await _finish(message);
          return;
        }

        final key =
            '${action.type}:${action.x}:${action.y}:${action.startX}:${action.endX}';
        if (key == lastKey && action.type != 'wait') {
          _addLog('Repeated move detected. Pausing to change state.');
          await Future.delayed(const Duration(milliseconds: 1500));
        }
        lastKey = key;

        if (action.type == 'tap' &&
            _isForbiddenTap(nodes, action.x, action.y)) {
          await _finish(
            'That control looks like a payment button, sir. '
            'I stopped for safety.',
          );
          return;
        }

        final executed = await _execute(action, size);
        _actionsPlayed++;
        _recentActions.add('${action.type} ${action.reason}'.trim());
        if (_recentActions.length > 4) _recentActions.removeAt(0);
        _addLog('Move $_actionsPlayed: ${action.type} — ${action.reason}');
        if (!executed) {
          await Future.delayed(const Duration(milliseconds: 800));
        } else {
          // Let the game react before the next screenshot.
          await Future.delayed(const Duration(milliseconds: 1100));
        }
      }
    } catch (error) {
      _addLog('Play loop error: $error');
      await _finish('I hit an error while playing, sir, so I stopped.');
    }
  }

  bool _isForbiddenTap(List<ScreenNode> nodes, int x, int y) {
    for (final node in nodes) {
      if (!node.isClickable) continue;
      final close =
          (node.centerX - x).abs() <= 90 && (node.centerY - y).abs() <= 90;
      if (!close) continue;
      final label = node.label.toLowerCase();
      if (_forbiddenTouchWords.any(label.contains)) return true;
    }
    return false;
  }

  Future<bool> _execute(GameAction action, Size size) async {
    switch (action.type) {
      case 'tap':
        final x = action.x.clamp(0, size.width).toInt();
        final y = action.y.clamp(0, size.height).toInt();
        return _automation.clickAt(x, y);
      case 'swipe':
        return _automation.swipe(
          startX: action.startX.clamp(0, size.width).toInt(),
          startY: action.startY.clamp(0, size.height).toInt(),
          endX: action.endX.clamp(0, size.width).toInt(),
          endY: action.endY.clamp(0, size.height).toInt(),
          durationMs: action.durationMs,
        );
      case 'hold':
        final x = action.x.clamp(0, size.width).toInt();
        final y = action.y.clamp(0, size.height).toInt();
        return _automation.swipe(
          startX: x,
          startY: y,
          endX: x,
          endY: y,
          durationMs: action.durationMs.clamp(400, 2000).toInt(),
        );
      case 'wait':
        await Future.delayed(Duration(milliseconds: action.durationMs));
        return true;
      default:
        return false;
    }
  }

  Future<void> _finish(String message) async {
    _stopRequested = true;
    _loopRunning = false;
    _lastResult = message;
    _setState(GameMateState.ready);
    _addLog(message);
    try {
      await _voice.speak(message);
    } catch (_) {}
  }

  /// Clears the session and analysis.
  Future<void> reset() async {
    _stopRequested = true;
    _loopRunning = false;
    _profile = null;
    _actionsPlayed = 0;
    _recentActions.clear();
    _log.clear();
    _lastResult = null;
    _setState(GameMateState.idle);
  }
}
