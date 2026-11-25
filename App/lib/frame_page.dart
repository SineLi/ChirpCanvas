import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'demo_data.dart';
import 'ui.dart';

class FramePage extends StatelessWidget {
  const FramePage({super.key, required this.frame, required this.demoMenu});

  final DemoFrame frame;
  final Widget demoMenu;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const toolbarHeight = 64.0;
    final topPadding = MediaQuery.paddingOf(context).top;
    final content = PageContent(
      children: [
        if (frame.connection == DemoConnection.unpaired)
          _PairingCard(onConnect: () => _connect(context))
        else ...[
          Card.outlined(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(DemoFrame.name, style: theme.textTheme.titleLarge),
                      Chip(
                        avatar: Icon(frame.connection.icon),
                        label: Text(frame.connection.label),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  if (frame.isConnected)
                    OutlinedButton.icon(
                      onPressed: frame.disconnect,
                      icon: const Icon(Icons.bluetooth_disabled_rounded),
                      label: const Text('断开连接'),
                    )
                  else
                    FilledButton.icon(
                      onPressed: () => _connect(context),
                      icon: const Icon(Icons.bluetooth_rounded),
                      label: const Text('重新连接'),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          _LocationCard(frame: frame),
        ],
      ],
    );
    return LayoutBuilder(
      builder: (context, viewport) => CustomScrollView(
        key: const PageStorageKey('frame'),
        slivers: [
          SliverAppBar.large(
            expandedHeight: pageAppBarExpandedHeight,
            toolbarHeight: toolbarHeight,
            title: const Text('相框设置'),
            actions: [demoMenu],
          ),
          SliverToBoxAdapter(
            child: ConstrainedBox(
              // Leave room for the toolbar to collapse even on a short page.
              constraints: BoxConstraints(
                minHeight: (viewport.maxHeight - toolbarHeight - topPadding)
                    .clamp(0.0, viewport.maxHeight),
              ),
              child: Align(alignment: Alignment.topCenter, child: content),
            ),
          ),
        ],
      ),
    );
  }

  void _connect(BuildContext context) {
    frame.connect();
    showFeedback(context, '演示相框已连接');
  }
}

class _PairingCard extends StatelessWidget {
  const _PairingCard({required this.onConnect});

  final VoidCallback onConnect;

  @override
  Widget build(BuildContext context) {
    return Card.outlined(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Chip(
              avatar: Icon(Icons.bluetooth_searching_rounded),
              label: Text('未配对'),
            ),
            const SizedBox(height: 12),
            Text('连接相框', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            const Text('从附近设备选择相框，或扫描相框屏幕上的二维码。'),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: () async {
                    final found = await showDialog<bool>(
                      context: context,
                      builder: (context) => SimpleDialog(
                        title: const Text('附近的演示相框'),
                        children: [
                          SimpleDialogOption(
                            onPressed: () => Navigator.pop(context, true),
                            child: const ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(Icons.bluetooth_rounded),
                              title: Text(DemoFrame.name),
                              trailing: Icon(Icons.chevron_right_rounded),
                            ),
                          ),
                        ],
                      ),
                    );
                    if (found == true && context.mounted) onConnect();
                  },
                  icon: const Icon(Icons.bluetooth_searching_rounded),
                  label: const Text('搜索附近相框'),
                ),
                OutlinedButton.icon(
                  onPressed: () async {
                    final paired = await showDialog<bool>(
                      context: context,
                      builder: (_) => const _DemoCodeDialog(),
                    );
                    if (paired == true && context.mounted) onConnect();
                  },
                  icon: const Icon(Icons.qr_code_scanner_rounded),
                  label: const Text('扫码'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DemoCodeDialog extends StatefulWidget {
  const _DemoCodeDialog();

  @override
  State<_DemoCodeDialog> createState() => _DemoCodeDialogState();
}

class _DemoCodeDialogState extends State<_DemoCodeDialog> {
  String _code = '';

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('模拟扫码'),
      content: TextField(
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(4),
        ],
        decoration: const InputDecoration(
          hintText: '输入演示配对码 ${DemoFrame.pairingCode}',
        ),
        onChanged: (value) => setState(() => _code = value),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _code == DemoFrame.pairingCode
              ? () => Navigator.pop(context, true)
              : null,
          child: const Text('配对'),
        ),
      ],
    );
  }
}

class _LocationCard extends StatelessWidget {
  const _LocationCard({required this.frame});

  final DemoFrame frame;

  void _apply(BuildContext context, String? city) {
    frame.setCity(city);
    showFeedback(context, city == null ? '已跳过位置设置' : '演示位置已同步');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final city = frame.city;
    return Card.outlined(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('同步位置', style: theme.textTheme.titleLarge),
            const SizedBox(height: 10),
            Chip(
              avatar: const Icon(Icons.place_outlined),
              label: Text(city ?? '尚未设置位置'),
            ),
            const SizedBox(height: 15),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  onPressed: frame.isConnected
                      ? () => _apply(context, DemoFrame.cities.first)
                      : null,
                  icon: const Icon(Icons.my_location_rounded),
                  label: const Text('使用当前位置'),
                ),
                OutlinedButton.icon(
                  onPressed: frame.isConnected
                      ? () async {
                          final city = await showDialog<String>(
                            context: context,
                            builder: (context) => SimpleDialog(
                              title: const Text('选择城市'),
                              children: [
                                for (final city in DemoFrame.cities)
                                  SimpleDialogOption(
                                    onPressed: () =>
                                        Navigator.pop(context, city),
                                    child: Text(city),
                                  ),
                              ],
                            ),
                          );
                          if (city != null && context.mounted) {
                            _apply(context, city);
                          }
                        }
                      : null,
                  icon: const Icon(Icons.location_city_outlined),
                  label: const Text('手动选城市'),
                ),
                TextButton(
                  onPressed: frame.isConnected
                      ? () => _apply(context, null)
                      : null,
                  child: Text(city == null ? '跳过' : '清除位置'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
