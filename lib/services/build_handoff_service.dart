import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/screen_node.dart';
import 'app_launcher_service.dart';
import 'screen_automation_service.dart';

enum HandoffStage {
  idle,
  openingChatGpt,
  writingRequest,
  waitingReply,
  copyingReply,
  openingFreebuff,
  writingPrompt,
  sendingPrompt,
  done,
  failed,
}

class HandoffOutcome {
  final bool success;
  final String message;
  final String prompt;
  final HandoffStage stage;

  const HandoffOutcome({
    required this.success,
    required this.message,
    required this.prompt,
    required this.stage,
  });
}

/// FULL HANDS-FREE BUILD HANDOFF.
///
/// Flow for one development task:
///  1. Open the ChatGPT app (or chatgpt.com in a browser).
///  2. Tap the input, paste the master-prompt request, and tap Send.
///  3. Wait for the answer, then tap ChatGPT's Copy button.
///  4. Read the clipboard.
///  5. Open Freebuff, paste the master prompt, and tap Send.
///
/// It uses the accessibility service to read taps and type. It does not guess
/// screens: every step waits for a real input box, Send button or Copy button.
///
/// Honest limits:
///  - A login screen, a "verify you are human" check, or a paywall stops the
///    run. JARVIS says which step stopped and leaves the text on the clipboard.
///  - App layouts change. If a button has a new name, the step fails and the
///    user can finish by hand.
///  - ChatGPT can take longer than two minutes. The wait is capped at 120
///    seconds, then JARVIS stops and tells the user.
class BuildHandoffService extends ChangeNotifier {
  BuildHandoffService._();
  static final BuildHandoffService instance = BuildHandoffService._();

  final ScreenAutomationService _automation = ScreenAutomationService.instance;

  HandoffStage _stage = HandoffStage.idle;
  String _status = '';
  List<String> _log = [];
  bool _running = false;

  HandoffStage get stage => _stage;
  String get status => _status;
  List<String> get log => List.unmodifiable(_log);
  bool get isRunning => _running;

  void _set(HandoffStage stage, String status) {
    _stage = stage;
    _status = status;
    _log = [..._log, status];
    if (_log.length > 60) _log = _log.sublist(_log.length - 60);
    notifyListeners();
  }

  // ------------------------------------------------------------------
  // Label helpers (pure, tested)
  // ------------------------------------------------------------------

  static bool isSendLabel(String label) {
    final l = label.trim().toLowerCase();
    if (l.isEmpty) return false;
    return l == 'send' ||
        l == 'send message' ||
        l == 'submit' ||
        l == 'ask' ||
        l == 'send prompt' ||
        l == 'arrow_upward' ||
        l == 'send arrow' ||
        l.startsWith('send ');
  }

  static bool isCopyLabel(String label) {
    final l = label.trim().toLowerCase();
    if (l.isEmpty) return false;
    return l == 'copy' ||
        l == 'copy text' ||
        l == 'copy response' ||
        l == 'copy to clipboard' ||
        l == 'copy message' ||
        l.startsWith('copy ');
  }

  static ScreenNode? findEditable(List<ScreenNode> nodes) {
    ScreenNode? fallback;
    for (final node in nodes) {
      if (!node.isEditable || !node.isEnabled) continue;
      if (node.isClickable) return node;
      fallback ??= node;
    }
    return fallback;
  }

  // ------------------------------------------------------------------
  // Run
  // ------------------------------------------------------------------

  Future<HandoffOutcome> runAuto(String request) async {
    if (_running) {
      return HandoffOutcome(
        success: false,
        message: 'A handoff is already running, sir.',
        prompt: '',
        stage: _stage,
      );
    }
    _running = true;
    _log = [];
    _stage = HandoffStage.idle;

    try {
      if (!await _automation.isServiceEnabled()) {
        return _fail(
          HandoffStage.failed,
          'The accessibility service is off, sir. Turn it on, then start the '
          'handoff again.',
        );
      }

      // 1. ChatGPT
      _set(HandoffStage.openingChatGpt, 'Opening ChatGPT.');
      final chatGptApp = await AppLauncherService.instance.launch(
        'com.openai.chatgpt',
      );
      var usedWeb = false;
      if (chatGptApp == null) {
        usedWeb = await _openUrl(
          'https://chatgpt.com/?q=${Uri.encodeComponent(request)}',
        );
        if (!usedWeb) {
          return _fail(
            HandoffStage.openingChatGpt,
            'I could not open ChatGPT, sir. Install the ChatGPT app or a '
            'browser, then try again.',
          );
        }
      }

      await Future<void>.delayed(const Duration(seconds: 3));

      // 2. Paste the request and send. On the web link the text is already
      // typed and sent, so typing is skipped when no input box is free.
      if (!usedWeb) {
        _set(HandoffStage.writingRequest, 'Typing the request in ChatGPT.');
        final typed = await _pasteIntoInput(request);
        if (!typed) {
          return _fail(
            HandoffStage.writingRequest,
            'I could not find the ChatGPT input box, sir. The request is on '
            'your clipboard. Paste it and send it yourself.',
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 800));
        _set(HandoffStage.writingRequest, 'Sending the request.');
        final sent = await _tapSend();
        if (!sent) {
          return _fail(
            HandoffStage.writingRequest,
            'I typed the request, sir, but could not find the Send button. '
            'Tap Send yourself.',
          );
        }
      }

      // 3. Wait for the answer and copy it.
      _set(HandoffStage.waitingReply, 'Waiting for ChatGPT to answer.');
      final copied = await _tapCopyWhenReady(
        timeout: const Duration(seconds: 120),
      );
      if (!copied) {
        return _fail(
          HandoffStage.waitingReply,
          'ChatGPT did not show a Copy button in time, sir. It may still be '
          'writing, or it may be asking you to sign in. Copy the answer '
          'yourself and tap "Use ChatGPT reply".',
        );
      }

      _set(HandoffStage.copyingReply, 'Reading the copied master prompt.');
      final prompt = await _readClipboardChanged(request);
      if (prompt.isEmpty) {
        return _fail(
          HandoffStage.copyingReply,
          'I tapped Copy, sir, but the clipboard is empty. Copy the answer '
          'yourself and tap "Use ChatGPT reply".',
        );
      }

      // 4. Freebuff
      _set(HandoffStage.openingFreebuff, 'Opening Freebuff.');
      final appLaunched = await AppLauncherService.instance.launch(
        'com.freebuff.app',
      );
      final launched =
          appLaunched != null || await _openUrl('https://freebuff.com/code');
      if (!launched) {
        return _fail(
          HandoffStage.openingFreebuff,
          'I could not open Freebuff, sir. The master prompt is on your '
          'clipboard.',
        );
      }

      await Future<void>.delayed(const Duration(seconds: 4));
      _set(
        HandoffStage.writingPrompt,
        'Pasting the master prompt in Freebuff.',
      );
      final pasted = await _pasteIntoInput(prompt);
      if (!pasted) {
        return _fail(
          HandoffStage.writingPrompt,
          'I could not find the Freebuff input box, sir. The master prompt is '
          'on your clipboard. Paste it and send it.',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 800));
      _set(HandoffStage.sendingPrompt, 'Sending to Freebuff.');
      final sent = await _tapSend();
      if (!sent) {
        return HandoffOutcome(
          success: false,
          message:
              'The master prompt is pasted in Freebuff, sir, but I could '
              'not find the Send button. Tap Send yourself.',
          prompt: prompt,
          stage: HandoffStage.sendingPrompt,
        );
      }

      _set(HandoffStage.done, 'Master prompt sent to Freebuff.');
      return HandoffOutcome(
        success: true,
        message:
            'Master prompt sent to Freebuff, sir. Freebuff is building it '
            'now.',
        prompt: prompt,
        stage: HandoffStage.done,
      );
    } catch (e) {
      debugPrint('[BuildHandoff] Failed: $e');
      return _fail(HandoffStage.failed, 'The handoff stopped, sir: $e');
    } finally {
      _running = false;
      notifyListeners();
    }
  }

  HandoffOutcome _fail(HandoffStage stage, String message) {
    _set(stage, message);
    return HandoffOutcome(
      success: false,
      message: message,
      prompt: '',
      stage: stage,
    );
  }

  // ------------------------------------------------------------------
  // Screen steps
  // ------------------------------------------------------------------

  Future<bool> _openUrl(String value) async {
    try {
      return await launchUrl(
        Uri.parse(value),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      return false;
    }
  }

  /// Waits for an input box, then pastes or types [text].
  Future<bool> _pasteIntoInput(String text) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } catch (_) {}

    for (var attempt = 0; attempt < 6; attempt++) {
      final nodes = await _automation.dumpScreen();
      final editable = findEditable(nodes);
      if (editable != null) {
        await _automation.clickNode(editable);
        await Future<void>.delayed(const Duration(milliseconds: 400));

        var ok = false;
        try {
          ok =
              await _automation.pasteClipboard() ||
              await _automation.typeText(text);
        } catch (_) {
          ok = await _automation.typeText(text);
        }
        await Future<void>.delayed(const Duration(milliseconds: 600));
        if (ok) return true;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    return false;
  }

  Future<bool> _tapSend() async {
    for (var attempt = 0; attempt < 4; attempt++) {
      final nodes = await _automation.dumpScreen();
      for (final node in nodes) {
        if (!node.hasLabel || !node.isEnabled) continue;
        if (isSendLabel(node.label)) {
          if (await _automation.clickNode(node)) return true;
        }
      }
      // Fall back to the keyboard Enter key.
      if (await _automation.pressEnter()) return true;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    return false;
  }

  /// Waits until a Copy button appears on screen, then taps it.
  Future<bool> _tapCopyWhenReady({required Duration timeout}) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final nodes = await _automation.dumpScreen();
      for (final node in nodes) {
        if (!node.hasLabel || !node.isEnabled) continue;
        if (isCopyLabel(node.label)) {
          if (await _automation.clickNode(node)) {
            await Future<void>.delayed(const Duration(milliseconds: 500));
            return true;
          }
        }
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    return false;
  }

  /// Reads the clipboard until it differs from the original [request].
  Future<String> _readClipboardChanged(String request) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final data = await Clipboard.getData(Clipboard.kTextPlain);
        final text = (data?.text ?? '').trim();
        if (text.length > 80 && text != request.trim()) return text;
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 800));
    }
    return '';
  }
}
