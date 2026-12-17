import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

const kGithubRepo = 'JimWang-sg/remote-control';
const kGithubUrl = 'https://github.com/JimWang-sg/remote-control';

final LocalAuthentication _localAuth = LocalAuthentication();

/// 本地指纹/生物识别验证；设备不支持或未录入生物识别时返回 false。
Future<bool> biometricGate(String reason) async {
  try {
    if (!await _localAuth.isDeviceSupported()) return false;
    if (!await _localAuth.canCheckBiometrics) return false;
    return await _localAuth.authenticate(
      localizedReason: reason,
      biometricOnly: true,
      persistAcrossBackgrounding: true,
    );
  } catch (_) {
    return false;
  }
}

/// 设备是否具备可用的生物识别（用于决定是否启用 App 锁）
Future<bool> biometricsAvailable() async {
  try {
    return await _localAuth.isDeviceSupported() &&
        await _localAuth.canCheckBiometrics;
  } catch (_) {
    return false;
  }
}

const _players = <String, String>{
  'webcodecs': 'WebCodecs（低延迟，推荐）',
  'mse': 'H264 Converter（兼容，触摸稳）',
  'broadway': 'Broadway.js（纯 JS 解码，最慢）',
  'tinyh264': 'Tiny H264（小体积）',
};

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  runApp(const RemoteApp());
}

class AppConfig {
  String host;
  String port;
  String user;
  String pass;
  String udid;
  String player;
  String maxSize; // 远程画面长边像素，0=不限制
  String bitRate; // 码率 kbps，0=默认
  String maxFps; // 最大帧率，0=默认
  bool fingerprintVerified; // 初次打开验证过指纹后置 true，后续不再验证

  AppConfig({
    this.host = '192.168.0.181',
    this.port = '8088',
    this.user = 'ch',
    this.pass = '',
    this.udid = 'emulator-5554',
    this.player = 'webcodecs',
    this.maxSize = '0',
    this.bitRate = '12000',
    this.maxFps = '60',
    this.fingerprintVerified = false,
  });

  String get baseUrl => 'http://$host:$port';

  String streamUrl([String? playerOverride]) {
    final extra = StringBuffer();
    final ms = int.tryParse(maxSize) ?? 0;
    final br = int.tryParse(bitRate) ?? 0;
    final fps = int.tryParse(maxFps) ?? 0;
    if (ms > 0) extra.write('&maxSize=$ms');
    // 0=真机感默认：12 Mbps + 60fps（旧默认 6 Mbps/30fps，滑动发糊发涩）
    extra.write('&bitRate=${(br > 0 ? br : 12000) * 1000}');
    extra.write('&maxFps=${fps > 0 ? fps : 60}');
    return '$baseUrl/?_=${DateTime.now().millisecondsSinceEpoch}'
        '#!action=stream&udid=$udid&player=${playerOverride ?? player}'
        '&ws=${Uri.encodeComponent('ws://$host:$port/?action=proxy-adb&remote=tcp%3A8886&udid=$udid')}'
        '&fitToScreen=false$extra';
  }

  Map<String, dynamic> toJson() => {
        'host': host,
        'port': port,
        'user': user,
        'pass': pass,
        'udid': udid,
        'player': player,
        'maxSize': maxSize,
        'bitRate': bitRate,
        'maxFps': maxFps,
        'fingerprintVerified': fingerprintVerified,
      };

  factory AppConfig.fromJson(Map<String, dynamic> j) => AppConfig(
        host: (j['host'] ?? '192.168.0.181').toString(),
        port: (j['port'] ?? '8088').toString(),
        user: (j['user'] ?? 'ch').toString(),
        pass: (j['pass'] ?? '').toString(),
        udid: (j['udid'] ?? 'emulator-5554').toString(),
        player: (j['player'] ?? 'webcodecs').toString(),
        maxSize: (j['maxSize'] ?? '0').toString(),
        bitRate: (j['bitRate'] ?? '12000').toString(),
        maxFps: (j['maxFps'] ?? '60').toString(),
        fingerprintVerified: j['fingerprintVerified'] == true,
      );
}

class ConfigStore {
  static Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return File('${dir.path}/config.json');
  }

  static Future<AppConfig?> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return null;
      final j = jsonDecode(await f.readAsString());
      if (j is Map) return AppConfig.fromJson(Map<String, dynamic>.from(j));
    } catch (_) {}
    return null;
  }

  static Future<void> save(AppConfig c) async {
    try {
      final f = await _file();
      await f.writeAsString(jsonEncode(c.toJson()));
    } catch (_) {}
  }
}

class RemoteApp extends StatelessWidget {
  const RemoteApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '远控',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorSchemeSeed: const Color(0xFF4F8EF7),
      ),
      home: const RootPage(),
    );
  }
}

class RootPage extends StatefulWidget {
  const RootPage({super.key});

  @override
  State<RootPage> createState() => _RootPageState();
}

class _RootPageState extends State<RootPage> with WidgetsBindingObserver {
  AppConfig? _cfg;
  bool _loading = true;
  bool _lockEnabled = false;
  bool _locked = false;
  bool _authing = false;
  bool _verifiedOnce = false; // 本次运行已验证（首次配置保存时写入标记）

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ConfigStore.load().then((c) async {
      if (!mounted) return;
      setState(() {
        _cfg = c;
        _loading = false;
      });
      if (c?.fingerprintVerified == true) return; // 已验证过，后续打开不再验指纹
      final can = await biometricsAvailable();
      if (!mounted) return;
      if (can) {
        setState(() {
          _lockEnabled = true;
          _locked = true;
        });
        _unlock();
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 只在初次打开时验证指纹，切后台/回前台都不再上锁
    if (!_lockEnabled) return;
    if (state == AppLifecycleState.resumed && _locked && !_authing) {
      _unlock();
    }
  }

  Future<void> _unlock() async {
    if (_authing) return;
    setState(() => _authing = true);
    final ok = await biometricGate('验证指纹以打开远控');
    if (!mounted) return;
    if (ok) {
      _verifiedOnce = true;
      final cfg = _cfg;
      if (cfg != null && !cfg.fingerprintVerified) {
        cfg.fingerprintVerified = true;
        await ConfigStore.save(cfg);
      }
    }
    if (!mounted) return;
    setState(() {
      _authing = false;
      if (ok) _locked = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_locked) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.fingerprint, size: 64, color: Colors.white54),
              const SizedBox(height: 16),
              const Text('已锁定', style: TextStyle(fontSize: 18)),
              const SizedBox(height: 8),
              const Text('验证指纹后继续使用',
                  style: TextStyle(color: Colors.white54, fontSize: 13)),
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: _authing ? null : _unlock,
                icon: const Icon(Icons.fingerprint, size: 18),
                label: Text(_authing ? '等待验证…' : '验证指纹'),
              ),
            ],
          ),
        ),
      );
    }
    final cfg = _cfg;
    if (cfg == null) {
      return SetupPage(
        initial: AppConfig(),
        firstRun: true,
        onSaved: (c) async {
          if (_verifiedOnce) c.fingerprintVerified = true;
          await ConfigStore.save(c);
          if (!mounted) return;
          setState(() => _cfg = c);
        },
      );
    }
    return ViewerPage(
      config: cfg,
      onConfigChanged: (c) async {
        await ConfigStore.save(c);
        if (!mounted) return;
        setState(() => _cfg = c);
      },
    );
  }
}

class SetupPage extends StatefulWidget {
  const SetupPage({
    super.key,
    required this.initial,
    required this.onSaved,
    this.firstRun = false,
  });

  final AppConfig initial;
  final Future<void> Function(AppConfig) onSaved;
  final bool firstRun;

  @override
  State<SetupPage> createState() => _SetupPageState();
}

class _SetupPageState extends State<SetupPage> {
  late final TextEditingController _host;
  late final TextEditingController _port;
  late final TextEditingController _user;
  late final TextEditingController _pass;
  late final TextEditingController _udid;
  late final TextEditingController _maxSize;
  late final TextEditingController _bitRate;
  late final TextEditingController _maxFps;
  late String _player;
  String? _testResult;
  bool _testing = false;
  final TextEditingController _devW = TextEditingController();
  final TextEditingController _devH = TextEditingController();
  final TextEditingController _devD = TextEditingController();
  String? _devMsg;
  bool _devBusy = false;

  @override
  void initState() {
    super.initState();
    _host = TextEditingController(text: widget.initial.host);
    _port = TextEditingController(text: widget.initial.port);
    _user = TextEditingController(text: widget.initial.user);
    _pass = TextEditingController(text: widget.initial.pass);
    _udid = TextEditingController(text: widget.initial.udid);
    _maxSize = TextEditingController(text: widget.initial.maxSize);
    _bitRate = TextEditingController(text: widget.initial.bitRate);
    _maxFps = TextEditingController(text: widget.initial.maxFps);
    _player = _players.containsKey(widget.initial.player)
        ? widget.initial.player
        : 'webcodecs';
  }

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _user.dispose();
    _pass.dispose();
    _udid.dispose();
    _maxSize.dispose();
    _bitRate.dispose();
    _maxFps.dispose();
    super.dispose();
  }

  AppConfig _buildConfig() => AppConfig(
        host: _host.text.trim(),
        port: _port.text.trim().isEmpty ? '8088' : _port.text.trim(),
        user: _user.text.trim(),
        pass: _pass.text,
        udid: _udid.text.trim(),
        player: _player,
        maxSize: _maxSize.text.trim().isEmpty ? '0' : _maxSize.text.trim(),
        bitRate: _bitRate.text.trim().isEmpty ? '0' : _bitRate.text.trim(),
        maxFps: _maxFps.text.trim().isEmpty ? '0' : _maxFps.text.trim(),
        fingerprintVerified: widget.initial.fingerprintVerified,
      );

  Future<void> _scan() async {
    final text = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const ScanPage()),
    );
    if (text == null || text.trim().isEmpty) return;
    _applyScan(text.trim());
  }

  /// 解析二维码内容：JSON / 带 udid 的 ws-scrcpy 链接 / http(s)://host:port / host:port
  void _applyScan(String text) {
    String? host, port, udid;
    try {
      final j = jsonDecode(text);
      if (j is Map) {
        host = (j['host'] ?? j['server'])?.toString();
        port = j['port']?.toString();
        udid = j['udid']?.toString();
      }
    } catch (_) {}
    if (host == null) {
      Uri? u;
      try {
        u = Uri.parse(text.contains('://') ? text : 'http://$text');
      } catch (_) {
        u = null;
      }
      if (u != null && u.host.isNotEmpty) {
        host = u.host;
        if (u.hasPort) port = u.port.toString();
        final q = u.queryParameters['udid'];
        if (q != null && q.isNotEmpty) udid = q;
        final frag = Uri.splitQueryString(u.fragment.replaceFirst('#!', ''));
        if ((udid == null || udid.isEmpty) && frag['udid'] != null) {
          udid = frag['udid'];
        }
      }
    }
    if (host == null) return;
    setState(() {
      _host.text = host!;
      if (port != null && port.isNotEmpty) _port.text = port;
      if (udid != null && udid.isNotEmpty) _udid.text = udid;
    });
  }

  Future<Map<String, dynamic>> _deviceCall(String path, Map<String, String> q) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final port = _port.text.trim().isEmpty ? '8088' : _port.text.trim();
      final uri = Uri.http('${_host.text.trim()}:$port', '/device-api$path',
          {...q, 'udid': _udid.text.trim()});
      final req = await client.postUrl(uri);
      req.headers.set('Authorization',
          'Basic ${base64Encode(utf8.encode('${_user.text.trim()}:${_pass.text}'))}');
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      return jsonDecode(body) as Map<String, dynamic>;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _applyDevice() async {
    if (_devBusy) return;
    final q = <String, String>{};
    if (_devW.text.trim().isNotEmpty) q['width'] = _devW.text.trim();
    if (_devH.text.trim().isNotEmpty) q['height'] = _devH.text.trim();
    if (_devD.text.trim().isNotEmpty) q['density'] = _devD.text.trim();
    if (q.isEmpty) {
      setState(() => _devMsg = '请至少填写宽/高或 DPI');
      return;
    }
    setState(() {
      _devBusy = true;
      _devMsg = '应用中…';
    });
    try {
      final r = await _deviceCall('/device/apply', q);
      setState(() => _devMsg = r['ok'] == true ? '已应用' : '失败：${r['error'] ?? r}');
    } catch (e) {
      setState(() => _devMsg = '失败：$e');
    } finally {
      if (mounted) setState(() => _devBusy = false);
    }
  }

  Future<void> _resetDevice() async {
    if (_devBusy) return;
    setState(() {
      _devBusy = true;
      _devMsg = '恢复中…';
    });
    try {
      final r = await _deviceCall('/device/reset', {});
      setState(() => _devMsg = r['ok'] == true ? '已恢复默认' : '失败：${r['error'] ?? r}');
    } catch (e) {
      setState(() => _devMsg = '失败：$e');
    } finally {
      if (mounted) setState(() => _devBusy = false);
    }
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _testResult = null;
    });
    final c = _buildConfig();
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.getUrl(Uri.parse('${c.baseUrl}/'));
      req.headers.set(
        'Authorization',
        'Basic ${base64Encode(utf8.encode('${c.user}:${c.pass}'))}',
      );
      final resp = await req.close();
      await resp.drain<void>();
      if (!mounted) return;
      setState(() {
        _testResult = resp.statusCode == 200
            ? '连接成功（HTTP 200）'
            : '已连通，但返回 HTTP ${resp.statusCode}（账号或密码可能不对）';
      });
    } catch (e) {
      if (mounted) setState(() => _testResult = '连接失败：$e');
    } finally {
      client.close(force: true);
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.firstRun ? '远控 · 首次配置' : '设置'),
        automaticallyImplyLeading: !widget.firstRun,
        actions: [
          IconButton(
            tooltip: '扫码填入',
            icon: const Icon(Icons.qr_code_scanner),
            onPressed: _scan,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            '填写网页远控服务的地址（本机 ws-scrcpy + nginx 地址）',
            style: TextStyle(color: Colors.white60, fontSize: 13),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _host,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: '服务器地址',
              hintText: '192.168.0.181',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _port,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: '端口',
              hintText: '8088',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _user,
            decoration: const InputDecoration(
              labelText: '用户名',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _pass,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: '密码',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _udid,
            decoration: const InputDecoration(
              labelText: '设备 UDID',
              hintText: 'emulator-5554',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _maxSize,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '分辨率长边',
                    hintText: '0=原始',
                    helperText: '如 1080 / 720',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _bitRate,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '码率 kbps',
                    hintText: '0=12000',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _maxFps,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '帧率',
                    hintText: '0=60',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: _player,
            decoration: const InputDecoration(
              labelText: '播放器（解码方式）',
              border: OutlineInputBorder(),
            ),
            items: _players.entries
                .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                .toList(),
            onChanged: (v) {
              if (v != null) setState(() => _player = v);
            },
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _testing ? null : _test,
                icon: const Icon(Icons.wifi_tethering, size: 18),
                label: Text(_testing ? '测试中…' : '测试连接'),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed: () async {
                    await widget.onSaved(_buildConfig());
                    if (!widget.firstRun && context.mounted) {
                      Navigator.of(context).pop();
                    }
                  },
                  icon: const Icon(Icons.link, size: 18),
                  label: const Text('保存并连接'),
                ),
              ),
            ],
          ),
          if (_testResult != null) ...[
            const SizedBox(height: 12),
            Text(_testResult!, style: const TextStyle(fontSize: 13)),
          ],
          const SizedBox(height: 20),
          const Align(
            alignment: Alignment.centerLeft,
            child: Text('远程手机配置（修改被控设备的分辨率 / DPI）',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _devW,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '宽',
                    hintText: '1080',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _devH,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '高',
                    hintText: '2400',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _devD,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'DPI',
                    hintText: '420',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _devBusy ? null : _applyDevice,
                icon: const Icon(Icons.tune, size: 18),
                label: const Text('应用到被控手机'),
              ),
              const SizedBox(width: 12),
              OutlinedButton.icon(
                onPressed: _devBusy ? null : _resetDevice,
                icon: const Icon(Icons.restore, size: 18),
                label: const Text('恢复默认'),
              ),
            ],
          ),
          if (_devMsg != null) ...[
            const SizedBox(height: 8),
            Text(_devMsg!, style: const TextStyle(fontSize: 13)),
          ],
          const SizedBox(height: 24),
          const Text(
            '提示：设备列表里有模拟器和已连接的真机，UDID 可在网页设备列表里查看。',
            style: TextStyle(color: Colors.white38, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

/// 本地摄像头扫码页：识别后把内容回传给设置页
class ScanPage extends StatefulWidget {
  const ScanPage({super.key});

  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> {
  final MobileScannerController _controller = MobileScannerController();
  bool _sent = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_sent) return;
    for (final b in capture.barcodes) {
      final v = b.rawValue;
      if (v != null && v.trim().isNotEmpty) {
        _sent = true;
        Navigator.of(context).pop(v);
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(title: const Text('扫码')),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(controller: _controller, onDetect: _onDetect),
          const Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                '对准二维码：服务器地址、设备 UDID 或 ws-scrcpy 链接',
                style: TextStyle(color: Colors.white70, fontSize: 13),
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class ViewerPage extends StatefulWidget {
  const ViewerPage(
      {super.key, required this.config, required this.onConfigChanged});

  final AppConfig config;
  final Future<void> Function(AppConfig) onConfigChanged;

  @override
  State<ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends State<ViewerPage> with WidgetsBindingObserver {
  late AppConfig _cfg;
  late WebViewController _controller;
  bool _loading = true;
  String? _error;
  bool _isList = false;
  bool _audioOn = false;
  bool _bootstrapping = false;
  AppLifecycleState? _lastLifecycle;
  Timer? _watchdog;

  // 画质默认：12 Mbps + 60fps（ws-scrcpy 默认只有 480px/0.5Mbps，放大后会糊；
  // 旧版 6 Mbps/30fps 在 1080x2400 上滑动明显发涩）
  static const _videoSettings =
      '{"bitrate":12000000,"maxFps":60,"iFrameInterval":5,"bounds":{"width":1080,"height":2400}}';

  @override
  void initState() {
    super.initState();
    AndroidWebViewController.enableDebugging(true);
    WidgetsBinding.instance.addObserver(this);
    _cfg = AppConfig.fromJson(widget.config.toJson());
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0xFF000000))
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (mounted) {
              setState(() {
                _loading = true;
                _error = null;
              });
            }
          },
          onPageFinished: (url) {
            if (!mounted) return;
            setState(() => _loading = false);
            if (_bootstrapping) {
              _injectAndOpenStream();
            } else {
              _injectTouchFix();
              if (_audioOn) _setAudio(true);
            }
          },
          onWebResourceError: (e) {
            if (e.isForMainFrame == true && mounted) {
              setState(() {
                _loading = false;
                _error = '加载失败（${e.errorCode}）：${e.description}';
              });
            }
          },
          onHttpAuthRequest: (request) {
            request.onProceed(WebViewCredential(
              user: _cfg.user,
              password: _cfg.pass,
            ));
          },
        ),
      );
    final platform = _controller.platform;
    if (platform is AndroidWebViewController) {
      platform.setMediaPlaybackRequiresUserGesture(false);
    }
    _start();
  }

  @override
  void dispose() {
    _watchdog?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final prev = _lastLifecycle;
    _lastLifecycle = state;
    // 息屏/切后台再回来时 WebView 里的解码器多半已停，重走一遍流程
    if (state == AppLifecycleState.resumed &&
        prev != null &&
        prev != AppLifecycleState.resumed &&
        !_isList) {
      _start();
    }
  }

  String? _adaptedSize;
  double _bottomDragDy = 0;
  DateTime? _bottomDragStart;

  /// 把模拟器分辨率适配到本机屏幕比例，画面满屏无黑边（宽固定 1080，密度不变）
  Future<void> _adaptRemoteScreen() async {
    if (!_cfg.udid.startsWith('emulator-')) return;
    try {
      final view = WidgetsBinding.instance.platformDispatcher.views.first;
      final ps = view.physicalSize;
      if (ps.width <= 0 || ps.height <= 0) return;
      final pw = ps.width < ps.height ? ps.width : ps.height;
      final ph = ps.width < ps.height ? ps.height : ps.width;
      var h = (1080 * ph / pw).round();
      h -= h % 2;
      if (h < 1600) h = 1600;
      if (h > 2800) h = 2800;
      final size = '1080x$h';
      if (_adaptedSize == size) return;
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
      try {
        final uri = Uri.http('${_cfg.host}:${_cfg.port}',
            '/device-api/device/apply',
            {'udid': _cfg.udid, 'width': '1080', 'height': '$h'});
        final req = await client.postUrl(uri);
        req.headers.set('Authorization',
            'Basic ${base64Encode(utf8.encode('${_cfg.user}:${_cfg.pass}'))}');
        final resp = await req.close();
        await resp.drain<void>();
        if (resp.statusCode == 200) _adaptedSize = size;
      } finally {
        client.close(force: true);
      }
    } catch (_) {}
  }

  /// 先打开站点首页（同源）把画质设置写进 localStorage，再进入串流页
  void _start() async {
    _isList = false;
    _bootstrapping = true;
    await _adaptRemoteScreen();
    if (!mounted) return;
    _controller.loadRequest(Uri.parse('${_cfg.baseUrl}/'));
  }

  Future<void> _injectAndOpenStream() async {
    _bootstrapping = false;
    try {
      // 先看 WebView 能不能真的解 H.264（有的 WebView 有 VideoDecoder 但 isConfigSupported 返回 false）
      await _controller.runJavaScriptReturningResult(
          "window.__vd='';"
          "(function(){"
          " if(typeof VideoDecoder!=='function'||typeof VideoDecoder.isConfigSupported!=='function'){window.__vd='mse';return;}"
          " VideoDecoder.isConfigSupported({codec:'avc1.42E01E'})"
          "  .then(function(s){window.__vd=(s&&s.supported)?'webcodecs':'mse';})"
          "  .catch(function(){window.__vd='mse';});"
          "})()");
      await Future.delayed(const Duration(milliseconds: 400));
      final raw = await _controller.runJavaScriptReturningResult("window.__vd||''");
      final pick = raw.toString().replaceAll('"', '').trim();
      if (pick == 'mse' && _cfg.player == 'webcodecs') {
        _cfg.player = 'mse';
        await widget.onConfigChanged(_cfg);
      }
    } catch (_) {}
    try {
      final brKbps = int.tryParse(_cfg.bitRate) ?? 0;
      final fpsCfg = int.tryParse(_cfg.maxFps) ?? 0;
      final bitrate = (brKbps > 0 ? brKbps : 12000) * 1000;
      final maxFps = fpsCfg > 0 ? fpsCfg : 60;
      final js = "(() => {"
          " const dpr = window.devicePixelRatio || 3;"
          " const cb = document.querySelector('.control-buttons-list');"
          " const cw = cb ? cb.clientWidth : 52;"
          " const w = Math.floor(innerWidth * dpr / 8) * 8;"
          " const h = Math.floor(innerHeight * dpr / 8) * 8;"
          " const s = JSON.stringify({bitrate: $bitrate, maxFps: $maxFps, iFrameInterval: 5, bounds: {width: w, height: h}});"
          " const u = '${_cfg.udid}';"
          " ['WebCodecsPlayer','MseDecoder','BroadwayDecoder','Tinyh264Decoder']"
          " .forEach(p => localStorage.setItem(p + ':' + u + ':' + innerWidth + 'x' + innerHeight, s));"
          " return w + 'x' + h; })()";
      await _controller.runJavaScriptReturningResult(js);
    } catch (_) {}
    // WebCodecs 可选（低延迟）；不支持的 WebView 已在上面自动切 mse，
    // 12 秒无画面也会由 _checkStreamHealth 兜底切回 mse。
    if (mounted) _loadStream();
  }

  /// 触摸兜底：有的机型上视频区的触摸没落在 .touch-layer 画布上，ws-scrcpy 会直接丢弃。
  /// 这里只对 .video 区域内的触摸重定向到 touch-layer（不碰右侧控制按钮），并上报诊断。
  Future<void> _injectTouchFix() async {
    final js = r"""
(function(){
  if (window.__rcTouchFix) return;
  window.__rcTouchFix = true;
  try {
    var st = document.createElement('style');
    st.textContent = '.control-buttons-list,.more-box{display:none!important}' +
      'html,body{margin:0!important;padding:0!important;background:#000!important;overflow:hidden!important}' +
      '.device-view,.video{width:100vw!important;height:100dvh!important}' +
      '.video-layer,.touch-layer{width:100%!important;height:100%!important}';
    document.head.appendChild(st);
  } catch(e){}
  var host = '__HOST__';
  var sent = 0;
  function report(msg){
    try { if (sent++ < 60) (new Image()).src = 'http://' + host + ':8766/d?m=' + encodeURIComponent(msg); } catch(e){}
  }
  function cls(el){ if(!el) return 'null'; var c = el.className; if (c && c.baseVal !== undefined) c = c.baseVal; return el.tagName + '.' + (c || ''); }
  window.__rcTouchSent = 0;
  try {
    var _send = WebSocket.prototype.send;
    WebSocket.prototype.send = function(d){
      try {
        if (d && (d instanceof ArrayBuffer || ArrayBuffer.isView(d))) {
          var u8 = d instanceof ArrayBuffer ? new Uint8Array(d) : new Uint8Array(d.buffer, d.byteOffset, d.byteLength);
          if (u8.length >= 29 && u8[0] === 2) {
            window.__rcCtrlWs = this;
            var dv = new DataView(u8.buffer, u8.byteOffset, u8.byteLength);
            var act = u8[1], px = dv.getUint32(10), py = dv.getUint32(14),
                pw = dv.getUint16(18), ph = dv.getUint16(20), pp = dv.getUint16(22), pb = dv.getUint32(24);
            window.__rcTouchSent++;
            if (window.__rcTouchSent <= 10) {
              report('MSG a=' + act + ' x=' + px + ' y=' + py + ' w=' + pw + ' h=' + ph + ' p=' + pp + ' b=' + pb +
                     ' ws=' + String(this.url || '').slice(-30));
            }
            if (pp === 0 && act !== 1) {
              dv.setUint16(22, 0xffff);
              report('PATCH p0 a=' + act);
            }
          }
        }
      } catch(e){}
      return _send.apply(this, arguments);
    };
  } catch(e){}
  var tl = null;
  function findTl(){ if (!tl || !document.body.contains(tl)) tl = document.querySelector('.touch-layer'); return tl; }
  function clampForce(f){
    if (typeof f !== 'number' || !isFinite(f) || f <= 0) return 1;
    return f > 1 ? 1 : f;
  }
  function conv(t, target){
    return new Touch({identifier: t.identifier, target: target, clientX: t.clientX, clientY: t.clientY,
      pageX: t.pageX, pageY: t.pageY, screenX: t.screenX, screenY: t.screenY,
      radiusX: t.radiusX || 1, radiusY: t.radiusY || 1, rotationAngle: t.rotationAngle || 0, force: clampForce(t.force)});
  }
  function fix(e){
    if (e.__rcSyn) return;   // 我们自己派发的合成事件，不再拦截（避免递归）
    var c = findTl();
    if (!c) return;
    var t = e.target;
    var inVideo = !!(t && t.closest && t.closest('.video'));
    if (t !== c && !inVideo) return;   // 控制按钮等其它区域不动
    try {
      var ch = [], al = [], tt = [];
      for (var i = 0; i < e.changedTouches.length; i++) ch.push(conv(e.changedTouches[i], c));
      for (var i = 0; i < e.touches.length; i++) al.push(conv(e.touches[i], c));
      for (var i = 0; i < e.targetTouches.length; i++) tt.push(conv(e.targetTouches[i], c));
      if (e.type === 'touchstart') {
        var p1 = e.touches.length ? e.touches[0] : e.changedTouches[0];
        report((t === c ? 'OK ' : 'FIX ') + 'touchstart xy=' + Math.round(p1.clientX) + ',' + Math.round(p1.clientY) +
               ' target=' + cls(t) + ' force=' + p1.force + ' sent=' + window.__rcTouchSent);
      }
      if (e.type === 'touchend') {
        report('END sent=' + window.__rcTouchSent);
      }
      var ev = new TouchEvent(e.type, {touches: al, targetTouches: tt, changedTouches: ch,
        bubbles: true, cancelable: true, view: window});
      ev.__rcSyn = true;
      e.stopPropagation();
      e.preventDefault();
      c.dispatchEvent(ev);
    } catch (err) { report('err ' + err); }
  }

  ['touchstart','touchmove','touchend','touchcancel'].forEach(function(n){
    document.addEventListener(n, fix, {capture: true, passive: false});
  });

  // 通过控制 WebSocket 直接发 KEYCODE_BACK(4)：type=0, action, keycode, repeat, meta
  window.__rcBack = function(){
    try {
      var ws = window.__rcCtrlWs;
      if (ws && ws.readyState === 1) {
        var b = new ArrayBuffer(14), d = new DataView(b);
        d.setInt8(0, 0); d.setInt32(2, 4); d.setInt32(6, 0); d.setInt32(10, 0);
        d.setInt8(1, 0); ws.send(b);
        d.setInt8(1, 1); ws.send(b);
        return true;
      }
    } catch(e){}
    try {
      var btn = document.querySelector('button.control-button[title="Back"]');
      if (btn) {
        btn.dispatchEvent(new MouseEvent('mousedown', {bubbles:true}));
        btn.dispatchEvent(new MouseEvent('mouseup', {bubbles:true}));
        return true;
      }
    } catch(e){}
    return false;
  };

  // 本地播放被控设备的音频流：WebAudio 直播 PCM，小抖动缓冲压低延迟。
  // 旧版用 <audio> 播 MP3，浏览器会缓冲数秒；PCM 路断流/卡死会自动重连，
  // 缓冲太深丢帧贴回实时，欠载重新蓄水，避免卡顿和长时间没声音。
  window.__rcAudioSet = function(on, url, auth, fallbackUrl){
    var S = window.__rcAudioState;
    function stopAll(){
      if (S) {
        S.enabled = false;
        if (S.watchdog) clearInterval(S.watchdog);
        try { if (S.ctrl) S.ctrl.abort(); } catch(e){}
        try { if (S.ctx) S.ctx.close(); } catch(e){}
      }
      window.__rcAudioState = null;
      if (window.__rcAudio) { try { window.__rcAudio.pause(); window.__rcAudio.src = ''; } catch(e){} window.__rcAudio = null; }
    }
    try {
      if (!on) { stopAll(); return false; }
      if (S && S.enabled && S.url === url) {
        if (S.ctx && S.ctx.state === 'suspended') S.ctx.resume();
        return true;
      }
      stopAll();
      var AC = window.AudioContext || window.webkitAudioContext;
      if (!AC || !window.fetch || !window.ReadableStream) throw new Error('no webaudio');
      var ctx = new AC({ latencyHint: 'interactive' });
      S = window.__rcAudioState = {
        enabled: true, url: url, auth: auth, fallbackUrl: fallbackUrl,
        ctx: ctx, ctrl: null, nextTime: 0, pending: new Uint8Array(0),
        sources: [], lastByteAt: Date.now(), reconnects: 0, failures: 0,
        watchdog: null, connecting: false
      };
      var stats = window.__rcAudioStats = { bytes: 0, chunks: 0, underruns: 0, drops: 0, reconnects: 0, bufferedMs: 0 };
      if (ctx.resume) ctx.resume();
      var FRAME_BYTES = 10584; // 60ms @44100 立体声 s16le，聚合调度减少源数量
      var TARGET = 0.18, MAX_LEAD = 0.45;
      function schedule(bytes){
        var n = Math.floor(bytes.length / 4);
        if (!n) return;
        var now = ctx.currentTime;
        var lead = S.nextTime - now;
        if (lead > MAX_LEAD) { stats.drops++; return; } // 太深丢帧，不停已排队源
        if (S.nextTime < now + 0.02) { S.nextTime = now + TARGET; stats.underruns++; }
        var buf = ctx.createBuffer(2, n, 44100);
        var l = buf.getChannelData(0), r = buf.getChannelData(1);
        var dv = new DataView(bytes.buffer, bytes.byteOffset, n * 4);
        for (var i = 0; i < n; i++) {
          l[i] = dv.getInt16(i * 4, true) / 32768;
          r[i] = dv.getInt16(i * 4 + 2, true) / 32768;
        }
        var src = ctx.createBufferSource();
        src.buffer = buf;
        // 时钟漂移微调：缓冲深稍加速、浅稍减速，避免周期性丢帧/欠载
        src.playbackRate.value = lead > 0.30 ? 1.02 : (lead < 0.10 ? 0.98 : 1.0);
        src.connect(ctx.destination);
        src.onended = function(){ var i = S.sources.indexOf(src); if (i >= 0) S.sources.splice(i, 1); };
        S.sources.push(src);
        src.start(S.nextTime);
        S.nextTime += buf.duration / src.playbackRate.value;
        stats.bufferedMs = Math.round((S.nextTime - ctx.currentTime) * 1000);
      }
      function connect(){
        if (!S.enabled || S.connecting) return;
        S.connecting = true;
        S.nextTime = 0;
        S.pending = new Uint8Array(0);
        S.lastByteAt = Date.now();
        var ctrl = new AbortController();
        S.ctrl = ctrl;
        fetch(url, { headers: auth ? { 'Authorization': auth } : {}, cache: 'no-store', signal: ctrl.signal })
          .then(function(resp){
            if (!resp.ok || !resp.body) throw new Error('http ' + resp.status);
            S.failures = 0;
            var reader = resp.body.getReader();
            function pump(){
              return reader.read().then(function(res){
                if (!S.enabled || ctrl.signal.aborted) return;
                if (res.done) throw new Error('stream ended');
                var chunk = res.value;
                S.lastByteAt = Date.now();
                stats.bytes += chunk.length; stats.chunks++;
                var merged = new Uint8Array(S.pending.length + chunk.length);
                merged.set(S.pending); merged.set(chunk, S.pending.length);
                var off = 0;
                while (merged.length - off >= FRAME_BYTES) {
                  schedule(merged.subarray(off, off + FRAME_BYTES));
                  off += FRAME_BYTES;
                }
                S.pending = merged.slice(off);
                return pump();
              });
            }
            return pump();
          })
          .catch(function(e){
            S.connecting = false;
            if (!S.enabled || ctrl.signal.aborted) return;
            S.failures++;
            stats.reconnects++;
            var delay = Math.min(5000, 800 * S.failures);
            setTimeout(connect, delay);
          });
      }
      // 看门狗：AudioContext 被系统挂起就恢复；4 秒没数据就断开重连
      S.watchdog = setInterval(function(){
        if (!S.enabled) return;
        if (ctx.state === 'suspended') { try { ctx.resume(); } catch(e){} }
        if (!S.connecting && Date.now() - S.lastByteAt > 4000) {
          stats.reconnects++;
          try { if (S.ctrl) S.ctrl.abort(); } catch(e){}
          S.connecting = false;
          connect();
        }
      }, 1000);
      connect();
      return true;
    } catch(e){
      // WebAudio 不可用才回退旧 MP3
      try {
        window.__rcAudio = new Audio(fallbackUrl);
        window.__rcAudio.preload = 'none';
        var p = window.__rcAudio.play();
        if (p && p.catch) p.catch(function(){});
        return true;
      } catch(e2){ return false; }
    }
  };
})();
""".replaceAll('__HOST__', _cfg.host);
    try {
      await _controller.runJavaScript(js);
    } catch (_) {}
  }

  void _loadStream([String? player]) {
    _isList = false;
    if (player != null) _cfg.player = player;
    _controller.loadRequest(Uri.parse(_cfg.streamUrl()));
    _watchdog?.cancel();
    _watchdog = Timer(const Duration(seconds: 12), _checkStreamHealth);
  }

  /// 12 秒还没出画面就自动换个播放器再试（webcodecs 解不了 H.264 的机型常见）
  Future<void> _checkStreamHealth() async {
    if (!mounted) return;
    try {
      final raw = await _controller.runJavaScriptReturningResult(
          "(()=>{const v=document.querySelector('video');"
          " if(v) return (v.videoWidth>0)?'ok':'novideo';"
          " const c=document.querySelector('canvas.video-layer');"
          " return (c && c.width>0)?'ok':'novideo';})()");
      final st = raw.toString().replaceAll('"', '').trim();
      if (st == 'novideo' && _cfg.player == 'webcodecs') {
        _cfg.player = 'mse';
        await widget.onConfigChanged(_cfg);
        if (mounted) _loadStream();
      }
    } catch (_) {}
  }

  void _loadList() {
    _isList = true;
    _bootstrapping = false;
    _controller.loadRequest(Uri.parse('${_cfg.baseUrl}/'));
  }

  /// 把系统返回（全屏下从侧边滑动）直接映射为远控设备的返回键，本机不执行返回。
  /// 优先走设备 API（adb keyevent），不依赖 WebView 里控制 WebSocket 是否已捕获；
  /// API 不通时再回退页面内 __rcBack。
  Future<bool> _sendRemoteBack() => _sendRemoteKey(4);

  /// 底部上滑映射远程主页（慢滑停留则最近任务），本机不执行
  Future<bool> _sendRemoteHome() => _sendRemoteKey(3);
  Future<bool> _sendRemoteRecents() => _sendRemoteKey(187);

  Future<bool> _sendRemoteKey(int code) async {
    if (_isList) return false;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      final uri = Uri.http('${_cfg.host}:${_cfg.port}',
          '/device-api/device/key', {'udid': _cfg.udid, 'code': '$code'});
      final req = await client.postUrl(uri);
      req.headers.set('Authorization',
          'Basic ${base64Encode(utf8.encode('${_cfg.user}:${_cfg.pass}'))}');
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      final r = jsonDecode(body) as Map<String, dynamic>;
      if (r['ok'] == true) return true;
    } catch (_) {
    } finally {
      client.close(force: true);
    }
    if (code != 4) return false;
    try {
      final raw = await _controller.runJavaScriptReturningResult(
          "window.__rcBack ? window.__rcBack() : false");
      return raw.toString().replaceAll('"', '').trim() == 'true';
    } catch (_) {
      return false;
    }
  }

  /// 开关本地播放被控设备的声音
  Future<void> _setAudio(bool on) async {
    setState(() => _audioOn = on);
    // 低延迟 PCM 经 nginx Basic 认证；旧 MP3 流作回退
    final url = 'http://${_cfg.host}:${_cfg.port}/device-api/audio/pcm';
    final auth =
        'Basic ${base64Encode(utf8.encode('${_cfg.user}:${_cfg.pass}'))}';
    final fallback = 'http://${_cfg.host}:8092/audio.mp3';
    try {
      await _controller.runJavaScript(
          "window.__rcAudioSet ? window.__rcAudioSet(${on ? 'true' : 'false'}, '$url', '$auth', '$fallback') : false");
    } catch (_) {}
  }

  Future<void> _openMenu() async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.arrow_back),
              title: const Text('远程返回键'),
              onTap: () => Navigator.pop(ctx, 'back'),
            ),
            ListTile(
              leading: Icon(_audioOn ? Icons.volume_up : Icons.volume_off),
              title: Text(_audioOn ? '声音：开' : '声音：关'),
              onTap: () => Navigator.pop(ctx, 'audio'),
            ),
            ListTile(
              leading: const Icon(Icons.refresh),
              title: const Text('重新加载'),
              onTap: () => Navigator.pop(ctx, 'reload'),
            ),
            ListTile(
              leading: const Icon(Icons.devices),
              title: Text(_isList ? '返回串流画面' : '设备列表'),
              onTap: () => Navigator.pop(ctx, 'list'),
            ),
            ListTile(
              leading: const Icon(Icons.videocam),
              title: const Text('切换播放器'),
              onTap: () => Navigator.pop(ctx, 'player'),
            ),
            ListTile(
              leading: const Icon(Icons.fingerprint),
              title: const Text('模拟指纹'),
              subtitle: const Text('弹出指纹验证时点这个'),
              onTap: () => Navigator.pop(ctx, 'fingerprint'),
            ),
            ListTile(
              leading: const Icon(Icons.settings),
              title: const Text('设置'),
              onTap: () => Navigator.pop(ctx, 'settings'),
            ),
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('关于'),
              onTap: () => Navigator.pop(ctx, 'about'),
            ),
            ListTile(
              leading: const Icon(Icons.system_update_alt),
              title: const Text('检查更新'),
              subtitle: const Text('下载并安装新版本'),
              onTap: () => Navigator.pop(ctx, 'update'),
            ),
            ListTile(
              leading: const Icon(Icons.exit_to_app),
              title: const Text('退出'),
              onTap: () => Navigator.pop(ctx, 'exit'),
            ),
          ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'back':
        _sendRemoteBack();
      case 'audio':
        _setAudio(!_audioOn);
      case 'reload':
        _isList ? _loadList() : _start();
      case 'list':
        if (_isList) {
          _loadStream();
        } else {
          _loadList();
        }
      case 'player':
        _choosePlayer();
      case 'fingerprint':
        _simulateFingerprint();
      case 'settings':
        _openSettings();
      case 'about':
      case 'update':
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const AboutPage()),
        );
      case 'exit':
        SystemNavigator.pop();
    }
  }

  /// 模拟模拟器指纹触摸（虚拟指纹 1），用于 Play 购物验证等黑屏指纹弹窗
  Future<void> _simulateFingerprint() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final uri = Uri.http('${_cfg.host}:${_cfg.port}',
          '/device-api/device/fingerprint', {'udid': _cfg.udid, 'finger': '1'});
      final req = await client.postUrl(uri);
      req.headers.set('Authorization',
          'Basic ${base64Encode(utf8.encode('${_cfg.user}:${_cfg.pass}'))}');
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      final r = jsonDecode(body) as Map<String, dynamic>;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(r['ok'] == true
              ? '已模拟指纹'
              : '模拟指纹失败：${r['error'] ?? r['err'] ?? resp.statusCode}')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('模拟指纹失败：$e')));
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _choosePlayer() async {
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('选择播放器'),
        children: _players.entries
            .map((e) => SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, e.key),
                  child: Row(
                    children: [
                      Icon(
                        e.key == _cfg.player
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: Text(e.value)),
                    ],
                  ),
                ))
            .toList(),
      ),
    );
    if (picked == null || picked == _cfg.player) return;
    setState(() => _cfg.player = picked);
    await widget.onConfigChanged(_cfg);
    _start();
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SetupPage(
          initial: _cfg,
          onSaved: (c) async {
            _cfg = c;
            await widget.onConfigChanged(c);
          },
        ),
      ),
    );
    if (!mounted) return;
    setState(() {});
    _start();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (_isList) {
          _loadStream();
          return;
        }
        // 全屏时从侧边滑动（系统返回手势）只映射为远控设备的返回键，不再弹出控制菜单
        await _sendRemoteBack();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: [
            WebViewWidget(controller: _controller),
            if (_loading && _error == null)
              const Center(
                child: SizedBox(
                  width: 28,
                  height: 28,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
              ),
            if (_error != null)
              Container(
                color: Colors.black87,
                alignment: Alignment.center,
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.error_outline,
                        size: 42, color: Colors.white54),
                    const SizedBox(height: 12),
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        FilledButton(
                          onPressed: () => _isList ? _loadList() : _start(),
                          child: const Text('重试'),
                        ),
                        const SizedBox(width: 12),
                        OutlinedButton(
                          onPressed: _openSettings,
                          child: const Text('设置'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 30,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onVerticalDragStart: (_) {
                  _bottomDragDy = 0;
                  _bottomDragStart = DateTime.now();
                },
                onVerticalDragUpdate: (d) => _bottomDragDy += d.delta.dy,
                onVerticalDragEnd: (_) {
                  final ms = _bottomDragStart == null
                      ? 0
                      : DateTime.now().difference(_bottomDragStart!).inMilliseconds;
                  if (_bottomDragDy < -50) {
                    if (ms >= 450) {
                      _sendRemoteRecents();
                    } else {
                      _sendRemoteHome();
                    }
                  }
                  _bottomDragDy = 0;
                  _bottomDragStart = null;
                },
              ),
            ),
            Positioned(
              top: 4,
              right: 4,
              child: Opacity(
                opacity: 0.55,
                child: GestureDetector(
                  onTap: _openMenu,
                  child: Container(
                    width: 34,
                    height: 34,
                    decoration: const BoxDecoration(
                      color: Colors.black54,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.menu,
                        size: 19, color: Colors.white70),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 关于页面：显示版本号，并从 GitHub Releases 检查/下载更新
class AboutPage extends StatefulWidget {
  const AboutPage({super.key});

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  String _version = '';
  String _build = '';
  bool _checking = false;
  bool _checked = false;
  bool _hasUpdate = false;
  String _latestTag = '';
  String _latestNotes = '';
  String? _assetUrl;
  String? _error;
  bool _downloading = false;
  double _progress = 0;

  @override
  void initState() {
    super.initState();
    _loadInfo();
  }

  Future<void> _loadInfo() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted) return;
      setState(() {
        _version = info.version;
        _build = info.buildNumber;
      });
    } catch (_) {}
  }

  static int _cmpVer(String a, String b) {
    final pa = a.replaceFirst(RegExp(r'^[vV]'), '').split(RegExp(r'[.+\-]'));
    final pb = b.replaceFirst(RegExp(r'^[vV]'), '').split(RegExp(r'[.+\-]'));
    final n = pa.length > pb.length ? pa.length : pb.length;
    for (var i = 0; i < n; i++) {
      final x = i < pa.length ? int.tryParse(pa[i]) ?? 0 : 0;
      final y = i < pb.length ? int.tryParse(pb[i]) ?? 0 : 0;
      if (x != y) return x.compareTo(y);
    }
    return 0;
  }

  Future<void> _checkUpdate() async {
    setState(() {
      _checking = true;
      _error = null;
      _checked = false;
      _hasUpdate = false;
      _latestTag = '';
      _latestNotes = '';
      _assetUrl = null;
    });
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(
          Uri.parse('https://api.github.com/repos/$kGithubRepo/releases/latest'));
      req.headers.set('Accept', 'application/vnd.github+json');
      req.headers.set('User-Agent', 'remote-control-app');
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      if (resp.statusCode != 200) {
        throw Exception('GitHub 返回 ${resp.statusCode}');
      }
      final j = jsonDecode(body) as Map<String, dynamic>;
      final tag = (j['tag_name'] ?? '').toString();
      String? url;
      for (final a in (j['assets'] as List? ?? [])) {
        final n = (a['name'] ?? '').toString();
        if (n.endsWith('.apk')) {
          url = a['browser_download_url']?.toString();
          break;
        }
      }
      if (!mounted) return;
      setState(() {
        _latestTag = tag;
        _latestNotes = (j['body'] ?? '').toString().trim();
        _assetUrl = url;
        _checked = true;
        _hasUpdate = tag.isNotEmpty && _cmpVer(tag, _version) > 0 && url != null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '检查更新失败：$e');
    } finally {
      client.close(force: true);
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _downloadAndInstall() async {
    final url = _assetUrl;
    if (url == null) return;
    setState(() {
      _downloading = true;
      _progress = 0;
      _error = null;
    });
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('User-Agent', 'remote-control-app');
      final resp = await req.close();
      if (resp.statusCode != 200) {
        throw Exception('下载失败 HTTP ${resp.statusCode}');
      }
      final total = resp.contentLength;
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/update.apk');
      final sink = file.openWrite();
      var got = 0;
      var last = DateTime.now();
      await for (final chunk in resp) {
        sink.add(chunk);
        got += chunk.length;
        if (DateTime.now().difference(last).inMilliseconds > 250) {
          last = DateTime.now();
          if (mounted) {
            setState(() => _progress = total > 0 ? got / total : 0);
          }
        }
      }
      await sink.close();
      if (mounted) setState(() => _progress = 1);
      await const MethodChannel('com.ch.remote_control/install')
          .invokeMethod('installApk', {'path': file.path});
    } catch (e) {
      if (mounted) setState(() => _error = '更新失败：$e');
    } finally {
      client.close(force: true);
      if (mounted) setState(() => _downloading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('关于')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const SizedBox(height: 8),
          Icon(Icons.phonelink_lock, size: 56, color: cs.primary),
          const SizedBox(height: 10),
          const Center(
            child: Text('远控',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
          ),
          const SizedBox(height: 4),
          Center(
            child: Text(
              _version.isEmpty ? '版本 …' : '版本 $_version（build $_build）',
              style: TextStyle(color: cs.onSurfaceVariant),
            ),
          ),
          const SizedBox(height: 24),
          Card(
            child: ListTile(
              leading: const Icon(Icons.code),
              title: const Text('GitHub 项目'),
              subtitle: const Text(kGithubUrl),
              onTap: () {},
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _checking ? null : _checkUpdate,
            icon: _checking
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.system_update_alt),
            label: Text(_checking ? '检查中…' : '检查更新'),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: cs.error)),
          ],
          if (_checked && !_hasUpdate) ...[
            const SizedBox(height: 12),
            const Center(child: Text('已是最新版本')),
          ],
          if (_hasUpdate) ...[
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('发现新版本 $_latestTag',
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w600)),
                    if (_latestNotes.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(_latestNotes),
                    ],
                    const SizedBox(height: 12),
                    if (_downloading) ...[
                      LinearProgressIndicator(value: _progress > 0 ? _progress : null),
                      const SizedBox(height: 6),
                      Text('下载中 ${(_progress * 100).toStringAsFixed(0)}%'),
                    ] else
                      FilledButton.icon(
                        onPressed: _downloadAndInstall,
                        icon: const Icon(Icons.download),
                        label: const Text('下载并安装'),
                      ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 24),
          Center(
            child: Text(
              '手机端远控客户端：通过 ws-scrcpy 网页串流控制本机安卓模拟器/设备',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}
