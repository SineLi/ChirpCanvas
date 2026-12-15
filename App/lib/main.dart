import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'android_ble_transport.dart';
import 'ble_frame.dart';
import 'demo_data.dart';
import 'frame_controller.dart';
import 'frame_location.dart';
import 'frame_page.dart';
import 'history_page.dart';
import 'harmony_privacy_gate.dart';
import 'hit_log_protocol.dart';
import 'hit_log_store.dart';
import 'hit_log_sync.dart';
import 'home_page.dart';
import 'local_hit_log.dart';
import 'network_access.dart';
import 'ohos_ble_transport.dart';
import 'ohos_capabilities.dart';
import 'onboarding_page.dart';
import 'phone_location.dart';
import 'privacy_policy.dart';
import 'simulated_frame_device.dart';
import 'simulated_hit_log.dart';
import 'web_bluetooth.dart';

const _networkPreferenceKey = 'allow_app_network';
const _privacyVersionKey = 'accepted_privacy_policy_version';
const _welcomeCompletedKey = 'first_launch_welcome_completed';
const _startupPairingKey = 'first_launch_device_paired';
const _locationPendingKey = 'first_launch_location_pending';
const _locationKey = 'frame_location_id';
const _darkModeKey = 'dark_mode';

Future<void> main() => runChirpCanvas();

Future<void> runChirpCanvas({bool recordHarmonyPairing = false}) async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    yield const LicenseEntryWithLineBreaks(
      ['GeoNames'],
      '© GeoNames contributors · https://www.geonames.org/\n'
      'CC BY 4.0 · https://creativecommons.org/licenses/by/4.0/\n\n'
      'ChirpCanvas selects and matches WGS84 city reference points from the GeoNames cities15000 data export.',
    );
  });
  if (isOhos && recordHarmonyPairing) {
    runApp(
      HarmonyPrivacyGate(
        requestConsentOnStart: true,
        loadApp: () async => ChirpCanvasApp(
          createFrame: ({required initiallyPaired, required savedLocation}) =>
              DemoFrame(
                device: SimulatedFrameDevice(),
                readPhoneLocation: readOhosPhoneLocation,
                requestBluetoothPermission:
                    OhosBleTransport.requestBluetoothPermission,
              ),
        ),
      ),
    );
    return;
  }
  runApp(
    isOhos
        ? HarmonyPrivacyGate(loadApp: _loadChirpCanvas)
        : await _loadChirpCanvas(),
  );
}

Future<Widget> _loadChirpCanvas() async {
  SharedPreferences? preferences;
  try {
    preferences = await SharedPreferences.getInstance();
  } catch (error) {
    // 偏好不可读时仍可在本次运行完成引导，下一次启动再尝试恢复。
    debugPrint('读取应用偏好失败: $error');
  }
  CreateFrameController? createFrame;
  CreateDemoFrameController? createDemoFrame;
  LocalFrameLocationPreference? locationPreference;
  if (!usesLocalHitLog && !kDebugMode) {
    return const MaterialApp(
      title: 'ChirpCanvas',
      home: Scaffold(body: Center(child: Text('请使用 Android、鸿蒙或支持蓝牙的浏览器连接相框。'))),
    );
  }
  if (usesLocalHitLog) {
    HitLogStore? store;
    try {
      store = await openLocalHitLog();
    } catch (error) {
      debugPrint('打开本地识别记录失败: $error');
    }
    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    if (isAndroid) {
      String? savedPosition;
      try {
        savedPosition = await readAndroidSavedLocation();
      } catch (error) {
        // 只有“首次没有缓存”才兼容旧城市。读坏的缓存不能恢复已清除的旧值。
        savedPosition = '';
        debugPrint('打开本机位置缓存失败: $error');
      }
      locationPreference = (
        savedId: savedPosition,
        save: writeAndroidSavedLocation,
      );
    }
    const useDemoFrame =
        kDebugMode && bool.fromEnvironment('CHIRP_USE_DEMO_FRAME');
    const useAndroidBle =
        !useDemoFrame &&
        (!kDebugMode ||
            bool.fromEnvironment(
              'CHIRP_ANDROID_BLE_PROBE',
              defaultValue: true,
            ));
    const useOhosBle =
        !useDemoFrame &&
        (!kDebugMode ||
            bool.fromEnvironment('CHIRP_OHOS_BLE_PROBE', defaultValue: true));
    const useWebBle =
        !useDemoFrame &&
        kIsWeb &&
        (!kDebugMode ||
            bool.fromEnvironment('CHIRP_WEB_BLE_PROBE', defaultValue: true));
    final savedOffset = decodeSavedOffset(
      locationPreference?.savedId ?? preferences?.getString(_locationKey),
    );
    if (kDebugMode) {
      createDemoFrame = _makeSimulatedFrameWithHitLog(
        store,
        initialUtcOffset: savedOffset,
        readPhoneLocation: switch ((kIsWeb, isAndroid, isOhos)) {
          (true, _, _) => readWebPhoneLocation,
          (_, true, _) => readAndroidPhoneLocation,
          (_, _, true) => readOhosPhoneLocation,
          _ => null,
        },
      );
    }
    createFrame =
        (isAndroid && useAndroidBle) || (isOhos && useOhosBle) || useWebBle
        ? ({required initiallyPaired, required savedLocation}) => BleFrame(
            transport: useWebBle
                ? createWebBleTransport(preferences)
                : isOhos
                ? OhosBleTransport()
                : AndroidBleTransport(),
            historyStore: store,
            readPhoneLocation: useWebBle
                ? readWebPhoneLocation
                : isOhos
                ? readOhosPhoneLocation
                : readAndroidPhoneLocation,
            savedLocation: savedLocation,
            savedOffset: savedOffset,
          )
        : createDemoFrame;
  }
  return ChirpCanvasApp(
    preferences: preferences,
    createFrame: createFrame,
    createDemoFrame: createDemoFrame,
    locationPreference: locationPreference,
  );
}

const _destinations = [
  (label: '首页', icon: Icons.home_outlined, selectedIcon: Icons.home),
  (label: '识别记录', icon: Icons.history, selectedIcon: Icons.history),
  (label: '相框设置', icon: Icons.settings_outlined, selectedIcon: Icons.settings),
];

typedef CreateFrameController =
    FrameController Function({
      required bool initiallyPaired,
      required FrameLocation? savedLocation,
    });

typedef CreateDemoFrameController =
    DemoFrame Function({
      required bool initiallyPaired,
      required FrameLocation? savedLocation,
    });

typedef LocalFrameLocationPreference = ({
  String? savedId,
  Future<void> Function(String?) save,
});

class ChirpCanvasApp extends StatefulWidget {
  const ChirpCanvasApp({
    super.key,
    this.preferences,
    this.createFrame,
    this.createDemoFrame,
    this.locationPreference,
  });

  final SharedPreferences? preferences;
  final LocalFrameLocationPreference? locationPreference;

  /// 注入的控制器由 App 创建和释放，首次引导结束时继续使用原会话。
  final CreateFrameController? createFrame;

  /// 调试菜单切换到虚拟相框时使用的控制器工厂。
  final CreateDemoFrameController? createDemoFrame;

  @override
  State<ChirpCanvasApp> createState() => _ChirpCanvasAppState();
}

class _ChirpCanvasAppState extends State<ChirpCanvasApp>
    with WidgetsBindingObserver {
  late ThemeMode _themeMode = widget.preferences?.getBool(_darkModeKey) == true
      ? ThemeMode.dark
      : ThemeMode.light;
  late bool _welcomeCompleted = isOhos
      ? (widget.preferences?.getBool(_welcomeCompletedKey) ?? false) ||
            widget.preferences?.getInt(_privacyVersionKey) != null
      : widget.preferences?.getInt(_privacyVersionKey) == privacyPolicyVersion;
  late bool? _startupPaired = widget.preferences?.getBool(_startupPairingKey);
  late bool _allowNetwork =
      _welcomeCompleted &&
      (widget.preferences?.getBool(_networkPreferenceKey) ?? false);
  late bool _locationPending =
      widget.preferences?.getBool(_locationPendingKey) ?? false;
  late FrameLocation? _savedLocation = FrameLocation.forId(
    widget.locationPreference?.savedId ??
        widget.preferences?.getString(_locationKey),
  );
  late FrameController _frame = _createInitialFrame();

  FrameController _createInitialFrame() {
    final create =
        widget.createFrame ??
        (kDebugMode ? widget.createDemoFrame ?? _createDemoFrame : null);
    if (create == null) {
      throw StateError('A Bluetooth frame controller is required.');
    }
    return create(
      initiallyPaired: _locationPending || _startupPaired == true,
      savedLocation: _savedLocation,
    );
  }

  final _retiredFrames = <FrameController>[];
  bool _inVirtualDebugMode = false;
  bool _finishingPairing = false;
  bool _finishingLocation = false;
  bool _savingOnboardingLocation = false;
  bool _savingNetworkSetting = false;
  bool _networkSaveFailed = false;

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    _updateForegroundRefresh(_frame, binding.lifecycleState);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _updateForegroundRefresh(_frame, state);
  }

  void _updateForegroundRefresh(
    FrameController frame,
    AppLifecycleState? state,
  ) {
    if (frame is BleFrame) {
      frame.setForegroundRefreshActive(
        state == null || state == AppLifecycleState.resumed,
      );
    }
  }

  void _retireFrame(FrameController oldFrame) {
    _retiredFrames.add(oldFrame);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_retiredFrames.remove(oldFrame)) {
        oldFrame.dispose();
      }
    });
  }

  DemoFrame _ensureVirtualFrame() {
    final current = _frame;
    if (current is DemoFrame) return current;
    final next = (widget.createDemoFrame ?? _createDemoFrame)(
      initiallyPaired: false,
      savedLocation: _savedLocation,
    );
    setState(() {
      _frame = next;
      _inVirtualDebugMode = true;
    });
    _retireFrame(current);
    return next;
  }

  void _restoreRealFrame() {
    final createReal = widget.createFrame;
    if (!_inVirtualDebugMode || createReal == null) return;
    final current = _frame;
    final next = createReal(
      initiallyPaired: _locationPending || _startupPaired == true,
      savedLocation: _savedLocation,
    );
    _updateForegroundRefresh(next, WidgetsBinding.instance.lifecycleState);
    setState(() {
      _frame = next;
      _inVirtualDebugMode = false;
    });
    _retireFrame(current);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _frame.dispose();
    for (final retired in _retiredFrames) {
      retired.dispose();
    }
    _retiredFrames.clear();
    super.dispose();
  }

  Future<bool> _savePreference(
    Future<bool> Function(SharedPreferences) save,
  ) async {
    final preferences = widget.preferences;
    if (preferences == null) return false;
    try {
      return await save(preferences);
    } catch (error) {
      debugPrint('保存应用偏好失败: $error');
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
        (preferences) => isOhos
            ? preferences.setBool(_welcomeCompletedKey, true)
            : preferences.setInt(_privacyVersionKey, privacyPolicyVersion),
      );
    }
    if (mounted) setState(() => _welcomeCompleted = true);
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

  Future<void> _rememberLocation(FrameLocation? location) async {
    setState(() => _savedLocation = location);
    final savedPosition = encodeSavedPosition(location, _frame.fixedUtcOffset);
    if (widget.locationPreference case final storage?) {
      try {
        await storage.save(savedPosition);
      } catch (error) {
        debugPrint('保存本机位置缓存失败: $error');
      }
      return;
    }
    await _savePreference(
      (preferences) => savedPosition == null
          ? preferences.remove(_locationKey)
          : preferences.setString(_locationKey, savedPosition),
    );
  }

  Future<void> _setOnboardingLocation(FrameLocation? location) async {
    if (!_locationPending || _savingOnboardingLocation || _finishingLocation) {
      return;
    }
    // 位置写回期间同时锁住修改和完成按钮，避免迟到回执越过首启步骤。
    setState(() => _savingOnboardingLocation = true);
    try {
      await _frame.setLocation(location);
      if (mounted) await _rememberLocation(_frame.location);
    } finally {
      if (mounted) setState(() => _savingOnboardingLocation = false);
    }
  }

  Future<void> _finishLocation() async {
    if (_finishingLocation || _savingOnboardingLocation) return;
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
    setState(() => _startupPaired = true);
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
        allowed: _welcomeCompleted && _allowNetwork,
        onChanged: _savingNetworkSetting ? null : _setNetworkAllowed,
        saveFailed: _networkSaveFailed,
        child: child!,
      ),
      home: _welcomeCompleted && !_locationPending && paired != null
          ? _Shell(
              initiallyPaired: paired,
              frame: _frame,
              savedLocation: _savedLocation,
              onLocationChanged: _rememberLocation,
              onFramePaired: _rememberDevicePairing,
              onDarkModeChanged: _setDarkMode,
              onEnsureVirtualFrame: kDebugMode ? _ensureVirtualFrame : null,
              onRestoreRealFrame: kDebugMode && _inVirtualDebugMode
                  ? _restoreRealFrame
                  : null,
            )
          : ListenableBuilder(
              listenable: _frame,
              builder: (_, _) => OnboardingFlow(
                transport: _frame.pairingTransport,
                step: !_welcomeCompleted
                    ? OnboardingStep.welcome
                    : _locationPending
                    ? OnboardingStep.location
                    : OnboardingStep.pairing,
                location: _frame.location,
                readPhoneLocation: _frame.readPhoneLocation,
                onLocationChanged:
                    _finishingLocation ||
                        _savingOnboardingLocation ||
                        !_frame.isConnected
                    ? null
                    : _setOnboardingLocation,
                onLocationDone: _finishingLocation || _savingOnboardingLocation
                    ? null
                    : _finishLocation,
                onAccept: _confirmWelcome,
                onPaired: _finishingPairing
                    ? null
                    : () => _completePairing(true),
                onSkip: _finishingPairing
                    ? null
                    : () => _completePairing(false),
              ),
            ),
    );
  }
}

DemoFrame _createDemoFrame({
  required bool initiallyPaired,
  required FrameLocation? savedLocation,
}) {
  final frame = DemoFrame(device: SimulatedFrameDevice());
  if (initiallyPaired) {
    frame.preview(paired: true, savedLocation: savedLocation);
  }
  return frame;
}

/// 三端共用模拟相框与 V2 同步器。平台只提供本地缓存及可用的位置来源。
CreateDemoFrameController _makeSimulatedFrameWithHitLog(
  HitLogStore? store, {
  Duration? initialUtcOffset,
  ReadPhoneLocation? readPhoneLocation,
}) => ({required initiallyPaired, required savedLocation}) {
  // 回放窗口样例，不按 App 墙钟补造在暂停或断开期间发生的识别。
  final simulatedDevice = SimulatedHitLog(
    generation: BigInt.one,
    blocks: simulatedRecentBlocks(DateTime.now()),
    latency: const Duration(milliseconds: 45),
  );
  final logSupport = frameLogSupport(
    SimulatedHitLog.protocolVersion,
    SimulatedHitLog.capabilities,
  );
  late final DemoFrame frame;
  final history = store != null && logSupport == FrameLogSupport.hitWindows
      ? HitLogSynchronizer(
          deviceId: DemoFramePairingTransport.candidate.id,
          client: HitLogProtocolClient((request) async {
            if (!frame.isConnected) throw const SimulatedHitLogLinkLost();
            final response = await simulatedDevice.exchange(request);
            if (!frame.isConnected) throw const SimulatedHitLogLinkLost();
            return response;
          }),
          store: store,
        )
      : null;
  frame = DemoFrame(
    historySync: history,
    historyUnavailable: store == null,
    readPhoneLocation: readPhoneLocation,
    device: SimulatedFrameDevice(initialUtcOffset: initialUtcOffset),
  );
  if (initiallyPaired) {
    frame.preview(paired: true, savedLocation: savedLocation);
  }
  unawaited(frame.restoreHitLog());
  return frame;
};

enum _DemoAction {
  pairVirtual,
  paired,
  unpaired,
  disconnected,
  pairingError,
  onboarding,
  restoreRealBle,
}

class _Shell extends StatefulWidget {
  const _Shell({
    required this.initiallyPaired,
    required this.frame,
    required this.savedLocation,
    required this.onLocationChanged,
    required this.onFramePaired,
    required this.onDarkModeChanged,
    required this.onEnsureVirtualFrame,
    this.onRestoreRealFrame,
  });

  final bool initiallyPaired;
  final FrameController frame;
  final FrameLocation? savedLocation;
  final ValueChanged<FrameLocation?> onLocationChanged;
  final VoidCallback onFramePaired;
  final ValueChanged<bool> onDarkModeChanged;
  final DemoFrame Function()? onEnsureVirtualFrame;
  final VoidCallback? onRestoreRealFrame;

  @override
  State<_Shell> createState() => _ShellState();
}

class _ShellState extends State<_Shell> {
  late int _index = widget.initiallyPaired ? 0 : 2;

  void _navigate(int index) {
    if (_index == index) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _index = index);
  }

  void _selectDemoAction(_DemoAction action) {
    final ensureVirtualFrame = widget.onEnsureVirtualFrame;
    if (ensureVirtualFrame == null) return;
    final savedLocation = widget.savedLocation;
    switch (action) {
      case _DemoAction.pairVirtual:
        final frame = ensureVirtualFrame();
        frame.preview(paired: false, savedLocation: savedLocation);
        unawaited(_openVirtualPairing(frame));
      case _DemoAction.paired:
      case _DemoAction.unpaired:
        final frame = ensureVirtualFrame();
        final paired = action == _DemoAction.paired;
        frame.preview(paired: paired, savedLocation: savedLocation);
        _navigate(paired ? 0 : 2);
      case _DemoAction.disconnected:
      case _DemoAction.pairingError:
        final frame = ensureVirtualFrame();
        frame.preview(paired: true, savedLocation: savedLocation);
        frame.disconnect(pairingRejected: action == _DemoAction.pairingError);
        _navigate(2);
      case _DemoAction.onboarding:
        _previewOnboarding();
      case _DemoAction.restoreRealBle:
        widget.onRestoreRealFrame?.call();
        _navigate(2);
    }
  }

  Future<void> _openVirtualPairing(DemoFrame frame) async {
    final paired = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (routeContext) => DevicePairingPage(
          transport: frame.pairingTransport,
          showBack: true,
          onPaired: () => Navigator.of(routeContext).pop(true),
        ),
      ),
    );
    if (paired == true && mounted) {
      _navigate(0);
    }
  }

  Future<void> _showDemoDialog(BuildContext aboutContext) async {
    final action = await showDialog<_DemoAction>(
      context: aboutContext,
      builder: (dialogContext) => AlertDialog(
        title: const Text('测试功能'),
        scrollable: true,
        contentPadding: const EdgeInsets.only(top: 12),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final item in [
              (_DemoAction.pairVirtual, '配对虚拟相框'),
              (_DemoAction.paired, '预览已配对状态'),
              (_DemoAction.unpaired, '预览未配对状态'),
              (_DemoAction.disconnected, '预览未连接状态'),
              (_DemoAction.pairingError, '预览连接异常'),
              (_DemoAction.onboarding, '预览 OOBE'),
              if (widget.onRestoreRealFrame != null)
                (_DemoAction.restoreRealBle, '恢复真实蓝牙模式'),
            ])
              ListTile(
                title: Text(item.$2),
                onTap: () => Navigator.of(dialogContext).pop(item.$1),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
    if (action == null || !mounted) return;
    if (aboutContext.mounted && ModalRoute.isCurrentOf(aboutContext) == true) {
      Navigator.of(aboutContext).pop();
    }
    _selectDemoAction(action);
  }

  Future<void> _previewOnboarding() async {
    // 演示首次引导独用一个控制器，避免改动当前会话或首启偏好。
    final frame = DemoFrame(
      device: SimulatedFrameDevice(),
      previewBrowserChooser: true,
    );
    var step = OnboardingStep.welcome;
    FrameLocation? location;
    try {
      await Navigator.of(context).push<void>(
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
                transport: frame.pairingTransport,
                step: step,
                onAccept: (_) async =>
                    setPreviewState(() => step = OnboardingStep.pairing),
                onPaired: () =>
                    setPreviewState(() => step = OnboardingStep.location),
                location: location,
                useDemoLocation: true,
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
    } finally {
      frame.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final frame = widget.frame;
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
              listenable: frame,
              builder: (context, _) {
                final pages = [
                  HomePage(
                    frame: frame,
                    openHistory: () => _navigate(1),
                    openSettings: () => _navigate(2),
                  ),
                  HistoryPage(frame: frame),
                  FramePage(
                    frame: frame,
                    onOpenDemoMenu: kDebugMode
                        ? (aboutContext) =>
                              unawaited(_showDemoDialog(aboutContext))
                        : null,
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
