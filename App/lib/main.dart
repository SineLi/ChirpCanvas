import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'demo_data.dart';
import 'frame_location.dart';
import 'frame_page.dart';
import 'history_page.dart';
import 'home_page.dart';
import 'network_access.dart';
import 'onboarding_page.dart';
import 'privacy_policy.dart';

const _networkPreferenceKey = 'allow_app_network';
const _privacyVersionKey = 'accepted_privacy_policy_version';
const _startupPairingKey = 'first_launch_device_paired';
const _locationPendingKey = 'first_launch_location_pending';
const _locationKey = 'frame_location_id';
const _darkModeKey = 'dark_mode';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (kIsWeb) {
    // Ship the browser decoder with the app so scanning needs no third-party CDN.
    MobileScannerPlatform.instance.setBarcodeLibraryScriptUrl(
      'vendor/zxing-0.21.3.min.js',
    );
  }
  SharedPreferences? preferences;
  try {
    preferences = await SharedPreferences.getInstance();
  } catch (_) {
    // The onboarding choices can still be applied to this session.
  }
  runApp(ChirpCanvasApp(preferences: preferences));
}

const _destinations = [
  (label: '首页', icon: Icons.home_outlined, selectedIcon: Icons.home),
  (label: '识别记录', icon: Icons.history, selectedIcon: Icons.history),
  (label: '相框设置', icon: Icons.settings_outlined, selectedIcon: Icons.settings),
];

class ChirpCanvasApp extends StatefulWidget {
  const ChirpCanvasApp({super.key, this.preferences});

  final SharedPreferences? preferences;

  @override
  State<ChirpCanvasApp> createState() => _ChirpCanvasAppState();
}

class _ChirpCanvasAppState extends State<ChirpCanvasApp> {
  late ThemeMode _themeMode = widget.preferences?.getBool(_darkModeKey) == true
      ? ThemeMode.dark
      : ThemeMode.light;
  late bool _privacyAccepted =
      widget.preferences?.getInt(_privacyVersionKey) == privacyPolicyVersion;
  late bool? _startupPaired = widget.preferences?.getBool(_startupPairingKey);
  late bool _allowNetwork =
      _privacyAccepted &&
      (widget.preferences?.getBool(_networkPreferenceKey) ?? false);
  late bool _locationPending =
      widget.preferences?.getBool(_locationPendingKey) ?? false;
  late FrameLocation? _location = FrameLocation.forId(
    widget.preferences?.getString(_locationKey),
  );
  bool _finishingPairing = false;
  bool _finishingLocation = false;
  bool _savingNetworkSetting = false;
  bool _networkSaveFailed = false;

  Future<bool> _savePreference(
    Future<bool> Function(SharedPreferences) save,
  ) async {
    final preferences = widget.preferences;
    if (preferences == null) return false;
    try {
      return await save(preferences);
    } catch (_) {
      return false;
    }
  }

  Future<void> _setNetworkAllowed(bool enabled) async {
    setState(() {
      _allowNetwork = enabled;
      _savingNetworkSetting = true;
      _networkSaveFailed = false;
    });
    final saved = await _savePreference(
      (preferences) => preferences.setBool(_networkPreferenceKey, enabled),
    );
    if (!mounted) return;
    setState(() {
      _savingNetworkSetting = false;
      _networkSaveFailed = !saved;
    });
  }

  Future<void> _confirmWelcome(bool allowNetwork) async {
    await _setNetworkAllowed(allowNetwork);
    if (!mounted) return;
    if (!_networkSaveFailed) {
      await _savePreference(
        (preferences) =>
            preferences.setInt(_privacyVersionKey, privacyPolicyVersion),
      );
    }
    if (mounted) setState(() => _privacyAccepted = true);
  }

  Future<void> _completePairing(bool paired) async {
    if (_finishingPairing) return;
    setState(() => _finishingPairing = true);
    await _savePreference(
      (preferences) => paired
          ? preferences.setBool(_locationPendingKey, true)
          : preferences.setBool(_startupPairingKey, false),
    );
    if (!mounted) return;
    setState(() {
      _startupPaired = paired;
      _locationPending = paired;
      _finishingPairing = false;
    });
  }

  Future<void> _setLocation(FrameLocation? location) async {
    setState(() => _location = location);
    await _savePreference(
      (preferences) => location == null
          ? preferences.remove(_locationKey)
          : preferences.setString(_locationKey, location.id),
    );
  }

  Future<void> _finishLocation() async {
    if (_finishingLocation) return;
    setState(() => _finishingLocation = true);
    final saved = await _savePreference(
      (preferences) => preferences.setBool(_startupPairingKey, true),
    );
    if (saved) {
      await _savePreference(
        (preferences) => preferences.remove(_locationPendingKey),
      );
    }
    if (mounted) {
      setState(() {
        _startupPaired = true;
        _locationPending = false;
        _finishingLocation = false;
      });
    }
  }

  Future<void> _rememberDevicePairing() async {
    await _savePreference(
      (preferences) => preferences.setBool(_startupPairingKey, true),
    );
  }

  Future<void> _setDarkMode(bool enabled) async {
    setState(() => _themeMode = enabled ? ThemeMode.dark : ThemeMode.light);
    await _savePreference(
      (preferences) => preferences.setBool(_darkModeKey, enabled),
    );
  }

  ThemeData _theme(Brightness brightness) => ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(
      seedColor: const Color(0xff092748),
      brightness: brightness,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final paired = _startupPaired;
    return MaterialApp(
      title: 'ChirpCanvas',
      debugShowCheckedModeBanner: false,
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN')],
      theme: _theme(Brightness.light),
      darkTheme: _theme(Brightness.dark),
      themeMode: _themeMode,
      builder: (context, child) => AppNetworkAccess(
        allowed: _privacyAccepted && _allowNetwork,
        onChanged: _savingNetworkSetting ? null : _setNetworkAllowed,
        saveFailed: _networkSaveFailed,
        child: child!,
      ),
      home: _privacyAccepted && !_locationPending && paired != null
          ? _Shell(
              initiallyPaired: paired,
              location: _location,
              onLocationChanged: _setLocation,
              onFramePaired: _rememberDevicePairing,
              onDarkModeChanged: _setDarkMode,
            )
          : OnboardingFlow(
              step: !_privacyAccepted
                  ? OnboardingStep.welcome
                  : _locationPending
                  ? OnboardingStep.location
                  : OnboardingStep.pairing,
              location: _location,
              onLocationChanged: _finishingLocation ? null : _setLocation,
              onLocationDone: _finishingLocation ? null : _finishLocation,
              onAccept: _confirmWelcome,
              onPaired: _finishingPairing ? null : () => _completePairing(true),
              onSkip: _finishingPairing ? null : () => _completePairing(false),
            ),
    );
  }
}

enum _DemoAction {
  paired,
  unpaired,
  noSignal,
  pairingError,
  deviceWarnings,
  onboarding,
}

class _Shell extends StatefulWidget {
  const _Shell({
    required this.initiallyPaired,
    required this.location,
    required this.onLocationChanged,
    required this.onFramePaired,
    required this.onDarkModeChanged,
  });

  final bool initiallyPaired;
  final FrameLocation? location;
  final ValueChanged<FrameLocation?> onLocationChanged;
  final VoidCallback onFramePaired;
  final ValueChanged<bool> onDarkModeChanged;

  @override
  State<_Shell> createState() => _ShellState();
}

class _ShellState extends State<_Shell> {
  late final _frame = DemoFrame()
    ..preview(paired: widget.initiallyPaired, savedLocation: widget.location);
  late int _index = widget.initiallyPaired ? 0 : 2;

  @override
  void dispose() {
    _frame.dispose();
    super.dispose();
  }

  void _navigate(int index) {
    if (_index == index) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _index = index);
  }

  void _selectDemoAction(_DemoAction action) {
    switch (action) {
      case _DemoAction.paired:
      case _DemoAction.unpaired:
        final paired = action == _DemoAction.paired;
        _frame.preview(paired: paired, savedLocation: widget.location);
        _navigate(paired ? 0 : 2);
      case _DemoAction.noSignal:
      case _DemoAction.pairingError:
        _frame.preview(paired: true, savedLocation: widget.location);
        _frame.disconnect(pairingRejected: action == _DemoAction.pairingError);
        _navigate(2);
      case _DemoAction.deviceWarnings:
        _frame.preview(paired: true, savedLocation: widget.location);
        _frame.lastTimeSyncedAt = null;
        _frame.storageError = true;
        _navigate(2);
      case _DemoAction.onboarding:
        _previewOnboarding();
    }
  }

  void _previewOnboarding() {
    var step = OnboardingStep.welcome;
    FrameLocation? location;
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (routeContext) {
          void close() {
            if (routeContext.mounted &&
                ModalRoute.isCurrentOf(routeContext) == true) {
              Navigator.of(routeContext).pop();
            }
          }

          return StatefulBuilder(
            builder: (_, setPreviewState) => OnboardingFlow(
              step: step,
              onAccept: (_) async =>
                  setPreviewState(() => step = OnboardingStep.pairing),
              onPaired: () =>
                  setPreviewState(() => step = OnboardingStep.location),
              location: location,
              onLocationChanged: (value) =>
                  setPreviewState(() => location = value),
              onLocationDone: close,
              onSkip: close,
              onClose: close,
            ),
          );
        },
      ),
    );
  }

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
                final demoMenu = PopupMenuButton<_DemoAction>(
                  icon: const Icon(Icons.science_outlined),
                  tooltip: '切换演示状态',
                  onSelected: _selectDemoAction,
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: _DemoAction.paired,
                      child: Text('预览已配对状态'),
                    ),
                    PopupMenuItem(
                      value: _DemoAction.unpaired,
                      child: Text('预览未配对状态'),
                    ),
                    PopupMenuItem(
                      value: _DemoAction.noSignal,
                      child: Text('预览未收到信号'),
                    ),
                    PopupMenuItem(
                      value: _DemoAction.pairingError,
                      child: Text('预览连接异常'),
                    ),
                    PopupMenuItem(
                      value: _DemoAction.deviceWarnings,
                      child: Text('预览相框告警'),
                    ),
                    PopupMenuItem(
                      value: _DemoAction.onboarding,
                      child: Text('预览 OOBE'),
                    ),
                  ],
                );
                final pages = [
                  HomePage(
                    frame: _frame,
                    openHistory: () => _navigate(1),
                    openSettings: () => _navigate(2),
                    demoMenu: demoMenu,
                  ),
                  HistoryPage(frame: _frame, demoMenu: demoMenu),
                  FramePage(
                    frame: _frame,
                    demoMenu: demoMenu,
                    onDarkModeChanged: widget.onDarkModeChanged,
                    onPaired: widget.onFramePaired,
                    onLocationChanged: widget.onLocationChanged,
                  ),
                ];
                return IndexedStack(
                  index: _index,
                  children: [
                    for (final (index, page) in pages.indexed)
                      TickerMode(
                        enabled: index == _index,
                        child: ExcludeFocus(
                          excluding: index != _index,
                          child: page,
                        ),
                      ),
                  ],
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
