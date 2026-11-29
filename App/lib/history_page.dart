import 'package:flutter/material.dart';

import 'bird_catalog.dart';
import 'demo_data.dart';
import 'detection.dart';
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
    if (_searchOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _tabs.index == 0 && _searchOpen) {
          _searchFocus.requestFocus();
        }
      });
    }
  }

  Future<void> _pickDates() async {
    final today = DemoFrame.referenceDay;
    var first = DateTime(today.year - 1, today.month, today.day);
    for (final date in widget.frame.log.days.keys) {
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
    final log = widget.frame.log;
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
                _buildLog(context, log, value.text.trim()),
          ),
          _buildSpecies(log),
        ],
      ),
    );
  }

  Widget _buildLog(BuildContext context, DetectionLog log, String query) {
    final theme = Theme.of(context);
    final day = DemoFrame.referenceDay;
    final start = _custom?.start ?? _range.start(day);
    final end = DateUtils.addDaysToDate(_custom?.end ?? day, 1);
    final normalizedQuery = query.toLowerCase();
    final days = <DateTime, List<Detection>>{};
    for (final day in log.days.entries) {
      if (day.key.isBefore(start) || !day.key.isBefore(end)) continue;
      final entries = normalizedQuery.isEmpty
          ? day.value
          : day.value
                .where((entry) => _matches(entry.bird, normalizedQuery))
                .toList();
      if (entries.isNotEmpty) days[day.key] = entries;
    }
    final custom = _custom;

    return _historyScroll(context, 'history-log', [
      SliverToBoxAdapter(
        child: PageContent(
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
                  title: Text(log.days.isEmpty ? '暂无同步的识别记录' : '没有符合条件的记录'),
                ),
              ),
          ],
        ),
      ),
      for (final day in days.entries) ...[
        PageSliver(
          sliver: SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
              child: Text(
                '${_dateLabel(day.key)} · ${day.value.length} 条',
                style: theme.textTheme.titleSmall,
              ),
            ),
          ),
        ),
        PageSliver(
          sliver: DetectionList(entries: day.value, log: log),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 16)),
      ],
    ]);
  }

  bool _matches(BirdSpecies bird, String query) =>
      bird.label.toLowerCase().contains(query) ||
      bird.scientificName.toLowerCase().contains(query) ||
      bird.englishName.toLowerCase().contains(query);

  @override
  void dispose() {
    _tabs.dispose();
    _searchFocus.dispose();
    _search.dispose();
    super.dispose();
  }

  Widget _buildSpecies(DetectionLog log) {
    final species = log.firstBySpecies.values.toList()
      ..sort((a, b) {
        final byTime = b.time.compareTo(a.time);
        return byTime == 0
            ? a.bird.deploymentIndex.compareTo(b.bird.deploymentIndex)
            : byTime;
      });
    return Builder(
      builder: (context) => _historyScroll(context, 'history-species', [
        SliverToBoxAdapter(
          child: PageContent(
            children: [
              Text('已发现 ${species.length} / ${deploymentSpecies.length} 种'),
              if (species.isEmpty)
                const Card.outlined(child: ListTile(title: Text('暂无已识别鸟种'))),
            ],
          ),
        ),
        if (species.isNotEmpty)
          PageSliver(
            sliver: DetectionList(
              entries: species,
              log: log,
              isSpeciesList: true,
            ),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ]),
    );
  }

  Widget _historyScroll(
    BuildContext context,
    String key,
    List<Widget> slivers,
  ) {
    return CustomScrollView(
      key: PageStorageKey(key),
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverOverlapInjector(
          handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
        ),
        ...slivers,
      ],
    );
  }

  String _dateLabel(DateTime date) => date.year == DemoFrame.referenceDay.year
      ? formatDate(date)
      : '${date.year}年${formatDate(date)}';
}
