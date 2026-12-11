import 'package:flutter/material.dart';

import '../../services/build_handoff_service.dart';
import '../../services/build_studio_service.dart';

/// JARVIS BUILD STUDIO.
///
/// Turn a development task into a master prompt, then hand the prompt to
/// Freebuff. ChatGPT writes the prompt, or JARVIS writes it with the AI
/// provider set in Settings.
class BuildStudioScreen extends StatefulWidget {
  const BuildStudioScreen({super.key});

  @override
  State<BuildStudioScreen> createState() => _BuildStudioScreenState();
}

class _BuildStudioScreenState extends State<BuildStudioScreen> {
  final _service = BuildStudioService.instance;
  final _handoff = BuildHandoffService.instance;
  final _taskController = TextEditingController();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _service.addListener(_onChanged);
    _handoff.addListener(_onChanged);
    final task = _service.brief?.task;
    if (task != null) _taskController.text = task;
  }

  @override
  void dispose() {
    _service.removeListener(_onChanged);
    _handoff.removeListener(_onChanged);
    _taskController.dispose();
    super.dispose();
  }

  /// Full auto: ChatGPT -> copy -> Freebuff -> send.
  Future<void> _runHandoff() async {
    final brief = _service.brief;
    if (brief == null || _busy) return;
    setState(() => _busy = true);
    try {
      final outcome = await _handoff.runAuto(brief.chatGptRequest);
      if (outcome.prompt.isNotEmpty) {
        await _service.adoptPrompt(outcome.prompt);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(outcome.message),
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 8),
          ),
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _onChanged() {
    if (!mounted) return;
    final task = _service.brief?.task;
    if (task != null && _taskController.text.trim().isEmpty) {
      _taskController.text = task;
    }
    setState(() {});
  }

  Future<void> _run(Future<String> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final message = await action();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(message),
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 6),
          ),
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Color _stageColor(BuildStage stage) => switch (stage) {
    BuildStage.idle => Colors.grey,
    BuildStage.taskReady => Colors.cyanAccent,
    BuildStage.writing => Colors.amber,
    BuildStage.promptReady => Colors.greenAccent,
    BuildStage.error => Colors.redAccent,
  };

  String _sourceLabel(String source) => switch (source) {
    'chatgpt' => 'FROM CHATGPT',
    'jarvis' => 'WRITTEN BY JARVIS',
    'fallback' => 'BUILT-IN TEMPLATE',
    _ => 'READY',
  };

  @override
  Widget build(BuildContext context) {
    final brief = _service.brief;
    final prompt = brief?.masterPrompt ?? '';
    final words = prompt.trim().isEmpty
        ? 0
        : prompt.trim().split(RegExp(r'\s+')).length;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'BUILD STUDIO',
          style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 1.2),
        ),
      ),
      body: ListenableBuilder(
        listenable: Listenable.merge([_service, _handoff]),
        builder: (context, _) {
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.architecture_rounded,
                            size: 30,
                            color: _stageColor(_service.stage),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'JARVIS BUILD STUDIO',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: 1.1,
                                  ),
                                ),
                                Text(
                                  switch (_service.stage) {
                                    BuildStage.idle => 'WAITING FOR A TASK',
                                    BuildStage.taskReady => 'TASK UNDERSTOOD',
                                    BuildStage.writing =>
                                      'WRITING MASTER PROMPT',
                                    BuildStage.promptReady =>
                                      'MASTER PROMPT READY',
                                    BuildStage.error => 'NEEDS ATTENTION',
                                  },
                                  style: TextStyle(
                                    color: _stageColor(_service.stage),
                                    fontWeight: FontWeight.w700,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (brief != null)
                            Text(
                              brief.projectType.toUpperCase(),
                              style: const TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: Colors.white54,
                                letterSpacing: 1,
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Task to master prompt to Freebuff.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // 1. Task input
              TextField(
                controller: _taskController,
                minLines: 1,
                maxLines: 4,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(
                  labelText: 'What should I build?',
                  hintText: 'A website with many mini games to play for free',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (value) => _run(() => _service.startTask(value)),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _run(
                              () => _service.startTask(
                                _taskController.text,
                                autoWrite: true,
                              ),
                            ),
                      icon: const Icon(Icons.auto_awesome_rounded, size: 18),
                      label: const Text('Write my master prompt'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: 'Clear',
                    onPressed: _busy
                        ? null
                        : () {
                            _taskController.clear();
                            _service.reset();
                          },
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                ],
              ),

              if (_service.error != null) ...[
                const SizedBox(height: 12),
                Card(
                  color: Colors.red.withValues(alpha: 0.12),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.error_outline,
                          color: Colors.redAccent,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _service.error!,
                            style: const TextStyle(fontSize: 12, height: 1.4),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],

              if (brief != null) ...[
                const SizedBox(height: 18),
                _sectionTitle('1. UNDERSTOOD TASK'),
                const SizedBox(height: 8),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          brief.task,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            height: 1.35,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Project type: ${brief.projectType}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          onPressed: _busy
                              ? null
                              : () => _run(_service.openChatGpt),
                          icon: const Icon(Icons.open_in_new_rounded, size: 18),
                          label: const Text(
                            'Ask ChatGPT for the master prompt',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 18),
                _sectionTitle('FULL AUTO'),
                const SizedBox(height: 8),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'JARVIS opens ChatGPT, types the request, sends it, '
                          'copies the master prompt, opens Freebuff, pastes the '
                          'prompt and sends it.',
                          style: TextStyle(fontSize: 12, height: 1.45),
                        ),
                        const SizedBox(height: 10),
                        FilledButton.icon(
                          onPressed: _busy || _handoff.isRunning
                              ? null
                              : _runHandoff,
                          icon: const Icon(Icons.memory_rounded, size: 18),
                          label: const Text('Run full auto'),
                        ),
                        if (_handoff.status.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Text(
                            _handoff.status,
                            style: TextStyle(
                              fontSize: 11,
                              height: 1.4,
                              color: _handoff.stage == HandoffStage.failed
                                  ? Colors.amber
                                  : Colors.cyanAccent,
                            ),
                          ),
                        ],
                        const SizedBox(height: 8),
                        const Text(
                          'Needs the accessibility service. A login, paywall or '
                          '"verify you are human" screen stops it, and the text '
                          'stays on your clipboard.',
                          style: TextStyle(
                            fontSize: 10,
                            height: 1.4,
                            color: Colors.white54,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 18),
                _sectionTitle('2. MASTER PROMPT'),
                const SizedBox(height: 8),
                if (prompt.isEmpty)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'No prompt yet. Ask ChatGPT, or let me write it.',
                            style: TextStyle(fontSize: 13, height: 1.4),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              OutlinedButton.icon(
                                onPressed: _service.isBusy
                                    ? null
                                    : () =>
                                          _run(_service.writePromptWithJarvis),
                                icon: const Icon(
                                  Icons.edit_note_rounded,
                                  size: 18,
                                ),
                                label: const Text('JARVIS writes it'),
                              ),
                              OutlinedButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () => _run(_service.useClipboardPrompt),
                                icon: const Icon(
                                  Icons.content_paste_rounded,
                                  size: 18,
                                ),
                                label: const Text('Use ChatGPT reply'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.cyan.withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  _sourceLabel(brief.promptSource),
                                  style: const TextStyle(
                                    fontSize: 9,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: 0.8,
                                    color: Colors.cyanAccent,
                                  ),
                                ),
                              ),
                              const Spacer(),
                              Text(
                                '$words words',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 320),
                            child: SingleChildScrollView(
                              child: SelectableText(
                                prompt,
                                style: const TextStyle(
                                  fontSize: 12,
                                  height: 1.5,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FilledButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () => _run(_service.sendToFreebuff),
                                icon: const Icon(
                                  Icons.rocket_launch_rounded,
                                  size: 18,
                                ),
                                label: const Text('Send to Freebuff'),
                              ),
                              OutlinedButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () => _run(_service.copyPrompt),
                                icon: const Icon(Icons.copy_rounded, size: 18),
                                label: const Text('Copy'),
                              ),
                              OutlinedButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () => _run(_service.useClipboardPrompt),
                                icon: const Icon(
                                  Icons.content_paste_rounded,
                                  size: 18,
                                ),
                                label: const Text('Replace with clipboard'),
                              ),
                            ],
                          ),
                          if (_service.lastHandoff != null) ...[
                            const SizedBox(height: 10),
                            Text(
                              _service.lastHandoff!,
                              style: const TextStyle(
                                fontSize: 12,
                                color: Colors.greenAccent,
                                height: 1.4,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),

                if (brief.ideas.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  _sectionTitle('IDEAS'),
                  const SizedBox(height: 8),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final idea in brief.ideas)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: Text(
                                '• $idea',
                                style: const TextStyle(
                                  fontSize: 12,
                                  height: 1.4,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],

              const SizedBox(height: 18),
              _sectionTitle('HOW IT WORKS'),
              const SizedBox(height: 8),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: const [
                      Text(
                        '1. Tell JARVIS what to develop. It understands the task and names the project type.',
                        style: TextStyle(fontSize: 12, height: 1.45),
                      ),
                      SizedBox(height: 6),
                      Text(
                        '2. JARVIS writes a master prompt request. ChatGPT turns it into a full master prompt.',
                        style: TextStyle(fontSize: 12, height: 1.45),
                      ),
                      SizedBox(height: 6),
                      Text(
                        '3. JARVIS copies the master prompt and opens Freebuff. Paste it, send it, and the build starts.',
                        style: TextStyle(fontSize: 12, height: 1.45),
                      ),
                      SizedBox(height: 10),
                      Text(
                        'JARVIS cannot read the ChatGPT reply by itself. Copy the reply, then tap "Use ChatGPT reply". '
                        'JARVIS cannot type inside Freebuff either, so the prompt goes to the clipboard and you paste it.',
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.45,
                          color: Colors.white54,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _sectionTitle(String text) {
    return Text(
      text,
      style: const TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w900,
        letterSpacing: 1.2,
        color: Colors.white54,
      ),
    );
  }
}
