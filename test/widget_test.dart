import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control/main.dart';

void main() {
  group('compareVersions', () {
    test('基本比较', () {
      expect(compareVersions('v1.8.3', '1.8.2'), greaterThan(0));
      expect(compareVersions('1.8.2', 'v1.8.3'), lessThan(0));
      expect(compareVersions('v1.8.3', '1.8.3'), 0);
      expect(compareVersions('1.10.0', '1.9.9'), greaterThan(0));
      expect(compareVersions('1.8', '1.8.0'), 0);
      expect(compareVersions('v2.0.0+5', '2.0.0'), greaterThan(0));
    });
  });

  group('AppConfig', () {
    test('旧版配置迁移（无 scheme → https + 8443）', () {
      final c = AppConfig.fromJson({
        'host': '192.168.0.181',
        'port': '',
        'udid': 'abc123',
        'user': 'ch',
        'pass': 'x',
      });
      expect(c.scheme, 'https');
      expect(c.port, '8443');
      expect(c.player, 'webcodecs');
    });

    test('真机 streamUrl 默认参数', () {
      final c = AppConfig(
        id: '1',
        host: '192.168.0.181',
        port: '8443',
        udid: '7XBNW19531013671',
        user: 'ch',
        pass: 'x',
      );
      final u = c.streamUrl();
      expect(u, contains('maxSize=1920'));
      expect(u, contains('bitRate=8000000'));
      expect(u, contains('maxFps=30'));
      expect(u, contains('udid=7XBNW19531013671'));
      expect(u, startsWith('https://192.168.0.181:8443/'));
    });

    test('模拟器 streamUrl 不设 maxSize、码率更高', () {
      final c = AppConfig(
        id: '2',
        host: '192.168.0.181',
        port: '8443',
        udid: 'emulator-5554',
        user: 'ch',
        pass: 'x',
      );
      final u = c.streamUrl();
      expect(u.contains('maxSize='), isFalse);
      expect(u, contains('bitRate=12000000'));
      expect(u, contains('maxFps=60'));
    });

    test('toJson / fromJson 往返保留字段', () {
      final c = AppConfig(
        id: '3',
        name: '红米',
        host: '192.168.0.181',
        port: '8443',
        scheme: 'https',
        user: 'ch',
        pass: 'x',
        udid: 'BUQ',
        bitRate: '5000',
        showControlButtons: true,
      );
      final d = AppConfig.fromJson(c.toJson());
      expect(d.name, '红米');
      expect(d.bitRate, '5000');
      expect(d.showControlButtons, isTrue);
      expect(d.id, '3');
    });
  });

  group('mergeImportedDevices', () {
    test('按 id 与 网关+UDID 去重合并，丢弃缺字段条目', () {
      final existing = [
        AppConfig(id: 'a', host: '192.168.0.181', port: '8443', udid: 'U1', user: 'ch', pass: 'p'),
      ];
      final merged = mergeImportedDevices(existing, {
        'version': 1,
        'devices': [
          {'id': 'a', 'host': '192.168.0.181', 'port': '8443', 'udid': 'U1', 'name': '改名'},
          {'id': '', 'host': '192.168.0.181', 'port': '8443', 'udid': 'U2', 'name': '新设备'},
          {'id': 'x', 'host': '192.168.0.181', 'udid': 'U1', 'name': '同网关同UDID'},
          {'id': 'y', 'host': '', 'udid': 'U3'},
        ],
      });
      expect(merged.length, 2);
      // 第 3 条同网关同 UDID 的条目按「后者覆盖」覆盖了前面改名的条目
      expect(merged[0].name, '同网关同UDID');
      expect(merged[1].udid, 'U2');
      expect(merged[1].id.isNotEmpty, isTrue);
    });

    test('空/非法输入不崩溃', () {
      final existing = [AppConfig(id: 'a', host: 'h', port: '8443', udid: 'U', user: 'ch', pass: 'p')];
      expect(mergeImportedDevices(existing, null).length, 1);
      expect(mergeImportedDevices(existing, {'devices': 'oops'}).length, 1);
      expect(mergeImportedDevices(existing, [1, 'x']).length, 1);
    });
  });
}
