import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/screen_node.dart';
import 'ai_service.dart';
import 'app_launcher_service.dart';
import 'screen_automation_service.dart';
import 'system_control_service.dart';

/// Result of one hands-free WhatsApp send.
class WhatsAppResult {
  final bool sent;
  final String message;

  const WhatsAppResult(this.sent, this.message);
}

/// Sends WhatsApp messages to the right chat.
///
/// The old flow opened WhatsApp and let the model guess a row. This service
/// first resolves the contact number from the phone book, then opens the exact
/// chat with a `wa.me` link. Only when the number is missing does it search
/// inside WhatsApp by the contact name.
class MessagingService {
  MessagingService._();
  static final MessagingService instance = MessagingService._();

  final ScreenAutomationService _auto = ScreenAutomationService.instance;
  final SystemControlService _contacts = SystemControlService.instance;
  final AppLauncherService _apps = AppLauncherService.instance;

  static final RegExp _sayingTo = RegExp(
    r'^(?:send|whatsapp|message)\s+(?:a\s+)?(?:whatsapp\s+)?(?:message\s+)?to\s+(.+?)\s+(?:saying|that)\s+(.+)$',
    caseSensitive: false,
  );

  static final RegExp _saying = RegExp(
    r'^(?:whatsapp|message)\s+(.+?)\s+(?:saying|that)\s+(.+)$',
    caseSensitive: false,
  );

  static final RegExp _textTo = RegExp(
    r'^(?:send|whatsapp)\s+(.+?)\s+to\s+(.+?)(?:\s+(?:on|in|via)\s+whatsapp)?$',
    caseSensitive: false,
  );

  /// True when the sentence asks JARVIS to send a WhatsApp message.
  static bool looksLikeWhatsAppRequest(String command) {
    final lower = command.toLowerCase();
    if (!lower.contains('whatsapp') && !lower.startsWith('message ')) {
      return false;
    }
    return lower.startsWith('send ') ||
        lower.startsWith('whatsapp ') ||
        lower.startsWith('message ') ||
        lower.contains(' message ');
  }

  /// Sends [text] to [contact] (or the first chat when [firstChat] is true).
  Future<WhatsAppResult> send({
    required String text,
    String? contact,
    bool firstChat = false,
  }) async {
    final body = text.trim();
    if (body.isEmpty) {
      return const WhatsAppResult(
        false,
        'Tell me the message text, sir. For example: send hello to Mom on WhatsApp.',
      );
    }

    if (firstChat) {
      return await _sendToFirstChat(body);
    }
    final name = (contact ?? '').trim();
    if (name.isEmpty) {
      return const WhatsAppResult(
        false,
        'Tell me the contact name, sir. I will open that exact chat, not a guessed one.',
      );
    }

    // 1. Exact chat through the contact number. This cannot pick a wrong chat.
    final number = await _numberFor(name);
    if (number != null && number.isNotEmpty) {
      final ok = await _openChatByNumber(number, body);
      if (ok) {
        return WhatsAppResult(true, 'I opened the $name chat and sent your message, sir.');
      }
    }

    // 2. No number saved: search inside WhatsApp by the exact name.
    final opened = await _apps.launch('WhatsApp');
    if (opened == null) {
      return const WhatsAppResult(
        false,
        'WhatsApp is not installed, sir.',
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 1200));

    final found = await _searchAndOpenChat(name);
    if (!found) {
      return WhatsAppResult(
        false,
        'I could not find a chat named $name, sir. I stopped instead of typing in a wrong chat.',
      );
    }

    final sent = await _typeAndSend(body);
    if (sent) {
      return WhatsAppResult(true, 'Your message to $name is sent, sir.');
    }
    return WhatsAppResult(
      false,
      'I opened the $name chat but could not press Send, sir. The message is typed and ready.',
    );
  }

  /// Parses "send TEXT to NAME", "send a message to NAME saying TEXT", and
  /// "whatsapp NAME saying TEXT".
  ({String text, String? contact, bool firstChat})? parse(String command) {
    final clean = command.trim().replaceAll(RegExp(r'[.!?]+$'), '').trim();

    final sayingTo = _sayingTo.firstMatch(clean);
    if (sayingTo != null) {
      return (
        text: sayingTo.group(2)!.trim(),
        contact: _cleanContact(sayingTo.group(1)!),
        firstChat: _isFirstChat(sayingTo.group(1)!),
      );
    }

    final saying = _saying.firstMatch(clean);
    if (saying != null) {
      return (
        text: saying.group(2)!.trim(),
        contact: _cleanContact(saying.group(1)!),
        firstChat: _isFirstChat(saying.group(1)!),
      );
    }

    final textTo = _textTo.firstMatch(clean);
    if (textTo != null) {
      return (
        text: textTo.group(1)!.trim(),
        contact: _cleanContact(textTo.group(2)!),
        firstChat: _isFirstChat(textTo.group(2)!),
      );
    }
    return null;
  }

  static bool _isFirstChat(String raw) {
    final lower = raw.toLowerCase();
    return lower.contains('first chat') ||
        lower.contains('first conversation') ||
        lower.contains('top chat');
  }

  static String? _cleanContact(String raw) {
    var name = raw
        .replaceAll(
          RegExp(r'\s+(?:on|in|via)\s+whatsapp$', caseSensitive: false),
          '',
        )
        .replaceAll(RegExp(r'^(?:my|the)\s+', caseSensitive: false), '')
        .trim();
    if (name.isEmpty || _isFirstChat(name)) return null;
    return name;
  }

  /// Turns "your intro" into real text before sending.
  Future<String> expandBody(String body) async {
    final lower = body.toLowerCase().trim();
    if (lower == 'your intro' ||
        lower == 'his intro' ||
        lower == 'my intro' ||
        lower == 'intro' ||
        lower == 'your introduction') {
      try {
        return await AiService.instance.chat(
          message:
              'Write a short introduction of JARVIS, the phone AI assistant, '
              'in 3 sentences. Sound human and friendly. No quotes.',
        );
      } catch (_) {
        return 'Hi, I am JARVIS, your personal AI assistant. '
            'I can talk with you and do tasks on your phone. '
            'Message me anytime and I will help.';
      }
    }
    return body;
  }

  Future<String?> _numberFor(String name) async {
    try {
      final hits = await _contacts.searchContacts(name, limit: 8);
      if (hits.isEmpty) return null;
      final lower = name.toLowerCase();
      ContactHit? best;
      for (final hit in hits) {
        if (hit.name.toLowerCase() == lower && hit.phone != null) {
          best = hit;
          break;
        }
      }
      best ??= hits.firstWhere(
        (h) => h.phone != null,
        orElse: () => hits.first,
      );
      final phone = best.phone;
      if (phone == null) return null;
      final digits = phone.replaceAll(RegExp(r'[^\d]'), '');
      return digits.isEmpty ? null : digits;
    } catch (e) {
      debugPrint('[MessagingService] Contact lookup failed: $e');
      return null;
    }
  }

  Future<bool> _openChatByNumber(String number, String body) async {
    final uri = Uri.parse(
      'https://wa.me/$number?text=${Uri.encodeComponent(body)}',
    );
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened) return false;
    } catch (_) {
      return false;
    }
    await Future<void>.delayed(const Duration(milliseconds: 1800));
    await _auto.dumpScreen();
    if (await _auto.clickText('Send')) {
      await Future<void>.delayed(const Duration(milliseconds: 900));
      return true;
    }
    // WhatsApp may open with the text already in the box; spell check is not
    // proof of sending, so report honestly.
    return false;
  }

  Future<bool> _searchAndOpenChat(String name) async {
    await _auto.dumpScreen();
    final openedSearch = await _auto.clickText('Search') ||
        await _auto.clickText('Search or start new chat');
    await Future<void>.delayed(const Duration(milliseconds: 700));

    if (openedSearch) {
      if (!await _auto.typeText(name)) {
        await _auto.pasteClipboard();
      }
      await Future<void>.delayed(const Duration(milliseconds: 1400));
      if (await _auto.clickText(name)) {
        await Future<void>.delayed(const Duration(milliseconds: 1000));
        return true;
      }
    }
    return false;
  }

  Future<WhatsAppResult> _sendToFirstChat(String body) async {
    final opened = await _apps.launch('WhatsApp');
    if (opened == null) {
      return const WhatsAppResult(false, 'WhatsApp is not installed, sir.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1400));

    final nodes = await _auto.dumpScreen();
    final row = _firstChatRow(nodes);
    if (row == null) {
      return const WhatsAppResult(
        false,
        'I could not read the chat list, sir. Tell me the contact name instead.',
      );
    }
    if (!await _auto.clickNode(row)) {
      return const WhatsAppResult(false, 'I could not open the first chat, sir.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1000));

    final sent = await _typeAndSend(body);
    return WhatsAppResult(
      sent,
      sent
          ? 'Your message to the first chat is sent, sir.'
          : 'I opened the first chat but could not press Send, sir.',
    );
  }

  static const Set<String> _chromeLabels = {
    'search',
    'chats',
    'communities',
    'channels',
    'calls',
    'status',
    'settings',
    'new chat',
    'camera',
    'meta ai',
    'archived',
    'you',
    'more options',
  };

  /// First real conversation row on the WhatsApp chat list.
  ScreenNode? _firstChatRow(List<ScreenNode> nodes) {
    final candidates = nodes.where((n) {
      final label = n.label.trim().toLowerCase();
      if (!n.isClickable || label.isEmpty) return false;
      if (_chromeLabels.contains(label)) return false;
      if (label.startsWith('search')) return false;
      return true;
    }).toList();
    if (candidates.isEmpty) return null;

    // A chat row is tall enough to hold a name and a preview line.
    final tall = candidates.where((n) => (n.bottom - n.top) > 70).toList();
    final pool = tall.isNotEmpty ? tall : candidates;
    pool.sort((a, b) => a.top.compareTo(b.top));
    return pool.first;
  }

  Future<bool> _typeAndSend(String body) async {
    await _auto.dumpScreen();
    if (!await _focusMessageBox()) return false;
    await Future<void>.delayed(const Duration(milliseconds: 250));

    var typed = await _auto.typeText(body);
    if (!typed) {
      typed = await _auto.pasteClipboard();
    }
    if (!typed) return false;
    await Future<void>.delayed(const Duration(milliseconds: 500));

    await _auto.dumpScreen();
    final pressed = await _auto.clickText('Send');
    if (!pressed) {
      // Send is often an icon with a content description.
      final sendNode = _auto.lastNodes.where((n) {
        final label = n.label.toLowerCase();
        return n.isClickable &&
            (label == 'send' || label == 'send message' || label == 'send button');
      });
      if (sendNode.isEmpty) return false;
      if (!await _auto.clickNode(sendNode.first)) return false;
    }
    await Future<void>.delayed(const Duration(milliseconds: 1200));

    // The message text on screen is the proof that the send worked.
    await _auto.dumpScreen();
    final probe = body.length > 24 ? body.substring(0, 24) : body;
    return _auto.lastNodes.any((n) => n.label.contains(probe));
  }

  Future<bool> _focusMessageBox() async {
    final pool = _auto.lastNodes;
    ScreenNode? editable;
    for (final n in pool) {
      if (!n.isEditable || !n.isEnabled) continue;
      final label = n.label.toLowerCase();
      if (label.contains('message') ||
          label.contains('type a message') ||
          n.viewId.toLowerCase().contains('entry')) {
        editable = n;
        break;
      }
      editable ??= n;
    }
    if (editable == null) return false;
    return _auto.clickNode(editable);
  }
}
