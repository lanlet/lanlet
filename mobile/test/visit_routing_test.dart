import 'package:flutter_test/flutter_test.dart';
import 'package:lanlet/visit_routing.dart';

void main() {
  for (final source in [
    'https://example.com/lesson/chapter?a=1&b=two#part-3',
    'http://192.0.2.35:30677/game/index.html?room=ABC123',
    'https://example.com/?search=hello',
  ]) {
    test('browser visit preserves complete address: $source', () async {
      final address = Uri.parse(source);
      Uri? opened;
      await routeWebVisit<String>(
        address: address,
        inspectNode: (_) async =>
            throw StateError('must not probe a deep link'),
        openNode: (_) async => fail('must not reinterpret a web link'),
        openWeb: (uri) async {
          opened = uri;
        },
      );
      expect(opened.toString(), source);
    });
  }
  test(
    'ordinary root website and legacy Host fall back without native credentials',
    () async {
      final address = Uri.parse('http://192.0.2.35:19430/');
      Uri? opened;
      await routeWebVisit<String>(
        address: address,
        inspectNode: (_) async =>
            throw const FormatException('Not a node catalog'),
        openNode: (_) async => fail('unverified node'),
        openWeb: (uri) async {
          opened = uri;
        },
      );
      expect(opened, address);
    },
  );
  test(
    'verified root catalog uses native flow and never falls back after its error',
    () async {
      var plainVisits = 0;
      await expectLater(
        routeWebVisit<String>(
          address: Uri.parse('http://192.0.2.35:19430/'),
          inspectNode: (_) async => 'verified-node',
          openNode: (node) async {
            expect(node, 'verified-node');
            throw StateError('password rejected');
          },
          openWeb: (_) async {
            plainVisits++;
          },
        ),
        throwsStateError,
      );
      expect(plainVisits, 0);
    },
  );
}
