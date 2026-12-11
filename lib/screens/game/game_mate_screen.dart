import 'package:flutter/material.dart';

import '../../services/game_mate_service.dart';

/// JARVIS GAME MATE control screen.
///
/// Analyse the open game, start or stop the play loop, and read the move log.
class GameMateScreen extends StatefulWidget {
  const GameMateScreen({super.key});

  @override
  State<GameMateScreen> createState() => _GameMateScreenState();
}

class _GameMateScreenState extends State<GameMateScreen> {
  final _service = GameMateService.instance;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _service.addListener(_onChanged);
  }

  @override
  void dispose() {
    _service.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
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
            duration: const Duration(seconds: 5),
          ),
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Color _stateColor() => switch (_service.state) {
    GameMateState.idle => Colors.grey,
    GameMateState.analyzing => Colors.amber,
    GameMateState.ready => Colors.greenAccent,
    GameMateState.playing => Colors.cyanAccent,
    GameMateState.stopped => Colors.orange,
    GameMateState.error => Colors.redAccent,
  };

  String get _stateLabel => switch (_service.state) {
    GameMateState.idle => 'IDLE',
    GameMateState.analyzing => 'ANALYSING GAME',
    GameMateState.ready => 'READY TO PLAY',
    GameMateState.playing => 'PLAYING',
    GameMateState.stopped => 'STOPPED',
    GameMateState.error => 'ERROR',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final profile = _service.profile;
    final playing = _service.isPlaying;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'GAME MATE',
          style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 1.2),
        ),
      ),
      body: ListenableBuilder(
        listenable: _service,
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
                            Icons.sports_esports_rounded,
                            color: _stateColor(),
                            size: 30,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'JARVIS GAME MATE',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: 1.1,
                                  ),
                                ),
                                Text(
                                  _stateLabel,
                                  style: TextStyle(
                                    color: _stateColor(),
                                    fontWeight: FontWeight.w700,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (_service.actionsPlayed > 0)
                            Text(
                              '${_service.actionsPlayed} moves',
                              style: theme.textTheme.bodySmall,
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Open a game and say "Jarvis, let\'s play together". '
                        'JARVIS reads the screen, learns the goal, and says '
                        'when it is ready. Then say "now you play".',
                        style: theme.textTheme.bodySmall?.copyWith(
                          height: 1.45,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            onPressed: _busy || playing
                                ? null
                                : () => _run(_service.prepareGame),
                            icon: const Icon(
                              Icons.visibility_rounded,
                              size: 18,
                            ),
                            label: const Text('Analyse game'),
                          ),
                          FilledButton.icon(
                            onPressed: _busy || playing || !_service.isReady
                                ? null
                                : () => _run(_service.beginPlay),
                            icon: const Icon(
                              Icons.play_arrow_rounded,
                              size: 18,
                            ),
                            label: const Text('Play for me'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _busy || !playing
                                ? null
                                : () => _run(_service.stopPlaying),
                            icon: const Icon(Icons.stop_rounded, size: 18),
                            label: const Text('Stop'),
                          ),
                          TextButton.icon(
                            onPressed: _busy
                                ? null
                                : () => _run(() async {
                                    await _service.reset();
                                    return 'Game Mate reset.';
                                  }),
                            icon: const Icon(Icons.refresh_rounded, size: 18),
                            label: const Text('Reset'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              if (profile != null)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                profile.game,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                            Text(
                              '${profile.confidence}% sure',
                              style: theme.textTheme.labelSmall,
                            ),
                          ],
                        ),
                        if (profile.genre.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(profile.genre, style: theme.textTheme.bodySmall),
                        ],
                        if (profile.goal.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Text(
                            'GOAL',
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                              letterSpacing: 1.1,
                            ),
                          ),
                          Text(profile.goal, style: theme.textTheme.bodyMedium),
                        ],
                        if (profile.strategy.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Text(
                            'PLAN',
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                              letterSpacing: 1.1,
                            ),
                          ),
                          Text(
                            profile.strategy,
                            style: theme.textTheme.bodySmall?.copyWith(
                              height: 1.4,
                            ),
                          ),
                        ],
                        if (profile.controls.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Text(
                            'CONTROLS',
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                              letterSpacing: 1.1,
                            ),
                          ),
                          const SizedBox(height: 4),
                          for (final control in profile.controls)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 3),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text('• '),
                                  Expanded(
                                    child: Text(
                                      control,
                                      style: theme.textTheme.bodySmall,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 12),
              if (_service.lastResult != null)
                Card(
                  color: theme.colorScheme.surfaceContainerHighest,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Text(
                      _service.lastResult!,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                ),
              const SizedBox(height: 12),
              Text(
                'MOVE LOG',
                style: theme.textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.2,
                ),
              ),
              const SizedBox(height: 4),
              if (_service.log.isEmpty)
                Text('No moves yet.', style: theme.textTheme.bodySmall),
              for (final line in _service.log)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Text(
                    line,
                    style: theme.textTheme.bodySmall?.copyWith(height: 1.35),
                  ),
                ),
              const SizedBox(height: 16),
              Card(
                color: Colors.amber.withValues(alpha: 0.08),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Text(
                    'Real limits: each move needs a screenshot and an AI reply, '
                    'so JARVIS is slow. Puzzles, card and turn-based games work '
                    'best. Fast action games are very hard. Games that block '
                    'screenshots cannot be played. JARVIS never taps payment '
                    'buttons and refuses real-money betting games.',
                    style: theme.textTheme.bodySmall?.copyWith(height: 1.45),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
