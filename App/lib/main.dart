import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'demo_data.dart';
import 'frame_page.dart';
import 'history_page.dart';
import 'home_page.dart';

void main() => runApp(const ChirpCanvasApp());

const _destinations = [
  (label: '首页', icon: Icons.home_outlined, selectedIcon: Icons.home),
  (label: '识别记录', icon: Icons.history, selectedIcon: Icons.history),
  (label: '相框设置', icon: Icons.settings_outlined, selectedIcon: Icons.settings),
];

class ChirpCanvasApp extends StatefulWidget {
  const ChirpCanvasApp({super.key});

  @override
  State<ChirpCanvasApp> createState() => _ChirpCanvasAppState();
}

class _ChirpCanvasAppState extends State<ChirpCanvasApp> {
  ThemeMode _themeMode = ThemeMode.light;

  ThemeData _theme(Brightness brightness) => ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(
      seedColor: const Color(0xff092748),
      brightness: brightness,
    ),
  );

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ChirpCanvas',
      debugShowCheckedModeBanner: false,
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
      theme: _theme(Brightness.light),
      darkTheme: _theme(Brightness.dark),
      themeMode: _themeMode,
      home: _Shell(
        onDarkModeChanged: (enabled) => setState(() {
          _themeMode = enabled ? ThemeMode.dark : ThemeMode.light;
        }),
      ),
    );
  }
}

class _Shell extends StatefulWidget {
  const _Shell({required this.onDarkModeChanged});

  final ValueChanged<bool> onDarkModeChanged;

  @override
  State<_Shell> createState() => _ShellState();
}

class _ShellState extends State<_Shell> {
  final _frame = DemoFrame();
  int _index = 0;

  @override
  void dispose() {
    _frame.dispose();
    super.dispose();
  }

  void _navigate(int index) => setState(() => _index = index);

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 800;
    return Scaffold(
      body: Row(
        children: [
          if (wide) ...[
            SafeArea(
              child: NavigationRail(
                selectedIndex: _index,
                onDestinationSelected: _navigate,
                labelType: NavigationRailLabelType.all,
                destinations: [
                  for (final destination in _destinations)
                    NavigationRailDestination(
                      icon: Icon(destination.icon),
                      selectedIcon: Icon(destination.selectedIcon),
                      label: Text(destination.label),
                    ),
                ],
              ),
            ),
            const VerticalDivider(width: 1),
          ],
          Expanded(
            child: ListenableBuilder(
              listenable: _frame,
              builder: (context, _) {
                final demoMenu = PopupMenuButton<bool>(
                  icon: const Icon(Icons.science_outlined),
                  tooltip: '切换演示状态',
                  onSelected: (paired) {
                    _frame.preview(paired: paired);
                    _navigate(paired ? 0 : 2);
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: true, child: Text('预览已配对状态')),
                    PopupMenuItem(value: false, child: Text('预览首次配对')),
                  ],
                );
                if (_index == 0) {
                  return HomePage(
                    frame: _frame,
                    openHistory: () => _navigate(1),
                    openSettings: () => _navigate(2),
                    demoMenu: demoMenu,
                  );
                }
                if (_index == 1) {
                  return HistoryPage(frame: _frame, demoMenu: demoMenu);
                }
                return FramePage(
                  frame: _frame,
                  demoMenu: demoMenu,
                  onDarkModeChanged: widget.onDarkModeChanged,
                );
              },
            ),
          ),
        ],
      ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: _index,
              onDestinationSelected: _navigate,
              destinations: [
                for (final destination in _destinations)
                  NavigationDestination(
                    icon: Icon(destination.icon),
                    selectedIcon: Icon(destination.selectedIcon),
                    label: destination.label,
                  ),
              ],
            ),
    );
  }
}
