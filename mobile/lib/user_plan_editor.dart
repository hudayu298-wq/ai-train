import 'package:flutter/material.dart';

import 'coach_resources.dart';
import 'cycle_plan_panel.dart';
import 'training_plan_overview.dart';
import 'ui_components.dart';

class UserPlanEditor extends StatefulWidget {
  const UserPlanEditor({
    super.key,
    required this.post,
    required this.onSaved,
    required this.exercises,
    this.rmRecords = const [],
    this.compact = false,
    this.autoGenerate = false,
    this.exerciseDetails = const {},
    this.currentPlan,
    this.onCompleteProfile,
    this.futureWeek,
  });
  final Future<dynamic> Function(String, Map<String, dynamic>) post;
  final Future<void> Function() onSaved;
  final Map<String, String> exercises;
  final Map<String, Map<String, dynamic>> exerciseDetails;
  final List<dynamic> rmRecords;
  final bool compact, autoGenerate;
  final Map<String, dynamic>? currentPlan;
  final VoidCallback? onCompleteProfile;
  final Map<String, dynamic>? futureWeek;
  @override
  State<UserPlanEditor> createState() => _UserPlanEditorState();
}

class _UserPlanEditorState extends State<UserPlanEditor> {
  final title = TextEditingController();
  final day = TextEditingController();
  final weight = TextEditingController();
  final sets = TextEditingController();
  final reps = TextEditingController();
  final rest = TextEditingController();
  final rir = TextEditingController();
  final dayGoal = TextEditingController();
  final dayMetadata = <String, Map<String, dynamic>>{};
  final groupOverrides = <String, List<List<String>>>{};
  String selectedFocus = 'full_body', selectedMethod = 'straight_sets';
  String? selectedPrimary;
  String exercise = 'bench';
  String movementCategory = '', bodyRegion = '';
  bool busy = false, editingCurrent = false;
  int? editing;
  String? message;
  final List<Map<String, dynamic>> entries = [];
  Map<String, dynamic>? assessment;
  Map<String, dynamic>? aiDraft;
  String? generationId, basePlanId;
  Map<String, dynamic>? get editorSource =>
      aiDraft ?? widget.futureWeek ?? widget.currentPlan;

  @override
  void initState() {
    super.initState();
    exercise = widget.exercises.keys.firstOrNull ?? '';
    final plan = widget.currentPlan;
    if (plan != null) {
      basePlanId = plan['id'];
      if (widget.futureWeek == null &&
          !widget.compact &&
          plan['source'] == 'ai') {
        aiDraft = plan;
      }
      title.text = plan['name'];
      for (final d in editorSource!['days']) {
        for (final e in d['exercises']) {
          entries.add({'day': d['name'], ...Map<String, dynamic>.from(e)});
        }
      }
    }
    if (widget.autoGenerate) {
      WidgetsBinding.instance.addPostFrameCallback((_) => generate());
    }
  }

  String movementFor(String id) =>
      widget.exerciseDetails[id]?['movement_pattern'] as String? ?? '未分类';

  List<String> movementsFor(String id) =>
      (widget.exerciseDetails[id]?['joint_action_categories'] as List?)
          ?.map((v) => '$v')
          .toList() ??
      [movementFor(id)];

  List<String> regionsFor(String id) =>
      (widget.exerciseDetails[id]?['body_regions'] as List? ?? [])
          .map((v) => '$v')
          .toList();

  List<String> get movementCategories =>
      (widget.exercises.keys
          .where(
            (id) => bodyRegion.isEmpty || regionsFor(id).contains(bodyRegion),
          )
          .expand(movementsFor)
          .toSet()
          .toList()
        ..sort());

  List<String> get bodyRegions =>
      (widget.exercises.keys
          .where(
            (id) =>
                movementCategory.isEmpty ||
                movementsFor(id).contains(movementCategory),
          )
          .expand(regionsFor)
          .toSet()
          .toList()
        ..sort());

  Map<String, String> get filteredExercises => {
    for (final e in widget.exercises.entries)
      if ((movementCategory.isEmpty ||
              movementsFor(e.key).contains(movementCategory)) &&
          (bodyRegion.isEmpty || regionsFor(e.key).contains(bodyRegion)))
        e.key: e.value,
  };

  void filterExercises({String? category, String? region}) {
    if (category != null) {
      movementCategory = category;
      if (!bodyRegions.contains(bodyRegion)) bodyRegion = '';
    }
    if (region != null) {
      bodyRegion = region;
      if (!movementCategories.contains(movementCategory)) movementCategory = '';
    }
    normalizeExerciseSelection();
  }

  void normalizeExerciseSelection() {
    if (!filteredExercises.containsKey(exercise)) {
      exercise = filteredExercises.keys.firstOrNull ?? '';
    }
  }

  @override
  void didUpdateWidget(covariant UserPlanEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    final allCategories = widget.exercises.keys.expand(movementsFor).toSet();
    if (!allCategories.contains(movementCategory)) movementCategory = '';
    if (!bodyRegions.contains(bodyRegion)) bodyRegion = '';
    normalizeExerciseSelection();
  }

  @override
  void dispose() {
    for (final c in [title, day, weight, sets, reps, rest, rir, dayGoal]) {
      c.dispose();
    }
    super.dispose();
  }

  double numeric(TextEditingController c) {
    final n = double.tryParse(c.text);
    if (n == null || !n.isFinite) throw Exception('请填写有效数值');
    return n;
  }

  int integer(TextEditingController c) {
    final n = int.tryParse(c.text);
    if (n == null) throw Exception('组数、次数与休息秒数请填写整数');
    return n;
  }

  Widget field(String label, TextEditingController c, {bool text = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: TextField(
          controller: c,
          keyboardType: text
              ? TextInputType.text
              : const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: label,
            border: const OutlineInputBorder(),
          ),
        ),
      );
  Widget selector(
    String label,
    String value,
    ValueChanged<String> change, {
    Map<String, String>? options,
  }) {
    final choices = options ?? widget.exercises;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: DropdownButtonFormField<String>(
        key: ValueKey('$label-$value-${choices.keys.join(',')}'),
        initialValue: choices.containsKey(value) ? value : null,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
        ),
        items: choices.entries
            .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
            .toList(),
        onChanged: busy || choices.isEmpty
            ? null
            : (v) {
                if (v != null) setState(() => change(v));
              },
      ),
    );
  }

  Future<void> run(Future<void> Function() work) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = null;
    });
    try {
      await work();
    } catch (e) {
      if (mounted) setState(() => message = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Map<String, dynamic> payload() {
    if (editing != null) throw Exception('请先更新正在编辑的动作，再保存或评估');
    if (title.text.trim().isEmpty || entries.isEmpty) {
      throw Exception('请填写计划名称并添加至少一个动作');
    }
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final e in entries) {
      groups.putIfAbsent(e['day'], () => []).add({
        for (final k in [
          'exercise_id',
          'weight_kg',
          'sets',
          'reps',
          'rest_seconds',
          'target_rir',
        ])
          if (k != 'target_rir' || e[k] != null) k: e[k],
      });
    }
    final editedDays = <Map<String, dynamic>>[
      for (final d in groups.entries)
        {
          'name': d.key,
          'exercises': d.value,
          for (final original in editorSource?['days'] ?? [])
            if (original['name'] == d.key)
              for (final key in [
                'weekday',
                'start_time',
                'duration_minutes',
                'focus',
                'session_goal',
                'training_method',
                'primary_exercise_id',
              ])
                if (original[key] != null) key: original[key],
          ...?dayMetadata[d.key],
          'execution_groups': groupsFor(d.key),
        },
    ];
    if (widget.futureWeek case final week?) {
      final plan = widget.currentPlan!;
      return {
        'name': plan['name'],
        'base_plan_id': plan['id'],
        'edited_cycle_week': week['week'],
        'days': plan['days'],
        'cycle_schedule': [
          for (final original in plan['cycle_schedule'])
            if (original['week'] == week['week'])
              {
                'week': week['week'],
                'phase': week['phase'],
                'purpose': week['purpose'],
                'days': editedDays,
              }
            else
              {
                'week': original['week'],
                'phase': original['phase'],
                'purpose': original['purpose'],
                'days': original['days'],
              },
        ],
      };
    }
    return {
      'name': title.text.trim(),
      if (generationId != null) 'generation_id': generationId,
      if (generationId == null && basePlanId != null)
        'base_plan_id': basePlanId,
      'days': editedDays,
    };
  }

  Map<String, dynamic> previewPlan(Map<String, dynamic> source) {
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final e in entries) {
      groups.putIfAbsent(e['day'], () => []).add(e);
    }
    return {
      ...source,
      'name': title.text,
      'days': [
        for (final group in groups.entries)
          {
            for (final original in source['days'] ?? [])
              if (original['name'] == group.key)
                ...Map<String, dynamic>.from(original),
            'name': group.key,
            'exercises': group.value,
            ...?dayMetadata[group.key],
            'execution_groups': groupsFor(group.key),
          },
      ],
    };
  }

  List<List<String>> groupsFor(String name) {
    final ids = entries
        .where((e) => e['day'] == name)
        .map((e) => e['exercise_id'])
        .toSet();
    final original = (editorSource?['days'] as List? ?? [])
        .where((d) => d['name'] == name)
        .firstOrNull;
    final groups =
        groupOverrides[name] ??
        (original?['execution_groups'] as List? ?? [])
            .map((group) => List<String>.from(group as List))
            .toList();
    return groups
        .map((group) => group.where(ids.contains).toList())
        .where((group) => group.length >= 2)
        .toList();
  }

  Future<void> addGroup(String name) async {
    final existing = groupsFor(name);
    final assigned = existing.expand((group) => group).toSet();
    final ids = entries
        .where((e) => e['day'] == name && !assigned.contains(e['exercise_id']))
        .map((e) => e['exercise_id'] as String)
        .toSet();
    final selected = <String>[];
    final result = await showDialog<List<String>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text('$name · 新建交替组'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('依执行顺序选择 2 至 4 个动作。'),
                for (final id in ids)
                  CheckboxListTile(
                    value: selected.contains(id),
                    title: Text(widget.exercises[id] ?? id),
                    subtitle: selected.contains(id)
                        ? Text('第 ${selected.indexOf(id) + 1} 个')
                        : null,
                    onChanged: !selected.contains(id) && selected.length == 4
                        ? null
                        : (checked) => update(() {
                            if (checked == true) {
                              selected.add(id);
                            } else {
                              selected.remove(id);
                            }
                          }),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: selected.length < 2
                  ? null
                  : () => Navigator.pop(context, selected),
              child: const Text('使用顺序'),
            ),
          ],
        ),
      ),
    );
    if (result != null && mounted) {
      setState(() => groupOverrides[name] = [...existing, result]);
    }
  }

  Widget groupEditor() => ExpansionTile(
    title: const Text('计划交替组'),
    subtitle: const Text('开练时继承动作顺序，休息仍按计划确认'),
    children: [
      for (final name in entries.map((e) => e['day'] as String).toSet()) ...[
        for (final group in groupsFor(name))
          ListTile(
            title: Text(name),
            subtitle: Text(
              group.map((id) => widget.exercises[id] ?? id).join(' → '),
            ),
            trailing: IconButton(
              tooltip: '移除此交替组',
              icon: const Icon(Icons.remove_circle_outline),
              onPressed: busy
                  ? null
                  : () => setState(
                      () => groupOverrides[name] = groupsFor(name)
                          .where(
                            (candidate) => !candidate.every(group.contains),
                          )
                          .toList(),
                    ),
            ),
          ),
        if (entries
                .where((e) => e['day'] == name)
                .map((e) => e['exercise_id'])
                .toSet()
                .difference(groupsFor(name).expand((group) => group).toSet())
                .length >=
            2)
          TextButton(
            onPressed: busy ? null : () => addGroup(name),
            child: Text('为 $name 添加交替组'),
          ),
      ],
    ],
  );

  Future<void> suggestAlternatives() async {
    final name = day.text.trim();
    final source = exercise;
    final original = (editorSource?['days'] as List? ?? [])
        .where((d) => d['name'] == name)
        .firstOrNull;
    final focus = dayMetadata[name]?['focus'] ?? original?['focus'];
    final exclude = entries
        .where((e) => e['day'] == name)
        .map((e) => e['exercise_id'] as String)
        .toList();
    final options = filters;
    final choice = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => CoachResources(
          available: widget.exercises.keys.toSet(),
          load: (different) => widget.post('/training/alternatives', {
            'exercise_id': source,
            'exclude': exclude,
            'filters': options,
            'focus': ?focus,
            'different_equipment': different,
          }),
        ),
      ),
    );
    if (!mounted || choice == null || !widget.exercises.containsKey(choice)) return;
    setState(() {
      movementCategory = '';
      bodyRegion = '';
      exercise = choice;
      weight.clear();
      assessment = null;
      message = '已选入编辑区，请重新核对负重和组次，保存计划后生效。';
    });
  }

  void addEntry() {
    try {
      if (!filteredExercises.containsKey(exercise)) {
        throw Exception('请先选择可用的计划动作');
      }
      if (day.text.trim().isEmpty) throw Exception('请填写训练日名称');
      for (var i = 0; i < entries.length; i++) {
        if (i != editing && entries[i]['day'] == day.text.trim() && entries[i]['exercise_id'] == exercise) {
          throw Exception('这个训练日已有该动作，请编辑已有条目');
        }
      }
      final w = weight.text.trim().isEmpty ? null : numeric(weight),
          s = integer(sets),
          r = integer(reps),
          pause = integer(rest);
      final reserve = rir.text.trim().isEmpty ? null : integer(rir);
      if ((w != null && (w <= 0 || w > 500)) ||
          s < 1 ||
          s > 20 ||
          r < 1 ||
          r > 100 ||
          pause < 0 ||
          pause > 1800) {
        throw Exception('请检查重量、组次和休息范围');
      }
      if (reserve != null && (reserve < 0 || reserve > 10)) {
        throw Exception('余力请填写0至10次，或留空待确认');
      }
      setState(() {
        final e = {
          'day': day.text.trim(),
          'exercise_id': exercise,
          'weight_kg': w,
          'sets': s,
          'reps': r,
          'rest_seconds': pause,
          'target_rir': reserve,
        };
        if (editing == null) {
          entries.add(e);
        } else {
          final previous = entries[editing!];
          final name = day.text.trim();
          final oldId = previous['exercise_id'];
          if (previous['day'] == name && oldId != exercise) {
            groupOverrides[name] = [
              for (final group in groupsFor(name))
                [for (final id in group) id == oldId ? exercise : id],
            ];
            if (selectedPrimary == oldId) {
              selectedPrimary = exercise;
              dayMetadata[name] = {...?dayMetadata[name], 'primary_exercise_id': exercise};
            }
          }
          entries[editing!] = e;
        }
        editing = null;
        assessment = null;
        message = null;
      });
    } catch (e) {
      setState(() => message = e.toString());
    }
  }

  void updateDayDetails() {
    final name = day.text.trim();
    final ids = entries
        .where((e) => e['day'] == name)
        .map((e) => '${e['exercise_id']}')
        .toList();
    setState(() {
      if (ids.isEmpty || dayGoal.text.trim().isEmpty) {
        message = '请先添加该训练日的动作，并填写本次训练目标';
        return;
      }
      dayMetadata[name] = {
        'focus': selectedFocus,
        'session_goal': dayGoal.text.trim(),
        'training_method': selectedMethod,
        'primary_exercise_id': ids.contains(selectedPrimary)
            ? selectedPrimary
            : ids.first,
      };
      message = '已更新该训练日说明，确认保存计划后生效';
    });
  }

  final excludedEquipment = <String>{}, excludedRegions = <String>{};
  String difficultyLimit = '';

  Map<String, dynamic> get filters => {
    if (excludedEquipment.isNotEmpty)
      'excluded_equipment': excludedEquipment.toList(),
    if (excludedRegions.isNotEmpty)
      'excluded_regions': excludedRegions.toList(),
    if (difficultyLimit.isNotEmpty) 'max_difficulty': difficultyLimit,
  };

  Widget generationFilters() {
    final equipment = <String>{}, regions = <String>{};
    for (final e in widget.exerciseDetails.values) {
      equipment.addAll(
        (e['equipment'] as String? ?? '')
            .split(RegExp(r'[/、,，+]'))
            .map((v) => v.trim())
            .where((v) => v.isNotEmpty),
      );
      regions.addAll((e['body_regions'] as List? ?? []).whereType<String>());
    }
    Widget exclude(String title, Set<String> options, Set<String> chosen) =>
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title),
            Wrap(
              spacing: 6,
              children: [
                for (final option in options.toList()..sort())
                  FilterChip(
                    label: Text(option),
                    selected: chosen.contains(option),
                    onSelected: busy
                        ? null
                        : (on) => setState(() {
                            if (on) {
                              chosen.add(option);
                            } else {
                              chosen.remove(option);
                            }
                          }),
                  ),
              ],
            ),
          ],
        );
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text(filters.isEmpty ? '本次生成限制' : '已设置本次生成限制'),
      subtitle: const Text('用于生成计划和查找替代动作，不会修改画像。请核对器械和实际训练部位。'),
      children: [
        DropdownButtonFormField<String>(
          initialValue: difficultyLimit,
          decoration: const InputDecoration(labelText: '动作难度上限'),
          items: [
            for (final item in const {
              '': '沿用默认规则',
              'beginner': '初级',
              'intermediate': '中级',
              'advanced': '高级',
            }.entries)
              DropdownMenuItem(value: item.key, child: Text(item.value)),
          ],
          onChanged: busy
              ? null
              : (v) => setState(() => difficultyLimit = v ?? ''),
        ),
        const SizedBox(height: 12),
        exclude('排除不可用器械', equipment, excludedEquipment),
        exclude('排除暂不训练的部位', regions, excludedRegions),
      ],
    );
  }

  Future<void> generate() => run(() async {
    final result = Map<String, dynamic>.from(
      await widget.post(
        filters.isEmpty ? '/plans/generate' : '/plans/generate/filtered',
        filters,
      ),
    );
    if (!mounted) return;
    setState(() {
      aiDraft = result;
      generationId = result['generation_id'];
      basePlanId = null;
      title.text = result['name'];
      dayMetadata.clear();
      groupOverrides.clear();
      entries.clear();
      for (final d in result['days']) {
        for (final e in d['exercises']) {
          entries.add({'day': d['name'], ...Map<String, dynamic>.from(e)});
        }
      }
      editing = null;
      assessment = Map<String, dynamic>.from(result['assessment']);
      message = 'AI草稿已生成，请检查下方动作与负荷，确认后保存';
    });
  });

  Widget confirmButton() => FilledButton(
    onPressed: busy
        ? null
        : () => run(() async {
            final result = await widget.post('/plans', payload());
            await widget.onSaved();
            if (mounted) {
              setState(() {
                assessment = Map<String, dynamic>.from(result['assessment']);
                message = '计划已确认保存';
              });
            }
          }),
    child: Text(
      widget.futureWeek != null
          ? '确认保存第${widget.futureWeek!['week']}周'
          : widget.compact
          ? (aiDraft == null ? '保存修改' : '确认使用这个计划')
          : '保存我的计划并评估',
    ),
  );

  List<Widget> editorControls() => [
    const Divider(height: 28),
    Text('检查与调整计划草稿', style: Theme.of(context).textTheme.titleLarge),
    const Text('重量为空表示待确认；开始该动作前应先填写合适的负荷。'),
    if (widget.futureWeek == null) field('计划名称', title, text: true),
    field('训练日名称（如周一）', day, text: true),
    ExpansionTile(
      title: const Text('编辑该训练日的目标与训练法'),
      children: [
        field('本次训练目标', dayGoal, text: true),
        selector(
          '本次训练部位',
          selectedFocus,
          (v) => selectedFocus = v,
          options: focusLabels,
        ),
        selector(
          '本次训练法',
          selectedMethod,
          (v) => selectedMethod = v,
          options: {...methodChoices}..remove('auto'),
        ),
        OutlinedButton(
          onPressed: busy ? null : updateDayDetails,
          child: const Text('更新训练日说明'),
        ),
      ],
    ),
    selector(
      '关节动作分类',
      movementCategory,
      (v) => filterExercises(category: v),
      options: {
        '': '全部关节动作',
        for (final category in movementCategories) category: category,
      },
    ),
    selector(
      '训练部位',
      bodyRegion,
      (v) => filterExercises(region: v),
      options: {'': '全部训练部位', for (final region in bodyRegions) region: region},
    ),
    selector('计划动作', exercise, (v) => exercise = v, options: filteredExercises),
    if (movementCategory.isNotEmpty || bodyRegion.isNotEmpty)
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: busy
              ? null
              : () => setState(() {
                  movementCategory = '';
                  bodyRegion = '';
                  normalizeExerciseSelection();
                }),
          icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
          label: const Text('清除动作筛选'),
        ),
      ),
    Text(
      filteredExercises.isEmpty
          ? '当前分类与部位下没有可用动作，请调整筛选。'
          : '可选 ${filteredExercises.length} 个负重动作。',
    ),
    if (filteredExercises.containsKey(exercise) &&
        widget.exerciseDetails.containsKey(exercise))
      Text(
        '${movementFor(exercise)} · 训练部位：${regionsFor(exercise).join('、')}\n${widget.exerciseDetails[exercise]?['weight_basis'] ?? ''}',
      ),
    if (filteredExercises.containsKey(exercise) && widget.futureWeek?['phase'] != 'deload')
      OutlinedButton.icon(
        onPressed: busy ? null : suggestAlternatives,
        icon: const Icon(Icons.swap_horiz),
        label: const Text('查找替代动作'),
      ),
    field('计划重量 / kg', weight),
    field('组数', sets),
    field('每组次数', reps),
    field('组间休息 / 秒', rest),
    field('目标余力 / 次（可留空）', rir),
    OutlinedButton(
      onPressed: busy || !filteredExercises.containsKey(exercise)
          ? null
          : addEntry,
      child: Text(editing == null ? '添加到计划' : '更新该动作'),
    ),
    for (int i = 0; i < entries.length; i++)
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(
          '${entries[i]['day']} · ${widget.exercises[entries[i]['exercise_id']]}',
        ),
        subtitle: Text(
          '${entries[i]['weight_kg'] == null ? '重量待确认' : '${entries[i]['weight_kg']}kg'} · ${entries[i]['sets']} × ${entries[i]['reps']} · 余力${entries[i]['target_rir'] ?? '待确认'}次 · 休息${entries[i]['rest_seconds']}秒',
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: const Icon(Icons.edit_outlined),
              onPressed: busy
                  ? null
                  : () => setState(() {
                      final e = entries[i];
                      editing = i;
                      day.text = e['day'];
                      final original = {
                        ...Map<String, dynamic>.from(
                          (editorSource?['days'] as List? ?? [])
                              .where((d) => d['name'] == e['day'])
                              .firstOrNull ?? {},
                        ),
                        ...?dayMetadata[e['day']],
                      };
                      dayGoal.text = '${original['session_goal'] ?? ''}';
                      selectedFocus = original['focus'] ?? 'full_body';
                      selectedMethod =
                          original['training_method'] ?? 'straight_sets';
                      selectedPrimary = original['primary_exercise_id'];
                      exercise = e['exercise_id'];
                      movementCategory = '';
                      bodyRegion = '';
                      weight.text = e['weight_kg'] == null
                          ? ''
                          : '${e['weight_kg']}';
                      sets.text = '${e['sets']}';
                      reps.text = '${e['reps']}';
                      rest.text = '${e['rest_seconds']}';
                      rir.text = e['target_rir'] == null
                          ? ''
                          : '${e['target_rir']}';
                    }),
            ),
            IconButton(
              icon: const Icon(Icons.delete_outline),
              onPressed: busy
                  ? null
                  : () => setState(() {
                      entries.removeAt(i);
                      editing = null;
                      assessment = null;
                    }),
            ),
          ],
        ),
      ),
    groupEditor(),
    if (widget.futureWeek == null)
      OutlinedButton(
        onPressed: busy
            ? null
            : () => run(() async {
                final result = await widget.post('/plans/assess', payload());
                if (mounted) {
                  setState(
                    () => assessment = Map<String, dynamic>.from(result),
                  );
                }
              }),
        child: const Text('仅评估草稿'),
      ),
    if (!widget.compact) confirmButton(),
    if (assessment != null) ...[
      Text(assessment!['note']),
      for (final item in assessment!['items'])
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(
            '${item['day']} · ${widget.exercises[item['exercise_id']]}',
          ),
          subtitle: Text(
            '${item['load_percent'] == null ? '暂无可用RM评估' : '相对负荷 ${item['load_percent']}% · 1RM参考 ${item['reference_1rm_kg']}kg'}\n${item['message']}',
          ),
        ),
    ],
  ];

  @override
  Widget build(BuildContext context) {
    if (widget.futureWeek case final week?) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            phaseLabel(week['phase']),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          Text('${week['purpose']}'),
          InfoStrip(
            "只保存第${week['week']}周的改动。当前目标、其他周和历史训练保持原版本。",
            icon: Icons.calendar_month_outlined,
          ),
          if (week['phase'] == 'deload') const Text('恢复周保留原动作，负重与组次可下调。'),
          if (busy) const LinearProgressIndicator(),
          ...editorControls(),
          if (message != null) Text(message!),
        ],
      );
    }
    return _planEditor(context);
  }

  Widget _planEditor(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('AI 制定训练计划', style: Theme.of(context).textTheme.titleLarge),
          const Text(
            '先在画像补齐胸、背、腿力量参考，再结合训练日、目标与器械生成具体负重建议。点击生成会将画像、力量参考及RM发送到已配置的模型，并替换未保存草稿。',
          ),
          const SizedBox(height: 12),
          if (widget.exerciseDetails.isNotEmpty) generationFilters(),
          if (widget.onCompleteProfile != null)
            TextButton.icon(
              onPressed: busy ? null : widget.onCompleteProfile,
              icon: const Icon(Icons.person_outline),
              label: const Text('完善画像与胸背腿力量评估'),
            ),
          if (widget.currentPlan == null)
            FilledButton.icon(
              icon: const Icon(Icons.auto_awesome),
              label: Text(busy ? '处理中…' : '根据画像生成 AI 计划'),
              onPressed: busy ? null : generate,
            )
          else
            OutlinedButton.icon(
              icon: const Icon(Icons.auto_awesome),
              label: Text(busy ? '处理中…' : '根据画像生成 AI 计划'),
              onPressed: busy ? null : generate,
            ),
          const SizedBox(height: 12),
          if (busy) const LinearProgressIndicator(),
          if (message != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(message!),
            ),
          if (aiDraft != null) ...[
            TrainingPlanOverview(
              plan: previewPlan(aiDraft!),
              exercises: widget.exercises,
            ),
            if ((aiDraft!['risk_warnings'] as List? ?? []).isNotEmpty)
              ExpansionTile(
                initiallyExpanded: true,
                title: Text(
                  '需留意 · ${(aiDraft!['risk_warnings'] as List).length}项',
                ),
                children: [
                  for (final warning in aiDraft!['risk_warnings'])
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text('风险提示：$warning'),
                    ),
                ],
              ),
            ExpansionTile(
              title: const Text('制定依据、热身与恢复'),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('制定理由：${aiDraft!['rationale']}'),
                      Text('热身：${aiDraft!['warmup']}'),
                      Text('恢复：${aiDraft!['recovery']}'),
                      Text('调整建议：${aiDraft!['progression']}'),
                    ],
                  ),
                ),
              ],
            ),
            CycleSchedulePreview(plan: aiDraft!, exercises: widget.exercises),
          ],
          if (widget.currentPlan != null && aiDraft == null)
            ExpansionTile(
              title: const Text('周期进度与操作'),
              children: [
                CyclePlanPanel(
                  plan: widget.currentPlan!,
                  exercises: widget.exercises,
                  post: widget.post,
                  onSaved: widget.onSaved,
                ),
              ],
            ),
          if (widget.currentPlan != null && widget.compact && aiDraft == null)
            OutlinedButton.icon(
              onPressed: busy
                  ? null
                  : () => setState(() => editingCurrent = !editingCurrent),
              icon: Icon(
                editingCurrent ? Icons.expand_less : Icons.edit_outlined,
              ),
              label: Text(editingCurrent ? '收起当前计划编辑' : '修改当前计划'),
            ),
          if (widget.currentPlan != null &&
              widget.compact &&
              aiDraft == null &&
              widget.currentPlan!['cycle_complete'] != true &&
              (widget.currentPlan!['cycle_schedule'] as List? ?? []).any(
                (week) =>
                    week['week'] > (widget.currentPlan!['cycle_week'] ?? 1),
              ))
            ExpansionTile(
              title: const Text('编辑未来周'),
              subtitle: const Text('选择要修改的周次，其他周保持原样'),
              children: [
                for (final week in widget.currentPlan!['cycle_schedule'] ?? [])
                  if ((week['week'] as int) >
                      (widget.currentPlan!['cycle_week'] as int? ?? 1))
                    ListTile(
                      title: Text(
                        '第${week['week']}周 · ${phaseLabel(week['phase'])}',
                      ),
                      subtitle: Text('${week['purpose']}'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (routeContext) => Scaffold(
                            appBar: AppBar(title: Text('编辑第${week['week']}周')),
                            body: AppContent(
                              maxWidth: 720,
                              child: UserPlanEditor(
                                post: widget.post,
                                onSaved: () async {
                                  await widget.onSaved();
                                  if (routeContext.mounted) {
                                    Navigator.of(routeContext).pop();
                                  }
                                },
                                currentPlan: widget.currentPlan,
                                futureWeek: Map<String, dynamic>.from(week),
                                exercises: widget.exercises,
                                exerciseDetails: widget.exerciseDetails,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
              ],
            ),
          if (!widget.compact || aiDraft != null || editingCurrent) ...[
            if (editingCurrent && aiDraft == null && widget.currentPlan != null)
              TrainingPlanOverview(
                plan: previewPlan(widget.currentPlan!),
                exercises: widget.exercises,
              ),
            if (widget.compact) ...[
              confirmButton(),
              ExpansionTile(
                title: const Text('调整动作与负荷'),
                children: editorControls(),
              ),
            ] else
              ...editorControls(),
          ],
        ],
      ),
    ),
  );
}
