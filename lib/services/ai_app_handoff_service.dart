import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'app_launcher_service.dart';
import 'build_handoff_service.dart';
import 'screen_automation_service.dart';

enum AiMediaKind { image, video }

/// One AI app and what it can make.
class AiAppInfo {
  final String name;
  final bool images;
  final bool videos;

  const AiAppInfo(this.name, {this.images = false, this.videos = false});
}

class AiHandoffResult {
  final bool success;
  final String appName;
  final String message;

  const AiHandoffResult({
    required this.success,
    required this.appName,
    required this.message,
  });
}

/// Sends an image or video request to an AI app on the phone.
///
/// Flow:
///  1. Pick the best installed AI app for the job.
///  2. Open it.
///  3. Tap the chat input, paste the request, and tap Send.
///
/// The ranking is a judgement, and the reply says which app it used:
///  - Images: Gemini and ChatGPT first. Both make images in the chat. Copilot
///    and Meta AI are next.
///  - Video: Gemini and ChatGPT first, then Kling AI, Hailuo AI and Pika.
///
/// Honest limits:
///  - A model can refuse a request, or the app can ask you to sign in, pay, or
///    pick a mode. JARVIS sends the text and stops; it cannot force a result.
///  - Video limits and availability depend on the app and your region.
///  - If no AI app is installed, JARVIS says so and offers the built-in image
///    maker or a written video plan.
class AiAppHandoffService {
  AiAppHandoffService._();
  static final AiAppHandoffService instance = AiAppHandoffService._();

  final ScreenAutomationService _automation = ScreenAutomationService.instance;

  /// Apps that can make images, best first.
  static const List<AiAppInfo> imageRanking = [
    AiAppInfo('Gemini', images: true, videos: true),
    AiAppInfo('ChatGPT', images: true, videos: true),
    AiAppInfo('Copilot', images: true),
    AiAppInfo('Meta AI', images: true, videos: true),
    AiAppInfo('Kling AI', images: true, videos: true),
    AiAppInfo('Hailuo AI', images: true, videos: true),
    AiAppInfo('Perplexity', images: true),
  ];

  /// Apps that can make short videos, best first.
  static const List<AiAppInfo> videoRanking = [
    AiAppInfo('Gemini', images: true, videos: true),
    AiAppInfo('ChatGPT', images: true, videos: true),
    AiAppInfo('Kling AI', images: true, videos: true),
    AiAppInfo('Hailuo AI', images: true, videos: true),
    AiAppInfo('Pika', videos: true),
    AiAppInfo('Meta AI', images: true, videos: true),
  ];

  /// Orders the AI apps that are actually installed for [kind].
  static List<String> rankInstalled(
    AiMediaKind kind,
    List<String> installedNames,
  ) {
    final ranking = kind == AiMediaKind.video ? videoRanking : imageRanking;
    final lower = installedNames
        .map((n) => n.toLowerCase().trim())
        .where((n) => n.isNotEmpty)
        .toList();

    final result = <String>[];
    for (final app in ranking) {
      final want = app.name.toLowerCase();
      for (var i = 0; i < installedNames.length; i++) {
        final have = lower[i];
        if (have == want || have.startsWith('$want ') || have.contains(want)) {
          final name = installedNames[i];
          if (!result.contains(name)) result.add(name);
          break;
        }
      }
    }
    return result;
  }

  /// Reads "in Gemini" / "using ChatGPT" / "with Meta AI" from the sentence.
  static String? extractPreferredApp(String text) {
    final match = RegExp(
      r'\b(?:in|using|with|on|by)\s+(chat\s?gpt|gemini|meta\s?ai|copilot|'
      r'kling(?:\s?ai)?|hailuo(?:\s?ai)?|pika|perplexity|sora)\b',
      caseSensitive: false,
    ).firstMatch(text);
    if (match == null) return null;
    final raw = match.group(1)!.toLowerCase().replaceAll(' ', '');
    return switch (raw) {
      'chatgpt' => 'ChatGPT',
      'gemini' => 'Gemini',
      'metaai' => 'Meta AI',
      'copilot' => 'Copilot',
      'klingai' || 'kling' => 'Kling AI',
      'hailuoai' || 'hailuo' => 'Hailuo AI',
      'pika' => 'Pika',
      'perplexity' => 'Perplexity',
      'sora' => 'Sora',
      _ => null,
    };
  }

  /// The chat text sent to the AI app.
  static String buildRequest(AiMediaKind kind, String idea) {
    final subject = idea.trim();
    if (kind == AiMediaKind.video) {
      return 'Create a short video of $subject. '
          'Keep it 5 to 8 seconds, vertical 9:16, clear subject, smooth camera '
          'move, good light. Show the result in this chat.';
    }
    return 'Create an image of $subject. '
        'Square format, high detail, good light, clean background. '
        'Show the image in this chat.';
  }

  Future<AiHandoffResult> sendToApp({
    required AiMediaKind kind,
    required String idea,
    String? appName,
  }) async {
    if (idea.trim().isEmpty) {
      return const AiHandoffResult(
        success: false,
        appName: '',
        message: 'Tell me what to make, sir.',
      );
    }

    final enabled = await _automation.isServiceEnabled();
    if (!enabled) {
      return const AiHandoffResult(
        success: false,
        appName: '',
        message:
            'The accessibility service is off, sir. I need it to open the '
            'AI app, paste the request and send it.',
      );
    }

    final app = appName ?? await pickBestApp(kind);
    if (app == null) {
      return const AiHandoffResult(
        success: false,
        appName: '',
        message:
            'No AI app found on the phone, sir. Install Gemini or ChatGPT '
            'from the Play Store.',
      );
    }

    final launched = await AppLauncherService.instance.launch(app);
    if (launched == null) {
      return AiHandoffResult(
        success: false,
        appName: app,
        message: 'I could not open $app, sir.',
      );
    }

    await Future<void>.delayed(const Duration(seconds: 3));
    final request = buildRequest(kind, idea);

    // Give a fresh screen a moment to draw its input box.
    var pasted = false;
    for (var attempt = 0; attempt < 4 && !pasted; attempt++) {
      pasted = await _pasteIntoInput(request);
      if (!pasted) {
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    }
    if (!pasted) {
      return AiHandoffResult(
        success: false,
        appName: app,
        message:
            'I opened $app, sir, but could not find its chat box. It may '
            'be on a sign-in screen. The request is on your clipboard.',
      );
    }

    await Future<void>.delayed(const Duration(milliseconds: 700));
    final sent = await _tapSend();
    if (!sent) {
      return AiHandoffResult(
        success: false,
        appName: app,
        message:
            'The request is typed in $app, sir, but I could not find Send. '
            'Tap Send yourself.',
      );
    }

    return AiHandoffResult(
      success: true,
      appName: app,
      message: kind == AiMediaKind.video
          ? 'Video request sent to $app, sir. Video can take a few minutes.'
          : 'Image request sent to $app, sir. The picture will appear in the '
                'chat.',
    );
  }

  /// The best installed app for [kind], or null when none is installed.
  Future<String?> pickBestApp(AiMediaKind kind, {String? prefer}) async {
    if (prefer != null) {
      final app = await AppLauncherService.instance.findApp(prefer);
      if (app != null) return app.name;
    }
    try {
      final apps = await AppLauncherService.instance.installedApps();
      final names = apps.map((a) => a.name).toList();
      final ranked = rankInstalled(kind, names);
      return ranked.isEmpty ? null : ranked.first;
    } catch (e) {
      debugPrint('[AiAppHandoff] App list failed: $e');
      return null;
    }
  }

  Future<bool> _pasteIntoInput(String text) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } catch (_) {}

    final nodes = await _automation.dumpScreen();
    final editable = BuildHandoffService.findEditable(nodes);
    if (editable == null) return false;

    await _automation.clickNode(editable);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    try {
      if (await _automation.pasteClipboard()) return true;
    } catch (_) {}
    try {
      return await _automation.typeText(text);
    } catch (_) {
      return false;
    }
  }

  Future<bool> _tapSend() async {
    for (var attempt = 0; attempt < 3; attempt++) {
      final nodes = await _automation.dumpScreen();
      for (final node in nodes) {
        if (!node.hasLabel || !node.isEnabled) continue;
        if (BuildHandoffService.isSendLabel(node.label)) {
          if (await _automation.clickNode(node)) return true;
        }
      }
      if (await _automation.pressEnter()) return true;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    return false;
  }
}
