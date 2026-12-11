import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/screen_node.dart';
import 'package:private_agent/services/build_handoff_service.dart';

ScreenNode node({
  int index = 1,
  String text = '',
  String desc = '',
  bool editable = false,
  bool clickable = false,
}) {
  return ScreenNode(
    index: index,
    text: text,
    contentDescription: desc,
    className: 'android.widget.EditText',
    viewId: 'com.openai.chatgpt:id/input',
    isClickable: clickable,
    isEditable: editable,
    isScrollable: false,
    isCheckable: false,
    isEnabled: true,
    left: 0,
    top: 0,
    right: 100,
    bottom: 50,
    centerX: 50,
    centerY: 25,
  );
}

void main() {
  group('Handoff button labels', () {
    test('finds Send buttons', () {
      for (final label in [
        'Send',
        'send message',
        'Send prompt',
        'Submit',
        'Ask',
        'Arrow_upward',
      ]) {
        expect(BuildHandoffService.isSendLabel(label), isTrue, reason: label);
      }
      expect(BuildHandoffService.isSendLabel('Search'), isFalse);
      expect(BuildHandoffService.isSendLabel(''), isFalse);
    });

    test('finds Copy buttons and ignores Copy-like editing words', () {
      expect(BuildHandoffService.isCopyLabel('Copy'), isTrue);
      expect(BuildHandoffService.isCopyLabel('copy text'), isTrue);
      expect(BuildHandoffService.isCopyLabel('Copy response'), isTrue);
      expect(BuildHandoffService.isCopyLabel('Copy link'), isTrue);
      expect(BuildHandoffService.isCopyLabel('Cut'), isFalse);
      expect(BuildHandoffService.isCopyLabel('Paste'), isFalse);
    });
  });

  group('Handoff input finding', () {
    test('prefers an editable and clickable node', () {
      final found = BuildHandoffService.findEditable([
        node(index: 1, text: 'ChatGPT'),
        node(index: 2, editable: true),
        node(index: 3, editable: true, clickable: true, desc: 'Message'),
      ]);
      expect(found, isNotNull);
      expect(found!.index, 3);
    });

    test('returns null when the screen has no input', () {
      expect(BuildHandoffService.findEditable([node(text: 'Hello')]), isNull);
    });
  });
}
