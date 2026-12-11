import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'ai_service.dart';
import 'app_launcher_service.dart';

enum BuildStage { idle, taskReady, writing, promptReady, error }

/// A development job that is handed to a coding agent.
class BuildBrief {
  final String task;
  final String projectType;
  final String chatGptRequest;
  final String? masterPrompt;
  final String promptSource; // '', 'chatgpt', 'jarvis', 'fallback'
  final List<String> ideas;
  final DateTime createdAt;

  const BuildBrief({
    required this.task,
    required this.projectType,
    required this.chatGptRequest,
    this.masterPrompt,
    this.promptSource = '',
    this.ideas = const [],
    required this.createdAt,
  });

  bool get hasPrompt => (masterPrompt ?? '').trim().isNotEmpty;

  BuildBrief copyWith({
    String? masterPrompt,
    String? promptSource,
    List<String>? ideas,
  }) {
    return BuildBrief(
      task: task,
      projectType: projectType,
      chatGptRequest: chatGptRequest,
      masterPrompt: masterPrompt ?? this.masterPrompt,
      promptSource: promptSource ?? this.promptSource,
      ideas: ideas ?? this.ideas,
      createdAt: createdAt,
    );
  }
}

/// JARVIS BUILD STUDIO.
///
/// Flow for any development task (website, game, app, API, bot):
///  1. JARVIS understands the task and names the project type.
///  2. JARVIS writes a request for ChatGPT that asks for a master prompt.
///  3. The user opens ChatGPT with that request, then copies the reply back.
///     JARVIS can also write the master prompt itself with the configured
///     AI provider, as a fast alternative.
///  4. JARVIS copies the master prompt and opens Freebuff, where the prompt
///     is pasted and the app is built.
///
/// Honest limits:
///  - JARVIS cannot read the ChatGPT reply by itself. The user copies it and
///    taps "Use ChatGPT reply", or pastes it into the box.
///  - JARVIS cannot type inside the Freebuff app without the accessibility
///    service. The prompt goes to the clipboard, and the user pastes it.
///  - A master prompt is a plan. The coding agent still has to build, test and
///    fix the project.
class BuildStudioService extends ChangeNotifier {
  BuildStudioService._();
  static final BuildStudioService instance = BuildStudioService._();

  final AiService _ai = AiService.instance;
  final AppLauncherService _launcher = AppLauncherService.instance;

  BuildStage _stage = BuildStage.idle;
  BuildBrief? _brief;
  String? _error;
  String? _lastHandoff;

  BuildStage get stage => _stage;
  BuildBrief? get brief => _brief;
  String? get error => _error;
  String? get lastHandoff => _lastHandoff;
  bool get isBusy => _stage == BuildStage.writing;
  bool get hasPrompt => _brief?.hasPrompt ?? false;

  // ------------------------------------------------------------------
  // Task detection
  // ------------------------------------------------------------------

  static const List<String> _buildVerbs = [
    'build',
    'develop',
    'create',
    'make',
    'design',
    'code',
    'program',
    'launch',
    'ship',
    'write',
  ];

  /// Starter ideas when the task is a collection of games.
  static const List<String> gameIdeas = [
    'Tap Rush - tap the moving target before the timer ends.',
    'Memory Grid - match pairs of cards in as few turns as possible.',
    'Snake Lite - eat dots, grow, and do not hit the wall.',
    '2048 Mini - slide tiles and reach 2048.',
    'Word Hunt - find hidden words in a letter grid.',
    'Brick Breaker - bounce the ball and clear every brick.',
    'Quiz Sprint - answer 10 quick questions in 60 seconds.',
    'Minesweeper - open safe squares and flag the mines.',
    'Flappy Dot - fly through gaps without touching the pipes.',
    'Tic Tac Toe - play against a simple computer opponent.',
  ];

  static final RegExp _devObject = RegExp(
    r'\b(websites?|web sites?|web ?apps?|webpages?|web pages?|landing page|'
    r'portfolio|mini ?games?|games?|apps?|applications?|android app|mobile app|'
    r'ios app|tools?|dashboards?|apis?|backend|front ?end|extensions?|bots?|'
    r'scripts?|programs?|software|saas|e-?commerce|store|clones?|simulators?|'
    r'calculators?|platform|portal|blog)\b',
  );

  /// Phrases that are device actions, not development jobs.
  static const List<String> _exclusions = [
    'make a call',
    'make the call',
    'phone call',
    'video call',
    'make a note',
    'take a note',
    'make a reminder',
    'create a reminder',
    'set a reminder',
    'set an alarm',
    'create an alarm',
    'create a todo',
    'add a task',
    'send an email',
    'send a message',
    'write an email',
    'write a message',
    'build a routine',
    'create a routine',
    'play a game',
    "let's play",
    'lets play',
    'play the game',
    'install ',
    'uninstall ',
    'download ',
    'open the app',
    'close the app',
  ];

  /// True when the command asks JARVIS to develop something.
  static bool isDevelopmentTask(String command) {
    final lower = ' ${command.toLowerCase().trim()} ';
    if (lower.trim().isEmpty) return false;

    for (final bad in _exclusions) {
      if (lower.contains(bad)) return false;
    }

    // "learn to code" or "what is an app" is a question, not a build order.
    if (lower.contains('what is') ||
        lower.contains('what are') ||
        lower.contains('how to') ||
        lower.contains('how do i') ||
        lower.contains('explain')) {
      return false;
    }

    final hasVerb = _buildVerbs.any((v) => RegExp('\\b$v\\b').hasMatch(lower));
    if (!hasVerb) return false;

    return _devObject.hasMatch(lower);
  }

  /// Removes the wake word and the build verb from the task text.
  static String extractTask(String command) {
    var text = command.trim();
    text = text.replaceFirst(
      RegExp(r'^(hey\s+)?jarvis[,\s]+', caseSensitive: false),
      '',
    );
    text = text.replaceFirst(
      RegExp(
        r'^(please\s+)?(can you\s+)?(i want you to\s+)?'
        r'(build|develop|create|make|design|code|program|launch|ship)\s+'
        r'(me\s+)?(an|a|the)?\s*',
        caseSensitive: false,
      ),
      '',
    );
    text = text.trim();
    if (text.isEmpty) return command.trim();
    return text[0].toUpperCase() + text.substring(1);
  }

  static String detectProjectType(String task) {
    final lower = task.toLowerCase();
    if (lower.contains('website') ||
        lower.contains('web site') ||
        lower.contains('web app') ||
        lower.contains('webapp') ||
        lower.contains('landing page')) {
      return lower.contains('game') ? 'game website' : 'website';
    }
    if (lower.contains('android') ||
        lower.contains('mobile app') ||
        lower.contains('phone app') ||
        lower.contains('ios')) {
      return 'mobile app';
    }
    if (lower.contains('game')) return 'game';
    if (lower.contains('api') || lower.contains('backend')) {
      return 'backend service';
    }
    if (lower.contains('bot')) return 'bot';
    if (lower.contains('dashboard')) return 'dashboard';
    return 'app';
  }

  /// The message JARVIS sends to ChatGPT to get a master prompt.
  static String buildChatGptRequest({
    required String task,
    required String projectType,
  }) {
    return '''
You are a senior product architect. A coding agent (Freebuff) will build this project from a single master prompt.

User task: $task
Project type: $projectType

Write ONE complete master prompt for the coding agent. It must include:
1. Product goal and target users.
2. Full feature list, in build order.
3. Pages, screens or endpoints, with the content on each.
4. At least 10 concrete content ideas when the project is games or a collection (name each one and give a one-line rule).
5. Tech stack and file plan. Prefer plain HTML, CSS and JavaScript for websites. No paid APIs.
6. Design direction: layout, colours, fonts, and how it looks on a phone.
7. Acceptance checks the agent can run.
8. Rules: no placeholders, no fake data left in the build, responsive, accessible, keyboard friendly.

Rules for you:
- Output only the master prompt itself, in Markdown, ready to paste.
- Do not ask me questions. Make sensible choices.
- Keep it between 400 and 900 words.
''';
  }

  /// Strips code fences and extra chatter from a pasted prompt.
  static String normalizeMasterPrompt(String raw) {
    var text = raw.trim();
    final fenced = RegExp(
      r'^```[a-zA-Z0-9]*\s*([\s\S]*?)\s*```$',
    ).firstMatch(text);
    if (fenced != null) text = fenced.group(1)!.trim();
    text = text.replaceAll(RegExp(r'^```[a-zA-Z0-9]*\n?'), '');
    return text.replaceAll('```', '').trim();
  }

  /// A complete, usable prompt when the AI provider is not reachable.
  static String buildLocalPrompt({
    required String task,
    required String projectType,
  }) {
    final isGames = task.toLowerCase().contains('game');
    final ideas = isGames
        ? [
            for (var i = 0; i < gameIdeas.length; i++)
              '${i + 1}. ${gameIdeas[i]}',
          ].join('\n')
        : 'Add at least 10 concrete content items that a user can open and use.';

    return '''
# Master Prompt - $task

## Role
You are a senior full-stack developer. Build the complete project described below. This is a real build, not a demo. Do not leave placeholders.

## Goal
Build a $projectType: $task.

## Users
People on a phone first, with a desktop layout as a bonus.

## Features (build in this order)
1. A clear home screen with the project name, one line that explains it, and the main action.
2. The main content or game area.
3. A small help or rules panel.
4. Local saving of progress, score or draft content.
5. A shareable link to the current item or score.

## Content ideas
$ideas

## Stack and files
- Plain HTML, CSS and JavaScript. No build step. No paid APIs.
- Files: index.html, styles.css, app.js, and one data file.
- Mobile first. Test at 360 pixel width.

## Design
- Dark background, one bright accent colour, large touch targets.
- One readable font. Simple cards. No stock photos needed.
- Clear focus outline and readable contrast.

## Acceptance checks
- Every button does something real.
- No console errors.
- Layout works at 360 pixel and 1280 pixel width.
- Reloading the page keeps the saved state.
- Every feature in the list above is present.

## Rules
- Make sensible choices and do not ask questions.
- Keep the code small and easy to change.
''';
  }

  /// ChatGPT with the request already typed in the prompt box.
  static Uri chatGptUri(String request) {
    return Uri.parse('https://chatgpt.com/?q=${Uri.encodeComponent(request)}');
  }

  static Uri freeBuffWebUri() => Uri.parse('https://freebuff.com/code');

  // ------------------------------------------------------------------
  // Flow
  // ------------------------------------------------------------------

  Future<String> startTask(String command, {bool autoWrite = false}) async {
    if (!isDevelopmentTask(command)) {
      _stage = BuildStage.error;
      _error =
          'That is not a development task, sir. Say for example: '
          'build a website of mini games.';
      notifyListeners();
      return _error!;
    }

    final task = extractTask(command);
    final type = detectProjectType(task);
    _brief = BuildBrief(
      task: task,
      projectType: type,
      chatGptRequest: buildChatGptRequest(task: task, projectType: type),
      ideas: task.toLowerCase().contains('game') ? gameIdeas : const [],
      createdAt: DateTime.now(),
    );
    _stage = BuildStage.taskReady;
    _error = null;
    _lastHandoff = null;
    notifyListeners();

    if (autoWrite) return writePromptWithJarvis();
    return 'Build brief ready for "$task", sir. Project type: $type. '
        'Say "ask chat gpt" for a master prompt, or say "you write it".';
  }

  /// Opens ChatGPT with the master-prompt request pre-filled.
  Future<String> openChatGpt() async {
    final current = _brief;
    if (current == null) {
      return 'No build brief yet, sir. Tell me what to develop first.';
    }
    final uri = chatGptUri(current.chatGptRequest);
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok) {
        _error =
            'Could not open ChatGPT. Open chatgpt.com and paste the request.';
        notifyListeners();
        return 'I could not open ChatGPT, sir. The request is copied, so paste it at chatgpt.com.';
      }
      await Clipboard.setData(ClipboardData(text: current.chatGptRequest));
      return 'ChatGPT is open with the request, sir. Copy its master prompt, then tap "Use ChatGPT reply" in Build Studio.';
    } catch (e) {
      _error = 'ChatGPT launch failed: $e';
      notifyListeners();
      return 'I could not open ChatGPT, sir. The request is on your clipboard.';
    }
  }

  /// Asks the configured AI provider to write the master prompt directly.
  Future<String> writePromptWithJarvis() async {
    final current = _brief;
    if (current == null) {
      return 'No build brief yet, sir. Tell me what to develop first.';
    }
    _stage = BuildStage.writing;
    _error = null;
    notifyListeners();

    try {
      final reply = await _ai.generateResponse('''
You are a senior product architect. Write a master prompt for a coding agent (Freebuff) to build this project.

Task: ${current.task}
Project type: ${current.projectType}

The master prompt must include: product goal, users, full feature list in build order, pages or screens, at least 10 named content ideas when the task is games or a collection, stack and file plan, design direction, acceptance checks, and a rule that no placeholders are left.

Output only the master prompt in Markdown, 400 to 900 words. Do not ask questions.
''');
      final clean = normalizeMasterPrompt(reply);
      if (clean.length < 120) {
        throw const AiException(
          'The AI reply was too short to be a master prompt.',
        );
      }
      _brief = current.copyWith(masterPrompt: clean, promptSource: 'jarvis');
      _stage = BuildStage.promptReady;
      notifyListeners();
      return 'Master prompt written, sir. ${clean.split(' ').length} words. '
          'Tap "Send to Freebuff" when you are ready.';
    } catch (e) {
      final fallback = buildLocalPrompt(
        task: current.task,
        projectType: current.projectType,
      );
      _brief = current.copyWith(
        masterPrompt: fallback,
        promptSource: 'fallback',
      );
      _stage = BuildStage.promptReady;
      _error = 'AI provider failed, so I used my built-in template. $e';
      notifyListeners();
      return 'The AI provider did not answer, sir, so I wrote a solid template myself. '
          'It is ready to send to Freebuff.';
    }
  }

  /// Uses the clipboard text as the master prompt, for example after ChatGPT.
  Future<String> useClipboardPrompt() async {
    final current = _brief;
    if (current == null) {
      return 'No build brief yet, sir.';
    }
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final raw = data?.text ?? '';
    if (raw.trim().length < 80) {
      _error = 'The clipboard is empty or too short to be a master prompt.';
      notifyListeners();
      return 'The clipboard has no master prompt, sir. Copy ChatGPT reply first.';
    }
    _brief = current.copyWith(
      masterPrompt: normalizeMasterPrompt(raw),
      promptSource: 'chatgpt',
    );
    _stage = BuildStage.promptReady;
    _error = null;
    notifyListeners();
    return 'ChatGPT master prompt loaded, sir. Send it to Freebuff now.';
  }

  /// Puts the prompt on the clipboard and opens Freebuff.
  Future<String> sendToFreebuff() async {
    final current = _brief;
    final prompt = current?.masterPrompt?.trim() ?? '';
    if (prompt.isEmpty) {
      return 'No master prompt yet, sir. Get one from ChatGPT or ask me to write it.';
    }

    await Clipboard.setData(ClipboardData(text: prompt));

    final installed = await _launcher.launch('com.freebuff.app');
    var openedApp = installed != null;
    if (!openedApp) {
      try {
        openedApp = await launchUrl(
          freeBuffWebUri(),
          mode: LaunchMode.externalApplication,
        );
      } catch (_) {
        openedApp = false;
      }
    }

    _lastHandoff = openedApp
        ? 'Prompt copied. Freebuff is open. Paste it in the chat box.'
        : 'Prompt copied. Open Freebuff and paste it.';
    notifyListeners();
    return openedApp
        ? 'Master prompt copied, sir. Freebuff is open. Paste it in the chat box and send.'
        : 'Master prompt copied, sir. I could not open Freebuff, so open it yourself and paste.';
  }

  /// Stores a master prompt that came from the hands-free handoff.
  Future<void> adoptPrompt(String prompt, {String source = 'chatgpt'}) async {
    final current = _brief;
    if (current == null) return;
    _brief = current.copyWith(
      masterPrompt: normalizeMasterPrompt(prompt),
      promptSource: source,
    );
    _stage = BuildStage.promptReady;
    _error = null;
    notifyListeners();
  }

  Future<String> copyPrompt() async {
    final prompt = _brief?.masterPrompt?.trim() ?? '';
    if (prompt.isEmpty) return 'There is no master prompt to copy yet, sir.';
    await Clipboard.setData(ClipboardData(text: prompt));
    return 'Master prompt copied to the clipboard, sir.';
  }

  Future<String> handleVoiceCommand(String text) async {
    final lower = text.toLowerCase();
    if (lower.contains('chat gpt') || lower.contains('chatgpt')) {
      return openChatGpt();
    }
    if (lower.contains('you write') ||
        lower.contains('write it') ||
        lower.contains('write the prompt') ||
        lower.contains('make the prompt')) {
      return writePromptWithJarvis();
    }
    if (lower.contains('freebuff') ||
        lower.contains('send it') ||
        lower.contains('start building') ||
        lower.contains('start the build')) {
      return sendToFreebuff();
    }
    if (lower.contains('paste') || lower.contains('use the reply')) {
      return useClipboardPrompt();
    }
    return startTask(text);
  }

  void reset() {
    _brief = null;
    _stage = BuildStage.idle;
    _error = null;
    _lastHandoff = null;
    notifyListeners();
  }
}
