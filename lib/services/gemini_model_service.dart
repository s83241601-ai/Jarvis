import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'settings_service.dart';

class GeminiException implements Exception {
  final String message;
  final int? statusCode;

  const GeminiException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

/// Finds the newest Gemini model that the user's own key can use.
///
/// It calls the official `models.list` endpoint with the key, keeps only chat
/// models, and ranks them:
///  - newer major/minor version first,
///  - `flash` before `flash-lite` before `pro`,
///  - stable before `preview` and `experimental`.
///
/// The chosen name is stored in settings, so every chat, agent step and vision
/// request uses it. When the check fails, the last good name stays, so a
/// network blip never breaks the assistant.
class GeminiModelService {
  GeminiModelService._();
  static final GeminiModelService instance = GeminiModelService._();

  static const String apiBase =
      'https://generativelanguage.googleapis.com/v1beta';
  static const String fallbackModel = 'gemini-2.5-flash';

  /// Re-check at most this often, unless the user asks to check now.
  static const Duration cacheAge = Duration(hours: 12);

  final http.Client _client = http.Client();

  static String cleanName(String raw) {
    final name = raw.trim();
    return name.startsWith('models/') ? name.substring(7) : name;
  }

  /// True for models that answer chat and vision requests.
  static bool isChatModel(String rawName) {
    final name = cleanName(rawName).toLowerCase();
    if (!name.startsWith('gemini')) return false;
    const blocked = [
      'embedding',
      'embed',
      'aqa',
      'imagen',
      'veo',
      'tts',
      'image-generation',
      'live',
      'native-audio',
      'robotics',
      'computer-use',
      'deep-research',
      'learnlm',
    ];
    for (final word in blocked) {
      if (name.contains(word)) return false;
    }
    return true;
  }

  /// Higher score wins. Pure, so tests can check the ranking.
  static int modelScore(String rawName) {
    final name = cleanName(rawName).toLowerCase();
    final match = RegExp(
      r'^gemini-(\d+)(?:\.(\d+))?-([a-z0-9.\-]+)$',
    ).firstMatch(name);
    if (match == null) return -1;

    final major = int.tryParse(match.group(1) ?? '') ?? 0;
    final minor = int.tryParse(match.group(2) ?? '0') ?? 0;
    final variant = match.group(3) ?? '';

    var score = major * 1000 + minor * 100;
    if (variant == 'flash') {
      score += 40;
    } else if (variant.startsWith('flash-lite')) {
      score += 30;
    } else if (variant.startsWith('flash')) {
      score += 35;
    } else if (variant.startsWith('pro')) {
      score += 20;
    } else {
      score += 10;
    }

    final unstable =
        variant.contains('preview') ||
        variant.contains('exp') ||
        variant.contains('experimental') ||
        variant.contains('latest');
    if (!unstable) score += 25;

    // Versioned snapshots (gemini-2.5-flash-001) are older than the alias.
    if (RegExp(r'-\d{3}$').hasMatch(variant)) score -= 5;
    return score;
  }

  /// The best usable model name, or [fallbackModel] when the list is empty.
  static String pickBestModel(Iterable<String> rawNames) {
    final candidates = rawNames
        .map(cleanName)
        .where(isChatModel)
        .where((n) => modelScore(n) > 0)
        .toList();
    if (candidates.isEmpty) return fallbackModel;
    candidates.sort((a, b) {
      final byScore = modelScore(b).compareTo(modelScore(a));
      return byScore != 0 ? byScore : a.compareTo(b);
    });
    return candidates.first;
  }

  /// Asks Google which chat models this key can use.
  Future<List<String>> listChatModels(String apiKey) async {
    if (apiKey.trim().isEmpty) {
      throw const GeminiException('No Gemini API key, sir.');
    }
    final uri = Uri.parse('$apiBase/models?pageSize=1000');
    http.Response res;
    try {
      res = await _client
          .get(uri, headers: {'x-goog-api-key': apiKey.trim()})
          .timeout(const Duration(seconds: 30));
    } on TimeoutException {
      throw const GeminiException(
        'Google did not answer in 30 seconds. Check the network.',
      );
    } catch (e) {
      throw GeminiException('Network error while listing models: $e');
    }

    if (res.statusCode == 400 ||
        res.statusCode == 401 ||
        res.statusCode == 403) {
      throw GeminiException(
        'Google rejected the API key. Paste the key from Google AI Studio '
        'again.',
        statusCode: res.statusCode,
      );
    }
    if (res.statusCode != 200) {
      throw GeminiException(
        'Google model list failed with HTTP ${res.statusCode}.',
        statusCode: res.statusCode,
      );
    }

    try {
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      final models = decoded['models'];
      if (models is! List) {
        throw const GeminiException('Google sent an unexpected model list.');
      }
      final names = <String>[];
      for (final entry in models) {
        if (entry is! Map) continue;
        final methods = entry['supportedGenerationMethods'];
        if (methods is List && !methods.contains('generateContent')) continue;
        final name = entry['name']?.toString();
        if (name != null && isChatModel(name)) names.add(cleanName(name));
      }
      return names;
    } catch (e) {
      if (e is GeminiException) rethrow;
      throw GeminiException('Could not read the Google model list: $e');
    }
  }

  /// The newest chat model for this key. Throws [GeminiException] on failure.
  Future<String> detectLatestModel(String apiKey) async {
    final names = await listChatModels(apiKey);
    return pickBestModel(names);
  }

  /// Checks the key, saves the newest model, and returns it.
  /// On failure the current model stays and the error is rethrown.
  Future<String> verifyAndSave(String apiKey) async {
    final model = await detectLatestModel(apiKey);
    final settings = SettingsService.instance;
    await settings.setModel(model);
    await settings.setGeminiModelChecked(DateTime.now());
    debugPrint('[Gemini] Using model: $model');
    return model;
  }

  /// Called at start and before a Gemini request. Quiet: it never throws.
  /// Returns the model in use, or null when nothing changed.
  Future<String?> refreshIfDue({bool force = false}) async {
    final settings = SettingsService.instance;
    if (settings.provider != 'gemini' || settings.apiKey.isEmpty) return null;
    if (!force) {
      final last = settings.geminiModelChecked;
      if (last != null && DateTime.now().difference(last) < cacheAge) {
        return null;
      }
    }
    try {
      return await verifyAndSave(settings.apiKey);
    } catch (e) {
      debugPrint('[Gemini] Model refresh skipped: $e');
      if (settings.model.trim().isEmpty) {
        await settings.setModel(fallbackModel);
      }
      return null;
    }
  }
}
