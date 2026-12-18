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
}
