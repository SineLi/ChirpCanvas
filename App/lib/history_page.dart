import 'package:flutter/material.dart';

import 'demo_data.dart';
import 'detection_list.dart';
import 'ui.dart';

enum _Range {
  today('今天'),
  week('本周');

  const _Range(this.label);
  final String label;

  DateTime start(DateTime day) => switch (this) {
    today => day,
    week => DateUtils.addDaysToDate(day, DateTime.monday - day.weekday),
  };
}

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key, required this.frame, required this.demoMenu});

  final DemoFrame frame;
  final Widget demoMenu;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 2, vsync: this)
    ..addListener(_unfocusSearchOnTabChange);
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  _Range _range = _Range.today;
  DateTimeRange? _custom;
  bool _searchOpen = false;

  void _unfocusSearchOnTabChange() {
    if (_tabs.index != 0) _searchFocus.unfocus();
  }

  void _toggleSearch(BuildContext headerContext, bool listScrolled) {
    if (_searchOpen) {
      _searchFocus.unfocus();
      _search.clear();
    } else if (listScrolled) {
      // Return to the filters within the list while keeping the header pinned.
      final scroll = headerContext
          .findAncestorStateOfType<NestedScrollViewState>();
      scroll?.innerController.jumpTo(0);
    }
    setState(() => _searchOpen = !_searchOpen);
  }

  Future<void> _pickDates() async {
    final today = DemoFrame.referenceDay;
    var first = DateTime(today.year - 1, today.month, today.day);
    for (final entry in widget.frame.history) {
      final date = DateUtils.dateOnly(entry.time);
      if (date.isBefore(first)) first = date;
    }
    final range = await showDateRangePicker(
      context: context,
      locale: const Locale('zh', 'CN'),
      firstDate: first,
      lastDate: today,
      initialDateRange:
          _custom ?? DateTimeRange(start: _range.start(today), end: today),
    );
    if (range != null && mounted) setState(() => _custom = range);
  }

  @override
  Widget build(BuildContext context) {
    final history = widget.frame.history;
    return AnimatedBuilder(
      animation: _tabs,
      builder: (context, child) => NestedScrollView(
        key: const PageStorageKey('history'),
        headerSliverBuilder: (context, innerBoxIsScrolled) {
          final onLog = _tabs.index == 0;
          final actions = [
            widget.demoMenu,
            if (onLog)
              IconButton(
                tooltip: _searchOpen ? '关闭搜索' : '搜索识别记录',
                onPressed: () => _toggleSearch(context, innerBoxIsScrolled),
                icon: Icon(
                  _searchOpen ? Icons.search_off_rounded : Icons.search_rounded,
                ),
              ),
          ];
          final tabs = TabBar(
            controller: _tabs,
            tabs: const [
              Tab(text: '识别记录'),
              Tab(text: '我的鸟种'),
            ],
          );
          return [
            SliverOverlapAbsorber(
              handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
              sliver: SliverAppBar.large(
                expandedHeight: pageAppBarExpandedHeight,
                title: const Text('识别记录'),
                actions: actions,
                bottom: tabs,
                forceElevated: innerBoxIsScrolled,
              ),
            ),
          ];
        },
        body: child!,
      ),
      child: TabBarView(
        controller: _tabs,
        children: [
          ValueListenableBuilder(
            valueListenable: _search,
            builder: (context, value, _) =>
                _buildLog(context, history, value.text.trim()),
          ),
          _buildSpecies(history),
        ],
      ),
    );
  }

  Widget _buildLog(
    BuildContext context,
    List<Detection> history,
    String query,
  ) {
    final theme = Theme.of(context);
    final day = DemoFrame.referenceDay;
    final start = _custom?.start ?? _range.start(day);
    final end = DateUtils.addDaysToDate(_custom?.end ?? day, 1);
    final normalizedQuery = query.toLowerCase();
    final entries = history.where((entry) {
      final bird = entry.bird;
      return !entry.time.isBefore(start) &&
          entry.time.isBefore(end) &&
          (bird.label.contains(normalizedQuery) ||
              bird.scientificName.toLowerCase().contains(normalizedQuery));
    }).toList()..sort((a, b) => b.time.compareTo(a.time));
    final days = <DateTime, List<Detection>>{};
    for (final entry in entries) {
      days.putIfAbsent(DateUtils.dateOnly(entry.time), () => []).add(entry);
    }
    final custom = _custom;

    return _historyScroll(
      context,
      'history-log',
      PageContent(
        children: [
          AnimatedSize(
            alignment: Alignment.topCenter,
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            child: _searchOpen
                ? Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: SearchBar(
                      controller: _search,
                      focusNode: _searchFocus,
                      autoFocus: true,
                      hintText: '搜索鸟名或学名',
                      leading: const Icon(Icons.search),
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => _searchFocus.unfocus(),
                      trailing: [
                        if (_search.text.isNotEmpty)
                          IconButton(
                            tooltip: '清除搜索',
                            icon: const Icon(Icons.close_rounded, size: 20),
                            onPressed: () {
                              _search.clear();
                              _searchFocus.requestFocus();
                            },
                          ),
                      ],
                      elevation: const WidgetStatePropertyAll(0),
                      shape: WidgetStatePropertyAll(
                        RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      backgroundColor: WidgetStatePropertyAll(
                        theme.colorScheme.surfaceContainerHigh,
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          Wrap(
            spacing: 8,
            children: [
              for (final range in _Range.values)
                FilterChip(
                  label: Text(range.label),
                  selected: custom == null && _range == range,
                  onSelected: (_) => setState(() {
                    _range = range;
                    _custom = null;
                  }),
                ),
              ActionChip(
                avatar: const Icon(Icons.date_range),
                label: Text(
                  custom == null
                      ? '自选日期'
                      : '${_dateLabel(custom.start)}–${_dateLabel(custom.end)}',
                ),
                onPressed: _pickDates,
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (days.isEmpty)
            Card.outlined(
              child: ListTile(
                leading: const Icon(Icons.search_off),
                title: Text(history.isEmpty ? '暂无同步的识别记录' : '没有符合条件的记录'),
              ),
            ),
          for (final day in days.entries) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
              child: Text(
                '${_dateLabel(day.key)} · ${day.value.length} 条',
                style: theme.textTheme.titleSmall,
              ),
            ),
            DetectionList(entries: day.value, history: history),
            const SizedBox(height: 16),
          ],
        ],
      ),
    );
  }

  @override
  void dispose() {
    _tabs.dispose();
    _searchFocus.dispose();
    _search.dispose();
    super.dispose();
  }

  Widget _buildSpecies(List<Detection> history) {
    final species = firstDetectionsByBird(history).values.toList()
      ..sort((a, b) {
        final byTime = b.time.compareTo(a.time);
        return byTime == 0 ? a.bird.index.compareTo(b.bird.index) : byTime;
      });
    return Builder(
      builder: (context) => _historyScroll(
        context,
        'history-species',
        PageContent(
          children: [
            if (species.isEmpty)
              const Card.outlined(child: ListTile(title: Text('暂无已识别鸟种')))
            else
              DetectionList(
                entries: species,
                history: history,
                isSpeciesList: true,
              ),
          ],
        ),
      ),
    );
  }

  Widget _historyScroll(BuildContext context, String key, Widget content) {
    return CustomScrollView(
      key: PageStorageKey(key),
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverOverlapInjector(
          handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
        ),
        SliverToBoxAdapter(child: content),
      ],
    );
  }

  String _dateLabel(DateTime date) => date.year == DemoFrame.referenceDay.year
      ? formatDate(date)
      : '${date.year}年${formatDate(date)}';
}
