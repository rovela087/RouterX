import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:wifi_scan/wifi_scan.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:url_launcher/url_launcher.dart';

void main() => runApp(const RouterXApp());

class RouterXApp extends StatefulWidget {
  const RouterXApp({super.key, this.enableLivePingMonitor = true});

  final bool enableLivePingMonitor;

  static final ValueNotifier<ThemeMode> themeMode = ValueNotifier(ThemeMode.light);

  static bool get isDarkMode => themeMode.value == ThemeMode.dark;
  static Future<void> toggleTheme() async {
    final next = isDarkMode ? ThemeMode.light : ThemeMode.dark;
    themeMode.value = next;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('routerx_dark_mode', next == ThemeMode.dark);
    } catch (_) {
      // The theme still changes for this session if storage is unavailable.
    }
  }

  @override
  State<RouterXApp> createState() => _RouterXAppState();
}

class _RouterXAppState extends State<RouterXApp> {
  @override
  void initState() {
    super.initState();
    _loadTheme();
  }

  Future<void> _loadTheme() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      RouterXApp.themeMode.value =
          prefs.getBool('routerx_dark_mode') == true ? ThemeMode.dark : ThemeMode.light;
    } catch (_) {
      // Keep the default light theme.
    }
  }

  ThemeData _buildTheme(Brightness brightness) {
    const green = Color(0xFF79BFA1);
    final dark = brightness == Brightness.dark;
    final background = dark ? const Color(0xFF101714) : const Color(0xFFF7FBF8);
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: ColorScheme.fromSeed(
        seedColor: green,
        brightness: brightness,
        surface: dark ? const Color(0xFF1B2420) : Colors.white,
      ),
      scaffoldBackgroundColor: background,
      cardTheme: CardThemeData(
        color: dark ? const Color(0xFF1B2420) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: background,
        foregroundColor: dark ? const Color(0xFFE5F0EA) : const Color(0xFF18352A),
        elevation: 0,
      ),
      dividerColor: dark ? const Color(0xFF35443C) : const Color(0xFFE5EEE8),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: RouterXApp.themeMode,
      builder: (context, mode, _) => MaterialApp(
        title: 'RouterX',
        debugShowCheckedModeBanner: false,
        theme: _buildTheme(Brightness.light),
        darkTheme: _buildTheme(Brightness.dark),
        themeMode: mode,
        home: HomePage(enableLivePingMonitor: widget.enableLivePingMonitor),
      ),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key, this.enableLivePingMonitor = true});

  final bool enableLivePingMonitor;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _routerController = TextEditingController();
  bool _openingRouter = false;
  bool _detectingGateway = false;
  bool _hasWifiConnection = false;
  String? _connectedSsid;
  bool _autoOpenAttempted = false;
  int _selectedTab = 0;
  Timer? _homeRefreshTimer;
  bool? _internetAvailable;
  bool _refreshingHomeStatus = false;
  String? _ispName;
  String? _publicIp;
  int? _wifiRssiDbm;
  bool _refreshingPublicInfo = false;
  DateTime? _lastPublicInfoFetch;
  DateTime? _lastNetworkCheck;

  void _selectTab(int index) {
    if (mounted) setState(() => _selectedTab = index);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _detectGateway(showMessage: false, autoOpen: true);
      _refreshHomeDashboard();
      _homeRefreshTimer = Timer.periodic(const Duration(seconds: 15), (_) {
        _refreshHomeDashboard();
      });
    });
  }

  @override
  void dispose() {
    _homeRefreshTimer?.cancel();
    _routerController.dispose();
    super.dispose();
  }

  Future<void> _refreshHomeDashboard() async {
    if (_refreshingHomeStatus || !mounted) return;
    _refreshingHomeStatus = true;
    try {
      await _detectGateway(showMessage: false);
      unawaited(_refreshPublicNetworkInfo());
      await _refreshWifiSignal();
      final internet = await _checkInternetAccess();
      if (!mounted) return;
      setState(() {
        _internetAvailable = internet;
        _lastNetworkCheck = DateTime.now();
      });
    } finally {
      _refreshingHomeStatus = false;
    }
  }

  Future<bool> _checkInternetAccess() async {
    // DNS resolution alone does not prove that internet traffic can pass.
    // Test independent HTTPS endpoints and accept any valid HTTP response.
    const endpoints = <String>[
      'https://www.google.com/generate_204',
      'https://connectivitycheck.gstatic.com/generate_204',
      'https://www.cloudflare.com/cdn-cgi/trace',
    ];
    for (final endpoint in endpoints) {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 4)
        ..idleTimeout = const Duration(seconds: 4);
      try {
        final request = await client.getUrl(Uri.parse(endpoint))
            .timeout(const Duration(seconds: 5));
        request.followRedirects = true;
        final response = await request.close()
            .timeout(const Duration(seconds: 5));
        await response.drain<void>().timeout(const Duration(seconds: 3));
        if (response.statusCode >= 200 && response.statusCode < 400) {
          return true;
        }
      } catch (_) {
        // Try the next independent endpoint if this host is blocked or offline.
      } finally {
        client.close(force: true);
      }
    }
    return false;
  }

  Future<void> _refreshHomeManually() => _refreshHomeDashboard();

  Widget _homeSectionTitle(String title, {String? trailing}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 9),
      child: Row(children: [
        Expanded(child: Text(title, style: const TextStyle(
          color: Color(0xFF29483A), fontSize: 13, fontWeight: FontWeight.w800,
          letterSpacing: .35,
        ))),
        if (trailing != null) Text(trailing, style: const TextStyle(
          color: Color(0xFF829188), fontSize: 10, fontWeight: FontWeight.w600,
        )),
      ]),
    );
  }

  Widget _homeStatusRow(IconData icon, String label, String value, {Color? color}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(children: [
        Icon(icon, size: 17, color: color ?? const Color(0xFF54816B)),
        const SizedBox(width: 9),
        Expanded(child: Text(label, style: const TextStyle(fontSize: 12, color: Color(0xFF687A71)))),
        const SizedBox(width: 8),
        Flexible(child: Text(value, textAlign: TextAlign.end, maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
      ]),
    );
  }

  Widget _networkInfoTile({required IconData icon, required String title,
    required String primary, required String secondary, Color? statusColor}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 11),
      child: Row(children: [
        Container(width: 38, height: 38,
          decoration: BoxDecoration(color: const Color(0xFFEAF5EF), borderRadius: BorderRadius.circular(12)),
          child: Icon(icon, color: const Color(0xFF388B6B), size: 20)),
        const SizedBox(width: 11),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(fontSize: 11, color: Color(0xFF687A71), fontWeight: FontWeight.w700)),
          const SizedBox(height: 3),
          Text(primary, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: statusColor)),
          const SizedBox(height: 2),
          Text(secondary, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11, color: Color(0xFF829188))),
        ])),
      ]),
    );
  }

  Future<void> _refreshPublicNetworkInfo() async {
    if (_refreshingPublicInfo) return;
    final now = DateTime.now();
    if (_lastPublicInfoFetch != null &&
        now.difference(_lastPublicInfoFetch!) < const Duration(minutes: 2)) return;
    _refreshingPublicInfo = true;
    _lastPublicInfoFetch = now;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final request = await client.getUrl(Uri.https('ipwho.is', '/'))
          .timeout(const Duration(seconds: 6));
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close().timeout(const Duration(seconds: 6));
      final body = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 6));
      if (response.statusCode != HttpStatus.ok) throw HttpException('Public IP lookup failed');
      final data = jsonDecode(body) as Map<String, dynamic>;
      if (data['success'] != true) throw const FormatException('Public IP lookup failed');
      final connection = data['connection'] is Map ? data['connection'] as Map : const <String, dynamic>{};
      final ip = data['ip']?.toString().trim();
      final isp = connection['isp']?.toString().trim();
      if (!mounted) return;
      setState(() {
        _publicIp = ip == null || ip.isEmpty ? null : ip;
        _ispName = isp == null || isp.isEmpty ? null : isp;
      });
    } catch (_) {
      if (mounted) setState(() { _publicIp = null; _ispName = null; });
    } finally {
      client.close(force: true);
      _refreshingPublicInfo = false;
    }
  }

  Future<void> _refreshWifiSignal() async {
    try {
      if (!await _isWifiConnected()) {
        if (mounted) setState(() => _wifiRssiDbm = null);
        return;
      }
      final rssi = await const MethodChannel('routerx/settings')
          .invokeMethod<int>('getWifiSignalRssi');
      if (mounted) {
        setState(() => _wifiRssiDbm =
            rssi != null && rssi >= -126 && rssi <= 0 ? rssi : null);
      }
    } on PlatformException {
      if (mounted) setState(() => _wifiRssiDbm = null);
    } on MissingPluginException {
      if (mounted) setState(() => _wifiRssiDbm = null);
    } catch (_) {
      if (mounted) setState(() => _wifiRssiDbm = null);
    }
  }

  Future<bool> _isWifiConnected() async {
    try {
      return await const MethodChannel('routerx/settings')
              .invokeMethod<bool>('isWifiConnected') ??
          false;
    } on MissingPluginException {
      // Fallback for tests or older builds without the native transport method.
      final gateway = await NetworkInfo().getWifiGatewayIP();
      return gateway != null && gateway.trim().isNotEmpty;
    }
  }

  Future<void> _openWifiSettings() async {
    try {
      await const MethodChannel('routerx/settings').invokeMethod<void>('openWifiSettings');
    } on PlatformException {
      _showMessage('Could not open Wi-Fi Settings. Open Wi-Fi manually from Settings.');
    } on MissingPluginException {
      _showMessage('The Wi-Fi Settings shortcut is unavailable on this device.');
    }
  }

  Future<void> _detectGateway({bool showMessage = true, bool autoOpen = false}) async {
    if (_detectingGateway) return;
    if (mounted) setState(() => _detectingGateway = true);
    try {
      // Check the active Android transport first; mobile data must not count as Wi-Fi.
      final wifiConnected = await _isWifiConnected();
      if (!mounted) return;
      if (!wifiConnected) {
        setState(() { _hasWifiConnection = false; _connectedSsid = null; });
        if (showMessage) _showMessage('No Wi-Fi router detected. Connect to Wi-Fi and try again.');
        return;
      }
      // A Wi-Fi gateway is the local router. Internet access is not required.
      final info = NetworkInfo();
      final gateway = await info.getWifiGatewayIP();
      String? ssid;
      try {
        ssid = await info.getWifiName();
      } catch (_) {
        // SSID access can be restricted while the gateway remains available.
      }
      if (!mounted) return;
      if (gateway == null || gateway.trim().isEmpty) {
        setState(() => _hasWifiConnection = false);
        if (showMessage) _showMessage('No Wi-Fi router detected. Connect to Wi-Fi and try again.');
        return;
      }
      setState(() {
        _hasWifiConnection = true;
        _routerController.text = gateway.trim();
        _connectedSsid = _cleanSsid(ssid);
      });
      if (autoOpen && !_autoOpenAttempted) {
        _autoOpenAttempted = true;
        await _openRouterAdmin();
      } else if (showMessage) {
        _showMessage('Router detected: $gateway');
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _hasWifiConnection = false);
      if (showMessage) _showMessage('Could not detect the Wi-Fi gateway. Check your Wi-Fi connection.');
    } finally {
      if (mounted) setState(() => _detectingGateway = false);
    }
  }

  String? _cleanSsid(String? name) {
    if (name == null || name.trim().isEmpty || name == '<unknown ssid>') return null;
    return name.replaceAll('"', '').trim();
  }

  Future<void> _openRouterAdmin() async {
    if (_openingRouter) return;
    final wifiConnected = await _isWifiConnected();
    if (!mounted) return;
    if (!wifiConnected) {
      setState(() => _hasWifiConnection = false);
      _showMessage('Connect to Wi-Fi to access your router.');
      return;
    }
    final gateway = await NetworkInfo().getWifiGatewayIP();
    if (!mounted) return;
    if (gateway == null || gateway.trim().isEmpty) {
      setState(() => _hasWifiConnection = false);
      _showMessage('Connect to Wi-Fi to access your router.');
      return;
    }
    final uri = Uri.parse('http://${gateway.trim()}');
    setState(() {
      _hasWifiConnection = true;
      _routerController.text = gateway.trim();
      _openingRouter = true;
    });
    try {
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => EmbeddedRouterPage(initialUri: uri),
      ));
    } catch (_) {
      if (mounted) _showMessage('Could not open the router admin page.');
    } finally {
      if (mounted) setState(() => _openingRouter = false);
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: Row(children: [
          SizedBox(width: 38, height: 38, child: SvgPicture.asset('assets/routerx-icon.svg', fit: BoxFit.contain)),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('RouterX', style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: .3, height: 1.1)),
              Text(
                const ['Home', 'Speed Test', 'Nearby Wi-Fi', 'Tools', 'Settings'][_selectedTab],
                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: Color(0xFF687A71)),
              ),
            ],
          ),
        ]),
        actions: [
          
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: IconButton(
              tooltip: RouterXApp.isDarkMode ? 'Switch to light mode' : 'Switch to dark mode',
              onPressed: RouterXApp.toggleTheme,
              icon: Icon(
                RouterXApp.isDarkMode ? Icons.light_mode_rounded : Icons.dark_mode_rounded,
                size: 22,
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: IndexedStack(
              index: _selectedTab,
        children: [
          SafeArea(
            child: RefreshIndicator(
              onRefresh: _refreshHomeManually,
              color: const Color(0xFF388B6B),
              backgroundColor: Theme.of(context).cardColor,
              child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
          children: [
            const Text('ROUTER CONNECTION', style: TextStyle(
              color: Color(0xFF64786F), fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 1.3,
            )),
            const SizedBox(height: 10),
            if (_detectingGateway && !_hasWifiConnection)
              Card(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
                  child: Row(children: [
                    const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.4)),
                    const SizedBox(width: 12),
                    const Expanded(child: Text('Detecting Wi-Fi router...', style: TextStyle(fontWeight: FontWeight.w600))),
                  ]),
                ),
              )
            else if (!_hasWifiConnection)
              Card(
                color: const Color(0xFFEFF8F2),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(children: [
                        Container(
                          width: 38, height: 38,
                          decoration: BoxDecoration(color: const Color(0xFFDCEFE3), borderRadius: BorderRadius.circular(12)),
                          child: const Icon(Icons.wifi_off_rounded, color: Color(0xFF388B6B), size: 21),
                        ),
                        const SizedBox(width: 10),
                        const Expanded(child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('No Wi-Fi connection', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: Color(0xFF18352A))),
                            SizedBox(height: 2),
                            Text('Connect to Wi-Fi to use RouterX.', style: TextStyle(fontSize: 11, color: Color(0xFF52665C))),
                          ],
                        )),
                      ]),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: _openWifiSettings,
                          icon: const Icon(Icons.settings_rounded, size: 18),
                          label: const Text('Open Wi-Fi Settings'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(42),
                            backgroundColor: const Color(0xFF79BFA1),
                            foregroundColor: const Color(0xFF12382A),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                        ),
                      ),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          onPressed: _detectingGateway ? null : () => _detectGateway(showMessage: true, autoOpen: true),
                          icon: const Icon(Icons.refresh_rounded, size: 16),
                          label: const Text('Retry connection', style: TextStyle(fontSize: 11)),
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else
              Card(
                color: const Color(0xFFEFF8F2),
                child: Padding(
                  padding: const EdgeInsets.all(15),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        const Icon(Icons.check_circle_rounded, color: Color(0xFF388B6B), size: 22),
                        const SizedBox(width: 8),
                        const Expanded(child: Text('Router connected', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
                        Text(_routerController.text, style: const TextStyle(fontSize: 11, color: Color(0xFF52665C))),
                      ]),
                      const SizedBox(height: 5),
                      Text(_connectedSsid == null ? 'Connected Wi-Fi: SSID unavailable' : 'Connected Wi-Fi: $_connectedSsid', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: Color(0xFF52665C), fontWeight: FontWeight.w700)),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: _openingRouter ? null : _openRouterAdmin,
                          icon: _openingRouter
                              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.router_rounded, size: 18),
                          label: Text(_openingRouter ? 'Opening router...' : 'Open Router Admin'),
                          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(42)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 14),
            _homeSectionTitle('NETWORK INFORMATION', trailing: 'Auto refresh'),
            Card(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                child: Column(children: [
                  _networkInfoTile(icon: Icons.public_rounded, title: 'ISP NAME & PUBLIC IP',
                    primary: _ispName ?? 'Unavailable',
                    secondary: 'Public IP: ${_publicIp ?? 'Unavailable'}',
                    statusColor: _ispName == null ? const Color(0xFF829188) : null),
                  const Divider(height: 1),
                  _networkInfoTile(icon: Icons.router_rounded, title: 'MY ROUTER',
                    primary: _hasWifiConnection ? (_connectedSsid ?? 'Router name unavailable') : 'Disconnected',
                    secondary: 'Gateway: ${_hasWifiConnection && _routerController.text.isNotEmpty ? _routerController.text : 'Unavailable'}',
                    statusColor: _hasWifiConnection ? null : const Color(0xFFD16A55)),
                  const Divider(height: 1),
                  _networkInfoTile(icon: Icons.signal_wifi_4_bar_rounded, title: 'PHONE WI-FI SIGNAL',
                    primary: _wifiRssiDbm == null ? 'Unavailable' : '$_wifiRssiDbm dBm',
                    secondary: _wifiRssiDbm == null ? 'Connect to Wi-Fi to read signal strength' :
                      (_wifiRssiDbm! >= -55 ? 'Excellent signal' : _wifiRssiDbm! >= -67 ? 'Good signal' : _wifiRssiDbm! >= -75 ? 'Fair signal' : 'Weak signal'),
                    statusColor: _wifiRssiDbm == null ? const Color(0xFF829188) : null),
                ]),
              ),
            ),
            const SizedBox(height: 16),
            if (widget.enableLivePingMonitor)
              _LivePingMonitorCard(gateway: _hasWifiConnection ? _routerController.text : null),
            const SizedBox(height: 16),
            _homeSectionTitle(
              'TECHNICIAN SUMMARY',
              trailing: _lastNetworkCheck == null
                  ? 'Checking status'
                  : 'Updated ${TimeOfDay.fromDateTime(_lastNetworkCheck!).format(context)}',
            ),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(children: [
                  Row(children: [
                    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('INTERNET', style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: Color(0xFF829188), letterSpacing: .6)),
                      const SizedBox(height: 5),
                      Row(children: [
                        Icon(_internetAvailable == true ? Icons.check_circle_rounded : _internetAvailable == false ? Icons.error_rounded : Icons.more_horiz_rounded,
                          size: 15, color: _internetAvailable == true ? const Color(0xFF218A5B) : _internetAvailable == false ? const Color(0xFFD16A55) : const Color(0xFF829188)),
                        const SizedBox(width: 5),
                        Flexible(child: Text(_internetAvailable == null ? 'Checking...' : _internetAvailable! ? 'Online' : 'No internet',
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800))),
                      ]),
                    ])),
                    const SizedBox(width: 12),
                    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('WI-FI SIGNAL', style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: Color(0xFF829188), letterSpacing: .6)),
                      const SizedBox(height: 5),
                      Text(_wifiRssiDbm == null ? 'Unavailable' : '$_wifiRssiDbm dBm',
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                    ])),
                  ]),
                  const Divider(height: 22),
                  Row(children: [
                    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('ISP PROVIDER', style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: Color(0xFF829188), letterSpacing: .6)),
                      const SizedBox(height: 5),
                      Text(_ispName ?? 'Unavailable', maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                    ])),
                    const SizedBox(width: 12),
                    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('ROUTER GATEWAY', style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: Color(0xFF829188), letterSpacing: .6)),
                      const SizedBox(height: 5),
                      Text(_hasWifiConnection && _routerController.text.isNotEmpty ? _routerController.text : 'Unavailable',
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                    ])),
                  ]),
                ]),
              ),
            ),
            const SizedBox(height: 16),
          ],
        ),
            ),
          ),
          const SpeedTestPage(),
          const NearbyPage(),
          const ToolsPage(),
          const SettingsPage(),
              ],
            ),
          ),
          const _DeveloperFooter(),
        ],
      ),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          border: Border(
            top: BorderSide(
              color: Theme.of(context).dividerColor.withOpacity(.7),
              width: 0.7,
            ),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(
                RouterXApp.isDarkMode ? .16 : .045,
              ),
              blurRadius: 14,
              offset: const Offset(0, -4),
            ),
          ],
        ),
        child: NavigationBar(
          height: 72,
          elevation: 0,
          backgroundColor: Colors.transparent,
          indicatorColor: const Color(0xFFDCEFE3),
          indicatorShape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
          selectedIndex: _selectedTab,
          onDestinationSelected: _selectTab,
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.home_outlined, size: 22),
              selectedIcon: Icon(Icons.home_rounded, size: 23),
              label: 'Home',
            ),
            NavigationDestination(
              icon: Icon(Icons.speed_outlined, size: 22),
              selectedIcon: Icon(Icons.speed_rounded, size: 23),
              label: 'Speed',
            ),
            NavigationDestination(
              icon: Icon(Icons.wifi_find_outlined, size: 22),
              selectedIcon: Icon(Icons.wifi_find_rounded, size: 23),
              label: 'Nearby',
            ),
            NavigationDestination(
              icon: Icon(Icons.build_outlined, size: 22),
              selectedIcon: Icon(Icons.build_rounded, size: 23),
              label: 'Tools',
            ),
            NavigationDestination(
              icon: Icon(Icons.settings_outlined, size: 22),
              selectedIcon: Icon(Icons.settings_rounded, size: 23),
              label: 'Settings',
            ),
          ],
        ),
      ),
    );
  }
}


class _LivePingTarget {
  const _LivePingTarget(this.name, this.host, this.port, {this.isGateway = false});
  final String name;
  final String host;
  final int port;
  final bool isGateway;
}

class _LivePingResult {
  const _LivePingResult({required this.name, required this.host, required this.latencyMs, required this.method, required this.checkedAt});
  final String name;
  final String host;
  final double? latencyMs;
  final String method;
  final DateTime checkedAt;
  bool get isOnline => latencyMs != null;
}

class _LivePingMonitorCard extends StatefulWidget {
  const _LivePingMonitorCard({this.gateway});
  final String? gateway;
  @override
  State<_LivePingMonitorCard> createState() => _LivePingMonitorCardState();
}

class _LivePingMonitorCardState extends State<_LivePingMonitorCard> {
  static const _green = Color(0xFF388B6B);
  static const _targets = <_LivePingTarget>[
    _LivePingTarget('Cloudflare DNS', '1.1.1.1', 53),
    _LivePingTarget('Google DNS', '8.8.8.8', 53),
    _LivePingTarget('Google', 'google.com', 443),
    _LivePingTarget('YouTube', 'youtube.com', 443),
    _LivePingTarget('TikTok', 'tiktok.com', 443),
    _LivePingTarget('Facebook', 'facebook.com', 443),
  ];
  final Map<String, _LivePingResult> _results = {};
  final Map<String, List<double>> _history = {};
  Timer? _timer;
  bool _checking = false;
  DateTime? _lastUpdated;

  @override
  void initState() {
    super.initState();
    _checkAll();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _checkAll());
  }

  @override
  void didUpdateWidget(covariant _LivePingMonitorCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.gateway != widget.gateway) _checkAll();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<_LivePingResult> _probe(_LivePingTarget target) async {
    final now = DateTime.now();
    try {
      final output = await Process.run('ping', ['-c', '1', '-W', '2', target.host])
          .timeout(const Duration(milliseconds: 2600));
      final outputText = '${output.stdout}\n${output.stderr}';
      final match = RegExp(r'time[=<]\s*([\d.]+)\s*ms', caseSensitive: false).firstMatch(outputText);
      if (output.exitCode == 0 && match != null) {
        return _LivePingResult(name: target.name, host: target.host,
          latencyMs: double.tryParse(match.group(1)!), method: 'ICMP', checkedAt: now);
      }
    } catch (_) {
      // Some Android builds restrict access to the ping executable.
    }
    final ports = target.isGateway ? const [80, 443] : [target.port];
    for (final port in ports) {
      final watch = Stopwatch()..start();
      try {
        final socket = await Socket.connect(target.host, port,
            timeout: const Duration(milliseconds: 1800));
        watch.stop();
        socket.destroy();
        return _LivePingResult(name: target.name, host: target.host,
          latencyMs: watch.elapsedMicroseconds / 1000, method: 'TCP:$port', checkedAt: now);
      } catch (_) {
        watch.stop();
      }
    }
    return _LivePingResult(name: target.name, host: target.host,
      latencyMs: null, method: 'Timeout', checkedAt: now);
  }

  Future<void> _checkAll() async {
    if (_checking || !mounted) return;
    _checking = true;
    final gateway = widget.gateway;
    final targets = <_LivePingTarget>[
      if (gateway != null && gateway.trim().isNotEmpty)
        _LivePingTarget('Router Gateway', gateway.trim(), 80, isGateway: true),
      ..._targets,
    ];
    try {
      final results = await Future.wait(targets.map(_probe));
      if (!mounted) return;
      setState(() {
        for (final result in results) {
          _results[result.name] = result;
          final samples = _history.putIfAbsent(result.name, () => <double>[]);
          if (result.latencyMs != null) {
            samples.add(result.latencyMs!);
            if (samples.length > 30) samples.removeAt(0);
          }
        }
        _lastUpdated = DateTime.now();
      });
    } finally {
      _checking = false;
    }
  }

  String _latencyText(_LivePingResult? result) {
    if (result == null) return 'Checking...';
    return result.latencyMs == null ? 'Timeout' : '${result.latencyMs!.toStringAsFixed(1)} ms';
  }

  List<double> _samples() => _results.values
      .where((item) => item.latencyMs != null)
      .map((item) => item.latencyMs!).toList();

  @override
  Widget build(BuildContext context) {
    final all = _results.values.toList();
    final online = all.where((item) => item.isOnline).length;
    final samples = _samples();
    final average = samples.isEmpty ? null : samples.reduce((a, b) => a + b) / samples.length;
    final best = samples.isEmpty ? null : samples.reduce((a, b) => a < b ? a : b);
    final worst = samples.isEmpty ? null : samples.reduce((a, b) => a > b ? a : b);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final targets = <String>[
      if (widget.gateway != null && widget.gateway!.trim().isNotEmpty) 'Router Gateway',
      ..._targets.map((item) => item.name),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        const Expanded(child: Text('LIVE PING MONITOR', style: TextStyle(
          color: Color(0xFF64786F), fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 1.2))),
        if (_checking) const SizedBox(width: 13, height: 13,
          child: CircularProgressIndicator(strokeWidth: 1.8))
        else const Icon(Icons.circle, size: 9, color: _green),
        const SizedBox(width: 6),
        const Text('Live · 3s', style: TextStyle(color: Color(0xFF687A71), fontSize: 10, fontWeight: FontWeight.w700)),
        IconButton(tooltip: 'Check now', visualDensity: VisualDensity.compact,
          onPressed: _checking ? null : _checkAll, icon: const Icon(Icons.refresh_rounded, size: 19)),
      ]),
      Card(child: Padding(
        padding: const EdgeInsets.fromLTRB(13, 12, 13, 12),
        child: Column(children: [
          Row(children: [
            Expanded(child: _summaryMetric('RESPONDING', '$online/${targets.length}', _green)),
            Expanded(child: _summaryMetric('AVERAGE', average == null ? '—' : '${average.toStringAsFixed(1)} ms', const Color(0xFF54816B))),
            Expanded(child: _summaryMetric('MIN / MAX', samples.isEmpty ? '—' : '${best!.toStringAsFixed(0)} / ${worst!.toStringAsFixed(0)}', const Color(0xFF54816B))),
          ]),
          const Divider(height: 22),
          for (final name in targets) ...[
            _targetRow(name, _results[name]),
            if (name != targets.last) const Divider(height: 1),
          ],
          const SizedBox(height: 8),
          Row(children: [
            const Icon(Icons.info_outline_rounded, size: 13, color: Color(0xFF829188)),
            const SizedBox(width: 6),
            Expanded(child: Text(
              'ICMP is shown as ping. TCP values measure connection setup, not ICMP ping. Timeout may mean the host blocks probes.',
              style: TextStyle(fontSize: 9, height: 1.35,
                color: dark ? const Color(0xFFB5C9BE) : const Color(0xFF829188)))),
          ]),
          if (_lastUpdated != null) ...[
            const SizedBox(height: 5),
            Align(alignment: Alignment.centerRight, child: Text(
              'Updated ${TimeOfDay.fromDateTime(_lastUpdated!).format(context)}',
              style: const TextStyle(fontSize: 9, color: Color(0xFF829188)))),
          ],
        ]),
      )),
    ]);
  }

  Widget _summaryMetric(String label, String value, Color color) => Column(
    crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: const TextStyle(fontSize: 8, letterSpacing: .5,
        fontWeight: FontWeight.w800, color: Color(0xFF829188))),
      const SizedBox(height: 4),
      Text(value, maxLines: 1, overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: color)),
    ]);

  Widget _targetRow(String name, _LivePingResult? result) {
    final online = result?.isOnline == true;
    final color = result == null ? const Color(0xFF829188) :
        online ? _green : const Color(0xFFD16A55);
    final history = _history[name] ?? const <double>[];
    return Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Row(children: [
      Icon(online ? Icons.check_circle_rounded :
        result == null ? Icons.more_horiz_rounded : Icons.error_outline_rounded,
        size: 16, color: color),
      const SizedBox(width: 8),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
        Text(result?.method ?? 'Waiting for first check',
          style: const TextStyle(fontSize: 9, color: Color(0xFF829188))),
      ])),
      if (history.length > 1) ...[
        SizedBox(width: 42, height: 19, child: CustomPaint(painter: _PingSparkline(history, color))),
        const SizedBox(width: 7),
      ],
      Text(_latencyText(result), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: color)),
    ]));
  }
}

class _PingSparkline extends CustomPainter {
  const _PingSparkline(this.values, this.color);
  final List<double> values;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) return;
    final minValue = values.reduce((a, b) => a < b ? a : b);
    final maxValue = values.reduce((a, b) => a > b ? a : b);
    final range = math.max(1.0, maxValue - minValue).toDouble();
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final x = size.width * i / (values.length - 1);
      final y = size.height - ((values[i] - minValue) / range) * (size.height - 3) - 1.5;
      if (i == 0) { path.moveTo(x, y); } else { path.lineTo(x, y); }
    }
    canvas.drawPath(path, Paint()..color = color..strokeWidth = 1.6
      ..style = PaintingStyle.stroke..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round);
  }
  @override
  bool shouldRepaint(covariant _PingSparkline oldDelegate) =>
      oldDelegate.values != values || oldDelegate.color != color;
}



class _ConflictMap extends StatelessWidget {
  const _ConflictMap({
    required this.accessPoints,
    required this.channelFor,
    required this.selectedIndex,
    required this.onSelected,
    required this.connectedSsid,
  });

  final List<WiFiAccessPoint> accessPoints;
  final int Function(int) channelFor;
  final int? selectedIndex;
  final ValueChanged<int?> onSelected;
  final String? connectedSsid;

  Color _signalColor(int level) {
    if (level >= -55) return const Color(0xFF218A5B);
    if (level >= -67) return const Color(0xFF69A94B);
    if (level >= -78) return const Color(0xFFE0A13B);
    return const Color(0xFFD66B55);
  }

  String _signalLabel(int level) {
    if (level >= -55) return 'Excellent';
    if (level >= -67) return 'Good';
    if (level >= -78) return 'Fair';
    return 'Weak';
  }

  @override
  Widget build(BuildContext context) {
    final connected = connectedSsid?.replaceAll('"', '').trim();
    final count = accessPoints.length;
    final strongest = count == 0
        ? null
        : accessPoints.reduce((a, b) => a.level >= b.level ? a : b);
    final weakest = count == 0
        ? null
        : accessPoints.reduce((a, b) => a.level <= b.level ? a : b);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Signal strength',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: Color(0xFF29483A)),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(
                color: const Color(0xFFEAF5EF),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                '$count networks',
                style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: Color(0xFF388B6B)),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (count == 0)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 30, horizontal: 16),
            decoration: BoxDecoration(
              color: const Color(0xFFF4F8F5),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFE5EEE8)),
            ),
            child: const Column(
              children: [
                Icon(Icons.wifi_find_rounded, size: 34, color: Color(0xFF83A997)),
                SizedBox(height: 9),
                Text('No signal data yet', style: TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF40594D))),
                SizedBox(height: 4),
                Text('Tap Scan to detect nearby Wi-Fi networks.', textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 11, color: Color(0xFF82918B))),
              ],
            ),
          )
        else ...[
          Container(
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: const Color(0xFFF5F9F6),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFFE7EFE9)),
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(child: _summaryMetric('STRONGEST', strongest!.level, _signalColor(strongest.level))),
                    Container(width: 1, height: 34, color: const Color(0xFFDCE8E0)),
                    Expanded(child: _summaryMetric('WEAKEST', weakest!.level, _signalColor(weakest.level))),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 13),
          LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 340;
              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(left: 2, right: 2, bottom: 7),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: const [
                        Text('-100 dBm · Weak', style: TextStyle(fontSize: 9, color: Color(0xFF82918B))),
                        Text('-30 dBm · Strong', style: TextStyle(fontSize: 9, color: Color(0xFF82918B))),
                      ],
                    ),
                  ),
                  ...List.generate(count, (i) {
                    final ap = accessPoints[i];
                    final isConnected = connected != null &&
                        connected.isNotEmpty &&
                        ap.ssid.replaceAll('"', '').trim() == connected;
                    final isSelected = selectedIndex == i;
                    final color = _signalColor(ap.level);
                    final normalized = ((ap.level + 100) / 70).clamp(0.0, 1.0);
                    final name = ap.ssid.isEmpty ? 'Hidden network' : ap.ssid;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Material(
                        color: isSelected
                            ? const Color(0xFFEAF2FF)
                            : isConnected
                                ? const Color(0xFFEAF6EE)
                                : const Color(0xFFFAFCFA),
                        borderRadius: BorderRadius.circular(13),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(13),
                          onTap: () => onSelected(isSelected ? null : i),
                          child: Padding(
                            padding: EdgeInsets.symmetric(horizontal: compact ? 9 : 12, vertical: 10),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      width: 28,
                                      height: 28,
                                      decoration: BoxDecoration(
                                        color: color.withValues(alpha: .13),
                                        borderRadius: BorderRadius.circular(9),
                                      ),
                                      child: Icon(Icons.router_rounded, size: 16, color: color),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
                                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800,
                                              color: isConnected ? const Color(0xFF21834D) : const Color(0xFF33463D))),
                                          const SizedBox(height: 2),
                                          Text(
                                            '${isConnected ? 'CONNECTED · ' : ''}CH ${channelFor(ap.frequency)} · ${_signalLabel(ap.level)}',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(fontSize: 9, color: Color(0xFF78877F)),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                                      decoration: BoxDecoration(color: color.withValues(alpha: .12), borderRadius: BorderRadius.circular(8)),
                                      child: Text('${ap.level} dBm',
                                        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: color)),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 11),
                                SizedBox(
                                  height: 9,
                                  child: LayoutBuilder(
                                    builder: (context, barConstraints) {
                                      final markerLeft = (normalized * (barConstraints.maxWidth - 10)).clamp(0.0, barConstraints.maxWidth - 10);
                                      return Stack(
                                        clipBehavior: Clip.none,
                                        children: [
                                          Container(
                                            height: 7,
                                            decoration: BoxDecoration(
                                              borderRadius: BorderRadius.circular(10),
                                              gradient: const LinearGradient(colors: [
                                                Color(0xFFD66B55),
                                                Color(0xFFE0A13B),
                                                Color(0xFF9BC66A),
                                                Color(0xFF218A5B),
                                              ]),
                                            ),
                                          ),
                                          Positioned(
                                            left: markerLeft,
                                            top: -2,
                                            child: Container(
                                              width: 11,
                                              height: 11,
                                              decoration: BoxDecoration(
                                                color: Colors.white,
                                                shape: BoxShape.circle,
                                                border: Border.all(color: color, width: 3),
                                                boxShadow: [BoxShadow(color: color.withValues(alpha: .2), blurRadius: 4)],
                                              ),
                                            ),
                                          ),
                                        ],
                                      );
                                    },
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                ],
              );
            },
          ),
          Row(
            children: [
              _legend(const Color(0xFF218A5B), 'Strong'),
              const SizedBox(width: 13),
              _legend(const Color(0xFFE0A13B), 'Medium'),
              const SizedBox(width: 13),
              _legend(const Color(0xFFD66B55), 'Weak'),
              const Spacer(),
              const Text('Select a network', style: TextStyle(fontSize: 9, color: Color(0xFF82918B))),
            ],
          ),
        ],
        if (selectedIndex != null && selectedIndex! >= 0 && selectedIndex! < count) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFEAF2FF),
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: const Color(0xFFD6E5FA)),
            ),
            child: Row(
              children: [
                const Icon(Icons.touch_app_rounded, color: Color(0xFF356FA9), size: 17),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${accessPoints[selectedIndex!].ssid.isEmpty ? 'Hidden network' : accessPoints[selectedIndex!].ssid} · ${accessPoints[selectedIndex!].level} dBm',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Color(0xFF245E99), fontSize: 11, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 8),
        const Text(
          'The closer the dBm value is to -30, the stronger the signal. The graph shows measured signal strength, not physical direction. Android may limit scan refresh frequency.',
          style: TextStyle(color: Color(0xFF82918B), fontSize: 9, height: 1.4),
        ),
      ],
    );
  }

  Widget _summaryMetric(String label, int value, Color color) {
    return Column(
      children: [
        Text(label, style: const TextStyle(fontSize: 8, letterSpacing: .8, fontWeight: FontWeight.w700, color: Color(0xFF82918B))),
        const SizedBox(height: 4),
        Text('$value dBm', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900, color: color)),
      ],
    );
  }

  Widget _legend(Color color, String label) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
      const SizedBox(width: 4),
      Text(label, style: const TextStyle(fontSize: 9, color: Color(0xFF718078))),
    ],
  );
}

class NearbyPage extends StatefulWidget {
  const NearbyPage({super.key});
  @override
  State<NearbyPage> createState() => _NearbyPageState();
}

class _NearbyPageState extends State<NearbyPage> {
  List<WiFiAccessPoint> _accessPoints = [];
  bool _scanning = false;
  bool _channelHealth = false;
  String _band = 'All';
  String? _message;
  int? _selectedNetwork;
  String? _connectedSsid;
  bool _readingConnectedSsid = false;
  bool _permissionSettingsRequired = false;
  StreamSubscription<List<WiFiAccessPoint>>? _subscription;

  @override
  void initState() {
    super.initState();
    _refreshConnectedSsid();
    _subscription = WiFiScan.instance.onScannedResultsAvailable.listen((results) {
      if (!mounted) return;
      setState(() { _accessPoints = results; _scanning = false; _message = null; if (_selectedNetwork != null && _selectedNetwork! >= _visible.length) _selectedNetwork = null; });
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _scan());
  }

  Future<void> _refreshConnectedSsid() async {
    if (_readingConnectedSsid) return;
    setState(() => _readingConnectedSsid = true);
    try {
      final name = await NetworkInfo().getWifiName();
      if (mounted) setState(() => _connectedSsid = _cleanSsid(name));
    } catch (_) {
      if (mounted) setState(() => _connectedSsid = null);
    } finally {
      if (mounted) setState(() => _readingConnectedSsid = false);
    }
  }

  String? _cleanSsid(String? name) {
    if (name == null || name.trim().isEmpty || name == '<unknown ssid>') return null;
    return name.replaceAll('"', '').trim();
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  int _channel(int frequency) {
    if (frequency == 2484) return 14;
    if (frequency >= 2412 && frequency <= 2472) return ((frequency - 2407) / 5).round();
    if (frequency >= 5000 && frequency <= 5895) return ((frequency - 5000) / 5).round();
    if (frequency >= 5955) return ((frequency - 5950) / 5).round();
    return 0;
  }

  String _bandFor(WiFiAccessPoint ap) => ap.frequency < 2500 ? '2.4 GHz' : '5 GHz';

  Future<void> _scan() async {
    if (_scanning) return;
    setState(() { _scanning = true; _message = null; });
    try {
      // wifi_scan 0.4.x does not reliably request Android 13+ Nearby Wi-Fi permission.
      // Request both permissions explicitly; location is still required by Android
      // for startScan/getScanResults on supported API levels.
      final locationStatus = await Permission.locationWhenInUse.request();
      await Permission.nearbyWifiDevices.request();
      if (!locationStatus.isGranted) {
        if (mounted) {
          setState(() {
            _scanning = false;
            _permissionSettingsRequired = locationStatus.isPermanentlyDenied;
            _message = 'Allow Location permission to scan nearby Wi-Fi networks.';
          });
        }
        return;
      }
      final can = await WiFiScan.instance.canStartScan(askPermissions: false);
      if (can != CanStartScan.yes) {
        if (mounted) setState(() {
          _scanning = false;
          _message = can == CanStartScan.noLocationServiceDisabled
              ? 'Turn on Location Services to scan Wi-Fi networks.'
              : 'Wi-Fi scanning is unavailable in this Android state: $can';
        });
        return;
      }
      await _refreshConnectedSsid();
      final started = await WiFiScan.instance.startScan();
      if (!started) {
        if (mounted) setState(() { _scanning = false; _message = 'Android did not accept the scan request. Please try again shortly.'; });
        return;
      }
      // Android returns results asynchronously. Keep the previous results until fresh results arrive.
      Future.delayed(const Duration(seconds: 12), () {
        if (mounted && _scanning) setState(() { _scanning = false; _message = 'No new scan results were received. Check Android scan limits and Location settings.'; });
      });
    } catch (_) {
      if (mounted) setState(() { _scanning = false; _message = 'Could not scan Wi-Fi networks. Check app permissions and Location settings.'; });
    }
  }

  List<WiFiAccessPoint> get _visible {
    final list = _accessPoints.where((ap) => _band == 'All' || (_band == '2.4 GHz' ? ap.frequency < 2500 : ap.frequency >= 5000)).toList();
    list.sort((a,b) => b.level.compareTo(a.level));
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final all24 = _accessPoints.where((ap) => ap.frequency < 2500).length;
    final all5 = _accessPoints.where((ap) => ap.frequency >= 5000).length;
    final channelCounts = <int, int>{};
    for (final ap in _accessPoints) {
      final ch = _channel(ap.frequency);
      if (ch > 0) channelCounts[ch] = (channelCounts[ch] ?? 0) + 1;
    }
    final best = channelCounts.isEmpty ? null : (channelCounts.keys.toList()..sort((a,b) => channelCounts[a]!.compareTo(channelCounts[b]!))).first;
    return Scaffold(
      body: SafeArea(child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        const Text('Nearby Wi-Fi networks', style: TextStyle(color: Color(0xFF687A71), fontSize: 13)),
        const SizedBox(height: 14),
        Wrap(spacing: 8, children: [
          for (final item in ['All', '2.4 GHz', '5 GHz'])
            ChoiceChip(label: Text(item == 'All' ? 'All (${_accessPoints.length})' : item == '2.4 GHz' ? '$item ($all24)' : '$item ($all5)'), selected: _band == item, onSelected: (_) => setState(() => _band = item)),
        ]),
        const SizedBox(height: 14),
        Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(children: [
          Row(children: [
            const CircleAvatar(backgroundColor: Color(0xFFE4F4EC), child: Icon(Icons.wifi_rounded, color: Color(0xFF388B6B))),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Connected Wi-Fi', style: TextStyle(fontWeight: FontWeight.w700)),
              Text(_connectedSsid ?? 'SSID unavailable', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xFF52665C), fontSize: 13)),
            ])),
            IconButton(tooltip: 'Refresh connected Wi-Fi', onPressed: _readingConnectedSsid ? null : _refreshConnectedSsid, icon: _readingConnectedSsid ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.refresh_rounded)),
          ]),
          const Divider(height: 18),
          Row(children: [
            Expanded(child: Text(best == null ? 'Detected channels: none' : 'Most detected: Channel $best', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12))),
            FilledButton(onPressed: _scanning ? null : _scan, child: Text(_scanning ? 'Scanning' : 'Scan')),
          ]),
          Text('Nearby access points: ${_accessPoints.length}', style: const TextStyle(color: Color(0xFF687A71), fontSize: 11)),
        ]))),
        if (_message != null) Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_message!, style: const TextStyle(color: Color(0xFF9A6A25), fontSize: 12)),
            if (_permissionSettingsRequired)
              TextButton.icon(
                onPressed: openAppSettings,
                icon: const Icon(Icons.settings_rounded, size: 16),
                label: const Text('Open App Settings'),
              ),
          ]),
        ),
        if (_scanning) const LinearProgressIndicator(minHeight: 3),
        const SizedBox(height: 12),
        Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [const Expanded(child: Text('Conflict map', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17))), Text(_band == 'All' ? 'All bands' : _band, style: const TextStyle(color: Color(0xFF687A71)))]),
          const SizedBox(height: 14),
          const SizedBox(height: 8),
          _ConflictMap(accessPoints: _visible, channelFor: _channel, selectedIndex: _selectedNetwork, onSelected: (index) => setState(() => _selectedNetwork = index), connectedSsid: _connectedSsid),
          const SizedBox(height: 8),
          Text(best == null ? 'No channel data available yet.' : 'Detected access points on channel $best: ${channelCounts[best]}', style: const TextStyle(color: Color(0xFF687A71), fontSize: 12)),
        ]))),
        const SizedBox(height: 12),
        SegmentedButton<bool>(segments: const [ButtonSegment(value: false, label: Text('SSID Scan')), ButtonSegment(value: true, label: Text('Channel Health'))], selected: {_channelHealth}, onSelectionChanged: (v) => setState(() => _channelHealth = v.first)),
        const SizedBox(height: 10),
        if (_visible.isEmpty) const Card(child: Padding(padding: EdgeInsets.all(22), child: Center(child: Text('No Wi-Fi scan results. Tap Scan to try again.'))))
        else ..._visible.asMap().entries.map((entry) { final index = entry.key; final ap = entry.value; return Card(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: _selectedNetwork == index ? const Color(0xFF368DEB) : Colors.transparent, width: 1.5)), child: ListTile(onTap: () => setState(() => _selectedNetwork = index),
          leading: const Icon(Icons.wifi_rounded, color: Color(0xFF388B6B)),
          title: Row(children: [
            Expanded(child: Text(ap.ssid.isEmpty ? 'Hidden network' : ap.ssid, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700))),
            if (_connectedSsid != null && ap.ssid.replaceAll('"', '').trim() == _connectedSsid)
              const Padding(padding: EdgeInsets.only(left: 6), child: Text('CONNECTED', style: TextStyle(color: Color(0xFF218A5B), fontSize: 9, fontWeight: FontWeight.w800))),
          ]),
          subtitle: Text(_channelHealth ? '${_bandFor(ap)} · Channel ${_channel(ap.frequency)} · ${ap.capabilities}' : '${_bandFor(ap)} · Channel ${_channel(ap.frequency)}'),
          trailing: Text('${ap.level} dBm', style: TextStyle(color: ap.level >= -60 ? const Color(0xFF388B6B) : const Color(0xFF687A71), fontWeight: FontWeight.w700)),
        )); }),
      ])),
    );
  }
}


class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  Future<void> _clearLocalData(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Clear app data?'),
        content: const Text(
          'This removes saved router profiles, device inventory and Network Security checklist progress from this phone. Your theme preference will be kept.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB94343)),
            child: const Text('Clear data'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('routerx_saved_profiles');
      await prefs.remove('routerx_device_inventory');
      await prefs.remove('routerx_security_checks');
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Local app data cleared.')),
      );
    } catch (_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not clear local data. Please try again.')),
      );
    }
  }

  void _showAbout(BuildContext context) {
    showAboutDialog(
      context: context,
      applicationName: 'RouterX',
      applicationVersion: '1.0.0',
      applicationIcon: SizedBox(
        width: 64,
        height: 64,
        child: SvgPicture.asset('assets/routerx-icon.svg'),
      ),
      children: const [
        Text('RouterX is a network utility for router access, Wi-Fi analysis, internet speed testing and fiber optic power calculations.'),
        SizedBox(height: 8),
        Text('Router configuration options depend on the router model and firmware.'),
        SizedBox(height: 8),
        Text('Developed By Alif Sheikh'),
      ],
    );
  }

  Widget _sectionLabel(String title) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
    child: Text(title, style: const TextStyle(
      color: Color(0xFF64786F), fontSize: 11,
      fontWeight: FontWeight.w800, letterSpacing: 1.2,
    )),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          children: [
            Card(
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => const ContactProfilePage(),
                )),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(children: [
                    Container(
                      width: 54,
                      height: 54,
                      padding: const EdgeInsets.all(10),
                      decoration: const BoxDecoration(
                        color: Color(0xFFDCEFE3),
                        shape: BoxShape.circle,
                      ),
                      child: SvgPicture.asset('assets/routerx-icon.svg'),
                    ),
                    const SizedBox(width: 13),
                    const Expanded(child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Contact', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                        SizedBox(height: 3),
                        Text('Connect with the developer', style: TextStyle(fontSize: 12, color: Color(0xFF687A71))),
                      ],
                    )),
                    const Icon(Icons.chevron_right_rounded),
                  ]),
                ),
              ),
            ),
            _sectionLabel('SUPPORT & DIAGNOSTICS'),
            Card(
              child: Column(children: [
                ListTile(
                  leading: const Icon(Icons.monitor_heart_outlined),
                  title: const Text('App Diagnostics', style: TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: const Text('App version, Android version and permission status'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => const AppDiagnosticsPage(),
                  )),
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                ListTile(
                  leading: const Icon(Icons.bug_report_outlined),
                  title: const Text('Report a Problem', style: TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: const Text('Prepare a diagnostic report to share with the developer'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => const ReportProblemPage(),
                  )),
                ),
              ]),
            ),
            _sectionLabel('APPEARANCE'),
            Card(
              child: ValueListenableBuilder<ThemeMode>(
                valueListenable: RouterXApp.themeMode,
                builder: (context, mode, _) {
                  final dark = mode == ThemeMode.dark;
                  return SwitchListTile(
                    secondary: Icon(dark ? Icons.dark_mode_rounded : Icons.light_mode_rounded),
                    title: const Text('Dark mode', style: TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text(dark ? 'Dark theme is active' : 'Light theme is active'),
                    value: dark,
                    onChanged: (_) => RouterXApp.toggleTheme(),
                  );
                },
              ),
            ),
            _sectionLabel('APP DATA'),
            Card(
              child: ListTile(
                minVerticalPadding: 10,
                leading: const Icon(Icons.delete_sweep_outlined, color: Color(0xFFD16A6A)),
                title: const Text('Clear local app data', style: TextStyle(fontWeight: FontWeight.w700)),
                subtitle: const Text('Remove saved routers, devices and checklist progress'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => _clearLocalData(context),
              ),
            ),
            _sectionLabel('ABOUT'),
            Card(
              child: ListTile(
                leading: const Icon(Icons.info_outline_rounded),
                title: const Text('About RouterX'),
                subtitle: const Text('Version, app information and developer'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => _showAbout(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class AppDiagnosticsPage extends StatefulWidget {
  const AppDiagnosticsPage({super.key});

  @override
  State<AppDiagnosticsPage> createState() => _AppDiagnosticsPageState();
}

class _AppDiagnosticsPageState extends State<AppDiagnosticsPage> {
  bool _loading = true;
  PermissionStatus? _locationStatus;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    PermissionStatus? status;
    try {
      status = await Permission.locationWhenInUse.status;
    } catch (_) {
      status = null;
    }
    if (!mounted) return;
    setState(() {
      _locationStatus = status;
      _loading = false;
    });
  }

  String get _permissionLabel {
    final status = _locationStatus;
    if (status == null) return 'Unavailable';
    if (status.isGranted) return 'Granted';
    if (status.isPermanentlyDenied) return 'Permanently denied';
    if (status.isRestricted) return 'Restricted';
    if (status.isDenied) return 'Not granted';
    return status.toString();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('App Diagnostics'),
        actions: [
          IconButton(
            tooltip: 'Refresh diagnostics',
            onPressed: _loading ? null : _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      bottomNavigationBar: const _DeveloperFooter(),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              child: Column(children: [
                ListTile(
                  leading: const Icon(Icons.apps_rounded),
                  title: const Text('App version'),
                  subtitle: const Text('1.0.0+1'),
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                ListTile(
                  leading: const Icon(Icons.android_rounded),
                  title: const Text('Operating system'),
                  subtitle: Text(Platform.operatingSystemVersion),
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                ListTile(
                  leading: const Icon(Icons.location_on_outlined),
                  title: const Text('Location permission'),
                  subtitle: Text(_loading ? 'Checking…' : _permissionLabel),
                  trailing: _loading
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : null,
                ),
              ]),
            ),
            const SizedBox(height: 12),
            const Text(
              'Diagnostics are read from this phone. Location permission is used by Nearby Wi-Fi scanning.',
              style: TextStyle(fontSize: 12, height: 1.45, color: Color(0xFF687A71)),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _loading ? null : _refresh,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Refresh status'),
            ),
          ],
        ),
      ),
    );
  }
}

class ReportProblemPage extends StatefulWidget {
  const ReportProblemPage({super.key});

  @override
  State<ReportProblemPage> createState() => _ReportProblemPageState();
}

class _ReportProblemPageState extends State<ReportProblemPage> {
  final _descriptionController = TextEditingController();

  @override
  void dispose() {
    _descriptionController.dispose();
    super.dispose();
  }

  Future<void> _copyReport() async {
    final description = _descriptionController.text.trim();
    if (description.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Describe the problem before copying the report.')),
      );
      return;
    }
    final report = [
      'RouterX Problem Report',
      'App version: 1.0.0+1',
      'OS: ${Platform.operatingSystemVersion}',
      'Problem:',
      description,
    ].join('\n');
    await Clipboard.setData(ClipboardData(text: report));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Report copied. You can paste it into a message to the developer.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Report a Problem')),
      bottomNavigationBar: const _DeveloperFooter(),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              'Describe what happened and include the steps that caused the issue. Do not include passwords or private router credentials.',
              style: TextStyle(fontSize: 13, height: 1.5, color: Color(0xFF687A71)),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _descriptionController,
              minLines: 5,
              maxLines: 9,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Describe the problem',
                hintText: 'What did you tap, what did you expect, and what happened?',
                border: OutlineInputBorder(),
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: _copyReport,
              icon: const Icon(Icons.copy_rounded),
              label: const Text('Copy diagnostic report'),
            ),
          ],
        ),
      ),
    );
  }
}

class ContactProfilePage extends StatelessWidget {
  const ContactProfilePage({super.key});

  Future<void> _openSocial(BuildContext context, String url) async {
    final uri = Uri.parse(url);
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open this profile.')),
        );
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open this profile.')),
        );
      }
    }
  }

  Widget _socialTile(BuildContext context, {
    required IconData icon,
    required Color color,
    required String title,
    required String handle,
    required String url,
  }) {
    return Card(
      margin: EdgeInsets.zero,
      child: ListTile(
        minVerticalPadding: 10,
        leading: Container(
          width: 44, height: 44,
          decoration: BoxDecoration(
            color: color.withValues(alpha: .12),
            borderRadius: BorderRadius.circular(13),
          ),
          child: Icon(icon, color: color, size: 24),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
        subtitle: Text(handle, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: const Icon(Icons.open_in_new_rounded, size: 19),
        onTap: () => _openSocial(context, url),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Scaffold(
      appBar: AppBar(title: const Text('Contact')),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 22),
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(20, 26, 20, 24),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(24),
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: dark
                            ? const [Color(0xFF20382D), Color(0xFF17251F)]
                            : const [Color(0xFFE8F5EC), Color(0xFFD7EDE0)],
                      ),
                    ),
                    child: Column(children: [
                      Container(
                        width: 112, height: 112,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 4),
                          boxShadow: [
                            BoxShadow(color: Colors.black.withValues(alpha: .12), blurRadius: 16, offset: const Offset(0, 6)),
                          ],
                        ),
                        child: const CircleAvatar(
                          backgroundColor: Color(0xFFC9E5D2),
                          backgroundImage: AssetImage('assets/profile_photo.jpg'),
                        ),
                      ),
                      const SizedBox(height: 15),
                      Text('Alif Sheikh', style: TextStyle(
                        fontSize: 23, fontWeight: FontWeight.w900,
                        color: dark ? Colors.white : const Color(0xFF18352A),
                      )),
                      const SizedBox(height: 5),
                      Text('Developer of RouterX', style: TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600,
                        color: dark ? const Color(0xFFB7D0C1) : const Color(0xFF547466),
                      )),
                    ]),
                  ),
                  const SizedBox(height: 18),
                  Card(
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(children: [
                            Icon(Icons.wifi_tethering_rounded, color: Theme.of(context).colorScheme.primary),
                            const SizedBox(width: 9),
                            const Text('About RouterX', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                          ]),
                          const SizedBox(height: 10),
                          Text(
                            'RouterX is built to make everyday network tasks easier. It brings router access, Wi-Fi analysis, internet speed testing and fiber optic tools together in one place.',
                            style: TextStyle(fontSize: 13, height: 1.55, color: muted),
                          ),
                          const SizedBox(height: 9),
                          Text(
                            'I’m Alif Sheikh, the developer behind RouterX. Follow or contact me through the social profiles below for updates and communication.',
                            style: TextStyle(fontSize: 13, height: 1.55, color: muted),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 22),
                  const Padding(
                    padding: EdgeInsets.only(left: 4, bottom: 10),
                    child: Text('CONNECT WITH ME', style: TextStyle(
                      fontSize: 11, fontWeight: FontWeight.w800,
                      letterSpacing: 1.2, color: Color(0xFF64786F),
                    )),
                  ),
                  _socialTile(
                    context, icon: Icons.facebook_rounded, color: const Color(0xFF1877F2),
                    title: 'Facebook', handle: 'ahnaf.sheikh.087',
                    url: 'https://facebook.com/ahnaf.sheikh.087',
                  ),
                  const SizedBox(height: 10),
                  _socialTile(
                    context, icon: Icons.camera_alt_rounded, color: const Color(0xFFC13584),
                    title: 'Instagram', handle: '@ur_ahnaf.087',
                    url: 'https://www.instagram.com/ur_ahnaf.087/',
                  ),
                  const SizedBox(height: 10),
                  _socialTile(
                    context, icon: Icons.send_rounded, color: const Color(0xFF229ED9),
                    title: 'Telegram', handle: '@Alif_Sheikh',
                    url: 'https://t.me/Alif_Sheikh',
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              child: Text(
                'RouterX · Developed By Alif Sheikh',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  letterSpacing: .25,
                  color: muted,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DeveloperFooter extends StatelessWidget {
  const _DeveloperFooter();

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: SizedBox(
      height: 32,
      child: Center(
        child: Text(
          'Developed By Alif Sheikh',
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontSize: 10,
            fontWeight: FontWeight.w600,
            letterSpacing: .35,
          ),
        ),
      ),
    ),
  );
}


class SplitterPowerBudgetPage extends StatefulWidget {
  const SplitterPowerBudgetPage({super.key});
  @override
  State<SplitterPowerBudgetPage> createState() => _SplitterPowerBudgetPageState();
}

class _FxSplitter {
  _FxSplitter(this.id);
  final int id;
  String ratio = '1:8';
  double cableKm = 0;
  final Map<int, _FxSplitter> children = {};
}

class _SplitterPowerBudgetPageState extends State<SplitterPowerBudgetPage> {
  final _power = TextEditingController(text: '6.0');
  final _minimum = TextEditingController(text: '-1');
  final _connector = TextEditingController(text: '0.5');
  final _margin = TextEditingController(text: '0');
  String _wavelength = '1310';
  final List<_FxSplitter> _roots = [];
  int _nextId = 1;
  static const int _maxNodes = 40;
  static const Map<String, double> _balancedLoss = {
    '1:2': 4.0, '1:4': 7.3, '1:8': 10.5,
    '1:16': 13.8, '1:32': 16.8, '1:64': 20.4,
  };
  static const Map<String, List<double>> _unequalLoss = {
    '5:95': [15.0, 0.6], '10:90': [11.3, 0.9],
    '90:10': [0.9, 11.3], '95:5': [0.6, 15.0],
  };
  static const List<String> _ratios = [
    '1:2', '1:4', '1:8', '1:16', '1:32', '1:64',
    '5:95', '10:90', '90:10', '95:5',
  ];

  double? _value(TextEditingController c) {
    final value = double.tryParse(c.text.trim().replaceAll(',', '.'));
    return value != null && value.isFinite ? value : null;
  }
  double? get _source => _value(_power);
  double? get _minimumDbm => _value(_minimum);
  double? get _connectorDb => _value(_connector);
  double? get _marginDb => _value(_margin);
  double get _fiberDbKm => _wavelength == '1550' ? 0.30 : (_wavelength == '1490' ? 0.35 : 0.40);

  int _ports(String ratio) => _balancedLoss.containsKey(ratio)
      ? int.parse(ratio.split(':').last) : 2;
  double _splitLoss(String ratio, int port) =>
      _unequalLoss[ratio] == null ? _balancedLoss[ratio]! : _unequalLoss[ratio]![port];
  int get _nodeCount {
    int count(_FxSplitter n) => 1 + n.children.values.fold<int>(0, (s, c) => s + count(c));
    return _roots.fold<int>(0, (s, n) => s + count(n));
  }

  void _addRoot() {
    if (_nodeCount < _maxNodes) setState(() => _roots.add(_FxSplitter(_nextId++)));
  }
  void _addChild(_FxSplitter parent, int port) {
    if (_nodeCount < _maxNodes && !parent.children.containsKey(port)) {
      setState(() => parent.children[port] = _FxSplitter(_nextId++));
    }
  }
  void _removeNode(_FxSplitter target) {
    setState(() {
      bool remove(List<_FxSplitter> list) {
        for (final n in list.toList()) {
          if (identical(n, target)) { list.remove(n); return true; }
          for (final entry in n.children.entries.toList()) {
            if (remove([entry.value])) { n.children.remove(entry.key); return true; }
          }
        }
        return false;
      }
      remove(_roots);
    });
  }
  // Each node's cable length is the fiber segment from its parent output
  // to this splitter input. Connector loss is charged once at each splitter
  // input; safety margin is reserved only at the final end point.
  double _inputAt(_FxSplitter n, double parentPower) =>
      parentPower - n.cableKm * _fiberDbKm - _connectorDb!;
  double _outputAt(_FxSplitter n, double input, int port, {required bool isEndPoint}) =>
      input - _splitLoss(n.ratio, port) - (isEndPoint ? _marginDb! : 0.0);
  String _fmt(double n) => n.toStringAsFixed(2);

  @override
  void dispose() {
    _power.dispose(); _minimum.dispose(); _connector.dispose(); _margin.dispose();
    super.dispose();
  }

  InputDecoration _decoration(String label, String unit) => InputDecoration(
    labelText: label, suffixText: unit.isEmpty ? null : unit, filled: true,
    fillColor: Theme.of(context).brightness == Brightness.dark
        ? const Color(0xFF1B2420) : const Color(0xFFF7FBF8),
    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
  );

  Widget _field(TextEditingController c, String label, String unit, {bool signed = false}) =>
      TextField(controller: c,
        keyboardType: TextInputType.numberWithOptions(decimal: true, signed: signed),
        onChanged: (_) => setState(() {}),
        decoration: _decoration(label, unit));

  Widget _nodeCard(_FxSplitter node, double parentPower, int depth) {
    final input = _inputAt(node, parentPower);
    final count = _ports(node.ratio);
    return Container(
      margin: EdgeInsets.only(left: depth == 0 ? 0 : 10, top: 8),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF1B3026) : const Color(0xFFF0F8F3),
        border: Border.all(color: const Color(0xFFB9D9C6)),
        borderRadius: BorderRadius.circular(13)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.device_hub_rounded, color: Color(0xFF388B6B), size: 19),
          const SizedBox(width: 7),
          Expanded(child: Text('Splitter #' + node.id.toString(),
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13))),
          IconButton(visualDensity: VisualDensity.compact,
            tooltip: 'Remove splitter', onPressed: () => _removeNode(node),
            icon: const Icon(Icons.delete_outline_rounded, size: 19)),
        ]),
        Row(children: [
          Expanded(child: DropdownButtonFormField<String>(
            value: node.ratio, isExpanded: true,
            decoration: _decoration('Splitter ratio', ''),
            items: _ratios.map((r) => DropdownMenuItem(value: r, child: Text(r))).toList(),
            onChanged: (v) {
              if (v == null) return;
              setState(() { node.ratio = v; node.children.removeWhere((p, _) => p >= _ports(v)); });
            })),
          const SizedBox(width: 8),
          Expanded(child: TextFormField(
            key: ValueKey('cable-' + node.id.toString() + '-' + node.cableKm.toString()),
            initialValue: _fmt(node.cableKm),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: _decoration('Cable length', 'km'),
            onChanged: (v) {
              final d = double.tryParse(v.replaceAll(',', '.'));
              if (d != null && d >= 0) setState(() => node.cableKm = d);
            })),
        ]),
        const SizedBox(height: 7),
        Text('Input ' + _fmt(input) + ' dBm  •  Cable loss ' +
          _fmt(node.cableKm * _fiberDbKm) + ' dB',
          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Color(0xFF52665C))),
        const Divider(height: 18),
        ...List.generate(count, (port) {
          final child = node.children[port];
          final output = _outputAt(node, input, port, isEndPoint: child == null);
          return Container(
            margin: const EdgeInsets.only(bottom: 7),
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(color: Theme.of(context).cardColor,
              borderRadius: BorderRadius.circular(10)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('OUTPUT ' + (port + 1).toString(),
                    style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w800)),
                  Text(_fmt(output) + ' dBm',
                    style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w900, color: Color(0xFF388B6B))),
                  Text('Splitter loss ' + _fmt(_splitLoss(node.ratio, port)) + ' dB',
                    style: const TextStyle(fontSize: 10, color: Color(0xFF687A71))),
                ])),
                if (child == null)
                  TextButton.icon(
                    onPressed: _nodeCount >= _maxNodes ? null : () => _addChild(node, port),
                    icon: const Icon(Icons.add_circle_outline, size: 17),
                    label: const Text('Add splitter', style: TextStyle(fontSize: 11)))
                else
                  const Icon(Icons.account_tree_rounded, color: Color(0xFF388B6B)),
              ]),
              if (child == null && output < _minimumDbm!)
                const Text('Below minimum end signal',
                  style: TextStyle(color: Colors.red, fontSize: 10, fontWeight: FontWeight.w700)),
              if (child != null) _nodeCard(child, output, depth + 1),
            ]),
          );
        }),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final valid = _source != null && _minimumDbm != null && _connectorDb != null &&
      _marginDb != null && _connectorDb! >= 0 && _marginDb! >= 0 &&
      _roots.every((root) {
        bool validNode(_FxSplitter node) =>
            node.cableKm.isFinite && node.cableKm >= 0 &&
            node.children.values.every(validNode);
        return validNode(root);
      });
    return Scaffold(
      appBar: AppBar(title: const Text('FO Ratio Calculator'),
        actions: [
          IconButton(tooltip: 'Reset', onPressed: () => setState(() {
            _power.text = '6.0'; _minimum.text = '-1'; _connector.text = '0.5';
            _margin.text = '0'; _wavelength = '1310'; _roots.clear(); _nextId = 1;
          }), icon: const Icon(Icons.refresh_rounded)),
        ]),
      bottomNavigationBar: const _DeveloperFooter(),
      body: SafeArea(child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 26),
        children: [
          Card(margin: EdgeInsets.zero, child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('TRANSMITTER', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w900)),
              const SizedBox(height: 10),
              _field(_power, 'Optic power', 'dBm', signed: true),
              const SizedBox(height: 9),
              DropdownButtonFormField<String>(
                value: _wavelength, isExpanded: true,
                decoration: _decoration('Laser frequency', ''),
                items: const [
                  DropdownMenuItem(value: '1310', child: Text('1310 nm')),
                  DropdownMenuItem(value: '1490', child: Text('1490 nm')),
                  DropdownMenuItem(value: '1550', child: Text('1550 nm')),
                ],
                onChanged: (v) { if (v != null) setState(() => _wavelength = v); }),
              const SizedBox(height: 9),
              Row(children: [
                Expanded(child: InputDecorator(decoration: _decoration('Loss per km (auto)', ''),
                  child: Text(_fmt(_fiberDbKm) + ' dB/km', style: const TextStyle(fontWeight: FontWeight.w800)))),
                const SizedBox(width: 8),
                Expanded(child: _field(_minimum, 'Min end signal', 'dBm', signed: true)),
              ]),
              const SizedBox(height: 9),
              Row(children: [
                Expanded(child: _field(_connector, 'Connector loss', 'dB')),
                const SizedBox(width: 8),
                Expanded(child: _field(_margin, 'Safety margin', 'dB')),
              ]),
            ]))),
          const SizedBox(height: 12),
          Row(children: [
            const Expanded(child: Text('SPLITTER NETWORK',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900, letterSpacing: 1))),
            Text(_nodeCount.toString() + '/$_maxNodes',
              style: const TextStyle(fontSize: 11, color: Color(0xFF687A71))),
          ]),
          const SizedBox(height: 7),
          if (!valid)
            const Card(child: Padding(padding: EdgeInsets.all(13),
              child: Text('Enter valid values. Connector loss and safety margin cannot be negative.')))
          else ...[
            Card(margin: EdgeInsets.zero, child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(children: [
                const Icon(Icons.sensors_rounded, color: Color(0xFF388B6B), size: 22),
                const SizedBox(width: 8),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('TRANSMITTER OUTPUT', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800)),
                  Text(_fmt(_source!) + ' dBm', style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w900)),
                ])),
                FilledButton.icon(onPressed: _nodeCount >= _maxNodes ? null : _addRoot,
                  icon: const Icon(Icons.add, size: 18), label: const Text('Add splitter')),
              ]))),
            if (_roots.isEmpty)
              const Padding(padding: EdgeInsets.symmetric(vertical: 18),
                child: Text('Add a splitter to start building the optical distribution tree.',
                  textAlign: TextAlign.center, style: TextStyle(color: Color(0xFF687A71), fontSize: 12)))
            else
              ..._roots.map((n) => _nodeCard(n, _source!, 0)),
          ],
          const SizedBox(height: 12),
          const Text('Engineering estimate using reference PLC splitter insertion-loss values and wavelength-based fiber attenuation. Cable length is entered for each link in km. Connector loss is applied at each splitter input; safety margin is reserved once at each final output path, not at intermediate cascade points. Reference losses vary by splitter model and port. Use the manufacturer datasheet and verify actual optical power with a calibrated power meter.',
            style: TextStyle(fontSize: 10, height: 1.45, color: Color(0xFF687A71))),
        ],
      )),
    );
  }
}

class ToolsPage extends StatelessWidget {
  const ToolsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          const Text(
            'TOOLS',
            style: TextStyle(
              color: Color(0xFF64786F),
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.3,
            ),
          ),
          const SizedBox(height: 12),
          _ToolTile(
            icon: Icons.info_outline_rounded,
            title: 'Network Info',
            subtitle: 'Wi-Fi, IP and gateway details',
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const NetworkInfoPage()),
            ),
          ),
          _ToolTile(
            icon: Icons.calculate_outlined,
            title: 'Splitter Calculator',
            subtitle: 'Estimate optical output power using reference or datasheet loss',
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const SplitterPowerBudgetPage()),
            ),
          ),
        ],
      ),
    );
  }
}


class _ToolTile extends StatelessWidget {
  const _ToolTile({required this.icon, required this.title, required this.subtitle, required this.onTap});

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(15),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: const Color(0xFF388B6B), size: 27),
              const SizedBox(height: 12),
              Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
              const SizedBox(height: 4),
              Text(subtitle, style: const TextStyle(color: Color(0xFF687A71), fontSize: 11)),
            ],
          ),
        ),
      ),
    );
  }
}


class DeviceInventoryPage extends StatefulWidget {
  const DeviceInventoryPage({super.key});

  @override
  State<DeviceInventoryPage> createState() => _DeviceInventoryPageState();
}

class _DeviceInventoryPageState extends State<DeviceInventoryPage> {
  static const _storageKey = 'routerx_device_inventory';
  final List<Map<String, String>> _devices = [];
  bool _loading = true;
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _loadDevices();
  }

  Future<void> _loadDevices() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map && item['name'] is String && item['ip'] is String && item['mac'] is String) {
              _devices.add({
                'name': item['name'] as String,
                'ip': item['ip'] as String,
                'mac': item['mac'] as String,
              });
            }
          }
        }
      }
    } catch (_) {
      // Keep the inventory usable if local data is damaged.
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _saveDevices() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_storageKey, jsonEncode(_devices));
  }

  Future<void> _addDevice() async {
    final name = TextEditingController();
    final ip = TextEditingController();
    final mac = TextEditingController();
    final result = await showDialog<List<String>>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Add device'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: name, textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Device name', hintText: 'My phone')),
              const SizedBox(height: 10),
              TextField(controller: ip, keyboardType: TextInputType.url,
                decoration: const InputDecoration(labelText: 'IP address', hintText: '192.168.0.105')),
              const SizedBox(height: 10),
              TextField(controller: mac, decoration: const InputDecoration(labelText: 'MAC address (optional)')),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              if (name.text.trim().isEmpty || ip.text.trim().isEmpty) return;
              Navigator.pop(dialogContext, [name.text.trim(), ip.text.trim(), mac.text.trim()]);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    name.dispose();
    ip.dispose();
    mac.dispose();
    if (result == null) return;
    setState(() => _devices.add({'name': result[0], 'ip': result[1], 'mac': result[2]}));
    await _saveDevices();
  }

  Future<void> _editDevice(int index) async {
    final device = _devices[index];
    final name = TextEditingController(text: device['name']);
    final ip = TextEditingController(text: device['ip']);
    final mac = TextEditingController(text: device['mac']);
    final result = await showDialog<List<String>>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Edit device'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Device name'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: ip,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(labelText: 'IP address'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: mac,
                decoration: const InputDecoration(labelText: 'MAC address (optional)'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (name.text.trim().isEmpty || ip.text.trim().isEmpty) return;
              Navigator.pop(dialogContext, [
                name.text.trim(),
                ip.text.trim(),
                mac.text.trim(),
              ]);
            },
            child: const Text('Save changes'),
          ),
        ],
      ),
    );
    name.dispose();
    ip.dispose();
    mac.dispose();
    if (result == null || !mounted) return;
    setState(() {
      _devices[index] = {
        'name': result[0],
        'ip': result[1],
        'mac': result[2],
      };
    });
    await _saveDevices();
  }

  Future<void> _copyDeviceDetails(Map<String, String> device) async {
    final details = [
      'Device: ${device['name']}',
      'IP: ${device['ip']}',
      if (device['mac']!.isNotEmpty) 'MAC: ${device['mac']}',
    ].join('\n');
    await Clipboard.setData(ClipboardData(text: details));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Device details copied.')),
    );
  }

  String _csvCell(String value) => '"${value.replaceAll('"', '""')}"';

  Future<void> _exportDevices() async {
    if (_devices.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('There are no saved devices to export.')),
      );
      return;
    }
    final rows = <String>[
      ['Device name', 'IP address', 'MAC address'].map(_csvCell).join(','),
      ..._devices.map((device) => [
        device['name'] ?? '',
        device['ip'] ?? '',
        device['mac'] ?? '',
      ].map(_csvCell).join(',')),
    ];
    await Clipboard.setData(ClipboardData(text: rows.join('\n')));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('${_devices.length} device records copied as CSV.')),
    );
  }

  Future<void> _removeDevice(int index) async {
    setState(() => _devices.removeAt(index));
    await _saveDevices();
  }

  @override
  Widget build(BuildContext context) {
    final query = _searchQuery.trim().toLowerCase();
    final filteredEntries = _devices.asMap().entries.where((entry) {
      final device = entry.value;
      return query.isEmpty || device.values.any((value) => value.toLowerCase().contains(query));
    }).toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Connected Devices'),
        actions: [
          
          IconButton(
            tooltip: 'Export all devices as CSV',
            onPressed: _loading ? null : _exportDevices,
            icon: const Icon(Icons.file_download_outlined),
          ),
        ],
      ),
      bottomNavigationBar: const _DeveloperFooter(),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _addDevice,
        icon: const Icon(Icons.add),
        label: const Text('Add device'),
      ),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 90),
                children: [
                  const SizedBox(height: 14),
                  TextField(
                    onChanged: (value) => setState(() => _searchQuery = value),
                    decoration: InputDecoration(
                      hintText: 'Search name, IP or MAC address',
                      prefixIcon: const Icon(Icons.search_rounded),
                      suffixIcon: _searchQuery.isEmpty ? null : IconButton(
                        tooltip: 'Clear search',
                        onPressed: () => setState(() => _searchQuery = ''),
                        icon: const Icon(Icons.close_rounded),
                      ),
                      filled: true,
                      fillColor: const Color(0xFFF1FAF5),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text('${filteredEntries.length} OF ${_devices.length} SAVED DEVICES',
                    style: const TextStyle(color: Color(0xFF64786F), fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 1.2)),
                  const SizedBox(height: 10),
                  if (_devices.isEmpty)
                    const Card(
                      child: Padding(
                        padding: EdgeInsets.all(24),
                        child: Column(
                          children: [
                            Icon(Icons.devices_other_rounded, size: 42, color: Color(0xFF388B6B)),
                            SizedBox(height: 12),
                            Text('No devices saved yet', style: TextStyle(fontWeight: FontWeight.w700)),
                            SizedBox(height: 5),
                            Text('Add the devices you want to keep track of.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: Color(0xFF687A71), fontSize: 12)),
                          ],
                        ),
                      ),
                    )
                  else if (filteredEntries.isEmpty)
                    const Card(
                      child: Padding(
                        padding: EdgeInsets.all(22),
                        child: Text('No matching devices found.', textAlign: TextAlign.center,
                          style: TextStyle(color: Color(0xFF687A71))),
                      ),
                    )
                  else
                    ...filteredEntries.map((entry) {
                      final device = entry.value;
                      return Card(
                        child: ListTile(
                          leading: const CircleAvatar(
                            backgroundColor: Color(0xFFE4F4EC),
                            child: Icon(Icons.devices_rounded, color: Color(0xFF388B6B)),
                          ),
                          title: Text(device['name']!, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text([
                            device['ip']!,
                            if (device['mac']!.isNotEmpty) device['mac']!,
                          ].join(' • '), maxLines: 2, overflow: TextOverflow.ellipsis),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: 'Copy device details',
                                onPressed: () => _copyDeviceDetails(device),
                                icon: const Icon(Icons.copy_rounded, color: Color(0xFF388B6B)),
                              ),
                              IconButton(
                                tooltip: 'Edit device',
                                onPressed: () => _editDevice(entry.key),
                                icon: const Icon(Icons.edit_outlined, color: Color(0xFF388B6B)),
                              ),
                              IconButton(
                                tooltip: 'Remove device',
                                onPressed: () => _removeDevice(entry.key),
                                icon: const Icon(Icons.delete_outline, color: Color(0xFFE58B8B)),
                              ),
                            ],
                          ),
                        ),
                      );
                    }),
                ],
              ),
      ),
    );
  }
}


class WifiSettingsPage extends StatefulWidget {
  const WifiSettingsPage({super.key, required this.routerAddress});

  final String routerAddress;

  @override
  State<WifiSettingsPage> createState() => _WifiSettingsPageState();
}

class _WifiSettingsPageState extends State<WifiSettingsPage> {
  final _ssidController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _showPassword = false;
  bool _opening = false;

  @override
  void dispose() {
    _ssidController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _copyValue(String value, String label) async {
    if (value.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Enter $label first.')),
      );
      return;
    }
    await Clipboard.setData(ClipboardData(text: value.trim()));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('$label copied.')),
    );
  }

  Future<void> _openAdmin() async {
    if (_opening) return;
    final entered = widget.routerAddress.trim();
    if (entered.isEmpty) {
      _showAddressMessage();
      return;
    }
    final address = entered.contains('://') ? entered : 'http://$entered';
    final uri = Uri.tryParse(address);
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        !{'http', 'https'}.contains(uri.scheme.toLowerCase())) {
      _showAddressMessage();
      return;
    }
    setState(() => _opening = true);
    try {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => EmbeddedRouterPage(initialUri: uri),
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open router admin page.')),
        );
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  void _showAddressMessage() {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Set a valid router address on the home page first.')),
    );
  }

  Widget _step(int number, String title, String detail) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 14,
            backgroundColor: const Color(0xFFE4F4EC),
            child: Text('$number', style: const TextStyle(color: Color(0xFF388B6B), fontWeight: FontWeight.w700)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 3),
                Text(detail, style: const TextStyle(color: Color(0xFF687A71), fontSize: 12, height: 1.4)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Wi-Fi Settings'),
        
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 28),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.wifi_rounded, color: Color(0xFF388B6B), size: 26),
                        SizedBox(width: 10),
                        Expanded(child: Text('Prepare Wi-Fi changes', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Enter the new network name or password here as a private draft. RouterX can copy these values, but the actual change must be saved inside your router admin page.',
                      style: TextStyle(color: Color(0xFF687A71), fontSize: 12, height: 1.45),
                    ),
                    const SizedBox(height: 18),
                    TextField(
                      controller: _ssidController,
                      textCapitalization: TextCapitalization.none,
                      decoration: InputDecoration(
                        labelText: 'New Wi-Fi name (SSID)',
                        prefixIcon: const Icon(Icons.wifi),
                        suffixIcon: IconButton(
                          tooltip: 'Copy Wi-Fi name',
                          onPressed: () => _copyValue(_ssidController.text, 'Wi-Fi name'),
                          icon: const Icon(Icons.copy),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _passwordController,
                      obscureText: !_showPassword,
                      decoration: InputDecoration(
                        labelText: 'New Wi-Fi password',
                        prefixIcon: const Icon(Icons.lock_outline),
                        suffixIcon: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: _showPassword ? 'Hide password' : 'Show password',
                              onPressed: () => setState(() => _showPassword = !_showPassword),
                              icon: Icon(_showPassword ? Icons.visibility_off : Icons.visibility),
                            ),
                            IconButton(
                              tooltip: 'Copy Wi-Fi password',
                              onPressed: () => _copyValue(_passwordController.text, 'Wi-Fi password'),
                              icon: const Icon(Icons.copy),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('How to update your Wi-Fi', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                    const SizedBox(height: 16),
                    _step(1, 'Connect to your router Wi-Fi', 'Your phone must be connected to the network you want to manage.'),
                    _step(2, 'Open router admin', 'Sign in with the administrator credentials set on your router.'),
                    _step(3, 'Find Wireless / Wi-Fi settings', 'Menu names vary by brand and firmware. Look for SSID, Security or Wireless Password.'),
                    _step(4, 'Save and reconnect', 'Apply the changes. Your devices may disconnect and need the new Wi-Fi password.'),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _opening ? null : _openAdmin,
                        icon: _opening
                            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.open_in_browser),
                        label: Text(_opening ? 'Opening...' : 'Open Router Admin'),
                        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const Card(
              child: Padding(
                padding: EdgeInsets.all(14),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.security, color: Color(0xFF388B6B)),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Security tip: use WPA2-AES or WPA3 where available and choose a long, unique Wi-Fi password. Do not share your router administrator password.',
                        style: TextStyle(color: Color(0xFF52665C), fontSize: 12, height: 1.45),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}



class SpeedTestPage extends StatefulWidget {
  const SpeedTestPage({super.key});

  @override
  State<SpeedTestPage> createState() => _SpeedTestPageState();
}

class _SpeedTestPageState extends State<SpeedTestPage> {
  bool _testing = false;
  bool _cancelRequested = false;
  HttpClient? _activeClient;
  double? _downloadMbps;
  double? _uploadMbps;
  int? _latencyMs;
  int? _jitterMs;
  String? _server;
  String? _error;
  String _stage = 'Ready to test';
  int _completedStages = 0;
  double _liveSpeedMbps = 0;
  double _transferProgress = 0;
  String _liveMetricLabel = 'Download';
  String? _ispName;
  String? _publicIp;

  @override
  void initState() {
    super.initState();
    _loadNetworkIdentity();
  }

  Future<void> _loadNetworkIdentity() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final request = await client.getUrl(Uri.https('ipwho.is', '/'))
          .timeout(const Duration(seconds: 6));
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close().timeout(const Duration(seconds: 6));
      final body = await utf8.decoder.bind(response).join()
          .timeout(const Duration(seconds: 6));
      if (response.statusCode != HttpStatus.ok) return;
      final data = jsonDecode(body) as Map<String, dynamic>;
      if (data['success'] != true) return;
      final connection = data['connection'] is Map
          ? data['connection'] as Map
          : const <String, dynamic>{};
      if (!mounted) return;
      setState(() {
        _ispName = connection['isp']?.toString().trim();
        _publicIp = data['ip']?.toString().trim();
      });
    } catch (_) {
      // Keep the identity fields unavailable if the lookup cannot complete.
    } finally {
      client.close(force: true);
    }
  }

  void _setStage(String stage, int completed) {
    if (!mounted || _cancelRequested) return;
    setState(() {
      _stage = stage;
      _completedStages = completed;
    });
  }

  final List<int> _pingSamples = [];
  final List<double> _speedHistory = [];
  String _latencyMethod = 'ICMP Ping';

  Future<int?> _icmpPingOnce(String host) async {
    try {
      final result = await Process.run(
        'ping',
        ['-c', '1', '-W', '2', host],
      ).timeout(const Duration(seconds: 4));
      final output = '${result.stdout}\n${result.stderr}';
      final match = RegExp(r'time[=<]\\s*([\\d.]+)\\s*ms', caseSensitive: false)
          .firstMatch(output);
      if (result.exitCode == 0 && match != null) {
        return double.tryParse(match.group(1)!)?.round();
      }
    } catch (_) {
      // Some Android builds restrict launching the system ping binary.
    }
    return null;
  }

  Future<int> _tcpLatencyOnce(String host, int port) async {
    final watch = Stopwatch()..start();
    final socket = await Socket.connect(host, port,
        timeout: const Duration(seconds: 4));
    watch.stop();
    socket.destroy();
    return watch.elapsedMilliseconds;
  }

  Future<(int, int)> _measureLatencyAndJitter(HttpClient client) async {
    const host = '1.1.1.1';
    const targetSamples = 10;
    const minimumSamples = 5;
    const maxAttempts = 16;
    const maxDuration = Duration(seconds: 35);
    final samples = <int>[];
    final stopwatch = Stopwatch()..start();

    // Prefer real ICMP echo. If Android blocks the ping process, use a TCP
    // connection measurement and label it honestly (it is not ICMP ping).
    final firstIcmp = await _icmpPingOnce(host);
    final useIcmp = firstIcmp != null;
    _latencyMethod = useIcmp ? 'ICMP Ping' : 'TCP connect (not ICMP)';
    if (firstIcmp != null) samples.add(firstIcmp);

    var attempts = firstIcmp == null ? 0 : 1;
    while (samples.length < targetSamples &&
        attempts < maxAttempts &&
        stopwatch.elapsed < maxDuration) {
      if (_cancelRequested) throw const _SpeedTestCancelled();
      attempts++;
      try {
        final sample = useIcmp
            ? await _icmpPingOnce(host)
            : await _tcpLatencyOnce(host, 443);
        if (sample != null) {
          samples.add(sample);
          final differences = <int>[];
          for (var i = 1; i < samples.length; i++) {
            differences.add((samples[i] - samples[i - 1]).abs());
          }
          if (mounted && !_cancelRequested) {
            setState(() {
              _pingSamples
                ..clear()
                ..addAll(samples);
              _latencyMs =
                  (samples.reduce((a, b) => a + b) / samples.length).round();
              _jitterMs = differences.isEmpty
                  ? 0
                  : (differences.reduce((a, b) => a + b) /
                          differences.length)
                      .round();
              _stage = 'Measuring $_latencyMethod · ${samples.length}/$targetSamples';
            });
          }
        }
      } catch (_) {
        // A failed probe is counted; bounded attempts prevent an endless test.
      }
      if (samples.length < targetSamples &&
          attempts < maxAttempts &&
          stopwatch.elapsed < maxDuration) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    }

    if (samples.length < minimumSamples) {
      throw const SocketException(
        'Latency test timed out: fewer than 5 valid samples were received.',
      );
    }

    final average = samples.reduce((a, b) => a + b) / samples.length;
    final differences = <int>[];
    for (var i = 1; i < samples.length; i++) {
      differences.add((samples[i] - samples[i - 1]).abs());
    }
    // Jitter is the mean absolute difference between consecutive probes.
    final jitter = differences.reduce((a, b) => a + b) / differences.length;
    return (average.round(), jitter.round());
  }

  Future<String?> _detectTestNode(HttpClient client) async {
    try {
      final uri = Uri.parse(
        'https://www.cloudflare.com/cdn-cgi/trace?routerx-node=${DateTime.now().microsecondsSinceEpoch}',
      );
      final request = await client.getUrl(uri).timeout(const Duration(seconds: 10));
      final response = await request.close().timeout(const Duration(seconds: 10));
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        return null;
      }
      final body = await response.transform(utf8.decoder).join().timeout(
        const Duration(seconds: 10),
      );
      for (final line in body.split('\n')) {
        if (line.startsWith('colo=')) {
          final code = line.substring(5).trim();
          if (RegExp(r'^[A-Z]{3,4}$').hasMatch(code)) {
            return 'Cloudflare edge · $code';
          }
        }
      }
    } catch (_) {
      // Node identification is optional; the speed test can still run.
    }
    return null;
  }

  Future<double> _measureDownload(HttpClient client) async {
    // Use several real HTTP transfers in parallel. This avoids a single TCP
    // connection becoming the bottleneck on fast ISP/mobile connections.
    const streamCount = 4;
    const bytesPerStream = 10000000;
    const targetBytes = streamCount * bytesPerStream;
    final responses = await Future.wait(
      List.generate(streamCount, (index) async {
        final uri = Uri.parse(
          'https://speed.cloudflare.com/__down?bytes=$bytesPerStream&routerx=$index',
        );
        final request = await client.getUrl(uri).timeout(
          const Duration(seconds: 15),
        );
        request.followRedirects = true;
        request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
        request.headers.set(HttpHeaders.pragmaHeader, 'no-cache');
        return request.close().timeout(const Duration(seconds: 15));
      }),
    );

    for (final response in responses) {
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw HttpException('Download endpoint HTTP ${response.statusCode}');
      }
    }

    // Start timing after DNS/TLS, request setup and response headers. Only
    // the actual received payload is used for the throughput calculation.
    var received = 0;
    final stopwatch = Stopwatch()..start();
    await Future.wait(responses.map((response) async {
      await for (final chunk in response.timeout(const Duration(seconds: 40))) {
        if (_cancelRequested) throw const _SpeedTestCancelled();
        received += chunk.length;
        final elapsedSeconds = stopwatch.elapsedMicroseconds / 1000000;
        if (elapsedSeconds <= 0) continue;
        final liveMbps = received * 8 / elapsedSeconds / 1000000;
        if (mounted && !_cancelRequested) {
          setState(() {
            _transferProgress =
                (received / targetBytes).clamp(0.0, 1.0).toDouble();
            _liveSpeedMbps = liveMbps;
            _liveMetricLabel = 'Download';
            _stage = 'Downloading';
          });
        }
        _speedHistory.add(liveMbps);
        if (_speedHistory.length > 48) _speedHistory.removeAt(0);
      }
    }));
    stopwatch.stop();

    if (received < targetBytes * 0.95 || stopwatch.elapsedMicroseconds == 0) {
      throw const SocketException('Download transfer was incomplete.');
    }
    final averageMbps = received * 8 /
        (stopwatch.elapsedMicroseconds / 1000000) / 1000000;
    if (mounted && !_cancelRequested) {
      setState(() {
        _downloadMbps = averageMbps;
        _liveSpeedMbps = averageMbps;
        _transferProgress = 1;
      });
    }
    return averageMbps;
  }

  Future<double> _measureUpload(HttpClient client) async {
    // Four independent uploads let the test use multiple TCP connections,
    // while keeping the total test payload at 25 MB.
    const streamCount = 4;
    const bytesPerStream = 6250000;
    const totalBytes = streamCount * bytesPerStream;
    const chunkSize = 256 * 1024;
    final payload = List<int>.filled(bytesPerStream, 0x5A);
    final uri = Uri.parse('https://speed.cloudflare.com/__up');

    // Establish all requests before starting the throughput timer so DNS,
    // TLS and connection setup do not reduce the measured upload rate.
    final requests = await Future.wait(
      List.generate(streamCount, (index) async {
        final request = await client.postUrl(uri).timeout(
          const Duration(seconds: 15),
        );
        request.followRedirects = true;
        request.headers.contentType = ContentType.binary;
        request.headers.contentLength = bytesPerStream;
        request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
        request.headers.set(HttpHeaders.pragmaHeader, 'no-cache');
        return request;
      }),
    );

    var totalSent = 0;
    final stopwatch = Stopwatch();
    if (mounted && !_cancelRequested) {
      setState(() {
        _transferProgress = 0;
        _liveMetricLabel = 'Upload';
        _stage = 'Uploading';
      });
    }

    Stream<List<int>> payloadStream() async* {
      var sentOnStream = 0;
      while (sentOnStream < bytesPerStream) {
        if (_cancelRequested) throw const _SpeedTestCancelled();
        final end = sentOnStream + chunkSize < bytesPerStream
            ? sentOnStream + chunkSize
            : bytesPerStream;
        final chunk = payload.sublist(sentOnStream, end);
        sentOnStream = end;
        totalSent += chunk.length;
        yield chunk;

        final elapsedSeconds = stopwatch.elapsedMicroseconds / 1000000;
        if (elapsedSeconds > 0) {
          final liveMbps = totalSent * 8 / elapsedSeconds / 1000000;
          _speedHistory.add(liveMbps);
          if (_speedHistory.length > 48) _speedHistory.removeAt(0);
          if (mounted && !_cancelRequested) {
            setState(() {
              _liveSpeedMbps = liveMbps;
              _liveMetricLabel = 'Upload';
              _transferProgress =
                  (totalSent / totalBytes).clamp(0.0, 1.0).toDouble();
              _stage = 'Uploading';
            });
          }
        }
      }
    }

    stopwatch.start();
    final responses = await Future.wait(requests.map((request) async {
      await request.addStream(payloadStream()).timeout(
        const Duration(seconds: 40),
      );
      return request.close().timeout(const Duration(seconds: 40));
    }));
    for (final response in responses) {
      await response.drain<void>().timeout(const Duration(seconds: 15));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('Upload endpoint HTTP ${response.statusCode}');
      }
    }
    stopwatch.stop();

    if (_cancelRequested) throw const _SpeedTestCancelled();
    if (totalSent != totalBytes || stopwatch.elapsedMicroseconds == 0) {
      throw const SocketException('Upload transfer was incomplete.');
    }

    final averageMbps = totalSent * 8 /
        (stopwatch.elapsedMicroseconds / 1000000) / 1000000;
    if (mounted && !_cancelRequested) {
      setState(() {
        _uploadMbps = averageMbps;
        _liveSpeedMbps = averageMbps;
        _transferProgress = 1;
      });
    }
    return averageMbps;
  }

  Future<void> _runTest() async {
    if (_testing) return;
    setState(() {
      _testing = true;
      _cancelRequested = false;
      _downloadMbps = null;
      _uploadMbps = null;
      _latencyMs = null;
      _jitterMs = null;
      _pingSamples.clear();
      _speedHistory.clear();
      _latencyMethod = 'ICMP Ping';
      _server = null;
      _error = null;
      _stage = 'Finding test server...';
      _completedStages = 0;
      _liveSpeedMbps = 0;
      _transferProgress = 0;
      _liveMetricLabel = 'Download';
    });
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..idleTimeout = const Duration(seconds: 15);
    _activeClient = client;
    try {
      _server = await _detectTestNode(client);
      if (mounted && !_cancelRequested) setState(() {});

      _setStage('Measuring latency and jitter...', 0);
      final latency = await _measureLatencyAndJitter(client);
      if (mounted && !_cancelRequested) {
        setState(() {
          _latencyMs = latency.$1;
          _jitterMs = latency.$2;
          _completedStages = 1;
        });
      }

      _setStage('Measuring download speed...', 1);
      final download = await _measureDownload(client);
      if (mounted && !_cancelRequested) {
        setState(() {
          _downloadMbps = download;
          _completedStages = 2;
        });
      }

      if (mounted && !_cancelRequested) {
        setState(() {
          _liveSpeedMbps = 0;
          _liveMetricLabel = 'Upload';
          _speedHistory.clear();
        });
      }
      await Future<void>.delayed(const Duration(milliseconds: 450));
      if (_cancelRequested) throw const _SpeedTestCancelled();
      _setStage('Uploading...', 2);
      final upload = await _measureUpload(client);
      if (mounted && !_cancelRequested) {
        setState(() {
          _uploadMbps = upload;
          _completedStages = 3;
          _liveSpeedMbps = 0;
          _transferProgress = 0;
          _stage = 'Test complete';
        });
      }
    } on _SpeedTestCancelled {
      if (mounted) setState(() => _stage = 'Test cancelled');
    } on SocketException {
      if (mounted && !_cancelRequested) {
        setState(() => _error =
            'Internet connection unavailable. Check Wi-Fi or mobile data and retry.');
      }
    } on TimeoutException {
      if (mounted && !_cancelRequested) {
        setState(() => _error =
            'The test server took too long to respond. Please retry.');
      }
    } catch (_) {
      if (mounted && !_cancelRequested) {
        setState(() => _error = 'Speed test could not complete. Please retry.');
      }
    } finally {
      client.close(force: true);
      _activeClient = null;
      if (mounted) {
        setState(() {
          _testing = false;
          _cancelRequested = false;
        });
      }
    }
  }

  void _cancelTest() {
    if (!_testing) return;
    setState(() {
      _cancelRequested = true;
      _stage = 'Cancelling test...';
      _activeClient?.close(force: true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final hasResult = _downloadMbps != null && _uploadMbps != null;
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final primary = const Color(0xFF388B6B);
    final muted = theme.colorScheme.onSurfaceVariant;
    final shownSpeed = _testing ? _liveSpeedMbps : 0.0;
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 26),
          children: [
            Card(
              margin: EdgeInsets.zero,
              clipBehavior: Clip.antiAlias,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 18, 16, 18),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            color: primary.withOpacity(.12),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Icon(Icons.speed_rounded, color: primary, size: 25),
                        ),
                        const SizedBox(width: 11),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('INTERNET SPEED TEST',
                                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900,
                                  letterSpacing: .8, color: theme.colorScheme.onSurface)),
                              const SizedBox(height: 3),
                              Text(_testing ? _stage : 'Check your connection performance',
                                maxLines: 2, overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 11, color: muted)),
                            ],
                          ),
                        ),
                        if (_testing)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                            decoration: BoxDecoration(
                              color: primary.withOpacity(.10),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              SizedBox(width: 7, height: 7,
                                child: DecoratedBox(decoration: BoxDecoration(
                                  color: primary, shape: BoxShape.circle))),
                              const SizedBox(width: 5),
                              Text('LIVE', style: TextStyle(fontSize: 10,
                                fontWeight: FontWeight.w800, color: primary)),
                            ]),
                          ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.fromLTRB(12, 16, 12, 12),
                      decoration: BoxDecoration(
                        color: dark ? const Color(0xFF202B25) : const Color(0xFFF1F8F3),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Column(
                        children: [
                          Text(_testing ? _liveMetricLabel : 'SPEED TEST',
                            style: TextStyle(fontSize: 10, letterSpacing: 1.2,
                              fontWeight: FontWeight.w800, color: muted)),
                          const SizedBox(height: 4),
                          SizedBox(
                            height: 174,
                            width: double.infinity,
                            child: Stack(
                              alignment: Alignment.center,
                              children: [
                                TweenAnimationBuilder<double>(
                                  tween: Tween<double>(begin: 0, end: shownSpeed),
                                  duration: const Duration(milliseconds: 550),
                                  curve: Curves.easeOutCubic,
                                  builder: (context, animatedSpeed, child) => CustomPaint(
                                    size: const Size(270, 158),
                                    painter: _SpeedGaugePainter(
                                      value: animatedSpeed,
                                      color: primary,
                                    ),
                                  ),
                                ),
                                Positioned(
                                  bottom: 5,
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(shownSpeed.toStringAsFixed(1),
                                        style: TextStyle(fontSize: 43, height: 1.0,
                                          fontWeight: FontWeight.w900,
                                          color: theme.colorScheme.onSurface)),
                                      const SizedBox(height: 3),
                                      Text('Mbps', style: TextStyle(fontSize: 12,
                                        fontWeight: FontWeight.w700, color: muted)),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (_testing && _speedHistory.length > 1) ...[
                            const SizedBox(height: 4),
                            SizedBox(
                              height: 48,
                              width: double.infinity,
                              child: CustomPaint(
                                painter: _SpeedHistoryPainter(
                                  values: List<double>.from(_speedHistory),
                                  color: primary,
                                ),
                              ),
                            ),
                          ],
                          if (_testing) ...[
                            const SizedBox(height: 8),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: LinearProgressIndicator(
                                minHeight: 6,
                                value: _completedStages == 0
                                  ? 0.0
                                  : _completedStages == 1
                                    ? (1 + _transferProgress) / 3
                                    : _completedStages == 2
                                      ? (2 + _transferProgress) / 3
                                      : 1.0,
                                backgroundColor: dark ? const Color(0xFF39463F) : const Color(0xFFDCEAE0),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(children: [
                      Expanded(child: _speedMetric('PING', _latencyMs?.toString() ?? '—', 'ms',
                        Icons.network_ping_rounded, primary)),
                      const SizedBox(width: 8),
                      Expanded(child: _speedMetric('JITTER', _jitterMs?.toString() ?? '—', 'ms',
                        Icons.graphic_eq_rounded, primary)),
                    ]),
                    const SizedBox(height: 8),
                    Row(children: [
                      Expanded(child: _speedMetric('DOWNLOAD', _downloadMbps?.toStringAsFixed(2) ?? '—',
                        'Mbps', Icons.download_rounded, const Color(0xFF268A68))),
                      const SizedBox(width: 8),
                      Expanded(child: _speedMetric('UPLOAD', _uploadMbps?.toStringAsFixed(2) ?? '—',
                        'Mbps', Icons.upload_rounded, const Color(0xFF3987B8))),
                    ]),
                    const SizedBox(height: 14),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                      decoration: BoxDecoration(
                        color: dark ? const Color(0xFF202B25) : const Color(0xFFF1F8F3),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(children: [
                            Icon(Icons.business_rounded, size: 16, color: primary),
                            const SizedBox(width: 8),
                            Text('ISP', style: TextStyle(fontSize: 10,
                              fontWeight: FontWeight.w800, color: muted)),
                            const Spacer(),
                            Flexible(child: Text(_ispName?.isNotEmpty == true ? _ispName! : 'Unavailable',
                              maxLines: 3, softWrap: true,
                              textAlign: TextAlign.end, style: TextStyle(fontSize: 11,
                                fontWeight: FontWeight.w700, color: theme.colorScheme.onSurface))),
                          ]),
                          const SizedBox(height: 9),
                          Divider(height: 1, color: theme.dividerColor),
                          const SizedBox(height: 9),
                          Row(children: [
                            Icon(Icons.public_rounded, size: 16, color: primary),
                            const SizedBox(width: 8),
                            Text('Public IP', style: TextStyle(fontSize: 10,
                              fontWeight: FontWeight.w800, color: muted)),
                            const Spacer(),
                            Flexible(child: Text(_publicIp?.isNotEmpty == true ? _publicIp! : 'Unavailable',
                              maxLines: 1, overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.end, style: TextStyle(fontSize: 11,
                                fontWeight: FontWeight.w700, color: theme.colorScheme.onSurface))),
                          ]),
                        ],
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(11),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFEEEE),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(_error!, textAlign: TextAlign.center,
                          style: const TextStyle(color: Color(0xFFB94343), fontSize: 12)),
                      ),
                    ],
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _testing ? _cancelTest : _runTest,
                        icon: Icon(_testing ? Icons.stop_rounded : Icons.play_arrow_rounded),
                        label: Text(_testing ? 'Stop test' : hasResult ? 'Test again' : 'Start speed test'),
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(52),
                          backgroundColor: _testing ? const Color(0xFFB94343) : primary,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _speedMetric(String label, String value, String unit, IconData icon, Color accent) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      constraints: const BoxConstraints(minHeight: 86),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 11),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF202B25) : const Color(0xFFF7FAF8),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(icon, size: 15, color: accent),
            const SizedBox(width: 5),
            Text(label, style: TextStyle(fontSize: 9, letterSpacing: .6,
              fontWeight: FontWeight.w800, color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ]),
          const SizedBox(height: 7),
          Row(crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic, children: [
              Flexible(child: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 23, fontWeight: FontWeight.w900))),
              const SizedBox(width: 4),
              Text(unit, style: TextStyle(fontSize: 10,
                color: Theme.of(context).colorScheme.onSurfaceVariant)),
            ]),
        ],
      ),
    );
  }
}

class _SpeedGaugePainter extends CustomPainter {
  const _SpeedGaugePainter({required this.value, required this.color});
  final double value;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height * .88);
    final radius = math.min(size.width * .43, size.height * .82).toDouble();
    final rect = Rect.fromCircle(center: center, radius: radius);
    final base = Paint()
      ..color = color.withOpacity(.13)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 13
      ..strokeCap = StrokeCap.round;
    final active = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 13
      ..strokeCap = StrokeCap.round;
    const start = math.pi;
    const sweep = math.pi;
    canvas.drawArc(rect, start, sweep, false, base);
    // The dial uses a true non-linear 0–500 Mbps scale. Each numbered
    // major tick is spaced evenly; speed is interpolated between its values.
    const scaleValues = <double>[0, 10, 50, 100, 250, 500];
    final boundedValue = value.clamp(0.0, 500.0).toDouble();
    var fraction = 0.0;
    for (var i = 0; i < scaleValues.length - 1; i++) {
      final lower = scaleValues[i];
      final upper = scaleValues[i + 1];
      if (boundedValue <= upper) {
        final segment = (boundedValue - lower) / (upper - lower);
        fraction = (i + segment) / (scaleValues.length - 1);
        break;
      }
      if (i == scaleValues.length - 2) fraction = 1.0;
    }
    canvas.drawArc(rect, start, sweep * fraction, false, active);

    final tickPaint = Paint()
      ..color = color.withOpacity(.45)
      ..strokeWidth = 1.5;
    const majorLabels = <String>['0', '', '10', '', '50', '', '100', '', '250', '', '500'];
    final labelStyle = TextStyle(
      color: color.withOpacity(.82),
      fontSize: 10,
      fontWeight: FontWeight.w800,
    );
    for (var i = 0; i <= 10; i++) {
      final angle = start + sweep * i / 10;
      final direction = Offset(math.cos(angle), math.sin(angle));
      final p1 = center + direction * (radius - 18);
      final p2 = center + direction * (radius - 7);
      canvas.drawLine(p1, p2, tickPaint);

      final label = majorLabels[i];
      if (label.isNotEmpty) {
        final painter = TextPainter(
          text: TextSpan(text: label, style: labelStyle),
          textDirection: TextDirection.ltr,
        )..layout();
        final labelPoint = center + direction * (radius - 31);
        final dx = (labelPoint.dx - painter.width / 2)
            .clamp(1.0, size.width - painter.width - 1.0).toDouble();
        final dy = (labelPoint.dy - painter.height / 2)
            .clamp(0.0, size.height - painter.height).toDouble();
        painter.paint(canvas, Offset(dx, dy));
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SpeedGaugePainter oldDelegate) =>
      oldDelegate.value != value || oldDelegate.color != color;
}

class _SpeedHistoryPainter extends CustomPainter {
  const _SpeedHistoryPainter({required this.values, required this.color});
  final List<double> values;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) return;
    final maxValue = math.max(1.0, values.reduce((a, b) => math.max(a, b).toDouble())).toDouble();
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final x = size.width * i / (values.length - 1);
      final y = size.height - (values[i] / maxValue) * (size.height - 8) - 4;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(path, line);
    final fill = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          colors: [color.withOpacity(.22), color.withOpacity(.01)],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ).createShader(Offset.zero & size),
    );
  }

  @override
  bool shouldRepaint(covariant _SpeedHistoryPainter oldDelegate) =>
      oldDelegate.values != values || oldDelegate.color != color;
}

class _SpeedTestCancelled implements Exception {
  const _SpeedTestCancelled();
}

class NetworkInfoPage extends StatefulWidget {
  const NetworkInfoPage({super.key});

  @override
  State<NetworkInfoPage> createState() => _NetworkInfoPageState();
}

class _NetworkInfoPageState extends State<NetworkInfoPage> {
  bool _loading = true;
  String? _error;
  Map<String, String> _details = {};

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final info = NetworkInfo();
      final values = await Future.wait<String?>([
        info.getWifiName(),
        info.getWifiIP(),
        info.getWifiGatewayIP(),
        info.getWifiSubmask(),
      ]);
      if (!mounted) return;
      setState(() {
        _details = {
          'Wi-Fi name (SSID)': _cleanWifiName(values[0]) ?? 'Unavailable',
          'Device IP address': values[1] ?? 'Unavailable',
          'Router gateway': values[2] ?? 'Unavailable',
          'Subnet mask': values[3] ?? 'Unavailable',
        };
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'Network information is unavailable right now.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String? _cleanWifiName(String? name) {
    if (name == null || name.trim().isEmpty || name == '<unknown ssid>') return null;
    return name.replaceAll('"', '').trim();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Network Information'),
        actions: [
          
          IconButton(
            tooltip: 'Refresh network details',
            onPressed: _loading ? null : _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      bottomNavigationBar: const _DeveloperFooter(),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.wifi_rounded, color: Color(0xFF388B6B), size: 28),
                        SizedBox(width: 10),
                        Expanded(child: Text('Current Wi-Fi connection', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Details reported by Android for the currently connected Wi-Fi network.',
                      style: TextStyle(color: Color(0xFF687A71), fontSize: 12, height: 1.4),
                    ),
                    const SizedBox(height: 14),
                    if (_loading)
                      const Center(child: Padding(
                        padding: EdgeInsets.all(20),
                        child: CircularProgressIndicator(),
                      ))
                    else if (_error != null)
                      Text(_error!, style: const TextStyle(color: Color(0xFFB94343), fontSize: 12))
                    else
                      ..._details.entries.map((entry) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 11),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Text(entry.key, style: const TextStyle(color: Color(0xFF687A71), fontSize: 13)),
                            ),
                            const SizedBox(width: 12),
                            Flexible(
                              child: SelectableText(
                                entry.value,
                                textAlign: TextAlign.end,
                                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                              ),
                            ),
                          ],
                        ),
                      )),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _loading ? null : _refresh,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Refresh details'),
            ),
          ],
        ),
      ),
    );
  }
}


class NetworkSecurityPage extends StatefulWidget {
  const NetworkSecurityPage({super.key});

  @override
  State<NetworkSecurityPage> createState() => _NetworkSecurityPageState();
}

class _NetworkSecurityPageState extends State<NetworkSecurityPage> {
  static const _storageKey = 'routerx_security_checks';
  static const List<Map<String, String>> _checks = [
    {'title': 'Use WPA2-AES or WPA3 encryption', 'detail': 'Choose WPA3-Personal when supported, otherwise WPA2-AES. Avoid WEP and open Wi-Fi.'},
    {'title': 'Change the router admin password', 'detail': 'Replace the factory/default login password with a long, unique password. Do not reuse your Wi-Fi password.'},
    {'title': 'Disable WPS', 'detail': 'Turn off Wi-Fi Protected Setup, especially PIN mode, if you do not need it.'},
    {'title': 'Install router firmware updates', 'detail': 'Check the manufacturer or router admin page for security updates. Use only official firmware.'},
    {'title': 'Use a strong Wi-Fi password', 'detail': 'Use a unique, long password. Avoid phone numbers, names and common words.'},
    {'title': 'Turn off remote administration', 'detail': 'Disable management from the internet unless you specifically need it and understand the risks.'},
    {'title': 'Create a guest network', 'detail': 'Give visitors a separate guest Wi-Fi network and enable client isolation if available.'},
  ];

  List<bool> _completed = List<bool>.filled(_checks.length, false);
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadChecks();
  }

  Future<void> _loadChecks() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_storageKey);
      if (saved != null) {
        _completed = List<bool>.generate(
          _checks.length,
          (index) => index < saved.length && saved[index] == '1',
        );
      }
    } catch (_) {
      // Keep the checklist usable if local storage is unavailable.
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _toggleCheck(int index, bool value) async {
    setState(() => _completed[index] = value);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        _storageKey,
        _completed.map((item) => item ? '1' : '0').toList(),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save checklist on this device.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final completedCount = _completed.where((item) => item).length;
    final progress = completedCount / _checks.length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Network Security'),
        
      ),
      bottomNavigationBar: const _DeveloperFooter(),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.shield_rounded, color: Color(0xFF388B6B), size: 30),
                        const SizedBox(width: 12),
                        const Expanded(child: Text('Security checklist', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
                        Text('$completedCount/${_checks.length}', style: const TextStyle(fontWeight: FontWeight.w700)),
                      ],
                    ),
                    const SizedBox(height: 14),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: LinearProgressIndicator(value: progress, minHeight: 8),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      completedCount == _checks.length
                          ? 'All checklist items marked complete.'
                          : 'Mark each item after verifying it in your router settings.',
                      style: const TextStyle(color: Color(0xFF52665C), fontSize: 12),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (_loading)
              const Center(child: Padding(padding: EdgeInsets.all(28), child: CircularProgressIndicator()))
            else
              ...List.generate(_checks.length, (index) {
                final item = _checks[index];
                return Card(
                  child: CheckboxListTile(
                    value: _completed[index],
                    onChanged: (value) => _toggleCheck(index, value ?? false),
                    controlAffinity: ListTileControlAffinity.leading,
                    activeColor: const Color(0xFF79BFA1),
                    title: Text(item['title']!, style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: Text(item['detail']!, style: const TextStyle(color: Color(0xFF687A71), fontSize: 12, height: 1.4)),
                    ),
                  ),
                );
              }),
            const SizedBox(height: 8),

          ],
        ),
      ),
    );
  }
}


class EmbeddedRouterPage extends StatefulWidget {
  const EmbeddedRouterPage({super.key, required this.initialUri});
  final Uri initialUri;

  @override
  State<EmbeddedRouterPage> createState() => _EmbeddedRouterPageState();
}

class _EmbeddedRouterPageState extends State<EmbeddedRouterPage> {
  static const _channel = MethodChannel('routerx/settings');
  late final WebViewController _controller;
  bool _loading = true;
  bool _wifiBound = false;
  bool _triedHttpsFallback = false;
  bool _blankPage = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.white)
      ..setNavigationDelegate(NavigationDelegate(
        onPageStarted: (_) {
          if (mounted) {
            setState(() {
              _loading = true;
              _error = null;
              _blankPage = false;
            });
          }
        },
        onPageFinished: (url) async {
          if (!mounted) return;
          await Future<void>.delayed(const Duration(milliseconds: 1400));
          if (!mounted) return;
          try {
            final result = await _controller.runJavaScriptReturningResult(
              "document.body && (document.body.innerText.trim().length > 0 || "
              "document.querySelectorAll('iframe,img,canvas,form,input').length > 0) "
              "? 'visible' : 'blank'",
            );
            final isBlank = result.toString().replaceAll('"', '') == 'blank';
            if (isBlank && !_triedHttpsFallback && url.startsWith('http://')) {
              _triedHttpsFallback = true;
              await _controller.loadRequest(widget.initialUri.replace(scheme: 'https'));
              return;
            }
            if (mounted) {
              setState(() {
                _loading = false;
                _blankPage = isBlank;
              });
            }
          } catch (_) {
            if (mounted) setState(() => _loading = false);
          }
        },
        onWebResourceError: (error) {
          if (error.isForMainFrame != true || !mounted) return;
          if (!_triedHttpsFallback && widget.initialUri.scheme == 'http') {
            _triedHttpsFallback = true;
            _controller.loadRequest(widget.initialUri.replace(scheme: 'https'));
            return;
          }
          setState(() {
            _loading = false;
            _error = 'The router admin page did not load. Check the Wi-Fi connection and router gateway.';
          });
        },
      ));
    _initializeRouterConnection();
  }

  Future<void> _initializeRouterConnection() async {
    try {
      final connected = await _channel.invokeMethod<bool>('isWifiConnected') ?? false;
      if (!connected) {
        if (mounted) {
          setState(() {
            _loading = false;
            _error = "Connect this phone to the router's Wi-Fi network to open its admin page.";
          });
        }
        return;
      }
      _wifiBound = await _channel.invokeMethod<bool>('bindToWifi') ?? false;
      if (!_wifiBound) {
        if (mounted) {
          setState(() {
            _loading = false;
            _error = "Wi-Fi network not found. Reconnect to the router's Wi-Fi network.";
          });
        }
        return;
      }
      await _controller.loadRequest(widget.initialUri);
    } on PlatformException {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'The Wi-Fi connection is unavailable. Please try again.';
        });
      }
    } on MissingPluginException {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Router connection support is unavailable in this build. Update the app.';
        });
      }
    }
  }

  Future<void> _openWifiSettings() async {
    try {
      await _channel.invokeMethod<void>('openWifiSettings');
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Open Wi-Fi from your phone's Settings.")),
        );
      }
    }
  }

  Future<void> _retryHttp() async {
    setState(() {
      _loading = true;
      _error = null;
      _blankPage = false;
      _triedHttpsFallback = false;
    });
    await _controller.loadRequest(widget.initialUri);
  }

  Future<void> _retryHttps() async {
    setState(() {
      _loading = true;
      _error = null;
      _blankPage = false;
      _triedHttpsFallback = true;
    });
    await _controller.loadRequest(widget.initialUri.replace(scheme: 'https'));
  }

  @override
  void dispose() {
    if (_wifiBound) {
      _channel.invokeMethod<void>('unbindWifi').catchError((_) {});
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        if (await _controller.canGoBack()) {
          await _controller.goBack();
        } else if (context.mounted) {
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Router Admin Login'),
          actions: [
            
            IconButton(
              tooltip: 'Refresh',
              onPressed: _loading ? null : _retryHttp,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        bottomNavigationBar: const _DeveloperFooter(),
        body: Column(
          children: [
            if (_loading) const LinearProgressIndicator(minHeight: 2),
            Expanded(
              child: Stack(
                children: [
                  if (_wifiBound) WebViewWidget(controller: _controller),
                  if (_error != null || (_blankPage && !_loading))
                    ColoredBox(
                      color: Theme.of(context).scaffoldBackgroundColor,
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                _error != null ? Icons.wifi_off_rounded : Icons.router_outlined,
                                size: 42,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                              const SizedBox(height: 12),
                              Text(
                                _error ?? 'The router login page cannot be displayed.',
                                textAlign: TextAlign.center,
                                style: const TextStyle(fontWeight: FontWeight.w700),
                              ),
                              if (_blankPage) ...[
                                const SizedBox(height: 8),
                                const Text(
                                  'The router admin page may use a different address or login path.',
                                  textAlign: TextAlign.center,
                                ),
                              ],
                              const SizedBox(height: 14),
                              Wrap(
                                alignment: WrapAlignment.center,
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  OutlinedButton(
                                    onPressed: _openWifiSettings,
                                    child: const Text('Wi-Fi Settings'),
                                  ),
                                  OutlinedButton(
                                    onPressed: _wifiBound ? _retryHttp : null,
                                    child: const Text('Retry HTTP'),
                                  ),
                                  FilledButton(
                                    onPressed: _wifiBound ? _retryHttps : null,
                                    child: const Text('Try HTTPS'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
