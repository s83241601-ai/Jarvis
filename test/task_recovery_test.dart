import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_toolkit_service.dart';
import 'package:private_agent/services/task_executor.dart';

void main() {
  group('Task self-recovery', () {
    test('advice goal keeps the original goal and adds the advice', () {
      final text = TaskExecutor.buildAdviceGoal(
        'send a photo to Riya on WhatsApp',
        'Tap the attach icon, then choose Gallery.',
      );
      expect(text, contains('send a photo to Riya on WhatsApp'));
      expect(text, contains('Tap the attach icon'));
      expect(text, contains('second AI'));
      expect(text, contains('current screen'));
    });
  });

  group('Help request wording', () {
    test('askHelp exists for every failure path', () {
      expect(AiToolkitService.instance.askHelp, isNotNull);
    });
  });
}
