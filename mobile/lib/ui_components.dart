import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'ui_theme.dart';

/// Pointer feedback only. The Material control keeps its hit box, keyboard
/// activation and semantics, even when a press turns into a scroll.
class PressFeedback extends StatefulWidget {
  const PressFeedback({super.key, required this.enabled, required this.child});

  final bool enabled;
  final Widget child;

  @override
  State<PressFeedback> createState() => _PressFeedbackState();
}

class _PressFeedbackState extends State<PressFeedback> {
  PointerDownEvent? down;

  void release(PointerEvent event) {
    if (down?.pointer == event.pointer) setState(() => down = null);
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    final enabled = widget.enabled && !reduce;
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (event) {
        if (enabled && down == null && event.buttons == kPrimaryButton) {
          setState(() => down = event);
        }
      },
      onPointerMove: (event) {
        if (down != null &&
            (event.position - down!.position).distance > kTouchSlop) {
          release(event);
        }
      },
      onPointerUp: release,
      onPointerCancel: release,
      child: AnimatedScale(
        scale: enabled && down != null ? .97 : 1,
        duration: reduce ? Duration.zero : const Duration(milliseconds: 120),
        curve: AppMotion.easeOut,
        child: widget.child,
      ),
    );
  }
}

/// Keep the layout stable when a refresh starts or finishes.
class BusyLine extends StatelessWidget {
  const BusyLine({super.key, required this.active});
  final bool active;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 3,
    child: !active
        ? null
        : MediaQuery.disableAnimationsOf(context)
        ? Semantics(
            label: '正在加载',
            liveRegion: true,
            child: const ColoredBox(color: AppColors.primary),
          )
        : const LinearProgressIndicator(semanticsLabel: '正在加载'),
  );
}

class SectionHeading extends StatelessWidget {
  const SectionHeading(this.title, {super.key, this.icon});
  final String title;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Row(
      children: [
        if (icon != null) ...[
          Icon(icon, size: 21, color: AppColors.primary),
          const SizedBox(width: 10),
        ],
        Expanded(
          child: Text(title, style: Theme.of(context).textTheme.titleLarge),
        ),
      ],
    ),
  );
}

class InfoStrip extends StatelessWidget {
  const InfoStrip(
    this.text, {
    super.key,
    this.icon = Icons.info_outline,
    this.warning = false,
  });
  final String text;
  final IconData icon;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: warning ? colors.errorContainer : AppColors.highlight,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              icon,
              size: 19,
              color: warning ? colors.onErrorContainer : AppColors.primary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                style: TextStyle(
                  height: 1.55,
                  fontSize: 13,
                  color: warning ? colors.onErrorContainer : AppColors.ink,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A position in a sequence, never an indication of saved or completed work.
class StepPosition extends StatelessWidget {
  const StepPosition({
    super.key,
    required this.step,
    required this.total,
    required this.label,
  });
  final int step, total;
  final String label;

  @override
  Widget build(BuildContext context) => Semantics(
    label: label,
    child: ExcludeSemantics(
      child: SizedBox(
        height: 5,
        child: Row(
          children: [
            for (int i = 1; i <= total; i++) ...[
              if (i > 1) const SizedBox(width: 4),
              Expanded(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: i == step ? AppColors.primary : AppColors.line,
                    borderRadius: BorderRadius.circular(3),
                  ),
                  child: const SizedBox.expand(),
                ),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

class AppSearchField extends StatelessWidget {
  const AppSearchField({
    super.key,
    required this.controller,
    required this.label,
    required this.onSearch,
    this.maxLength,
  });
  final TextEditingController controller;
  final String label;
  final VoidCallback? onSearch;
  final int? maxLength;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    maxLength: maxLength,
    textInputAction: TextInputAction.search,
    onSubmitted: (_) => onSearch?.call(),
    decoration: InputDecoration(
      labelText: label,
      counterText: '',
      suffixIcon: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ValueListenableBuilder(
            valueListenable: controller,
            builder: (context, value, _) => value.text.isEmpty
                ? const SizedBox.shrink()
                : IconButton(
                    tooltip: '清空搜索',
                    onPressed: onSearch == null
                        ? null
                        : () {
                            controller.clear();
                            onSearch!();
                          },
                    icon: const Icon(Icons.close, size: 18),
                  ),
          ),
          IconButton(
            tooltip: '搜索',
            onPressed: onSearch,
            icon: const Icon(Icons.search),
          ),
        ],
      ),
    ),
  );
}

EdgeInsets readingInsets(BuildContext context, {double maxWidth = 840}) {
  final width = MediaQuery.sizeOf(context).width;
  final side = ((width - maxWidth) / 2).clamp(16.0, double.infinity);
  return EdgeInsets.fromLTRB(side, 20, side, 32);
}

class ModuleSection {
  const ModuleSection({
    required this.title,
    required this.description,
    required this.child,
    this.icon,
  });
  final String title, description;
  final IconData? icon;
  final Widget child;
}

/// Keep every form mounted, but give only one group layout, focus and semantics.
/// IndexedStack would reserve the height of the longest form on every step.
class ModuleSections extends StatefulWidget {
  const ModuleSections({
    super.key,
    required this.sections,
    this.enabled = true,
    this.overviewLabel = '查看全部分组',
    this.previousLabel = '上一组',
    this.nextLabel = '下一组',
  });
  final List<ModuleSection> sections;
  final bool enabled;
  final String overviewLabel, previousLabel, nextLabel;

  @override
  State<ModuleSections> createState() => ModuleSectionsState();
}

class ModuleSectionsState extends State<ModuleSections> {
  String? activeTitle;

  void open(int? index) {
    if (!mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(
      () => activeTitle = index == null ? null : widget.sections[index].title,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        Scrollable.ensureVisible(
          context,
          alignment: 0,
          duration: AppMotion.scrollDuration(context),
          curve: AppMotion.easeOut,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final found = widget.sections.indexWhere((s) => s.title == activeTitle);
    final int? index = found < 0 ? null : found;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (index == null)
          Card(
            child: Column(
              children: [
                for (var i = 0; i < widget.sections.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    leading: widget.sections[i].icon == null
                        ? null
                        : Icon(
                            widget.sections[i].icon,
                            size: 21,
                            color: AppColors.primary,
                          ),
                    title: Text(
                      widget.sections[i].title,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    subtitle: Text(widget.sections[i].description),
                    trailing: const Icon(Icons.chevron_right, size: 20),
                    onTap: widget.enabled ? () => open(i) : null,
                  ),
                ],
              ],
            ),
          )
        else ...[
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: widget.enabled ? () => open(null) : null,
              icon: const Icon(Icons.arrow_back, size: 18),
              label: Text(widget.overviewLabel),
            ),
          ),
          const SizedBox(height: 8),
          StepPosition(
            step: index + 1,
            total: widget.sections.length,
            label: '第 ${index + 1} 组，共 ${widget.sections.length} 组',
          ),
          const SizedBox(height: 12),
          SectionHeading(
            '${index + 1} / ${widget.sections.length} · ${widget.sections[index].title}',
            icon: widget.sections[index].icon,
          ),
          const SizedBox(height: 8),
          Text(
            widget.sections[index].description,
            style: const TextStyle(color: AppColors.muted),
          ),
          const SizedBox(height: 16),
        ],
        for (var i = 0; i < widget.sections.length; i++)
          Offstage(
            key: ValueKey(widget.sections[i].title),
            offstage: index != i,
            child: ExcludeFocus(
              excluding: index != i,
              child: TickerMode(
                enabled: index == i,
                child: widget.sections[i].child,
              ),
            ),
          ),
        if (index != null) ...[
          const SizedBox(height: 16),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              if (index > 0)
                OutlinedButton(
                  onPressed: widget.enabled ? () => open(index - 1) : null,
                  child: Text(widget.previousLabel),
                ),
              if (index + 1 < widget.sections.length)
                OutlinedButton(
                  onPressed: widget.enabled ? () => open(index + 1) : null,
                  child: Text(widget.nextLabel),
                ),
            ],
          ),
        ],
        const SizedBox(height: 16),
      ],
    );
  }
}

/// One frame for scrollable business pages; widths are local to the canvas.
class AppContent extends StatelessWidget {
  const AppContent({super.key, required this.child, this.maxWidth = 1040});
  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => SingleChildScrollView(
      padding: EdgeInsets.all(box.maxWidth < 640 ? 16 : 32),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: SizedBox(width: double.infinity, child: child),
        ),
      ),
    ),
  );
}

class PageIntro extends StatelessWidget {
  const PageIntro({
    super.key,
    required this.title,
    required this.description,
    this.action,
  });
  final String title, description;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(title, style: Theme.of(context).textTheme.headlineSmall),
        ),
        const SizedBox(height: 8),
        Text(description, style: const TextStyle(color: AppColors.muted)),
        if (action != null) ...[const SizedBox(height: 16), action!],
      ],
    ),
  );
}

/// Two equally sized columns, or one column when either would be under 360px.
/// Width arithmetic: 2 * ((available - 16) / 2) + 16 = available.
class AdaptiveColumns extends StatelessWidget {
  const AdaptiveColumns({super.key, required this.first, required this.second});
  final Widget first, second;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final width = box.maxWidth < 736 ? box.maxWidth : (box.maxWidth - 16) / 2;
      // Keep the same child elements across breakpoints, including unsaved forms.
      return Wrap(
        spacing: 16,
        children: [
          SizedBox(width: width, child: first),
          SizedBox(width: width, child: second),
        ],
      );
    },
  );
}

class AdaptiveFields extends StatelessWidget {
  const AdaptiveFields({
    super.key,
    required this.children,
    this.minWidth = 240,
    this.maxColumns = 2,
  });
  final List<Widget> children;
  final double minWidth;
  final int maxColumns;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final columns = ((box.maxWidth + 16) / (minWidth + 16)).floor().clamp(
        1,
        maxColumns,
      );
      final width = (box.maxWidth - (columns - 1) * 16) / columns;
      return Wrap(
        spacing: 16,
        runSpacing: 16,
        children: [
          for (final child in children) SizedBox(width: width, child: child),
        ],
      );
    },
  );
}
