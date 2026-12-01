import 'package:flutter_test/flutter_test.dart';
import 'package:lanlet/main.dart';

void main() {
  test('manual invitations accept explicit Web origins only', () {
    expect(visitAddress('192.0.2.40:19430')?.host, '192.0.2.40');
    expect(visitAddress('https://lanlet.example/a')?.scheme, 'https');
    for (final address in [
      'file:///etc/passwd',
      'javascript://alert(1)',
      'http://user:pass@192.0.2.40',
      'http://',
      'http://host:70000',
    ]) {
      expect(visitAddress(address), isNull, reason: address);
    }
  });

  test('scanned values only open explicit HTTP(S) links', () {
    expect(
      scannedWebAddress('https://lanlet.example/invite')?.host,
      'lanlet.example',
    );
    for (final value in [
      '192.0.2.40:19430',
      'mailto:test@example.com',
      'text only',
    ]) {
      expect(scannedWebAddress(value), isNull, reason: value);
    }
  });

  test('Wi-Fi and hotspot invitation addresses precede cellular addresses', () {
    final sorted = sortInviteAddresses([
      (interfaceName: 'rmnet_data4', address: '10.240.0.5'),
      (interfaceName: 'tun0', address: '10.240.0.4'),
      (interfaceName: 'wlan0', address: '192.168.240.3'),
      (interfaceName: 'ap0', address: '192.168.240.2'),
      (interfaceName: 'eth0', address: '172.20.240.1'),
    ]);

    expect(sorted, [
      '192.168.240.2',
      '192.168.240.3',
      '172.20.240.1',
      '10.240.0.4',
      '10.240.0.5',
    ]);
    expect(sorted, hasLength(5));
  });
}
