import 'package:flutter/material.dart';

import 'api_failure.dart';
import 'profile_setup.dart';

/// The client sends only a server-issued preview ID and the user's choice.
class ProgressionPanel extends StatefulWidget {
  const ProgressionPanel({
    super.key,
    required this.workoutId,
    required this.request,
    required this.refresh,
    this.initial,
  });
  final String workoutId;
  final FitnessRequest request;
  final Future<void> Function() refresh;
  final Map<String, dynamic>? initial;

  @override
  State<ProgressionPanel> createState() => _ProgressionPanelState();
}

class _ProgressionPanelState extends State<ProgressionPanel> {
  late Map<String, dynamic>? event = widget.initial;
  bool busy = false;
  String? error;
  String get path => '/workouts/${widget.workoutId}/progression';

  @override
  void didUpdateWidget(ProgressionPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.workoutId != widget.workoutId ||
        oldWidget.initial != widget.initial) {
      event = widget.initial;
      error = null;
    }
  }

  Future<void> run({bool? apply, bool undo = false}) async {
    if (busy) return;
    final id = widget.workoutId;
    final prior = event;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result = await widget.request(
        undo
            ? '/plans/changes/${prior!['id']}/undo'
            : apply == null
            ? '$path/preview'
            : '$path/decision',
        'POST',
        apply == null
            ? {}
            : {'preview_id': prior!['preview_id'], 'apply': apply},
      );
      if (!mounted || id != widget.workoutId) return;
      if (undo) {
        if (result['undone'] != true) throw Exception('未收到撤销回执');
        event = {...prior!, 'undone_by': result['plan_id']};
      } else {
        if (result['workout_id'] != id) throw Exception('未收到对应训练的评估结果');
        event = Map<String, dynamic>.from(result);
      }
      if (apply != null || undo) {
        try {
          await widget.refresh();
        } catch (_) {
          error = '操作已完成，请刷新查看最新计划。';
        }
      }
    } catch (e) {
      if (e is ApiFailure && (e.status == 409 || e.status == 404)) {
        event = null;
      }
      error = '训练记录不受影响。$e';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final value = event;
    final pending = value?['status'] == 'pending';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (value != null)
          PlanChangeCard(
            event: value,
            onUndo:
                !busy &&
                    value['status'] == 'applied' &&
                    value['undone_by'] == null
                ? () => run(undo: true)
                : null,
          ),
        if (busy) const LinearProgressIndicator(),
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (!busy && value == null)
          OutlinedButton(
            onPressed: () => run(),
            child: const Text('查看或重新评估进阶建议'),
          ),
        if (pending) ...[
          const Text('确认后将生成新计划版本。保留原计划会结束本次评估，稍后决定可直接离开。'),
          FilledButton(
            onPressed: busy ? null : () => run(apply: true),
            child: const Text('确认应用到计划'),
          ),
          OutlinedButton(
            onPressed: busy ? null : () => run(apply: false),
            child: const Text('保留原计划'),
          ),
        ],
      ],
    );
  }
}
