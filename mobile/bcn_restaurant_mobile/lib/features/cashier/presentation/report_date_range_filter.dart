import 'package:flutter/material.dart';

/// Shared date filter for mobile, tablet and desktop cashier reports.
class ReportDateRangeFilter extends StatelessWidget {
  const ReportDateRangeFilter({
    super.key,
    required this.range,
    required this.onChanged,
    required this.onRefresh,
  });

  final DateTimeRange range;
  final ValueChanged<DateTimeRange> onChanged;
  final VoidCallback onRefresh;

  static DateTimeRange today() {
    final date = DateUtils.dateOnly(DateTime.now());
    return DateTimeRange(start: date, end: date);
  }

  static String iso(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  String _display(DateTime date) =>
      '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';

  Future<void> _pick(BuildContext context, bool from) async {
    final selected = await showDatePicker(
      context: context,
      initialDate: from ? range.start : range.end,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100, 12, 31),
    );
    if (selected == null || !context.mounted) return;
    final date = DateUtils.dateOnly(selected);
    final start = from ? date : (date.isBefore(range.start) ? date : range.start);
    final end = from ? (date.isAfter(range.end) ? date : range.end) : date;
    onChanged(DateTimeRange(start: start, end: end));
  }

  Widget _field(BuildContext context, bool from) {
    final label = from ? 'From Date' : 'To Date';
    return Semantics(
      button: true,
      label: label,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => _pick(context, from),
        child: InputDecorator(
          decoration: InputDecoration(labelText: label, isDense: true,
            border: const OutlineInputBorder(),
            contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12)),
          child: Row(children: [
            const Icon(Icons.calendar_today_outlined, size: 16),
            const SizedBox(width: 6),
            Expanded(child: Text(_display(from ? range.start : range.end),
              maxLines: 1, overflow: TextOverflow.ellipsis)),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: LayoutBuilder(builder: (context, constraints) {
        final fields = Row(children: [
          Expanded(child: _field(context, true)),
          const SizedBox(width: 8),
          Expanded(child: _field(context, false)),
        ]);
        final actions = Row(mainAxisSize: MainAxisSize.min, children: [
          TextButton(onPressed: () => onChanged(today()), child: const Text('Today')),
          OutlinedButton.icon(onPressed: onRefresh,
            icon: const Icon(Icons.refresh, size: 18), label: const Text('Refresh')),
        ]);
        if (constraints.maxWidth >= 560) {
          return Row(children: [
            SizedBox(width: 340, child: fields),
            const SizedBox(width: 8), actions,
          ]);
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          fields, const SizedBox(height: 6),
          Align(alignment: Alignment.centerRight, child: actions),
        ]);
      }),
    );
  }
}
