import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

const kGithubRepo = 'JimWang-sg/remote-control';
const kGithubUrl = 'https://github.com/JimWang-sg/remote-control';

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

/// 设备接口 HttpClient：自签证书只放行配置的主机
HttpClient deviceHttpClient(String host, {int seconds = 6}) {
  final c = HttpClient()..connectionTimeout = Duration(seconds: seconds);
  c.badCertificateCallback = (cert, h, port) => h == host;
  return c;
}

/// 把底层异常翻译成用户看得懂的原因
String friendlyError(Object e) {
  final t = e.toString();
  if (t.contains('SocketException') ||
      t.contains('Connection refused') ||
      t.contains('Failed host lookup') ||
      t.contains('No route to host') ||
      t.contains('TimeoutException') ||
      t.contains('timed out')) {
    return '网关不可达（检查地址、端口、是否同一网络）';
  }
  if (t.contains('401')) return '账号或密码错误（401）';
  if (t.contains('403')) return '网关拒绝访问（403）';
  if (t.contains('404')) return '地址不对（404）';
  return t;
}

/// 比较版本号（忽略 v 前缀，按 . + - 分段比较数字）
int compareVersions(String a, String b) {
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

/// 一台被控设备（含它所在网关的连接信息与画面参数）
class AppConfig {
  String id; // 本地唯一 id
  String name; // 用户起的名字，如“荣耀 9X”
  String host;
  String port;
  String scheme; // https（安全上下文，WebCodecs 可用）/ http（回退）
  String user;
  String pass;
  String udid;
  String player;
  String maxSize; // 远程画面长边像素，0=不限制
  String bitRate; // 码率 kbps，0=默认
  String maxFps; // 最大帧率，0=默认
  bool showControlButtons; // 显示原控制按键栏（音量键等），默认隐藏满屏

  AppConfig({
    this.id = '',
    this.name = '',
    this.host = '',
    this.port = '8443',
    this.scheme = 'https',
    this.user = '',
    this.pass = '',
    this.udid = '',
    this.player = 'webcodecs',
    this.maxSize = '0',
    this.bitRate = '0',
    this.maxFps = '0',
    this.showControlButtons = false,
  });

  String get displayName => name.trim().isNotEmpty ? name.trim() : udid;
  String get gatewayLabel => '$host:$port';

  String get baseUrl => '$scheme://$host:$port';
  bool get isHttps => scheme == 'https';

  Uri deviceUri(String path, [Map<String, String>? q]) => Uri(
        scheme: scheme,
        host: host,
        port: int.tryParse(port) ?? (isHttps ? 8443 : 8088),
        path: '/device-api$path',
        queryParameters: q,
      );

  String streamUrl([String? playerOverride]) {
    final extra = StringBuffer();
    final ms = int.tryParse(maxSize) ?? 0;
    final br = int.tryParse(bitRate) ?? 0;
    final fps = int.tryParse(maxFps) ?? 0;
    final isEmu = udid.startsWith('emulator-');
    if (ms > 0) {
      extra.write('&maxSize=$ms');
    }
    // 真机默认 bounds=1920：9X 实测 886x1920（≈0.82 倍原生）编码 OK；
    // 海思编码器高度 >1920 或部分 1080 宽配置会 UnsupportedSetting 崩溃 → 黑屏
    else if (!isEmu) {
      extra.write('&maxSize=1920');
    }
    // 0=真机感默认：12 Mbps + 60fps（旧默认 6 Mbps/30fps，滑动发糊发涩）
    extra.write('&bitRate=${(br > 0 ? br : (isEmu ? 12000 : 8000)) * 1000}');
    extra.write('&maxFps=${fps > 0 ? fps : (isEmu ? 60 : 30)}');
    return '$baseUrl/?_=${DateTime.now().millisecondsSinceEpoch}'
        '#!action=stream&udid=$udid&player=${playerOverride ?? player}'
        '&ws=${Uri.encodeComponent('${isHttps ? 'wss' : 'ws'}://$host:$port/?action=proxy-adb&remote=tcp%3A8886&udid=$udid')}'
        '&fitToScreen=false$extra';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'host': host,
        'port': port,
        'scheme': scheme,
        'user': user,
        'pass': pass,
        'udid': udid,
        'player': player,
        'maxSize': maxSize,
        'bitRate': bitRate,
        'maxFps': maxFps,
        'showControlButtons': showControlButtons,
      };

  factory AppConfig.fromJson(Map<String, dynamic> j) {
    final rawScheme = (j['scheme'] ?? '').toString();
    final rawPort = (j['port'] ?? '').toString();
    final migrate = rawScheme.isEmpty; // 旧版只有 http/8088
    return AppConfig(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        host: (j['host'] ?? '').toString(),
        port: migrate ? '8443' : (rawPort.isEmpty ? '8443' : rawPort),
        scheme: migrate ? 'https' : rawScheme,
        user: (j['user'] ?? '').toString(),
        pass: (j['pass'] ?? '').toString(),
        udid: (j['udid'] ?? '').toString(),
        player: (j['player'] ?? 'webcodecs').toString(),
        maxSize: (j['maxSize'] ?? '0').toString(),
        bitRate: (j['bitRate'] ?? '0').toString(),
        maxFps: (j['maxFps'] ?? '0').toString(),
        showControlButtons: j['showControlButtons'] == true,
    );
  }
}

/// 本地设备列表存储（devices.json）；自动迁移旧版单设备 config.json
class DeviceStore {
  static const _secure = MethodChannel('com.ch.remote_control/secure');

  static Future<File> _file(String name) async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return File('${dir.path}/$name');
  }

  static String newId() => DateTime.now().microsecondsSinceEpoch.toString();

  /// 用系统 Keystore（AES-GCM）加密；失败返回空串（调用方退回明文，避免丢密码）
  static Future<String> _encrypt(String plain) async {
    if (plain.isEmpty) return '';
    try {
      return await _secure.invokeMethod<String>('encrypt', {'value': plain}) ??
          '';
    } catch (_) {
      return '';
    }
  }

  static Future<String> _decrypt(String enc) async {
    if (enc.isEmpty) return '';
    try {
      return await _secure.invokeMethod<String>('decrypt', {'value': enc}) ??
          '';
    } catch (_) {
      return '';
    }
  }

  static Future<List<AppConfig>> load() async {
    try {
      final f = await _file('devices.json');
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString());
        if (j is Map && j['devices'] is List) {
          final out = <AppConfig>[];
          var needsResave = false;
          for (final e in (j['devices'] as List).whereType<Map>()) {
            final m = Map<String, dynamic>.from(e);
            final enc = (m['passEnc'] ?? '').toString();
            if (enc.isNotEmpty) {
              m['pass'] = await _decrypt(enc);
            } else if ((m['pass'] ?? '').toString().isNotEmpty) {
              needsResave = true; // 旧版明文密码 → 下次保存时加密
            }
            final c = AppConfig.fromJson(m);
            if (c.host.isNotEmpty && c.udid.isNotEmpty) out.add(c);
          }
          if (needsResave) await save(out);
          return out;
        }
      }
      // 旧版只有一个 config.json → 迁移成一台设备
      final old = await _file('config.json');
      if (await old.exists()) {
        final j = jsonDecode(await old.readAsString());
        if (j is Map) {
          final c = AppConfig.fromJson(Map<String, dynamic>.from(j));
          if (c.host.isNotEmpty) {
            c.id = newId();
            final list = [c];
            await save(list);
            return list;
          }
        }
      }
    } catch (_) {}
    return [];
  }

  static Future<void> save(List<AppConfig> list) async {
    try {
      final f = await _file('devices.json');
      final devs = <Map<String, dynamic>>[];
      for (final c in list) {
        final m = c.toJson();
        final plain = (m.remove('pass') ?? '').toString();
        final enc = await _encrypt(plain);
        if (enc.isNotEmpty) {
          m['passEnc'] = enc;
        } else if (plain.isNotEmpty) {
          m['pass'] = plain; // Keystore 不可用时的兜底
        }
        devs.add(m);
      }
      await f.writeAsString(jsonEncode({'devices': devs}));
    } catch (_) {}
  }
}

Future<Map<String, dynamic>> _loadPrefs() async {
  try {
    final dir = await getApplicationSupportDirectory();
    final f = File('${dir.path}/prefs.json');
    if (await f.exists()) {
      final j = jsonDecode(await f.readAsString());
      if (j is Map) return Map<String, dynamic>.from(j);
    }
  } catch (_) {}
  return {};
}

Future<void> _savePref(String key, Object? value) async {
  final p = await _loadPrefs();
  if (value == null) {
    p.remove(key);
  } else {
    p[key] = value;
  }
  try {
    final dir = await getApplicationSupportDirectory();
    await File('${dir.path}/prefs.json').writeAsString(jsonEncode(p));
  } catch (_) {}
}

/// 把导入的 JSON（{'devices': [...]} 或直接 [...]）合并进现有列表：
/// 按 id 或 网关+UDID 去重（后者覆盖前者），缺 host/udid 的条目丢弃。
List<AppConfig> mergeImportedDevices(List<AppConfig> existing, Object? decoded) {
  final raw = decoded is Map
      ? (decoded['devices'] is List ? decoded['devices'] as List : const [])
      : (decoded is List ? decoded : const []);
  final list = [...existing];
  for (final e in raw.whereType<Map>()) {
    final c = AppConfig.fromJson(Map<String, dynamic>.from(e));
    if (c.host.isEmpty || c.udid.isEmpty) continue;
    if (c.id.isEmpty) c.id = DeviceStore.newId();
    final i = list.indexWhere(
        (x) => x.id == c.id || (x.host == c.host && x.udid == c.udid));
    if (i >= 0) {
      list[i] = c;
    } else {
      list.add(c);
    }
  }
  return list;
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

class _RootPageState extends State<RootPage> {
  List<AppConfig> _devices = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    DeviceStore.load().then((list) {
      if (!mounted) return;
      setState(() {
        _devices = list;
        _loading = false;
      });
    });
  }

  Future<void> _persist(List<AppConfig> list) async {
    setState(() => _devices = list);
    await DeviceStore.save(list);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return DeviceListPage(devices: _devices, onChange: _persist);
  }
}


class SetupPage extends StatefulWidget {
  const SetupPage({
    super.key,
    required this.initial,
    required this.onSaved,
    this.title = '设备设置',
    this.isNew = false,
    this.onDelete,
    this.existing = const [],
  });

  final AppConfig initial;
  final List<AppConfig> existing; // 已有设备：用于「复制网关」
  final Future<void> Function(AppConfig) onSaved;
  final String title;
  final bool isNew;
  final Future<void> Function()? onDelete;

  @override
  State<SetupPage> createState() => _SetupPageState();
}

class _SetupPageState extends State<SetupPage> {
  late final TextEditingController _name;
  late final TextEditingController _host;
  late final TextEditingController _port;
  late final TextEditingController _user;
  late final TextEditingController _pass;
  late final TextEditingController _udid;
  late final TextEditingController _maxSize;
  late final TextEditingController _bitRate;
  late final TextEditingController _maxFps;
  late String _player;
  late String _scheme;
  String? _testResult;
  bool _testing = false;
  final TextEditingController _devW = TextEditingController();
  final TextEditingController _devH = TextEditingController();
  final TextEditingController _devD = TextEditingController();
  String? _devMsg;
  bool _devBusy = false;
  bool _gwBusy = false;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.initial.name);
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
    _scheme = widget.initial.scheme;
  }

  @override
  void dispose() {
    _name.dispose();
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
        id: widget.initial.id,
        name: _name.text.trim(),
        host: _host.text.trim(),
        port: _port.text.trim().isEmpty
            ? (_scheme == 'https' ? '8443' : '8088')
            : _port.text.trim(),
        scheme: _scheme,
        user: _user.text.trim(),
        pass: _pass.text,
        udid: _udid.text.trim(),
        player: _player,
        maxSize: _maxSize.text.trim().isEmpty ? '0' : _maxSize.text.trim(),
        bitRate: _bitRate.text.trim().isEmpty ? '0' : _bitRate.text.trim(),
        maxFps: _maxFps.text.trim().isEmpty ? '0' : _maxFps.text.trim(),
        showControlButtons: widget.initial.showControlButtons,
      );

  /// 从已保存设备里选一个网关，复制地址/端口/账号/密码/协议
  Future<void> _pickGateway() async {
    final uniq = <String, AppConfig>{};
    for (final e in widget.existing) {
      if (e.host.isEmpty) continue;
      uniq['${e.host}:${e.port}|${e.user}'] = e;
    }
    if (uniq.isEmpty) return;
    final picked = await showModalBottomSheet<AppConfig>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Text('选择已有网关（复制地址与账号）',
                  style: TextStyle(fontWeight: FontWeight.w600)),
            ),
            for (final e in uniq.values)
              ListTile(
                leading: const Icon(Icons.dns_outlined),
                title: Text(e.gatewayLabel),
                subtitle: Text(e.user.isEmpty ? '无用户名' : '账号 ${e.user}'),
                onTap: () => Navigator.pop(ctx, e),
              ),
          ],
        ),
      ),
    );
    if (picked == null) return;
    setState(() {
      _host.text = picked.host;
      _port.text = picked.port;
      _user.text = picked.user;
      _pass.text = picked.pass;
      _scheme = picked.scheme;
    });
  }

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
    final client = deviceHttpClient(_host.text.trim());
    try {
      final cfg = _buildConfig();
      final uri = cfg.deviceUri(path, {...q, 'udid': _udid.text.trim()});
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
    final client = deviceHttpClient(c.host);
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
        final code = resp.statusCode;
        _testResult = code == 200
            ? '连接成功（HTTP 200）'
            : code == 401
                ? '账号或密码错误（401）'
                : code == 404
                    ? '地址不对（404）'
                    : '已连通，但返回 HTTP $code';
      });
    } catch (e) {
      if (mounted) setState(() => _testResult = '连接失败：${friendlyError(e)}');
    } finally {
      client.close(force: true);
      if (mounted) setState(() => _testing = false);
    }
  }

  /// 从网关拉取在线/离线设备列表（WS goog-device-list）
  Future<List<Map<String, dynamic>>> _fetchGatewayDevices() async {
    final c = _buildConfig();
    if (c.host.isEmpty) throw '请先填写服务器地址';
    final uri = Uri(
      scheme: c.isHttps ? 'wss' : 'ws',
      host: c.host,
      port: int.tryParse(c.port) ?? (c.isHttps ? 8443 : 8088),
      path: '/',
      queryParameters: {'action': 'goog-device-list'},
    );
    final auth = 'Basic ${base64Encode(utf8.encode('${c.user}:${c.pass}'))}';
    final ws = await WebSocket.connect(
      uri.toString(),
      headers: {'Authorization': auth},
      customClient: deviceHttpClient(c.host, seconds: 6),
    );
    try {
      final msg = await ws.first.timeout(const Duration(seconds: 6));
      final obj = jsonDecode(msg as String) as Map<String, dynamic>;
      final data = obj['data'];
      if (data is Map && data['list'] is List) {
        return (data['list'] as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
      return [];
    } finally {
      try {
        await ws.close();
      } catch (_) {}
    }
  }

  Future<void> _pickDevice() async {
    if (_gwBusy) return;
    setState(() {
      _gwBusy = true;
      _testResult = null;
    });
    try {
      final list = await _fetchGatewayDevices();
      if (!mounted) return;
      if (list.isEmpty) {
        setState(() => _testResult = '网关没有返回设备（检查地址/账号）');
        return;
      }
      final picked = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('选择被控设备'),
          children: list.map((d) {
            final m =
                '${d['ro.product.manufacturer'] ?? ''} ${d['ro.product.model'] ?? ''}'
                    .trim();
            final st = d['state'] == 'device' ? '在线' : '离线';
            return SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, d),
              child: Text('${m.isEmpty ? d['udid'] : m}\n${d['udid']} · $st'),
            );
          }).toList(),
        ),
      );
      if (picked == null || !mounted) return;
      final udid = (picked['udid'] ?? '').toString();
      final m =
          '${picked['ro.product.manufacturer'] ?? ''} ${picked['ro.product.model'] ?? ''}'
              .trim();
      setState(() {
        _udid.text = udid;
        if (_name.text.trim().isEmpty) _name.text = m.isNotEmpty ? m : udid;
      });
    } catch (e) {
      if (mounted) setState(() => _testResult = '获取设备失败：${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _gwBusy = false);
    }
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除设备'),
        content: Text('确定删除「${widget.initial.displayName}」？'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('删除')),
        ],
      ),
    );
    if (ok != true) return;
    await widget.onDelete?.call();
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          if (widget.onDelete != null)
            IconButton(
              tooltip: '删除设备',
              icon: const Icon(Icons.delete_outline),
              onPressed: _delete,
            ),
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
          Row(
            children: [
              const Expanded(
                child: Text(
                  '填写被控设备所在网关（ws-scrcpy + nginx）的地址和账号',
                  style: TextStyle(color: Colors.white60, fontSize: 13),
                ),
              ),
              if (widget.existing.any((e) => e.host.isNotEmpty))
                TextButton.icon(
                  onPressed: _pickGateway,
                  icon: const Icon(Icons.copy_all, size: 16),
                  label: const Text('用已有网关'),
                ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _name,
            decoration: const InputDecoration(
              labelText: '设备名称',
              hintText: '如：客厅的荣耀 9X',
              border: OutlineInputBorder(),
            ),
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
            decoration: InputDecoration(
              labelText: '设备 UDID',
              hintText: 'adb devices 里的序列号，如 7XBNW... 或 192.168.1.5:5555',
              border: const OutlineInputBorder(),
              suffixIcon: TextButton(
                onPressed: _gwBusy ? null : _pickDevice,
                child: Text(_gwBusy ? '…' : '从网关获取'),
              ),
            ),
          ),
          const SizedBox(height: 4),
          Card(
            margin: EdgeInsets.zero,
            child: ExpansionTile(
              shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.all(Radius.circular(12))),
              collapsedShape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.all(Radius.circular(12))),
              tilePadding: const EdgeInsets.symmetric(horizontal: 12),
              childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              title: const Text('高级设置', style: TextStyle(fontSize: 15)),
              subtitle: const Text('画质 / 解码方式 / 协议，默认即可',
                  style: TextStyle(fontSize: 12, color: Colors.white54)),
              children: [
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
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('HTTPS 安全连接'),
                  subtitle: const Text('WebCodecs 低延迟解码需要；关则用 http 回退'),
                  value: _scheme == 'https',
                  onChanged: (v) => setState(() {
                    _scheme = v ? 'https' : 'http';
                    if (_port.text.trim() == '8088' || _port.text.trim() == '8443') {
                      _port.text = v ? '8443' : '8088';
                    }
                  }),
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
              ],
            ),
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
                    if (context.mounted) Navigator.of(context).pop();
                  },
                  icon: const Icon(Icons.check, size: 18),
                  label: const Text('保存'),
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
            child: Text('被控设备分辨率 / DPI（可选，通过 adb 修改）',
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
            '提示：UDID 可在网关的网页设备列表里查看，或点 UDID 输入框右侧「从网关获取」自动填入。',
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
      {super.key,
      required this.config,
      required this.onConfigChanged,
      this.devices = const []});

  final AppConfig config;
  final List<AppConfig> devices;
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
  bool _landscape = false;
  static bool _hintShown = false;
  bool _bootstrapping = false;
  AppLifecycleState? _lastLifecycle;
  Timer? _watchdog;
  Timer? _reconnectTimer;
  int _reconnectAttempts = 0;
  Offset? _menuFrac; // 菜单键位置（0..1 相对可移动区域，null=默认右上角）
  double _menuMoved = 0;

  @override
  void initState() {
    super.initState();
    AndroidWebViewController.enableDebugging(kDebugMode);
    WidgetsBinding.instance.addObserver(this);
    _cfg = AppConfig.fromJson(widget.config.toJson());
    _loadMenuPos();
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
            _reconnectAttempts = 0;
            _reconnectTimer?.cancel();
            setState(() => _loading = false);
            if (_bootstrapping) {
              _injectAndOpenStream();
            } else {
              _injectTouchFix();
              _applyControlButtons();
            }
          },
          onWebResourceError: (e) {
            if (e.isForMainFrame == true && mounted) {
              setState(() {
                _loading = false;
                _error = '加载失败（${e.errorCode}）：${e.description}\n'
                    '${friendlyError('${e.errorCode} ${e.description}')}';
              });
              _scheduleReconnect();
            }
          },
          onHttpError: (e) {
            final code = e.response?.statusCode ?? 0;
            if (code <= 0 || !mounted || _bootstrapping) return;
            setState(() {
              _loading = false;
              _error = code == 401
                  ? '账号或密码错误（401）\n请到「编辑设备」里检查用户名/密码'
                  : code == 404
                      ? '地址不对（404）\n请检查服务器地址和端口'
                      : '网关返回 HTTP $code';
            });
          },
          onSslAuthError: (error) {
            final der = error.certificate?.data;
            final certText = der == null ? "" : String.fromCharCodes(der);
            if (_cfg.isHttps && certText.contains(_cfg.host)) {
              error.proceed();
            } else {
              error.cancel();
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
    if (!_hintShown) {
      _hintShown = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('底部上滑 = 主页，长按上滑 = 最近任务；从屏幕边缘右滑 = 返回'),
          duration: Duration(seconds: 4),
        ));
      });
    }
  }

  @override
  void dispose() {
    SystemChrome.setPreferredOrientations(const []);
    _reconnectTimer?.cancel();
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
  String? _sessionPlayer; // 本次会话兜底播放器，不覆盖用户保存的选择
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
      final client = deviceHttpClient(_cfg.host, seconds: 4);
      try {
        final uri = _cfg.deviceUri('/device/apply',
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
    // 注意：不能跳过 ws-scrcpy 首页直接进流（实测 blank.html 引导会黑屏，首页脚本有初始化）
    _controller.loadRequest(Uri.parse('${_cfg.baseUrl}/'));
  }

  Future<void> _injectAndOpenStream() async {
    _bootstrapping = false;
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
    // 尊重用户播放器选择；WebCodecs 12 秒无画面只做本次会话兜底，不改保存的选择。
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
    st.textContent = 'body:not(.rc-show-controls) .control-buttons-list,body:not(.rc-show-controls) .more-box{display:none!important}' +
      'html,body{margin:0!important;padding:0!important;background:#000!important;overflow:hidden!important}' +
      '.device-view,.video{width:100vw!important;height:100dvh!important}' +
      '.video-layer,.touch-layer{width:100%!important;height:100%!important}';
    document.head.appendChild(st);
  } catch(e){}
  // 设备列表页优化：中文、卡片、大按钮，隐藏不常用的代理/进程项
  try {
    var listCss = document.createElement('style');
    listCss.textContent =
      'html:has(body.list){overflow-y:auto!important;height:auto!important}' +
      'body.list{background:#0b0f14!important;color:#e8eef5!important;font-family:sans-serif!important;overflow-y:auto!important;overflow-x:hidden!important;height:100dvh!important;touch-action:pan-y!important;-webkit-overflow-scrolling:touch}' +
      'body.list #devices{padding:14px 14px 40px!important;box-sizing:border-box;max-width:640px;margin:0 auto}' +
      'body.list .device{background:#161e28!important;border:1px solid #263242;border-radius:16px;padding:16px!important;margin:0 0 14px!important}' +
      'body.list .device-name{font-size:20px!important;font-weight:700}' +
      'body.list .device-serial{color:#8fa3b8!important;font-size:13px!important}' +
      'body.list .device-version{color:#8fa3b8!important}' +
      'body.list .desc-block{margin:6px 6px 0 0!important;border:none!important}' +
      'body.list .server_pid,body.list .net_interface{display:none!important}' +
      'body.list a{color:#7db4ff!important;text-decoration:none}' +
      'body.list .rc-open{display:block;background:#2f7cf6;color:#fff!important;padding:14px 18px;border-radius:14px;font-size:17px;font-weight:700;margin:10px 0 0;text-align:center;box-sizing:border-box}' +
      'body.list .rc-sub{display:inline-block;background:#223044;color:#cfe0f2!important;padding:9px 14px;border-radius:10px;font-size:14px;margin:10px 8px 0 0}' +
      'body.list .rc-tool{display:inline-block;color:#8fa3b8!important;font-size:13px;margin:10px 12px 0 0}' +
      'body.list .rc-badge{display:inline-block;background:#1d3a24;color:#7ee2a0;padding:2px 9px;border-radius:99px;font-size:12px;margin-left:8px;vertical-align:middle}' +
      'body.list .rc-hint{color:#8fa3b8;font-size:14px;margin:6px 64px 16px 2px;line-height:1.6}' +
      'body.list h1,body.list h2{font-size:22px!important;margin:4px 64px 14px 2px!important;color:#e8eef5!important}';
    document.head.appendChild(listCss);
    var rename = {
      'shell': '终端', 'devtools': '开发工具', 'list files': '文件',
      'Configure stream': '串流设置',
      'H264 Converter': '打开画面（推荐）',
      'WebCodecs': '打开画面（WebCodecs 低延迟）',
      'Broadway.js': '软件解码（慢）',
      'Tiny H264': '轻量解码'
    };
    function beautifyList(){
      if (!document.body.classList.contains('list')) return;
      document.querySelectorAll('a,button').forEach(function(el){
        var t = (el.textContent || '').trim();
        if (rename[t]) el.textContent = rename[t];
        if (t === 'H264 Converter' || t === 'WebCodecs') el.className = 'rc-open';
        else if (t === 'Broadway.js' || t === 'Tiny H264' || t === 'Configure stream') el.className = 'rc-sub';
        else if (t === 'shell' || t === 'devtools' || t === 'list files') el.className = 'rc-tool';
      });
      document.querySelectorAll('.device').forEach(function(card){
        var name = card.querySelector('.device-name');
        var serial = card.querySelector('.device-serial');
        if (name && serial && !card.querySelector('.rc-badge')) {
          var badge = document.createElement('span');
          badge.className = 'rc-badge';
          if (serial.textContent.indexOf('emulator-') === 0) {
            name.textContent = '模拟器副机';
            badge.textContent = '常用';
          } else {
            badge.textContent = '测试机';
          }
          name.appendChild(badge);
        }
        var ver = card.querySelector('.device-version');
        if (ver && ver.textContent.indexOf('Android') < 0) {
          var rel = card.querySelector('.release-version');
          if (rel) ver.innerHTML = 'Android ' + rel.textContent;
        }
      });
      var title = document.querySelector('h1,h2,.title');
      if (title && /Device Tracker/.test(title.textContent)) title.textContent = '设备列表';
      document.querySelectorAll('h1,h2').forEach(function(h){ if (/Device Tracker/.test(h.textContent)) h.textContent = '设备列表'; });
      // 模拟器副机排最前
      var devs = document.querySelectorAll('.device');
      devs.forEach(function(d){ if ((d.textContent||'').indexOf('emulator-') >= 0 && d.parentNode && d.parentNode.firstElementChild !== d) d.parentNode.insertBefore(d, d.parentNode.firstElementChild); });
      if (!document.querySelector('.rc-hint')) {
        var hint = document.createElement('div');
        hint.className = 'rc-hint';
        hint.textContent = '点「打开画面」进入远程控制。模拟器副机是常用设备，华为是测试机（USB 与 WiFi 是同一台）。';
        var devices = document.querySelector('#devices');
        if (devices) devices.insertBefore(hint, devices.firstChild);
      }
    }
    beautifyList();
    new MutationObserver(function(){ beautifyList(); })
      .observe(document.body, { childList: true, subtree: true });
  } catch(e){}
  window.__rcControlButtons = function(show){
    try { document.body.classList.toggle('rc-show-controls', !!show); return true; }
    catch(e){ return false; }
  };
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
    if (player != null) _sessionPlayer = player;
    _controller.loadRequest(
        Uri.parse(_cfg.streamUrl(_sessionPlayer ?? _cfg.player)));
    _watchdog?.cancel();
    _watchdog = Timer(const Duration(seconds: 12), _checkStreamHealth);
  }

  /// 网络错误/断流后自动重试（最多 5 次，每次间隔 3 秒）
  void _scheduleReconnect() {
    if (!mounted) return;
    if (_reconnectTimer?.isActive ?? false) return;
    if (_reconnectAttempts >= 5) return;
    _reconnectAttempts++;
    _reconnectTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      _start();
    });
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
      final effective = _sessionPlayer ?? _cfg.player;
      if (st == 'novideo' && effective == 'webcodecs') {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('WebCodecs 12 秒无画面，本次切 H264 Converter（你的选择已保留）')));
        _loadStream('mse');
      } else if (st == 'novideo') {
        // 当前播放器也拿不到画面：自动重连（最多 5 次）
        if (_reconnectAttempts < 5 && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text('画面中断，正在重连（${_reconnectAttempts + 1}/5）…')));
        }
        _scheduleReconnect();
      }
    } catch (_) {}
  }

  /// 远程输入文本（ASCII；经网关 adb input text）
  Future<void> _sendText(String text) async {
    final client = deviceHttpClient(_cfg.host, seconds: 5);
    try {
      final uri = _cfg.deviceUri('/device/text', {'udid': _cfg.udid, 'text': text});
      final req = await client.postUrl(uri);
      req.headers.set('Authorization',
          'Basic ${base64Encode(utf8.encode('${_cfg.user}:${_cfg.pass}'))}');
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      Map<String, dynamic> r = const {};
      try {
        r = jsonDecode(body) as Map<String, dynamic>;
      } catch (_) {}
      if (r['ok'] != true && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('输入失败：${r['error'] ?? 'HTTP ${resp.statusCode}'}')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('输入失败：${friendlyError(e)}')));
      }
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _promptText() async {
    final ctl = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('输入文字'),
        content: TextField(
          controller: ctl,
          autofocus: true,
          maxLength: 200,
          decoration: const InputDecoration(
            hintText: '英文 / 数字 / 符号（不支持中文）',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctl.text),
            child: const Text('发送'),
          ),
        ],
      ),
    );
    if (text == null || text.isEmpty) return;
    await _sendText(text);
  }

  /// 截取被控设备当前画面并保存到相册（Pictures/remote_control）
  Future<void> _screenshot() async {
    final client = deviceHttpClient(_cfg.host, seconds: 20);
    try {
      final uri = _cfg.deviceUri('/device/screenshot', {'udid': _cfg.udid});
      final req = await client.getUrl(uri);
      req.headers.set('Authorization',
          'Basic ${base64Encode(utf8.encode('${_cfg.user}:${_cfg.pass}'))}');
      final resp = await req.close();
      if (resp.statusCode != 200) {
        throw 'HTTP ${resp.statusCode}';
      }
      final bytes = <int>[];
      await for (final chunk in resp) {
        bytes.addAll(chunk);
      }
      final name = 'rc_${DateTime.now().millisecondsSinceEpoch}.png';
      await const MethodChannel('com.ch.remote_control/media').invokeMethod(
        'saveImage',
        {'bytes': Uint8List.fromList(bytes), 'name': name},
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('截图已保存到相册（Pictures/remote_control）')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('截图失败：${friendlyError(e)}')));
      }
    } finally {
      client.close(force: true);
    }
  }

  void _loadList() {
    _isList = true;
    _bootstrapping = false;
    // 注意：不能跳过 ws-scrcpy 首页直接进流（实测 blank.html 引导会黑屏，首页脚本有初始化）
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
    final client = deviceHttpClient(_cfg.host, seconds: 3);
    try {
      final uri =
          _cfg.deviceUri('/device/key', {'udid': _cfg.udid, 'code': '$code'});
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

  /// 显示/隐藏原控制按键栏（音量/电源/返回/主页等），选择会记住
  Future<void> _applyControlButtons() async {
    try {
      await _controller.runJavaScript(
          "window.__rcControlButtons ? window.__rcControlButtons(${_cfg.showControlButtons}) : false");
    } catch (_) {}
  }

  Future<void> _toggleOrientation() async {
    _landscape = !_landscape;
    await SystemChrome.setPreferredOrientations(_landscape
        ? const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
        : const [DeviceOrientation.portraitUp]);
    if (mounted) setState(() {});
  }

  Future<void> _toggleControlButtons() async {
    _cfg.showControlButtons = !_cfg.showControlButtons;
    await widget.onConfigChanged(_cfg);
    await _applyControlButtons();
  }

  Widget _quickKey(BuildContext ctx, IconData icon, String label, String action) {
    return InkWell(
      onTap: () => Navigator.pop(ctx, action),
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 22),
            const SizedBox(height: 4),
            Text(label, style: const TextStyle(fontSize: 12)),
          ],
        ),
      ),
    );
  }

  Future<void> _loadMenuPos() async {
    final prefs = await _loadPrefs();
    final raw = prefs['menu_pos'];
    if (raw is String) {
      final p = raw.split(',');
      if (p.length == 2) {
        final x = double.tryParse(p[0]);
        final y = double.tryParse(p[1]);
        if (x != null && y != null && mounted) {
          setState(() =>
              _menuFrac = Offset(x.clamp(0.0, 1.0), y.clamp(0.0, 1.0)));
        }
      }
    }
  }

  Future<void> _saveMenuPos() async {
    final f = _menuFrac;
    if (f == null) return;
    await _savePref('menu_pos', '${f.dx.toStringAsFixed(4)},${f.dy.toStringAsFixed(4)}');
  }

  /// 可拖动的悬浮菜单键：拖动改位置（记住），点击打开菜单
  Widget _buildMenuButton(BuildContext context) {
    const btn = 44.0;
    final size = MediaQuery.of(context).size;
    final pad = MediaQuery.of(context).padding;
    final freeW = math.max(1.0, size.width - btn - pad.left - pad.right);
    final freeH = math.max(1.0, size.height - btn - pad.top - pad.bottom - 30);
    final f = _menuFrac ?? const Offset(1.0, 0.0);
    final left = pad.left + f.dx * freeW;
    final top = pad.top + f.dy * freeH;
    return Positioned(
      left: left,
      top: top,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _openMenu,
        onPanStart: (_) => _menuMoved = 0,
        onPanUpdate: (d) {
          _menuMoved += d.delta.distance;
          setState(() {
            final cur = _menuFrac ?? const Offset(1.0, 0.0);
            _menuFrac = Offset(
              (cur.dx + d.delta.dx / freeW).clamp(0.0, 1.0),
              (cur.dy + d.delta.dy / freeH).clamp(0.0, 1.0),
            );
          });
        },
        onPanEnd: (_) {
          if (_menuMoved > 6) _saveMenuPos();
        },
        child: Opacity(
          opacity: 0.75,
          child: Container(
            width: btn,
            height: btn,
            decoration: const BoxDecoration(
              color: Colors.black54,
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.menu, size: 22, color: Colors.white70),
          ),
        ),
      ),
    );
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
            Row(
              children: [
                Expanded(
                  child: _quickKey(ctx, Icons.arrow_back, '返回', 'back'),
                ),
                Expanded(
                  child: _quickKey(ctx, Icons.home_outlined, '主页', 'home'),
                ),
                Expanded(
                  child: _quickKey(ctx, Icons.apps, '最近任务', 'recents'),
                ),
                Expanded(
                  child: _quickKey(ctx, Icons.swap_horiz, '切换', 'switch'),
                ),
              ],
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.keyboard_alt_outlined),
              title: const Text('输入文字（英文/数字）'),
              onTap: () => Navigator.pop(ctx, 'text'),
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('截图保存到相册'),
              onTap: () => Navigator.pop(ctx, 'shot'),
            ),
            ListTile(
              leading: Icon(_cfg.showControlButtons
                  ? Icons.view_sidebar
                  : Icons.view_sidebar_outlined),
              title: Text(_cfg.showControlButtons ? '被控端按键栏：开' : '被控端按键栏：关'),
              subtitle: const Text('被控端右侧 音量/电源 那一列'),
              onTap: () => Navigator.pop(ctx, 'controls'),
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.screen_rotation),
              title: Text(_landscape ? '竖屏显示' : '横屏显示'),
              onTap: () => Navigator.pop(ctx, 'rotate'),
            ),
            ListTile(
              leading: const Icon(Icons.refresh),
              title: const Text('重新加载'),
              onTap: () => Navigator.pop(ctx, 'reload'),
            ),
            ListTile(
              leading: const Icon(Icons.close),
              title: const Text('关闭画面'),
              subtitle: const Text('停止串流，返回设备列表'),
              onTap: () => Navigator.pop(ctx, 'close'),
            ),
          ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'back':
        _sendRemoteKey(4);
      case 'home':
        _sendRemoteKey(3);
      case 'recents':
        _sendRemoteKey(187);
      case 'text':
        _promptText();
      case 'shot':
        _screenshot();
      case 'controls':
        _toggleControlButtons();
      case 'rotate':
        _toggleOrientation();
      case 'reload':
        _isList ? _loadList() : _start();
      case 'switch':
        _pickDeviceToSwitch();
      case 'close':
        // PopScope(canPop:false) 会把 maybePop 拦掉（转成远程返回键），这里必须强制 pop
        Navigator.of(context).pop();
    }
  }

  /// 列出其它设备，选中后把该配置作为 pop 结果返回给首页，由首页重新打开串流页
  Future<void> _pickDeviceToSwitch() async {
    final others =
        widget.devices.where((d) => d.id != _cfg.id).toList(growable: false);
    if (others.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('没有其它设备可切换')));
      }
      return;
    }
    final picked = await showDialog<AppConfig>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('切换到'),
        children: [
          for (final d in others)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, d),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    const Icon(Icons.smartphone, size: 20),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(d.displayName,
                              style: const TextStyle(fontSize: 15)),
                          Text(d.udid,
                              style: const TextStyle(
                                  fontSize: 11, color: Colors.white54)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (picked != null && mounted) {
      Navigator.of(context).pop(picked);
    }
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
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 28,
                      height: 28,
                      child: CircularProgressIndicator(strokeWidth: 2.5),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      _bootstrapping ? '正在加载页面…' : '正在连接设备…',
                      style: const TextStyle(
                          fontSize: 12, color: Colors.white54),
                    ),
                  ],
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
            _buildMenuButton(context),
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
  String _skippedTag = '';
  int _assetSize = 0;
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
      final prefs = await _loadPrefs();
      if (!mounted) return;
      setState(() {
        _version = info.version;
        _build = info.buildNumber;
        _skippedTag = (prefs['skipped_tag'] ?? '').toString();
      });
    } catch (_) {}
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
      var size = 0;
      for (final a in (j['assets'] as List? ?? [])) {
        final n = (a['name'] ?? '').toString();
        if (n.endsWith('.apk')) {
          url = a['browser_download_url']?.toString();
          size = int.tryParse('${a['size'] ?? 0}') ?? 0;
          break;
        }
      }
      if (!mounted) return;
      setState(() {
        _latestTag = tag;
        _latestNotes = (j['body'] ?? '').toString().trim();
        _assetUrl = url;
        _assetSize = size;
        _checked = true;
        _hasUpdate = tag.isNotEmpty &&
            compareVersions(tag, _version) > 0 &&
            url != null &&
            tag != _skippedTag;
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
      final expect = _assetSize > 0 ? _assetSize : (total > 0 ? total : 0);
      if (expect > 0 && got != expect) {
        throw Exception('下载不完整（$got / $expect 字节），请重试');
      }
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
            Center(
              child: _skippedTag.isNotEmpty && _skippedTag == _latestTag
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('已跳过 $_latestTag'),
                        TextButton(
                          onPressed: () async {
                            await _savePref('skipped_tag', null);
                            if (mounted) {
                              setState(() => _skippedTag = '');
                              await _checkUpdate();
                            }
                          },
                          child: const Text('恢复提示'),
                        ),
                      ],
                    )
                  : const Text('已是最新版本'),
            ),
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
                      Row(
                        children: [
                          FilledButton.icon(
                            onPressed: _downloadAndInstall,
                            icon: const Icon(Icons.download),
                            label: const Text('下载并安装'),
                          ),
                          const SizedBox(width: 8),
                          TextButton(
                            onPressed: () async {
                              await _savePref('skipped_tag', _latestTag);
                              if (mounted) {
                                setState(() {
                                  _skippedTag = _latestTag;
                                  _hasUpdate = false;
                                });
                              }
                            },
                            child: const Text('跳过此版本'),
                          ),
                        ],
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

/// 设备列表页：打开 App 先显示网关上的可用设备（在线/离线分组），点在线设备才进入远控画面
class DeviceListPage extends StatefulWidget {
  const DeviceListPage({
    super.key,
    required this.devices,
    required this.onChange,
  });

  final List<AppConfig> devices;
  final Future<void> Function(List<AppConfig>) onChange;

  @override
  State<DeviceListPage> createState() => _DeviceListPageState();
}

class _DeviceListPageState extends State<DeviceListPage>
    with WidgetsBindingObserver {
  final Map<String, String> _states = {}; // device.id -> device/offline/unreachable
  final Map<String, int> _lastUsed = {}; // device.id -> epoch ms
  bool _hintSeen = true;
  Timer? _timer;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _loadUiPrefs();
    _refresh();
    _startTimer();
  }

  Future<void> _loadUiPrefs() async {
    final prefs = await _loadPrefs();
    if (!mounted) return;
    final raw = prefs['last_used'];
    setState(() {
      _hintSeen = prefs['hint_seen'] == true;
      if (raw is Map) {
        raw.forEach((k, v) {
          final ms = int.tryParse('$v');
          if (ms != null) _lastUsed['$k'] = ms;
        });
      }
    });
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
      _startTimer();
    } else if (state == AppLifecycleState.paused) {
      _timer?.cancel();
      _timer = null;
    }
  }

  /// 查一个网关上的全部设备状态（同一网关只开一条 WebSocket）
  Future<Map<String, String>> _queryGatewayStates(AppConfig c) async {
    final out = <String, String>{};
    if (c.host.isEmpty) return out;
    WebSocket? ws;
    try {
      final uri = Uri(
        scheme: c.isHttps ? 'wss' : 'ws',
        host: c.host,
        port: int.tryParse(c.port) ?? (c.isHttps ? 8443 : 8088),
        path: '/',
        queryParameters: {'action': 'goog-device-list'},
      );
      final auth = 'Basic ${base64Encode(utf8.encode('${c.user}:${c.pass}'))}';
      ws = await WebSocket.connect(
        uri.toString(),
        headers: {'Authorization': auth},
        customClient: deviceHttpClient(c.host, seconds: 6),
      );
      final msg = await ws.first.timeout(const Duration(seconds: 6));
      final obj = jsonDecode(msg as String) as Map<String, dynamic>;
      final data = obj['data'];
      if (data is Map) {
        final list = data['list'];
        if (list is List) {
          for (final d in list) {
            if (d is Map && d['udid'] != null) {
              out[d['udid'].toString()] = (d['state'] ?? 'offline').toString();
            }
          }
        } else {
          final one = data['device'];
          if (one is Map && one['udid'] != null) {
            out[one['udid'].toString()] = (one['state'] ?? 'offline').toString();
          }
        }
      }
      return out;
    } finally {
      try {
        await ws?.close();
      } catch (_) {}
    }
  }

  Future<void> _refresh() async {
    if (_checking || widget.devices.isEmpty) return;
    _checking = true;
    try {
      final next = <String, String>{};
      // 按网关分组：同一 host/port/账号的设备共用一次查询
      final groups = <String, List<AppConfig>>{};
      for (final c in widget.devices) {
        final k = '${c.scheme}|${c.host}|${c.port}|${c.user}|${c.pass}';
        groups.putIfAbsent(k, () => []).add(c);
      }
      await Future.wait(groups.values.map((group) async {
        try {
          final states = await _queryGatewayStates(group.first);
          for (final c in group) {
            next[c.id] = states[c.udid] ?? 'offline';
          }
        } catch (_) {
          for (final c in group) {
            next[c.id] = 'unreachable';
          }
        }
      }));
      if (!mounted) return;
      setState(() {
        _states
          ..clear()
          ..addAll(next);
      });
    } finally {
      _checking = false;
    }
  }

  Future<void> _edit(AppConfig? d, {AppConfig? copyFrom}) async {
    final isNew = d == null;
    final initial = d == null
        ? AppConfig.fromJson({
            ...(copyFrom?.toJson() ?? <String, dynamic>{}),
            'id': DeviceStore.newId(),
            'name': copyFrom == null ? '' : '${copyFrom.displayName} 副本',
          })
        : AppConfig.fromJson(d.toJson());
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => SetupPage(
        initial: initial,
        title: isNew ? '添加设备' : '编辑设备',
        isNew: isNew,
        existing: widget.devices,
        onSaved: (c) async {
          final list = [...widget.devices];
          final i = list.indexWhere((e) => e.id == c.id);
          if (i >= 0) {
            list[i] = c;
          } else {
            list.add(c);
          }
          await widget.onChange(list);
        },
        onDelete: isNew
            ? null
            : () async {
                final list = [...widget.devices]
                  ..removeWhere((e) => e.id == initial.id);
                await widget.onChange(list);
                if (mounted) {
                  setState(() => _states.remove(initial.id));
                }
              },
      ),
    ));
    if (mounted) _refresh();
  }

  Future<void> _openViewer(AppConfig first) async {
    var d = first;
    // 进串流前实时确认设备在线；离线给明确提示，避免进去黑屏
    final st = await _checkStateFresh(d);
    if (!mounted) return;
    if (st != null && st != 'device') {
      final go = await _showOfflineDialog(d, st);
      if (go != true || !mounted) return;
    }
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    while (true) {
      await _touchLastUsed(d.id);
      if (!mounted) break;
      final next = await Navigator.of(context).push<AppConfig>(
        MaterialPageRoute(
          builder: (_) => ViewerPage(
            config: AppConfig.fromJson(d.toJson()),
            devices: widget.devices,
            onConfigChanged: (c) async {
              final list = [...widget.devices];
              final i = list.indexWhere((e) => e.id == c.id);
              if (i >= 0) {
                list[i] = c;
                await widget.onChange(list);
              }
            },
          ),
        ),
      );
      if (next == null || !mounted) break;
      d = next;
    }
    if (mounted) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      _refresh();
    }
  }

  /// 进串流前实时查一次设备状态；查不到（网络异常）返回 null，不拦截
  Future<String?> _checkStateFresh(AppConfig d) async {
    try {
      final states = await _queryGatewayStates(d);
      return states[d.udid] ?? 'offline';
    } catch (_) {
      return null;
    }
  }

  Future<bool?> _showOfflineDialog(AppConfig d, String st) {
    final why = st == 'unreachable' ? '网关连不上' : 'UDID 不在线';
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('设备不在线'),
        content: Text(
            '${d.displayName}（${d.udid}）$why。\n'
            '可能是 USB 已拔、WiFi adb 断开或手机重启。\n'
            '可以改设备的 UDID，或仍然尝试连接。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          TextButton(
              onPressed: () {
                Navigator.pop(ctx, false);
                _edit(d);
              },
              child: const Text('编辑设备')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('仍然尝试')),
        ],
      ),
    );
  }

  Future<void> _touchLastUsed(String id) async {
    if (!_hintSeen) {
      setState(() => _hintSeen = true);
      await _savePref('hint_seen', true);
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    setState(() => _lastUsed[id] = now);
    await _savePref('last_used', _lastUsed);
  }

  static String _ago(int ms) {
    final d = DateTime.now().millisecondsSinceEpoch - ms;
    if (d < 60000) return '刚刚';
    if (d < 3600000) return '${d ~/ 60000} 分钟前';
    if (d < 86400000) return '${d ~/ 3600000} 小时前';
    return '${d ~/ 86400000} 天前';
  }

  Future<void> _sortByRecent() async {
    final list = [...widget.devices];
    list.sort((a, b) =>
        (_lastUsed[b.id] ?? 0).compareTo(_lastUsed[a.id] ?? 0));
    await widget.onChange(list);
    if (mounted) setState(() {});
  }

  Future<void> _onReorder(int oldIndex, int newIndex) async {
    final list = [...widget.devices];
    final item = list.removeAt(oldIndex);
    list.insert(newIndex, item);
    await widget.onChange(list);
  }

  Future<void> _exportDevices() async {
    final data = jsonEncode({
      'version': 1,
      'devices': widget.devices.map((e) => e.toJson()).toList(),
    });
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('导出设备列表'),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('内容含网关密码，请只发给自己。点「复制」后在新手机上用「导入设备列表」粘贴。',
                  style: TextStyle(fontSize: 12)),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 200),
                child: SingleChildScrollView(
                  child: SelectableText(data, style: const TextStyle(fontSize: 11)),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('关闭')),
          FilledButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: data));
              if (ctx.mounted) Navigator.pop(ctx);
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('已复制到剪贴板')));
              }
            },
            child: const Text('复制'),
          ),
        ],
      ),
    );
  }

  Future<void> _importDevices() async {
    final ctl = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('导入设备列表'),
        content: TextField(
          controller: ctl,
          maxLines: 6,
          decoration: const InputDecoration(
            hintText: '粘贴导出的 JSON',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, ctl.text),
              child: const Text('导入')),
        ],
      ),
    );
    if (text == null || text.trim().isEmpty) return;
    try {
      final j = jsonDecode(text.trim());
      final list = mergeImportedDevices(widget.devices, j);
      if (list.isEmpty) throw '没有可导入的设备';
      await widget.onChange(list);
      if (mounted) {
        setState(() {});
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('已导入，当前共 ${list.length} 台设备')));
        _refresh();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('导入失败：$e')));
      }
    }
  }

  Future<void> _confirmDelete(AppConfig d) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除设备'),
        content: Text('确定删除「${d.displayName}」？'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('删除')),
        ],
      ),
    );
    if (ok != true) return;
    final list = [...widget.devices]..removeWhere((e) => e.id == d.id);
    await widget.onChange(list);
    if (mounted) setState(() => _states.remove(d.id));
  }

  String _stateLabel(String? s) {
    switch (s) {
      case 'device':
        return '在线';
      case 'offline':
        return '离线';
      case 'unreachable':
        return '网关不可达';
      default:
        return '检测中…';
    }
  }

  Color _stateColor(String? s) {
    switch (s) {
      case 'device':
        return const Color(0xFF3D7EFF);
      case 'offline':
        return const Color(0xFFE6A23C);
      case 'unreachable':
        return const Color(0xFFE05B5B);
      default:
        return Colors.grey;
    }
  }

  Widget _empty() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.devices_other, size: 64, color: Colors.white24),
          const SizedBox(height: 12),
          const Text('还没有添加被控设备',
              style: TextStyle(fontSize: 16, color: Colors.white54)),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: () => _edit(null),
            icon: const Icon(Icons.add),
            label: const Text('添加设备'),
          ),
        ],
      ),
    );
  }

  Widget _card(AppConfig d) {
    final s = _states[d.id];
    final online = s == 'device';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Card(
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: ListTile(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          onTap: () => _openViewer(d),
          leading: CircleAvatar(
            backgroundColor: online
                ? const Color(0x1A3D7EFF)
                : const Color(0x1FFFFFFF),
            child: Icon(Icons.smartphone,
                color: online ? const Color(0xFF3D7EFF) : Colors.grey),
          ),
          title: Text(d.displayName,
              style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text(
              '${d.udid} · ${_stateLabel(s)}\n网关 ${d.gatewayLabel}'
              '${_lastUsed[d.id] != null ? ' · 上次 ${_ago(_lastUsed[d.id]!)}' : ''}',
              style: TextStyle(
                  color: _stateColor(s).withValues(alpha: s == null ? 0.7 : 0.95),
                  fontSize: 12,
                  height: 1.4)),
          isThreeLine: true,
          trailing: PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert),
            onSelected: (v) {
              if (v == 'edit') _edit(d);
              if (v == 'copy') _edit(null, copyFrom: d);
              if (v == 'delete') _confirmDelete(d);
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                  value: 'edit',
                  child: Row(children: [
                    Icon(Icons.edit_outlined, size: 20),
                    SizedBox(width: 12),
                    Text('编辑设备'),
                  ])),
              PopupMenuItem(
                  value: 'copy',
                  child: Row(children: [
                    Icon(Icons.copy_outlined, size: 20),
                    SizedBox(width: 12),
                    Text('复制配置新建'),
                  ])),
              PopupMenuItem(
                  value: 'delete',
                  child: Row(children: [
                    Icon(Icons.delete_outline, size: 20),
                    SizedBox(width: 12),
                    Text('删除设备'),
                  ])),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final devs = widget.devices;
    return Scaffold(
      appBar: AppBar(
        title: const Text('可控设备', style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh),
            onPressed: _refresh,
          ),
          IconButton(
            tooltip: '添加设备',
            icon: const Icon(Icons.add),
            onPressed: () => _edit(null),
          ),
          PopupMenuButton<String>(
            tooltip: '更多',
            icon: const Icon(Icons.more_vert),
            onSelected: (v) {
              if (v == 'about') {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const AboutPage()),
                );
              } else if (v == 'sort_recent') {
                _sortByRecent();
              } else if (v == 'export') {
                _exportDevices();
              } else if (v == 'import') {
                _importDevices();
              } else if (v == 'exit') {
                SystemNavigator.pop();
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'sort_recent',
                child: Row(children: [
                  Icon(Icons.history, size: 20),
                  SizedBox(width: 12),
                  Text('按最近使用排序'),
                ]),
              ),
              PopupMenuItem(
                value: 'export',
                child: Row(children: [
                  Icon(Icons.upload_file_outlined, size: 20),
                  SizedBox(width: 12),
                  Text('导出设备列表'),
                ]),
              ),
              PopupMenuItem(
                value: 'import',
                child: Row(children: [
                  Icon(Icons.download_for_offline_outlined, size: 20),
                  SizedBox(width: 12),
                  Text('导入设备列表'),
                ]),
              ),
              PopupMenuItem(
                value: 'about',
                child: Row(children: [
                  Icon(Icons.info_outline, size: 20),
                  SizedBox(width: 12),
                  Text('关于 / 检查更新'),
                ]),
              ),
              PopupMenuDivider(),
              PopupMenuItem(
                value: 'exit',
                child: Row(children: [
                  Icon(Icons.exit_to_app, size: 20),
                  SizedBox(width: 12),
                  Text('退出'),
                ]),
              ),
            ],
          ),
        ],
      ),
      body: devs.isEmpty
          ? _empty()
          : RefreshIndicator(
              onRefresh: _refresh,
              child: ReorderableListView.builder(
                padding: const EdgeInsets.all(16),
                header: _hintSeen
                    ? null
                    : const Padding(
                        padding: EdgeInsets.only(bottom: 4),
                        child: Text('点击设备进入远控；长按可拖动排序；右侧菜单可编辑 / 删除',
                            style:
                                TextStyle(color: Colors.white38, fontSize: 12)),
                      ),
                itemCount: devs.length,
                onReorderItem: _onReorder,
                itemBuilder: (_, i) =>
                    KeyedSubtree(key: ValueKey(devs[i].id), child: _card(devs[i])),
              ),
            ),
    );
  }
}
