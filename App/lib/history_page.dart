import 'package:flutter/material.dart';

import 'demo_data.dart';
import 'detection_list.dart';
import 'ui.dart';

enum _Range {
  today('今天'),
  recent('近七天'),
  all('全部');

  const _Range(this.label);
  final String label;

  bool includes(DateTime time, DateTime day) {
    return switch (this) {
      today => DateUtils.isSameDay(time, day),
      recent => !time.isBefore(DateUtils.addDaysToDate(day, -6)),
      all => true,
    };
  }
}

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key, required this.frame});

  final DemoFrame frame;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  _Range _range = _Range.all;
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final day = DemoFrame.referenceDay;
    final entries = widget.frame.history.where((entry) {
      final bird = entry.bird;
      return _range.includes(entry.time, day) &&
          (bird.label.contains(_query) ||
              bird.scientificName.toLowerCase().contains(_query));
    });
    final days = <DateTime, List<Detection>>{};
    for (final entry in entries) {
      days.putIfAbsent(DateUtils.dateOnly(entry.time), () => []).add(entry);
    }

    return SingleChildScrollView(
      child: PageContent(
        children: [
          SearchBar(
            leading: const Icon(Icons.search),
            hintText: '搜索鸟名或学名',
            onChanged: (value) =>
                setState(() => _query = value.trim().toLowerCase()),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            children: [
              for (final range in _Range.values)
                FilterChip(
                  label: Text(range.label),
                  selected: _range == range,
                  onSelected: (_) => setState(() => _range = range),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (days.isEmpty)
            Card.outlined(
              child: ListTile(
                leading: const Icon(Icons.search_off),
                title: Text(
                  widget.frame.history.isEmpty ? '暂无同步的识别记录' : '没有符合条件的记录',
                ),
              ),
            ),
          for (final day in days.entries) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
              child: Text(
                '${formatDate(day.key)} · ${day.value.length} 条',
                style: theme.textTheme.titleSmall,
              ),
            ),
            DetectionList(entries: day.value, history: widget.frame.history),
            const SizedBox(height: 16),
          ],
        ],
      ),
    );
  }
}
