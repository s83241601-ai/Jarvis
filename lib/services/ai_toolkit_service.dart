import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'ai_app_handoff_service.dart';
import 'ai_service.dart';

enum AiToolKind { image, video, prompt, help }

class AiToolResult {
  final AiToolKind kind;
  final String message;
  final bool saved;
  final String? path;

  const AiToolResult({
    required this.kind,
    required this.message,
    this.saved = false,
    this.path,
  });
}

/// 🎨 AI TOOLKIT.
///
/// Gives JARVIS real AI media skills:
///  - Images: builds a prompt, renders it with a free image model, and saves
///    the picture in Pictures/JARVIS AI.
///  - Video: writes a shot list and the exact video-model prompt. It cannot
///    render video itself, and it says so.
///  - Prompts: writes ready prompts for image and video models.
///  - Help: asks the second AI provider (ChatGPT, Gemini, whichever is set as
///    the backup provider) for a fix when a task fails.
class AiToolkitService {
  AiToolkitService._();
  static final AiToolkitService instance = AiToolkitService._();

  final AiService _ai = AiService.instance;
  final http.Client _client = http.Client();

  static const MethodChannel _channel = MethodChannel(
    'com.privateagent/accessibility',
  );

  static const String imageModelUrl = 'https://image.pollinations.ai/prompt/';

  /// Decides what the user wants from the sentence.
  static AiToolKind? detectKind(String text) {
    final lower = text.toLowerCase();
    // Software builds belong to Build Studio, not the media lab.
    if (lower.contains('website') ||
        lower.contains(' web app') ||
        lower.contains('game') ||
        lower.contains('android app') ||
        lower.contains('mobile app')) {
      return null;
    }
    final isHelp =
        lower.contains('ask chatgpt') ||
        lower.contains('ask chat gpt') ||
        lower.contains('ask gemini') ||
        lower.contains('ask meta ai') ||
        lower.contains('ask another ai') ||
        lower.contains('ask other ai') ||
        lower.contains('second opinion') ||
        lower.contains('get help from');
    if (isHelp) return AiToolKind.help;

    final isVideo =
        lower.contains('video') &&
        !lower.contains('video call') &&
        (lower.contains('create') ||
            lower.contains('make') ||
            lower.contains('generate') ||
            lower.contains('write'));
    if (isVideo) return AiToolKind.video;

    final isImage =
        (lower.contains('image') ||
            lower.contains('picture') ||
            lower.contains('photo') ||
            lower.contains('logo') ||
            lower.contains('poster') ||
            lower.contains('draw ') ||
            lower.contains('paint ')) &&
        (lower.contains('create') ||
            lower.contains('make') ||
            lower.contains('generate') ||
            lower.contains('draw') ||
            lower.contains('paint') ||
            lower.contains('design'));
    if (isImage) return AiToolKind.image;

    final isPrompt =
        lower.contains('prompt') &&
        (lower.contains('write') ||
            lower.contains('create') ||
            lower.contains('make') ||
            lower.contains('generate'));
    if (isPrompt) return AiToolKind.prompt;

    return null;
  }

  /// Removes the request words and leaves the subject.
  static String extractIdea(String text) {
    var idea = text.trim();
    idea = idea.replaceFirst(
      RegExp(r'^(hey\s+)?jarvis[,\s]+', caseSensitive: false),
      '',
    );
    idea = idea.replaceFirst(
      RegExp(
        r'^(please\s+)?(can you\s+)?(create|make|generate|draw|paint|design|write)\s+'
        r'(me\s+)?(an?|the)?\s*',
        caseSensitive: false,
      ),
      '',
    );
    idea = idea.replaceFirst(
      RegExp(
        r'^(image|picture|photo|logo|poster|video|prompt)\s+(of|for|about|showing)?\s*',
        caseSensitive: false,
      ),
      '',
    );
    idea = idea.replaceAll(RegExp(r'\s+please\.?$', caseSensitive: false), '');
    idea = idea.trim();
    return idea.isEmpty ? text.trim() : idea;
  }

  /// A strong, simple prompt for an image model.
  static String buildImagePrompt(String idea) {
    final subject = extractIdea(idea);
    final hasStyle = RegExp(
      r'\b(photo|photorealistic|cartoon|anime|oil painting|3d|pixel|sketch|'
      r'watercolor|cinematic|minimalist)\b',
      caseSensitive: false,
    ).hasMatch(subject);
    final style = hasStyle
        ? ''
        : ', cinematic light, high detail, clean composition';
    return '$subject$style';
  }

  /// The image service link. No API key is needed.
  static Uri imageUri(String prompt, {int width = 1024, int height = 1024}) {
    return Uri.parse(
      '$imageModelUrl${Uri.encodeComponent(prompt)}'
      '?width=$width&height=$height&nologo=true&model=flux',
    );
  }

  static String buildVideoPlanPrompt(String idea) {
    final subject = extractIdea(idea);
    return '''
Write a short video plan for this idea: $subject

Give:
1. A logline in one sentence.
2. A shot list with 5 to 8 shots. Each shot: camera move, what happens, and duration.
3. The exact text-to-video prompt to paste into a video model such as Sora, Veo or Kling. Include style, lighting, mood and aspect ratio.
4. A short caption for social media.

Keep it under 350 words. Plain text, no markdown fences.
''';
  }

  static String buildPromptRequest(String kind, String idea) {
    return 'Write one strong, ready-to-paste ${kind.isEmpty ? 'AI' : kind} '
        'prompt for this idea: $idea. Include subject, style, lighting, mood, '
        'camera or composition, and aspect ratio. Output only the prompt.';
  }

  // ------------------------------------------------------------------
  // Actions
  // ------------------------------------------------------------------

  /// Renders an image and saves it in Pictures/JARVIS AI.
  Future<AiToolResult> createImage(String idea) async {
    final prompt = buildImagePrompt(idea);
    final uri = imageUri(prompt);
    try {
      final res = await _client.get(uri).timeout(const Duration(seconds: 75));
      if (res.statusCode != 200 || res.bodyBytes.length < 1500) {
        return AiToolResult(
          kind: AiToolKind.image,
          message:
              'The image service did not return a picture, sir. '
              'It may be busy. Try again in a minute.',
        );
      }
      final saved = await _saveToGallery(res.bodyBytes);
      if (!saved) {
        return AiToolResult(
          kind: AiToolKind.image,
          message:
              'I made the picture, sir, but could not save it to the '
              'gallery. Check the storage permission.',
        );
      }
      return const AiToolResult(
        kind: AiToolKind.image,
        message: 'Image ready, sir. It is saved in Pictures/JARVIS AI.',
        saved: true,
      );
    } on TimeoutException {
      return AiToolResult(
        kind: AiToolKind.image,
        message:
            'The image service timed out, sir. It is free and busy at '
            'times. Try again.',
      );
    } catch (e) {
      return AiToolResult(
        kind: AiToolKind.image,
        message:
            'I could not create the image, sir. Check the internet and '
            'try again.',
      );
    }
  }

  Future<bool> _saveToGallery(Uint8List bytes) async {
    try {
      final ok = await _channel.invokeMethod<bool>('saveImageToGallery', {
        'base64': base64Encode(bytes),
        'name': 'jarvis_ai_${DateTime.now().millisecondsSinceEpoch}.jpg',
        'folder': 'Pictures/JARVIS AI',
      });
      return ok ?? false;
    } catch (e) {
      debugPrint('[AiToolkit] Gallery save failed: $e');
      return false;
    }
  }

  /// Writes a video plan. It does not render video, and it says so.
  Future<AiToolResult> planVideo(String idea) async {
    final prompt = buildVideoPlanPrompt(idea);
    String plan;
    try {
      plan = await _ai.askSecondOpinion(
        prompt,
        systemPrompt:
            'You are a film director and AI video prompt expert. '
            'Answer in plain text with clear numbered sections.',
      );
    } catch (e) {
      return AiToolResult(
        kind: AiToolKind.video,
        message:
            'I could not reach an AI to write the video plan, sir. '
            'Check the AI provider in Settings.',
      );
    }
    final clean = plan.trim();
    if (clean.isEmpty) {
      return const AiToolResult(
        kind: AiToolKind.video,
        message: 'The AI returned an empty video plan, sir.',
      );
    }
    try {
      await Clipboard.setData(ClipboardData(text: clean));
    } catch (_) {}
    return AiToolResult(
      kind: AiToolKind.video,
      message:
          'Video plan ready, sir. I copied it to the clipboard. JARVIS '
          'cannot render video by itself, so paste the prompt into a video '
          'model such as Sora, Veo or Kling.',
    );
  }

  Future<AiToolResult> writePrompt(String text) async {
    final lower = text.toLowerCase();
    final kind = lower.contains('video')
        ? 'video'
        : lower.contains('image') || lower.contains('picture')
        ? 'image'
        : '';
    try {
      final reply = await _ai.generateResponse(
        buildPromptRequest(kind, extractIdea(text)),
      );
      final prompt = reply.trim();
      if (prompt.isEmpty) {
        return const AiToolResult(
          kind: AiToolKind.prompt,
          message: 'The AI returned an empty prompt, sir.',
        );
      }
      await Clipboard.setData(ClipboardData(text: prompt));
      return const AiToolResult(
        kind: AiToolKind.prompt,
        message: 'Prompt ready and copied to the clipboard, sir.',
      );
    } catch (e) {
      return const AiToolResult(
        kind: AiToolKind.prompt,
        message: 'I could not write the prompt, sir. Check the AI provider.',
      );
    }
  }

  /// Asks a second AI for a fix and returns its advice.
  Future<String> askHelp(String topic) async {
    try {
      final reply = await _ai.askSecondOpinion(
        'The user needs help with this: $topic\n\n'
        'Give the best way to do it with a phone, an AI assistant, or a website. '
        'Keep it short and practical.',
      );
      final clean = reply.trim();
      if (clean.isEmpty) return 'The other AI returned no advice, sir.';
      return clean;
    } catch (e) {
      return 'I could not reach another AI, sir. Check the AI provider and '
          'the backup provider in Settings.';
    }
  }

  /// Sends the request to a real AI app when one is installed. Falls back to
  /// the built-in image maker or a written video plan.
  Future<String> _createWithBestApp(AiMediaKind kind, String text) async {
    final preferred = AiAppHandoffService.extractPreferredApp(text);
    final app = await AiAppHandoffService.instance.pickBestApp(
      kind,
      prefer: preferred,
    );

    if (app != null) {
      final result = await AiAppHandoffService.instance.sendToApp(
        kind: kind,
        idea: extractIdea(text),
        appName: app,
      );
      if (result.success) return result.message;

      // The app did not take the request. Use the built-in paths, and say why.
      final fallback = kind == AiMediaKind.image
          ? (await createImage(text)).message
          : (await planVideo(text)).message;
      return '${result.message} $fallback';
    }

    if (preferred != null) {
      return '$preferred is not installed, sir. Install it from the Play Store '
          'to send the request there. Meanwhile, no other AI app was found.';
    }

    return kind == AiMediaKind.image
        ? (await createImage(text)).message
        : (await planVideo(text)).message;
  }

  /// Handles a full voice request and returns what to say.
  Future<String> handleVoiceCommand(String text) async {
    final kind = detectKind(text);
    if (kind == null) {
      return 'Tell me what to make, sir. For example: create an image of a '
          'lion, make a video of a rainy street, or ask ChatGPT how to fix a '
          'slow phone.';
    }
    switch (kind) {
      case AiToolKind.image:
        return _createWithBestApp(AiMediaKind.image, text);
      case AiToolKind.video:
        return _createWithBestApp(AiMediaKind.video, text);
      case AiToolKind.prompt:
        return (await writePrompt(text)).message;
      case AiToolKind.help:
        final question = text
            .replaceFirst(
              RegExp(r'^(hey\s+)?jarvis[,\s]+', caseSensitive: false),
              '',
            )
            .replaceFirst(
              RegExp(
                r'^(ask\s+(chat\s?gpt|gemini|meta\s?ai|another\s+ai|other\s+ai))\s+(about|for|to|how)?\s*',
                caseSensitive: false,
              ),
              '',
            )
            .trim();
        return askHelp(question.isEmpty ? text : question);
    }
  }
}
