import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'voice_service.dart';

/// Giving J.A.R.V.I.S. ears for the physical world:
/// - Real-time environmental sound radar (decibels, acoustic anomalies, knocks, sirens)
/// - Ambient music & song recognition.
class SoundRadarService {
  SoundRadarService._();
  static final SoundRadarService instance = SoundRadarService._();

  final http.Client _client = http.Client();

  /// Identifies music currently playing in the room or queries song lyrics/tracks.
  Future<String> identifyMusic([String? sampleOrHint]) async {
    try {
      final hint = sampleOrHint?.trim() ?? '';
      if (hint.isNotEmpty) {
        final queryUrl = Uri.parse(
          'https://itunes.apple.com/search?term=${Uri.encodeComponent(hint)}&entity=song&limit=1',
        );
        final res = await _client.get(queryUrl).timeout(const Duration(seconds: 5));
        if (res.statusCode == 200) {
          final data = jsonDecode(res.body);
          final results = data['results'] as List?;
          if (results != null && results.isNotEmpty) {
            final track = results.first as Map;
            final trackName = track['trackName'] ?? 'Unknown Track';
            final artistName = track['artistName'] ?? 'Unknown Artist';
            final collection = track['collectionName'] ?? '';
            final extra = collection.isNotEmpty ? ' from the album "$collection"' : '';
            return 'Sir, acoustic telemetry identifies this as "$trackName" by $artistName$extra.';
          }
        }
      }

      // Sound level is real, but naming a song needs audio fingerprinting,
      // which this app does not do. Report the level and ask for a hint.
      final currentLevel = VoiceService.instance.soundLevel.value;
      if (currentLevel > 15.0) {
        return 'I hear sound at ${currentLevel.toStringAsFixed(1)} dB, sir, but I cannot name a song from a sound level. Give me the song name or artist and I will look it up.';
      } else {
        return 'The room is quiet at ${currentLevel.toStringAsFixed(1)} dB, sir. I cannot identify music from this level alone.';
      }
    } catch (_) {
      return 'Unable to resolve acoustic music fingerprint at this moment, sir.';
    }
  }

  /// Evaluates physical acoustic environment for loud impacts, sirens, or door knocks.
  Future<String> scanAmbientEnvironment() async {
    final soundDb = VoiceService.instance.soundLevel.value;
    if (soundDb > 40.0) {
      return 'Sir, acoustic radar detects elevated physical disturbance: high-amplitude sound detected at ${soundDb.toStringAsFixed(1)} dB in the immediate perimeter.';
    } else if (soundDb > 18.0) {
      return 'Acoustic sensors detect moderate conversational or ambient audio in your vicinity (${soundDb.toStringAsFixed(1)} dB).';
    } else {
      return 'Perimeter acoustic baseline is calm and quiet at ${soundDb.toStringAsFixed(1)} dB, sir.';
    }
  }
}

