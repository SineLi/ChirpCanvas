import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'frame_page.dart';
import 'ohos_capabilities.dart';

enum _PrivacyAccess { checking, readOnly, unavailable, agreed }

class HarmonyPrivacyGate extends StatefulWidget {
  const HarmonyPrivacyGate({
    super.key,
    required this.loadApp,
    this.requestConsentOnStart = false,
  });

  final bool requestConsentOnStart;

  final Future<Widget> Function() loadApp;

  @override
  State<HarmonyPrivacyGate> createState() => _HarmonyPrivacyGateState();
}

class _HarmonyPrivacyGateState extends State<HarmonyPrivacyGate> {
  late final StreamSubscription<Object?> _subscription;
  late final AppLifecycleListener _lifecycle;
  _PrivacyAccess _access = _PrivacyAccess.checking;
  Future<Widget>? _fullApp;
  int _privacyRead = 0;
  late bool _startupRequestPending = widget.requestConsentOnStart;
  bool _requestingConsent = false;
  bool _consentRequestFailed = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _refreshConsent);
    _subscription = ohosPrivacyEvents.receiveBroadcastStream().listen(
      (_) => _refreshConsent(),
      onError: (Object _) => _refreshConsent(),
    );
    unawaited(_refreshConsent());
  }

  Future<void> _refreshConsent() async {
    final read = ++_privacyRead;
    var access = _PrivacyAccess.unavailable;
    try {
      final agreed = await ohosCapabilities.invokeMethod<bool>(
        'isHostedPrivacyAgreed',
      );
      access = agreed == true ? _PrivacyAccess.agreed : _PrivacyAccess.readOnly;
    } on PlatformException {
      // An unconfirmed status keeps device features gated.
    } on MissingPluginException {
      // An unconfirmed status keeps device features gated.
    }
    if (!mounted || read != _privacyRead) return;
    // Consume the recording-only request before an event or resume can re-enter.
    if (_startupRequestPending) {
      _startupRequestPending = false;
      if (access != _PrivacyAccess.agreed) {
        await _requestConsent();
        return;
      }
    }
    setState(() {
      _access = access;
      if (access == _PrivacyAccess.agreed) _fullApp ??= widget.loadApp();
    });
  }

  Future<void> _requestConsent() async {
    setState(() {
      _requestingConsent = true;
      _consentRequestFailed = false;
    });
    try {
      await ohosCapabilities.invokeMethod<void>('requestHostedPrivacyConsent');
    } on PlatformException {
      if (mounted) setState(() => _consentRequestFailed = true);
    } on MissingPluginException {
      if (mounted) setState(() => _consentRequestFailed = true);
    } finally {
      if (mounted) {
        setState(() => _requestingConsent = false);
        await _refreshConsent();
      }
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    unawaited(_subscription.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_access == _PrivacyAccess.agreed) {
      return FutureBuilder<Widget>(
        future: _fullApp,
        builder: (context, app) =>
            app.data ?? _statusApp(loading: !app.hasError),
      );
    }
    return _statusApp(loading: _access == _PrivacyAccess.checking);
  }

  Widget _statusApp({required bool loading}) => MaterialApp(
    title: 'ChirpCanvas',
    debugShowCheckedModeBanner: false,
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN')],
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff092748)),
    ),
    home: Builder(
      builder: (context) => Scaffold(
        appBar: AppBar(title: const Text('ChirpCanvas')),
        body: loading
            ? const Center(
                child: CircularProgressIndicator(semanticsLabel: '正在启动'),
              )
            : ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  Text(
                    '只读模式',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 12),
                  Text(switch (_access) {
                    _PrivacyAccess.unavailable => '暂时无法确认隐私签署状态。',
                    _PrivacyAccess.agreed => '应用暂时无法启动。',
                    _ => '同意隐私声明后即可配对和管理相框。',
                  }),
                  const SizedBox(height: 16),
                  if (_access != _PrivacyAccess.agreed)
                    FilledButton(
                      onPressed: _requestingConsent ? null : _requestConsent,
                      child: const Text('查看并选择隐私设置'),
                    ),
                  if (_consentRequestFailed)
                    const Padding(
                      padding: EdgeInsets.only(top: 12),
                      child: Text('暂时无法打开系统隐私弹窗，请稍后重试。'),
                    ),
                  ListTile(
                    title: const Text('关于 ChirpCanvas'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.of(context).push<void>(
                      MaterialPageRoute(builder: (_) => const AboutPage()),
                    ),
                  ),
                ],
              ),
      ),
    ),
  );
}
