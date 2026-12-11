import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/messaging_service.dart';

void main() {
  group('WhatsApp command parsing', () {
    test('send text to a contact on WhatsApp', () {
      final parsed = MessagingService.instance.parse(
        'send hello to Mom on WhatsApp',
      );
      expect(parsed, isNotNull);
      expect(parsed!.text, 'hello');
      expect(parsed.contact?.toLowerCase(), 'mom');
      expect(parsed.firstChat, isFalse);
    });

    test('send a message to a contact saying text', () {
      final parsed = MessagingService.instance.parse(
        'send a message to Ali saying I am late',
      );
      expect(parsed, isNotNull);
      expect(parsed!.text, 'I am late');
      expect(parsed.contact?.toLowerCase(), 'ali');
    });

    test('whatsapp a contact saying text', () {
      final parsed = MessagingService.instance.parse(
        'whatsapp Sara saying see you at 5',
      );
      expect(parsed, isNotNull);
      expect(parsed!.text, 'see you at 5');
      expect(parsed.contact?.toLowerCase(), 'sara');
    });

    test('first chat target is detected', () {
      final parsed = MessagingService.instance.parse(
        'send his intro to first chat on my WhatsApp',
      );
      expect(parsed, isNotNull);
      expect(parsed!.text, 'his intro');
      expect(parsed.firstChat, isTrue);
      expect(parsed.contact, isNull);
    });

    test('only WhatsApp sentences are claimed', () {
      expect(
        MessagingService.looksLikeWhatsAppRequest('open WhatsApp'),
        isFalse,
      );
      expect(
        MessagingService.looksLikeWhatsAppRequest('send hello to Mom on WhatsApp'),
        isTrue,
      );
      expect(
        MessagingService.looksLikeWhatsAppRequest('what is the weather'),
        isFalse,
      );
    });
  });
}
