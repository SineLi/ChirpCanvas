import 'package:flutter/material.dart';

/// The payload a frame needs to calculate local solar times.
class FrameLocation {
  const FrameLocation(
    this.id,
    this.city,
    this.englishName,
    this.latitude,
    this.longitude,
    this.timeZone,
  );

  final String id;
  final String city;
  final String englishName;
  final double latitude;
  final double longitude;
  final String timeZone;

  static FrameLocation? forId(String? id) =>
      frameCities.where((location) => location.id == id).firstOrNull;
}

const frameCities = [
  FrameLocation(
    'hong-kong',
    '香港',
    'Hong Kong',
    22.3193,
    114.1694,
    'Asia/Hong_Kong',
  ),
  FrameLocation(
    'guangzhou',
    '广州',
    'Guangzhou',
    23.1291,
    113.2644,
    'Asia/Shanghai',
  ),
  FrameLocation(
    'shenzhen',
    '深圳',
    'Shenzhen',
    22.5431,
    114.0579,
    'Asia/Shanghai',
  ),
  FrameLocation(
    'shanghai',
    '上海',
    'Shanghai',
    31.2304,
    121.4737,
    'Asia/Shanghai',
  ),
  FrameLocation('beijing', '北京', 'Beijing', 39.9042, 116.4074, 'Asia/Shanghai'),
  FrameLocation('chengdu', '成都', 'Chengdu', 30.5728, 104.0668, 'Asia/Shanghai'),
  FrameLocation(
    'hangzhou',
    '杭州',
    'Hangzhou',
    30.2741,
    120.1551,
    'Asia/Shanghai',
  ),
  FrameLocation('taipei', '台北', 'Taipei', 25.0330, 121.5654, 'Asia/Taipei'),
  FrameLocation('tokyo', '东京', 'Tokyo', 35.6762, 139.6503, 'Asia/Tokyo'),
  FrameLocation(
    'singapore',
    '新加坡',
    'Singapore',
    1.3521,
    103.8198,
    'Asia/Singapore',
  ),
  FrameLocation('london', '伦敦', 'London', 51.5072, -0.1276, 'Europe/London'),
  FrameLocation(
    'new-york',
    '纽约',
    'New York',
    40.7128,
    -74.0060,
    'America/New_York',
  ),
];

class FrameLocationCard extends StatelessWidget {
  const FrameLocationCard({
    super.key,
    required this.location,
    required this.onChanged,
  });

  final FrameLocation? location;
  final ValueChanged<FrameLocation?>? onChanged;

  Future<void> _chooseCity(BuildContext context) async {
    final selected = await Navigator.of(context).push<FrameLocation>(
      MaterialPageRoute(builder: (_) => const _CityPickerPage()),
    );
    if (selected != null && context.mounted) onChanged?.call(selected);
  }

  @override
  Widget build(BuildContext context) => Card.outlined(
    semanticContainer: false,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          leading: const Icon(Icons.location_on_outlined),
          title: Text(location?.city ?? '未设置位置'),
          subtitle: Text(
            location == null
                ? '相框隐藏日出和日落时间，背景按 07:00 / 18:00 切换。'
                : location!.timeZone,
          ),
          trailing: IconButton(
            tooltip: '清除位置',
            icon: const Icon(Icons.location_off_outlined),
            onPressed: location != null && onChanged != null
                ? () => onChanged!(null)
                : null,
          ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.all(8),
          child: OverflowBar(
            spacing: 8,
            children: [
              TextButton.icon(
                onPressed: onChanged == null
                    ? null
                    : () => onChanged!(frameCities.first),
                icon: const Icon(Icons.my_location_rounded),
                label: const Text('使用演示定位'),
              ),
              TextButton.icon(
                onPressed: onChanged == null
                    ? null
                    : () => _chooseCity(context),
                icon: const Icon(Icons.location_city_rounded),
                label: const Text('手动选城市'),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _CityPickerPage extends StatefulWidget {
  const _CityPickerPage();

  @override
  State<_CityPickerPage> createState() => _CityPickerPageState();
}

class _CityPickerPageState extends State<_CityPickerPage> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final matches = frameCities
        .where(
          (location) =>
              location.city.contains(_query) ||
              location.englishName.toLowerCase().contains(_query) ||
              location.timeZone.toLowerCase().contains(_query),
        )
        .toList();
    return Scaffold(
      appBar: AppBar(title: const Text('手动选城市')),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: SearchBar(
                leading: const Icon(Icons.search_rounded),
                hintText: '搜索城市',
                onChanged: (value) =>
                    setState(() => _query = value.trim().toLowerCase()),
              ),
            ),
            Expanded(
              child: matches.isEmpty
                  ? const Center(child: Text('没有符合条件的城市'))
                  : ListView.builder(
                      itemCount: matches.length,
                      itemBuilder: (context, index) {
                        final location = matches[index];
                        return ListTile(
                          title: Text(location.city),
                          subtitle: Text(location.timeZone),
                          onTap: () => Navigator.of(context).pop(location),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
