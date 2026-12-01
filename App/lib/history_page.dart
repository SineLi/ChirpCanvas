import 'package:flutter/material.dart';

import 'bird_catalog.dart';
import 'frame_controller.dart';
import 'frame_dates.dart';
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
  const HistoryPage({super.key, required this.frame, this.toolbarAction});

  final FrameController frame;
  final Widget? toolbarAction;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 2, vsync: this)
    ..addListener(_unfocusSearchOnTabChange);
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _speciesSearch = TextEditingController();
  final _speciesSearchFocus = FocusNode();
  _Range _range = _Range.today;
  DateTimeRange? _custom;
  bool _searchOpen = false;
  bool _speciesSearchOpen = false;

  void _unfocusSearchOnTabChange() {
    if (_tabs.index == 0) {
      _speciesSearchFocus.unfocus();
    } else {
      _searchFocus.unfocus();
    }
  }

  void _toggleSearch(BuildContext headerContext, bool listScrolled) {
    final onLog = _tabs.index == 0;
    final open = onLog ? _searchOpen : _speciesSearchOpen;
    final search = onLog ? _search : _speciesSearch;
    final focus = onLog ? _searchFocus : _speciesSearchFocus;
    if (open) {
      focus.unfocus();
      search.clear();
    } else if (listScrolled) {
      final scroll = headerContext
          .findAncestorStateOfType<NestedScrollViewState>();
      scroll?.innerController.jumpTo(0);
    }
    setState(() {
      if (onLog) {
        _searchOpen = !open;
      } else {
        _speciesSearchOpen = !open;
      }
    });
    if (!open) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && (_tabs.index == 0) == onLog) focus.requestFocus();
      });
    }
  }

  Future<void> _pickDates() async {
    final today = localToday;
    final selected =
        _custom ?? DateTimeRange(start: _range.start(today), end: today);
    var first = DateTime(today.year - 1, today.month, today.day);
    var last = today;
    if (selected.start.isBefore(first)) first = selected.start;
    if (selected.end.isAfter(last)) last = selected.end;
    // 校时回拨后，已缓存的可信记录可能晚于手机当天，仍可按日期查看。
    for (final date in widget.frame.log.days.keys) {
      if (date.isBefore(first)) first = date;
      if (date.isAfter(last)) last = date;
    }
    final range = await showDateRangePicker(
      context: context,
      locale: const Locale('zh', 'CN'),
      firstDate: first,
      lastDate: last,
      initialDateRange: selected,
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
          final searchOpen = onLog ? _searchOpen : _speciesSearchOpen;
          final actions = [
            ?widget.toolbarAction,
            IconButton(
              tooltip: searchOpen ? '关闭搜索' : (onLog ? '搜索识别记录' : '搜索我的鸟种'),
              onPressed: () => _toggleSearch(context, innerBoxIsScrolled),
              icon: Icon(
                searchOpen ? Icons.search_off_rounded : Icons.search_rounded,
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
          ValueListenableBuilder(
            valueListenable: _speciesSearch,
            builder: (context, value, _) =>
                _buildSpecies(log, value.text.trim().toLowerCase()),
          ),
        ],
      ),
    );
  }

  Widget _buildLog(BuildContext context, DetectionLog log, String query) {
    final theme = Theme.of(context);
    final day = localToday;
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
    // 无可信 UTC 的记录只参加鸟种搜索，独立于按日期筛选的结果。
    final unconfirmed = log.unconfirmed
        .where((entry) => _matches(entry.bird, normalizedQuery))
        .toList();
    final hasResults = days.isNotEmpty || unconfirmed.isNotEmpty;
    final custom = _custom;

    return _historyScroll(context, 'history-log', [
      SliverToBoxAdapter(
        child: PageContent(
          bottom: hasResults ? 12 : 24,
          children: [
            _searchField(
              context,
              open: _searchOpen,
              search: _search,
              focus: _searchFocus,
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
            if (!hasResults) ...[
              const SizedBox(height: 12),
              Card.outlined(
                child: ListTile(
                  leading: const Icon(Icons.search_off),
                  title: Text(
                    log.days.isEmpty && log.unconfirmed.isEmpty
                        ? '暂无同步的识别记录'
                        : '没有符合条件的记录',
                  ),
                ),
              ),
            ],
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
      if (unconfirmed.isNotEmpty) ...[
        PageSliver(
          sliver: SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
              child: Text('时间未确认', style: theme.textTheme.titleSmall),
            ),
          ),
        ),
        PageSliver(
          sliver: DetectionList(entries: unconfirmed, log: log),
        ),
      ],
      if (hasResults) const SliverToBoxAdapter(child: SizedBox(height: 8)),
    ]);
  }

  Widget _searchField(
    BuildContext context, {
    required bool open,
    required TextEditingController search,
    required FocusNode focus,
  }) => AnimatedSize(
    alignment: Alignment.topCenter,
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 200),
    curve: Curves.easeOutCubic,
    child: open
        ? Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: SearchBar(
              controller: search,
              focusNode: focus,
              hintText: '搜索鸟名或学名',
              leading: const Icon(Icons.search),
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => focus.unfocus(),
              trailing: [
                if (search.text.isNotEmpty)
                  IconButton(
                    tooltip: '清除搜索',
                    icon: const Icon(Icons.close_rounded, size: 20),
                    onPressed: () {
                      search.clear();
                      focus.requestFocus();
                    },
                  ),
              ],
              elevation: const WidgetStatePropertyAll(0),
              shape: WidgetStatePropertyAll(
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              backgroundColor: WidgetStatePropertyAll(
                Theme.of(context).colorScheme.surfaceContainerHigh,
              ),
            ),
          )
        : const SizedBox.shrink(),
  );

  bool _matches(BirdSpecies bird, String query) =>
      bird.label.toLowerCase().contains(query) ||
      bird.scientificName.toLowerCase().contains(query) ||
      bird.englishName.toLowerCase().contains(query);

  @override
  void dispose() {
    _tabs.dispose();
    _searchFocus.dispose();
    _search.dispose();
    _speciesSearchFocus.dispose();
    _speciesSearch.dispose();
    super.dispose();
  }

  Widget _buildSpecies(DetectionLog log, String query) {
    final species =
        log.firstBySpecies.values
            .where((entry) => _matches(entry.bird, query))
            .toList()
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
            bottom: species.isEmpty ? 24 : 0,
            children: [
              _searchField(
                context,
                open: _speciesSearchOpen,
                search: _speciesSearch,
                focus: _speciesSearchFocus,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
                child: Text(
                  '已发现 ${log.firstBySpecies.length} / ${deploymentSpecies.length} 种',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              if (species.isEmpty)
                Card.outlined(
                  child: ListTile(
                    title: Text(query.isEmpty ? '暂无已识别鸟种' : '没有符合条件的鸟种'),
                  ),
                ),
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

  String _dateLabel(DateTime date) => date.year == localToday.year
      ? formatDate(date)
      : '${date.year}年${formatDate(date)}';
}
