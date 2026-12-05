import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'ui.dart';

part 'china_cities.dart';
part 'city_points.g.dart';

typedef ReadPhoneLocation = Future<FrameLocation> Function();

enum FrameLocationLookupFailure implements Exception {
  denied('未获定位权限，可以手动选城市。'),
  busy('上一次定位尚未结束，请稍后重试。'),
  unavailable('无法读取手机位置，请检查系统定位或手动选城市。'),
  insecureContext('请通过 HTTPS 打开网页以使用定位，或手动选城市。'),
  timeout('手机定位超时，请重试或手动选城市。');

  const FrameLocationLookupFailure(this.message);
  final String message;
}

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
    this._latitude,
    this._longitude,
    this.timeZone, {
    this.utcOffset = const Duration(hours: 8),
  });

  final String id;
  final String province;
  final String city;
  final double _latitude;
  final double _longitude;
  final String timeZone;

  // 手选城市先使用已匹配的公开参考点。手机位置按设备实收的坐标读取。
  double get latitude => _publicCityPoints[id]?.$1 ?? _latitude;
  double get longitude => _publicCityPoints[id]?.$2 ?? _longitude;

  String get coordinatesLabel {
    final northSouth = latitude < 0 ? '南纬' : '北纬';
    final eastWest = longitude < 0 ? '西经' : '东经';
    return '$northSouth ${latitude.abs().toStringAsFixed(3)}° · '
        '$eastWest ${longitude.abs().toStringAsFixed(3)}°';
  }

  /// 手选目录中的城市均采用固定 UTC+08:00。设备当地日期使用下发偏移。
  final Duration utcOffset;

  static final Map<String, FrameLocation> _byId = {
    for (final province in chinaProvinces)
      for (final location in province.cities) location.id: location,
  };

  static final FrameLocation defaultDemoLocation = _byId['hong-kong']!;

  /// 近似坐标用于日出日落。城市依旧使用已有目录 ID 存储。
  factory FrameLocation.phone(
    double latitude,
    double longitude,
    Duration offset,
  ) {
    if (!latitude.isFinite ||
        !longitude.isFinite ||
        latitude.abs() > 90 ||
        longitude.abs() > 180 ||
        offset.inMinutes.abs() > 14 * 60) {
      throw FrameLocationLookupFailure.unavailable;
    }
    final lat = latitude.toStringAsFixed(3);
    final lon = longitude.toStringAsFixed(3);
    final roundedLatitude = double.parse(lat);
    final roundedLongitude = double.parse(lon);
    final vicinity = _closestCity(roundedLatitude, roundedLongitude);
    return FrameLocation(
      'phone:$lat,$lon,${offset.inMinutes}',
      vicinity?.province ?? '',
      vicinity == null ? '手机当前位置' : '${vicinity.city}附近',
      roundedLatitude,
      roundedLongitude,
      'phone',
      utcOffset: Duration(minutes: offset.inMinutes),
    );
  }

  // 城市点只能描述附近地名。太远或两个参考点距离接近时，保留通用标签。
  static FrameLocation? _closestCity(double latitude, double longitude) {
    const coverageKm = 30.0;
    const minimumLeadKm = 5.0;
    FrameLocation? closest;
    var firstDistance = double.infinity;
    var secondDistance = double.infinity;
    for (final city in _byId.values) {
      final distance = _distanceKm(latitude, longitude, city);
      if (distance < firstDistance) {
        secondDistance = firstDistance;
        firstDistance = distance;
        closest = city;
      } else if (distance < secondDistance) {
        secondDistance = distance;
      }
    }
    return firstDistance <= coverageKm &&
            secondDistance - firstDistance >= minimumLeadKm
        ? closest
        : null;
  }

  static double _distanceKm(
    double latitude,
    double longitude,
    FrameLocation city,
  ) {
    const radiansPerDegree = math.pi / 180;
    final latA = latitude * radiansPerDegree;
    final latB = city.latitude * radiansPerDegree;
    final halfDeltaLongitude =
        (city.longitude - longitude) * radiansPerDegree / 2;
    final latTerm = math.sin((latB - latA) / 2);
    final lonTerm = math.sin(halfDeltaLongitude);
    final haversine =
        latTerm * latTerm + math.cos(latA) * math.cos(latB) * lonTerm * lonTerm;
    return 12742 * math.asin(math.sqrt(haversine.clamp(0.0, 1.0)));
  }

  static FrameLocation? forId(String? id) {
    if (id == null || !id.startsWith('phone:')) return _byId[id];
    final fields = id.substring(6).split(',');
    if (fields.length != 3) return null;
    final latitude = double.tryParse(fields[0]);
    final longitude = double.tryParse(fields[1]);
    final offset = int.tryParse(fields[2]);
    if (latitude == null || longitude == null || offset == null) return null;
    try {
      return FrameLocation.phone(
        latitude,
        longitude,
        Duration(minutes: offset),
      );
    } on FrameLocationLookupFailure {
      return null;
    }
  }

  @override
  bool operator ==(Object other) => other is FrameLocation && id == other.id;

  @override
  int get hashCode => id.hashCode;
}

class FrameLocationCard extends StatefulWidget {
  const FrameLocationCard({
    super.key,
    required this.location,
    required this.onChanged,
    this.readPhoneLocation,
    this.useDemoLocation = false,
    this.margin,
  });

  final FrameLocation? location;
  final ValueChanged<FrameLocation?>? onChanged;
  final ReadPhoneLocation? readPhoneLocation;
  final bool useDemoLocation;
  final EdgeInsetsGeometry? margin;

  @override
  State<FrameLocationCard> createState() => _FrameLocationCardState();
}

class _FrameLocationCardState extends State<FrameLocationCard> {
  bool _findingLocation = false;

  Future<void> _usePhoneLocation() async {
    if (_findingLocation || widget.onChanged == null) return;
    final read = widget.readPhoneLocation;
    if (read == null) {
      showFeedback(context, FrameLocationLookupFailure.unavailable.message);
      return;
    }
    setState(() => _findingLocation = true);
    try {
      final location = await read();
      if (mounted) widget.onChanged?.call(location);
    } on FrameLocationLookupFailure catch (error) {
      if (mounted) showFeedback(context, error.message);
    } finally {
      if (mounted) setState(() => _findingLocation = false);
    }
  }

  Future<void> _chooseCity(BuildContext context) async {
    final selected = await showModalBottomSheet<FrameLocation>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (_) => _CityPickerSheet(selected: widget.location),
    );
    if (selected != null && context.mounted) widget.onChanged?.call(selected);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final location = widget.location;
    final city = location?.city;
    final change = _findingLocation ? null : widget.onChanged;
    return Card.outlined(
      margin: widget.margin,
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
                      Visibility(
                        visible: location != null,
                        maintainSize: true,
                        maintainAnimation: true,
                        maintainState: true,
                        child: Text(
                          location?.coordinatesLabel ??
                              FrameLocation
                                  .defaultDemoLocation
                                  .coordinatesLabel,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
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
                      : widget.useDemoLocation
                      ? () => change(FrameLocation.defaultDemoLocation)
                      : _usePhoneLocation,
                  icon: const Icon(Icons.my_location_rounded, size: 18),
                  label: Text(
                    widget.useDemoLocation
                        ? '使用演示定位'
                        : _findingLocation
                        ? '正在定位…'
                        : '使用当前位置',
                  ),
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
          subtitle: isDirect
              ? Text(province.cities.single.coordinatesLabel)
              : null,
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
          subtitle: Text(location.coordinatesLabel),
          trailing: isSelected ? const Icon(Icons.check_rounded) : null,
          onTap: () => Navigator.of(context).pop(location),
        );
      },
    );
  }
}
