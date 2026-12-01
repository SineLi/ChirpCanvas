import 'dart:math' as math;

import 'package:flutter/material.dart';

part 'china_cities.dart';

/// A provincial-level division containing one direct entry or prefecture cities.
class FrameProvince {
  const FrameProvince({
    required this.id,
    required this.name,
    required this.cities,
  });

  final String id;
  final String name;
  final List<FrameLocation> cities;

  bool get isDirectSelection => cities.length == 1;
}

/// The payload a frame needs to calculate local solar times.
class FrameLocation {
  const FrameLocation(
    this.id,
    this.province,
    this.city,
    this.latitude,
    this.longitude,
    this.timeZone, {
    this.utcOffset = const Duration(hours: 8),
  });

  final String id;
  final String province;
  final String city;
  final double latitude;
  final double longitude;
  final String timeZone;

  /// 手选目录中的城市均采用固定 UTC+08:00。设备当地日期使用下发偏移。
  final Duration utcOffset;

  static final Map<String, FrameLocation> _byId = {
    for (final province in chinaProvinces)
      for (final location in province.cities) location.id: location,
  };

  static final FrameLocation defaultDemoLocation = _byId['hong-kong']!;

  static FrameLocation? forId(String? id) => id == null ? null : _byId[id];

  @override
  bool operator ==(Object other) => other is FrameLocation && id == other.id;

  @override
  int get hashCode => id.hashCode;
}

class FrameLocationCard extends StatelessWidget {
  const FrameLocationCard({
    super.key,
    required this.location,
    required this.onChanged,
    this.margin,
  });

  final FrameLocation? location;
  final ValueChanged<FrameLocation?>? onChanged;
  final EdgeInsetsGeometry? margin;

  Future<void> _chooseCity(BuildContext context) async {
    final selected = await showModalBottomSheet<FrameLocation>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (_) => _CityPickerSheet(selected: location),
    );
    if (selected != null && context.mounted) onChanged?.call(selected);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final city = location?.city;
    final change = onChanged;
    return Card.outlined(
      margin: margin,
      semanticContainer: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 16, 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '当前城市',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        city ?? '尚未设置位置',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: Visibility(
                      visible: city != null,
                      maintainSize: true,
                      maintainAnimation: true,
                      maintainState: true,
                      child: TextButton(
                        onPressed: city != null && change != null
                            ? () => change(null)
                            : null,
                        child: const Text('清除位置'),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1, indent: 20, endIndent: 20),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
            child: OverflowBar(
              alignment: MainAxisAlignment.spaceBetween,
              overflowAlignment: OverflowBarAlignment.start,
              spacing: 8,
              children: [
                TextButton.icon(
                  onPressed: change == null
                      ? null
                      : () => change(FrameLocation.defaultDemoLocation),
                  icon: const Icon(Icons.my_location_rounded, size: 18),
                  label: const Text('使用演示定位'),
                ),
                TextButton.icon(
                  onPressed: change == null ? null : () => _chooseCity(context),
                  icon: const Icon(Icons.location_city_outlined, size: 18),
                  label: const Text('手动选城市'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CityPickerSheet extends StatefulWidget {
  const _CityPickerSheet({required this.selected});

  final FrameLocation? selected;

  @override
  State<_CityPickerSheet> createState() => _CityPickerSheetState();
}

class _CityPickerSheetState extends State<_CityPickerSheet> {
  FrameProvince? _selectedProvince;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final province = _selectedProvince;
    final sheetHeight = math.min(
      MediaQuery.sizeOf(context).height * 0.75,
      560.0,
    );

    return PopScope(
      canPop: province == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selectedProvince != null) {
          setState(() => _selectedProvince = null);
        }
      },
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: sheetHeight,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 52),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                  child: Row(
                    children: [
                      if (province != null)
                        IconButton(
                          tooltip: '返回选择省份',
                          onPressed: () =>
                              setState(() => _selectedProvince = null),
                          icon: const Icon(Icons.arrow_back_rounded),
                        )
                      else
                        const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              province == null ? '选择省份' : province.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleLarge,
                            ),
                            if (province != null)
                              Text(
                                '选择地级市',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: AnimatedSwitcher(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 180),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  child: province == null
                      ? _buildProvinceList(theme, colors)
                      : _buildCityList(province, theme, colors),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildProvinceList(ThemeData theme, ColorScheme colors) {
    final selected = widget.selected;
    return ListView.builder(
      key: const ValueKey('provinces'),
      itemCount: chinaProvinces.length,
      itemBuilder: (context, index) {
        final province = chinaProvinces[index];
        final isDirect = province.isDirectSelection;
        final hasSelection =
            selected != null && province.cities.any((city) => city == selected);
        return ListTile(
          selected: hasSelection,
          title: Text(province.name),
          trailing: isDirect
              ? (hasSelection ? const Icon(Icons.check_rounded) : null)
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (hasSelection)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Text(
                          selected.city,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: colors.primary,
                          ),
                        ),
                      ),
                    const Icon(Icons.chevron_right_rounded),
                  ],
                ),
          onTap: () {
            if (isDirect) {
              Navigator.of(context).pop(province.cities.single);
            } else {
              setState(() => _selectedProvince = province);
            }
          },
        );
      },
    );
  }

  Widget _buildCityList(
    FrameProvince province,
    ThemeData theme,
    ColorScheme colors,
  ) {
    final selected = widget.selected;
    return ListView.builder(
      key: ValueKey('cities-${province.id}'),
      itemCount: province.cities.length,
      itemBuilder: (context, index) {
        final location = province.cities[index];
        final isSelected = location == selected;
        return ListTile(
          selected: isSelected,
          title: Text(location.city),
          trailing: isSelected ? const Icon(Icons.check_rounded) : null,
          onTap: () => Navigator.of(context).pop(location),
        );
      },
    );
  }
}
