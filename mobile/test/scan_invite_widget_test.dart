import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lanlet/main.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

void main() {
  const clipboard = SystemChannels.platform;
  String? copied;

  setUp(() {
    appearance.value = ('zh', 'system');
    copied = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(clipboard, (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        });
  });

  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(clipboard, null),
  );

  Widget app(Widget child) => MaterialApp(
    home: ScaffoldMessenger(child: Scaffold(body: child)),
  );

  Future<_ScanSession> pushScanPage(WidgetTester tester) async {
    final previousPlatform = MobileScannerPlatform.instance;
    final fakePlatform = _FakeMobileScannerPlatform();
    MobileScannerPlatform.instance = fakePlatform;
    addTearDown(() {
      MobileScannerPlatform.instance = previousPlatform;
    });
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: navigator, home: Scaffold()),
    );
    final result = navigator.currentState!.push<String>(
      MaterialPageRoute(builder: (_) => const ScanPage()),
    );
    await tester.pumpAndSettle();
    return _ScanSession(result, fakePlatform);
  }

  MobileScanner scanner(WidgetTester tester) =>
      tester.widget<MobileScanner>(find.byType(MobileScanner));

  void detect(MobileScanner scanner, String value) {
    scanner.onDetect!(BarcodeCapture(barcodes: [Barcode(rawValue: value)]));
  }

  for (final locale in ['zh', 'en']) {
    testWidgets('scanner explains ML Kit before using the camera ($locale)', (
      tester,
    ) async {
      appearance.value = (locale, 'system');
      final en = locale == 'en';
      final links = <Uri>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(platform, (call) async {
        expect(call.method, 'openWeb');
        links.add(Uri.parse((call.arguments as Map)['url'] as String));
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(platform, null));
      final session = await pushScanPage(tester);
      expect(
        find.textContaining(en ? 'usage and performance metrics' : '使用情况和性能指标'),
        findsOneWidget,
      );
      await tester.tap(find.text(en ? 'Scanner privacy' : '扫码隐私'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining(en ? 'per-installation identifier' : '每次安装的标识符'),
        findsOneWidget,
      );
      expect(links, isEmpty);
      expect(session.scanner.starts, 0);
      expect(find.byType(MobileScanner), findsNothing);
      await tester.tap(
        find.text(en ? 'ML Kit terms and privacy' : 'ML Kit 条款与隐私'),
      );
      await tester.tap(
        find.text(en ? 'Android SDK data collection' : 'Android SDK 数据收集说明'),
      );
      await tester.pump();
      expect(links.map((uri) => uri.host), [
        'developers.google.com',
        'developers.google.com',
      ]);
      expect(links.map((uri) => uri.path), [
        '/ml-kit/terms',
        '/ml-kit/android-data-disclosure',
      ]);
      expect(links.first.queryParameters['hl'], en ? 'en' : 'zh-cn');
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(session.scanner.starts, 0);
      await tester.tap(find.text(en ? 'Open camera' : '打开相机'));
      await tester.pumpAndSettle();
      expect(find.byType(MobileScanner), findsOneWidget);
      expect(session.scanner.starts, 1);
    });
  }

  testWidgets('scanner preserves and copies multiline non-URL text exactly', (
    tester,
  ) async {
    const raw = '邀请码: A B\nkeep  both spaces\ncustom:thing';
    await tester.pumpWidget(
      app(
        ScanResultView(
          value: raw,
          onOpen: () {},
          onCopy: (value) async => copied = value,
          onContinue: () {},
          onClose: () {},
        ),
      ),
    );

    expect(find.text(raw), findsOneWidget);
    expect(find.text('打开网页'), findsNothing);
    await tester.tap(find.text('复制原文'));
    await tester.pump();
    expect(copied, raw);
  });

  testWidgets(
    'ScanPage takes a detected original through copy, rescan, and open',
    (tester) async {
      final session = await pushScanPage(tester);
      await tester.tap(find.text('打开相机'));
      await tester.pumpAndSettle();
      const first = '邀请码: A B\nkeep  both spaces';
      detect(scanner(tester), first);
      await tester.pump();
      expect(find.text(first), findsOneWidget);

      await tester.tap(find.text('复制原文'));
      await tester.pump();
      expect(copied, first);
      await tester.tap(find.text('继续扫码'));
      await tester.pump();

      const second = 'https://example.test/next';
      detect(scanner(tester), second);
      await tester.pump();
      await tester.tap(find.text('打开网页'));
      await tester.pumpAndSettle();
      expect(await session.result, second);
    },
  );

  testWidgets(
    'ScanPage close returns no navigation value after a second scan',
    (tester) async {
      final session = await pushScanPage(tester);
      await tester.tap(find.text('打开相机'));
      await tester.pumpAndSettle();
      detect(scanner(tester), 'plain invitation text');
      await tester.pump();
      await tester.tap(find.text('继续扫码'));
      await tester.pump();
      detect(scanner(tester), 'custom:other-scheme');
      await tester.pump();
      expect(find.text('打开网页'), findsNothing);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(await session.result, isNull);
    },
  );

  test('clipboard helper preserves the exact scanned original', () async {
    const raw = 'line one\n two spaces\ncustom:code';
    await copyExactText(raw);
    expect(copied, raw);
  });

  testWidgets('scanner exposes a deliberate browser action for HTTP URLs', (
    tester,
  ) async {
    var opened = false;
    await tester.pumpWidget(
      app(
        ScanResultView(
          value: 'https://example.test/invite',
          onOpen: () => opened = true,
          onCopy: (_) async {},
          onContinue: () {},
          onClose: () {},
        ),
      ),
    );

    await tester.tap(find.text('打开网页'));
    expect(opened, isTrue);
  });

  testWidgets('invite QR, visible URL, and copy use one exact source string', (
    tester,
  ) async {
    const address = 'http://192.0.2.40:19430/';
    await tester.pumpWidget(
      app(
        InviteAddressCard(
          address: address,
          onCopy: (value) async {
            copied = value;
          },
        ),
      ),
    );

    expect(find.text(address), findsOneWidget);
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.text('也可以将完整地址输入浏览器访问。'), findsOneWidget);
    await tester.tap(find.text('复制完整地址'));
    await tester.pump();
    expect(copied, address);

    copied = null;
    await tester.tap(find.text(address));
    await tester.pump();
    expect(copied, address);
  });
}

class _ScanSession {
  const _ScanSession(this.result, this.scanner);

  final Future<String?> result;
  final _FakeMobileScannerPlatform scanner;
}

class _FakeMobileScannerPlatform extends MobileScannerPlatform {
  final _captures = StreamController<BarcodeCapture?>.broadcast();
  int starts = 0;

  @override
  Stream<BarcodeCapture?> get barcodesStream => _captures.stream;

  @override
  Stream<TorchState> get torchStateStream =>
      Stream.value(TorchState.unavailable);

  @override
  Stream<double> get zoomScaleStateStream => Stream.value(1);

  @override
  Future<MobileScannerViewAttributes> start(StartOptions options) async {
    starts++;
    expect(options.autoZoom, false);
    return const MobileScannerViewAttributes(
      cameraDirection: CameraFacing.back,
      currentTorchMode: TorchState.unavailable,
      size: Size(200, 200),
      numberOfCameras: 1,
    );
  }

  @override
  Widget buildCameraView() => const SizedBox.square(dimension: 100);

  @override
  Future<void> dispose() => _captures.close();
}
