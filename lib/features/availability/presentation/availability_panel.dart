import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/dates.dart';
import '../application/availability_controller.dart';
import '../domain/availability.dart';

class AvailabilityPanel extends ConsumerStatefulWidget {
  const AvailabilityPanel({
    required this.code,
    this.ownerId,
    this.onSelected,
    this.dayNotes,
    this.dayDetails,
    super.key,
  });
  final String code;
  final String? ownerId;
  final ValueChanged<String>? onSelected;

  /// Short text per date, given the first date shown and how many there are.
  final Map<String, String> Function(String first, int count)? dayNotes;

  /// Shown under the calendar for the chosen date.
  final Widget Function(String date)? dayDetails;
  @override
  ConsumerState<AvailabilityPanel> createState() => _AvailabilityPanelState();
}

class _AvailabilityPanelState extends ConsumerState<AvailabilityPanel> {
  final timezone = TextEditingController(),
      lead = TextEditingController(),
      capacity = TextEditingController();
  String? start, selected;
  bool dirty = false, initialized = false;
  void markDirty(bool value) {
    ref.read(availabilityDirtyProvider.notifier).set(value);
    setState(() => dirty = value);
  }

  @override
  void initState() {
    super.initState();
    Future.microtask(load);
  }

  Future<void> load() async {
    if (!mounted) return;
    await ref
        .read(availabilityControllerProvider.notifier)
        .load(widget.code, start, widget.ownerId);
    if (!mounted) return;
    final today = ref.read(availabilityControllerProvider).calendar?.today;
    if (!initialized && widget.dayDetails != null && today != '') {
      setState(() => selected = today);
    }
    final s = ref.read(availabilityControllerProvider).settings;
    if (s != null && (!initialized || !dirty)) {
      // The app works in PKR, so an unset bakery starts from Pakistan time.
      timezone.text = s.timezone.isEmpty ? 'Asia/Karachi' : s.timezone;
      lead.text = '${s.leadDays}';
      capacity.text = '${s.capacity}';
      initialized = true;
    }
  }

  @override
  void dispose() {
    timezone.dispose();
    lead.dispose();
    capacity.dispose();
    super.dispose();
  }

  Future<bool> leave() async =>
      !dirty ||
      (await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('Discard unsaved availability edits?'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Keep editing'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Discard'),
                ),
              ],
            ),
          )) ==
          true;
  @override
  Widget build(BuildContext context) {
    final state = ref.watch(availabilityControllerProvider),
        calendar = state.calendar;
    final controller = ref.read(availabilityControllerProvider.notifier);
    final days = calendar?.days ?? <AvailabilityDay>[];
    final chosen = days.where((d) => d.date == selected).firstOrNull;
    final notes = days.isEmpty
        ? null
        : widget.dayNotes?.call(days.first.date, days.length);
    final configured = calendar?.configured == true;
    final settings = widget.ownerId == null
        ? const <Widget>[]
        : <Widget>[
            const Text(
              'Choose your business timezone explicitly. Lead time uses whole calendar days; capacity counts orders per service date.',
            ),
            for (final field in [
              (timezone, 'IANA timezone (for example Asia/Karachi)'),
              (lead, 'Minimum lead days'),
              (capacity, 'Daily order capacity'),
            ])
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: TextField(
                  controller: field.$1,
                  enabled: !state.busy,
                  decoration: InputDecoration(labelText: field.$2),
                  onChanged: (_) => markDirty(true),
                ),
              ),
            FilledButton(
              onPressed: state.busy || state.settings == null
                  ? null
                  : () async {
                      final l = int.tryParse(lead.text),
                          c = int.tryParse(capacity.text);
                      if (l == null ||
                          l < 0 ||
                          l > 365 ||
                          c == null ||
                          c < 1 ||
                          c > 10000 ||
                          timezone.text.trim().isEmpty) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'Enter a timezone, lead days 0–365 and capacity 1–10000.',
                            ),
                          ),
                        );
                        return;
                      }
                      await controller.save(
                        widget.code,
                        widget.ownerId!,
                        start,
                        timezone.text.trim(),
                        l,
                        c,
                      );
                      if (mounted &&
                          ref.read(availabilityControllerProvider).message ==
                              'Availability saved.') {
                        markDirty(false);
                      }
                    },
              child: const Text('Save availability'),
            ),
          ];
    return PopScope(
      canPop: !dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (!didPop && await leave() && context.mounted) {
          markDirty(false);
          if (context.mounted) Navigator.maybePop(context);
        }
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.dayDetails == null ? 'Availability' : 'Calendar',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          if (state.busy) const LinearProgressIndicator(),
          if (state.message != null)
            Semantics(liveRegion: true, child: Text(state.message!)),
          // Once set up, the calendar matters daily and the settings rarely.
          if (!configured) ...settings,
          Wrap(
            spacing: 8,
            children: [
              TextButton(
                onPressed: state.busy
                    ? null
                    : () async {
                        if (dirty && !await leave()) return;
                        if (!mounted) return;
                        markDirty(false);
                        await load();
                      },
                child: const Text('Reload / retry'),
              ),
              for (final direction in [-1, 1])
                TextButton(
                  onPressed: state.busy || dirty || calendar?.configured != true
                      ? null
                      : () {
                          final month = calendarMonth(
                            DateTime.parse(start ?? calendar!.today),
                            direction,
                          );
                          setState(() {
                            start = serviceDate(month);
                            selected = null;
                          });
                          load();
                        },
                  child: Text(direction < 0 ? 'Previous month' : 'Next month'),
                ),
              TextButton(
                onPressed: state.busy || dirty
                    ? null
                    : () {
                        setState(() {
                          start = null;
                          selected = calendar?.today;
                        });
                        load();
                      },
                child: const Text('Today'),
              ),
            ],
          ),
          if (calendar != null && !calendar.configured)
            const Text('Availability has not been configured by this bakery.'),
          if (calendar?.configured == true) ...[
            Text(
              '${(start ?? calendar!.today).substring(0, 7)} · ${calendar!.timezone} · Minimum ${calendar.leadDays} calendar days',
            ),
            if (widget.dayDetails == null) ...[
              const Text(
                'Legend: available · full · blocked · past · lead time restricted. Availability is rechecked when an order is confirmed.',
              ),
              const Text(
                'Pending requests do not reserve capacity. Availability is checked again at submission and later confirmation.',
              ),
            ],
            if (widget.dayDetails != null)
              _MonthGrid(
                days: days,
                notes: notes ?? const {},
                selected: selected,
                onSelected: (date) => setState(() => selected = date),
              )
            else
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final day in days)
                    OutlinedButton(
                      onPressed: () {
                        setState(() => selected = day.date);
                        if (day.state == 'available') {
                          widget.onSelected?.call(day.date);
                        }
                      },
                      child: Text('${day.date.substring(8)}: ${day.label}'),
                    ),
                ],
              ),
            if (chosen != null) ...[
              Text(
                '${longDate(chosen.date)}: ${chosen.label}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              ?widget.dayDetails?.call(chosen.date),
              if (widget.ownerId != null)
                FilledButton.tonal(
                  onPressed: state.busy || dirty || chosen.state == 'past'
                      ? null
                      : () => controller.block(
                          widget.code,
                          widget.ownerId!,
                          start,
                          chosen,
                        ),
                  child: Text(
                    chosen.state == 'blocked' ? 'Unblock date' : 'Block date',
                  ),
                ),
            ],
            if (settings.isNotEmpty) ...[
              const Divider(height: 40),
              Text(
                'Availability settings',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              ...settings,
            ],
          ],
        ],
      ),
    );
  }
}

/// A compact month for the baker: day numbers with what is on each date.
class _MonthGrid extends StatelessWidget {
  const _MonthGrid({
    required this.days,
    required this.notes,
    required this.selected,
    required this.onSelected,
  });
  final List<AvailabilityDay> days;
  final Map<String, String> notes;
  final String? selected;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final cells = <Widget>[
      for (final name in ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'])
        ExcludeSemantics(
          child: Center(
            child: FittedBox(fit: BoxFit.scaleDown, child: Text(name)),
          ),
        ),
      if (days.isNotEmpty)
        for (var i = 1; i < DateTime.parse(days.first.date).weekday; i++)
          const SizedBox(),
      for (final day in days) _day(context, colors, day),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var row = 0; row < cells.length; row += 7)
          SizedBox(
            height: row == 0 ? 28 : 56,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = row; i < row + 7; i++)
                  Expanded(
                    child: i < cells.length ? cells[i] : const SizedBox(),
                  ),
              ],
            ),
          ),
        const Text('Shaded dates are full. Crossed-out dates are blocked.'),
      ],
    );
  }

  Widget _day(BuildContext context, ColorScheme colors, AvailabilityDay day) {
    final note = notes[day.date];
    final chosen = day.date == selected;
    return Semantics(
      button: true,
      selected: chosen,
      label: [longDate(day.date), day.label, ?note].join(', '),
      onTap: () => onSelected(day.date),
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: Material(
          color: day.state == 'full'
              ? colors.surfaceContainerHighest
              : Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: BorderSide(
              color: chosen ? colors.primary : colors.outlineVariant,
              width: chosen ? 2 : 1,
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => onSelected(day.date),
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${int.parse(day.date.substring(8))}',
                      style: TextStyle(
                        color: day.state == 'past' && note == null
                            ? colors.onSurfaceVariant
                            : colors.onSurface,
                        decoration: day.state == 'blocked'
                            ? TextDecoration.lineThrough
                            : null,
                      ),
                    ),
                    if (note != null)
                      Text(
                        note.replaceAll(', ', '\n'),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: colors.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
