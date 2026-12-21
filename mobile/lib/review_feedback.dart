import 'package:flutter/material.dart';

const _choices = {'consider': '准备尝试', 'question': '需要讲解', 'decline': '暂不采纳'};

class ReviewFeedback extends StatelessWidget {
  const ReviewFeedback({super.key, required this.review, this.respond});
  final Map review;
  final Future<void> Function(String choice, int version)? respond;

  @override
  Widget build(BuildContext context) {
    if (review['valid'] != true) {
      return const ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text('建议已失效'),
        subtitle: Text('来源或服务授权已变化'),
      );
    }
    final state = review['feedback'] as Map?;
    final choice = state?['choice'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(),
        Text(
          '教练建议 · ${_choices[choice] ?? '等待学员回应'}',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 6),
        Text('${review['text']}'),
        if (respond != null)
          Wrap(
            spacing: 6,
            children: [
              for (final entry in _choices.entries)
                ChoiceChip(
                  label: Text(entry.value),
                  selected: choice == entry.key,
                  onSelected: choice == entry.key
                      ? null
                      : (_) async {
                          final ok = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: Text('向教练反馈「${entry.value}」？'),
                              content: const Text(
                                '教练可看到你的选择。反馈可以修改，不会改变训练计划或生成训练记录。',
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(ctx, false),
                                  child: const Text('取消'),
                                ),
                                FilledButton(
                                  onPressed: () => Navigator.pop(ctx, true),
                                  child: const Text('确认反馈'),
                                ),
                              ],
                            ),
                          );
                          if (ok == true && context.mounted) {
                            await respond!(entry.key, state?['version'] ?? 0);
                          }
                        },
                ),
            ],
          ),
        if (choice == 'question') const Text('可在本服务的聊天中继续讨论这条建议。'),
      ],
    );
  }
}
