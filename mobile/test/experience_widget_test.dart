import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lanlet/main.dart';
import 'package:lanlet/preferences.dart';
import 'package:lanlet/network_nodes.dart';
import 'package:lanlet/pack_presence.dart';
import 'package:lanlet_core/lanlet_core.dart';
import 'package:material_ui/material_ui.dart';

Finder statusTooltip(String message) => find.byWidgetPredicate(
  (widget) => widget is Tooltip && widget.message == message,
);

void main() {
  late Directory directory;
  late PersonalDesktop personal;
  final calls = <MethodCall>[];
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('lanlet-experience-');
    final store = PackStore(Directory('${directory.path}/packs'));
    await store.install(File('../tests/fixtures/catalog/packs/gomoku.zip'));
    personal = PersonalDesktop(store);
    await personal.remember(nodeId: 'local', packId: 'gomoku', name: '局域网五子棋');
    final preloadConfiguration =
        jsonDecode(await File('assets/packs/preloads.json').readAsString())
            as Map<String, dynamic>;
    final processedPreloads = {
      for (final entry in preloadConfiguration['packs'] as List)
        (entry as Map<String, dynamic>)['id'] as String: true,
    };
    await File(
      '${directory.path}/preloads-v1.json',
    ).writeAsString(jsonEncode({'schema': 1, 'seen': processedPreloads}));
    await Preferences(
      language: 'zh',
      theme: 'light',
    ).save(File('${directory.path}/settings.json'));
    appearance.value = ('zh', 'light');
    calls.clear();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(platform, (call) async {
      calls.add(call);
      return null;
    });
    messenger.setMockMethodCallHandler(nsd, (_) async => null);
    messenger.setMockMethodCallHandler(
      const MethodChannel('lanlet/nsd/events'),
      (_) async => null,
    );
  });
  tearDown(() async {
    await directory.delete(recursive: true);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(platform, null);
    messenger.setMockMethodCallHandler(nsd, null);
    messenger.setMockMethodCallHandler(
      const MethodChannel('lanlet/nsd/events'),
      null,
    );
  });
  Future<void> start(
    WidgetTester tester, {
    double scale = 1,
    double height = 844,
    double width = 390,
    List<String>? networkAddresses,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(
      () => tester.pumpWidget(
        ValueListenableBuilder<(String, String)>(
          valueListenable: appearance,
          builder: (context, value, _) => MaterialApp(
            theme: lanletTheme(
              value.$2 == 'dark' ? Brightness.dark : Brightness.light,
            ),
            home: MediaQuery(
              data: MediaQueryData(
                size: Size(width, height),
                textScaler: TextScaler.linear(scale),
              ),
              child: Home(
                directory: directory,
                addressLoader: networkAddresses == null
                    ? null
                    : () async => networkAddresses,
              ),
            ),
          ),
        ),
      ),
    );
    final dynamic state = tester.state(find.byType(Home));
    addTearDown(() async {
      await tester.runAsync(() async {
        await state.host?.close();
        await state.networkNodes?.close();
      });
    });
    await tester.runAsync(() async {
      for (var i = 0; i < 200 && state.busy == true; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    await tester.pump();
    expect(state.busy, false, reason: state.error as String?);
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.runAsync(() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
  }

  Future<void> hold(WidgetTester tester, Finder finder) async {
    await tester.runAsync(() async {
      final gesture = await tester.startGesture(tester.getCenter(finder));
      await Future<void>.delayed(const Duration(milliseconds: 650));
      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> completeOperation(WidgetTester tester) async {
    final dynamic state = tester.state(find.byType(Home));
    await tester.runAsync(() async {
      for (var i = 0; i < 250 && state.busy == true; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(state.busy, false, reason: state.error as String?);
  }

  Future<void> selectPolicy(WidgetTester tester, String label) async {
    await tap(tester, find.byType(DropdownButton<String>));
    await tap(tester, find.text(label).last);
  }

  Future<void> stop(WidgetTester tester) async {
    final dynamic state = tester.state(find.byType(Home));
    await tester.runAsync(() async {
      await state.host?.close();
      await state.networkNodes?.close();
    });
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
  }

  testWidgets(
    'reference favorites use four columns and recents retain 65dp accessible rows',
    (tester) async {
      await tester.runAsync(() async {
        final store = PackStore(Directory('${directory.path}/packs'));
        for (final name in ['file-album', 'live-im', 'snake-solo']) {
          final pack = await store.install(File('../tests/fixtures/catalog/packs/$name.zip'));
          await personal.remember(
            nodeId: 'local',
            packId: pack.id,
            name: pack.name,
          );
        }
        for (final id in ['gomoku', 'file-album', 'live-im', 'snake-solo']) {
          await personal.pin('local:$id', true);
        }
        await personal.launched('local:gomoku');
      });
      await start(tester);
      final row = find.byKey(const ValueKey('app-row-local:gomoku')).first;
      final favorites = [
        'gomoku',
        'file-album',
        'live-im',
        'snake-solo',
      ].map((id) => find.byKey(ValueKey('favorite-local:$id'))).toList();
      final bounds = tester.getRect(row);
      expect(bounds.width, 390);
      expect(bounds.height, lessThanOrEqualTo(65));
      for (var i = 1; i < favorites.length; i++) {
        expect(
          tester.getRect(favorites[i]).top,
          tester.getRect(favorites.first).top,
        );
        expect(
          tester.getRect(favorites[i]).left,
          greaterThan(tester.getRect(favorites[i - 1]).right),
        );
      }
      expect(tester.widget<AppBar>(find.byType(AppBar)).toolbarHeight, isNull);
      expect(
        Theme.of(tester.element(find.byType(Home))).appBarTheme.toolbarHeight,
        54,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('main-navigation'))).height,
        59,
      );
      expect(find.byType(Card), findsNothing);
      expect(find.text('离线可用'), findsNothing);
      expect(statusTooltip('离线可用'), findsNWidgets(5));
      final more = find.descendant(of: row, matching: find.byType(IconButton));
      for (final button in more.evaluate()) {
        expect(
          tester.getSize(find.byWidget(button.widget)).width,
          greaterThanOrEqualTo(48),
        );
        expect(
          tester.getSize(find.byWidget(button.widget)).height,
          greaterThanOrEqualTo(48),
        );
      }
      final semantics = tester.ensureSemantics();
      try {
        await tester.pump();
        expect(find.bySemanticsLabel(RegExp('离线可用')), findsWidgets);
      } finally {
        semantics.dispose();
      }
      await tap(tester, row);
      await settle(tester);
      expect(calls.where((call) => call.method == 'openWeb'), hasLength(1));
      await tap(tester, find.text('本机').last);
      expect(find.text('打开'), findsNothing);
      expect(find.text('分享功能包文件'), findsNothing);
      expect(find.text('允许网络访问'), findsNothing);
      await tap(tester, find.byTooltip('应用选项').first);
      await tap(tester, find.text('允许网络访问'));
      await settle(tester);
      final dynamic state = tester.state(find.byType(Home));
      expect(state.published, contains('gomoku'));
      expect(tester.takeException(), isNull);
      await stop(tester);
    },
  );

  testWidgets(
    'reference home shows six recent rows, searchable sources, inline stars and saved ordering',
    (tester) async {
      await tester.runAsync(() async {
        for (var i = 0; i < 8; i++) {
          await personal.remember(
            nodeId: '$i' * 64,
            packId: 'app-$i',
            name: '工具 $i',
            nodeName: '工作室 $i',
          );
          await personal.launched('${'$i' * 64}:app-$i');
        }
        for (var i = 0; i < 4; i++) {
          await personal.pin('${'$i' * 64}:app-$i', true);
        }
      });
      await start(tester, width: 414, height: 920);
      Finder rows() => find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey<String> &&
            (widget.key as ValueKey<String>).value.startsWith('app-row-'),
      );
      expect(rows(), findsNWidgets(6));
      final last = find.byKey(
        const ValueKey(
          'app-row-2222222222222222222222222222222222222222222222222222222222222222:app-2',
        ),
      );
      expect(
        tester.getRect(last).bottom,
        lessThan(
          tester.getRect(find.byKey(const ValueKey('main-navigation'))).top,
        ),
      );
      final first = find.byKey(
        const ValueKey(
          'app-row-7777777777777777777777777777777777777777777777777777777777777777:app-7',
        ),
      );
      await tap(
        tester,
        find.descendant(of: first, matching: find.byTooltip('加入常用')),
      );
      expect(
        (await tester.runAsync(personal.snapshot))!['favorites'],
        contains(
          '7777777777777777777777777777777777777777777777777777777777777777:app-7',
        ),
      );
      expect(
        (await tester.runAsync(personal.snapshot))!['recents'],
        hasLength(8),
      );
      await tap(tester, find.text('更多'));
      expect(rows(), findsNWidgets(8));
      await tap(tester, find.byTooltip('搜索'));
      await tester.enterText(
        find.byKey(const ValueKey('home-search')),
        '工作室 7',
      );
      await tester.pump();
      expect(rows(), findsOneWidget);
      expect(find.text('工具 7'), findsNWidgets(2));
      await tap(tester, find.byTooltip('搜索'));
      await tap(tester, find.text('编辑'));
      await tap(
        tester,
        find.byKey(
          const ValueKey(
            'favorite-0000000000000000000000000000000000000000000000000000000000000000:app-0',
          ),
        ),
      );
      await tap(tester, find.text('向后移动'));
      await settle(tester);
      expect((await tester.runAsync(personal.snapshot))!['favorites'], [
        '1111111111111111111111111111111111111111111111111111111111111111:app-1',
        '0000000000000000000000000000000000000000000000000000000000000000:app-0',
        '2222222222222222222222222222222222222222222222222222222222222222:app-2',
        '3333333333333333333333333333333333333333333333333333333333333333:app-3',
        '7777777777777777777777777777777777777777777777777777777777777777:app-7',
      ]);
      expect(tester.takeException(), isNull);
      await stop(tester);
    },
  );

  for (final language in ['zh', 'en']) {
    for (final theme in ['light', 'dark']) {
      testWidgets(
        'anchored actions $language $theme stay in viewport and dismiss outside or back',
        (tester) async {
          await tester.runAsync(() async {
            await personal.pin('local:gomoku', true);
            await personal.launched('local:gomoku');
          });
          await start(tester, width: 360, height: 740, scale: 1.3);
          appearance.value = (language, theme);
          await tester.pump();
          String label(String zh, String en) => language == 'zh' ? zh : en;
          final favorite = find.byKey(const ValueKey('favorite-local:gomoku'));
          await hold(tester, favorite);
          await tester.pumpAndSettle();
          final menu = find.byType(PopupMenuItem<String>);
          expect(menu, findsWidgets);
          expect(find.byType(BottomSheet), findsNothing);
          expect(find.text(label('向前移动', 'Move earlier')), findsNothing);
          expect(
            find.text(label('从最近使用中移除', 'Remove from recents')),
            findsNothing,
          );
          expect(find.text(label('取消', 'Cancel')), findsNothing);
          final first = tester.getRect(menu.first);
          expect(first.top, closeTo(tester.getCenter(favorite).dy + 8, 2));
          expect(first.left, greaterThanOrEqualTo(8));
          expect(first.right, lessThanOrEqualTo(352));
          await tester.tapAt(const Offset(4, 40));
          await tester.pumpAndSettle();
          expect(menu, findsNothing);
          final recent = find.byKey(const ValueKey('app-row-local:gomoku'));
          final more = find.descendant(
            of: recent,
            matching: find.byTooltip(label('应用选项', 'App options')),
          );
          await tap(tester, more);
          expect(
            find.text(label('从最近使用中移除', 'Remove from recents')),
            findsOneWidget,
          );
          expect(tester.getRect(menu.first).top, greaterThanOrEqualTo(8));
          expect(tester.getRect(menu.last).bottom, lessThanOrEqualTo(732));
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(menu, findsNothing);
          await tap(tester, find.text(label('本机', 'This device')).last);
          final localMore = find.byTooltip(label('应用选项', 'App options'));
          final anchor = tester.getRect(localMore);
          await tap(tester, localMore);
          expect(
            find.text(label('从最近使用中移除', 'Remove from recents')),
            findsNothing,
          );
          expect(
            tester.widget<PopupMenuItem<String>>(menu.first).value,
            'share',
          );
          expect(tester.widget<PopupMenuItem<String>>(menu.last).value, 'open');
          expect(tester.getRect(menu.first).top, closeTo(anchor.top + 8, 2));
          expect(tester.getRect(menu.last).bottom, lessThanOrEqualTo(732));
          expect(tester.takeException(), isNull);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          await stop(tester);
        },
      );
    }
  }

  testWidgets(
    'device rows expose sharing mode and global pause instead of local availability',
    (tester) async {
      await start(tester);
      await tap(tester, find.text('本机').last);
      final row = find.byKey(const ValueKey('app-row-local:gomoku'));
      expect(find.descendant(of: row, matching: find.text('本机')), findsNothing);
      expect(statusTooltip('离线可用'), findsNothing);
      expect(find.text('不分享'), findsOneWidget);
      await tap(tester, find.byTooltip('应用选项'));
      await tap(tester, find.text('允许网络访问'));
      await settle(tester);
      expect(find.text('公开访问 · 已暂停'), findsOneWidget);
      await tap(tester, find.text('网络共享'));
      await settle(tester);
      expect(find.text('公开访问'), findsOneWidget);
      final dynamic state = tester.state(find.byType(Home));
      await tester.runAsync(
        () =>
            state.host.setAccess(
                  'gomoku',
                  PackAccess.password,
                  password: 'row-password',
                )
                as Future<void>,
      );
      state.updateUi(() {});
      await tester.pump();
      expect(find.text('密码访问'), findsOneWidget);
      await tap(tester, find.text('网络共享'));
      await settle(tester);
      expect(find.text('密码访问 · 已暂停'), findsOneWidget);
      final semantics = tester.ensureSemantics();
      try {
        await tester.pump();
        expect(
          find.bySemanticsLabel(RegExp('本机.*局域网五子棋', dotAll: true)),
          findsWidgets,
        );
        expect(
          find.bySemanticsLabel(RegExp('密码访问.*已暂停', dotAll: true)),
          findsWidgets,
        );
      } finally {
        semantics.dispose();
      }
      expect(tester.takeException(), isNull);
      await stop(tester);
    },
  );

  testWidgets(
    'local link action gates access, shares the correct pack URL and keeps file sharing separate',
    (tester) async {
      final interfaces = ['127.0.0.1', '::1', '0.0.0.0', '192.168.240.11'];
      await start(tester, networkAddresses: interfaces);
      await tap(tester, find.text('本机').last);
      final dynamic state = tester.state(find.byType(Home));
      final link = find.byTooltip('分享访问链接');
      expect(link, findsOneWidget);
      expect(find.text('分享链接'), findsOneWidget);
      expect(tester.getSize(link).width, greaterThanOrEqualTo(48));
      await tap(tester, link);
      expect(find.text('请先在本机页开启「网络共享」。'), findsOneWidget);
      expect(state.shared, isFalse);
      expect(state.published, isEmpty);
      expect(
        calls.where((c) => c.method == 'shareLink' || c.method == 'openWeb'),
        isEmpty,
      );
      await tap(tester, find.text('取消'));
      await tap(tester, find.byTooltip('应用选项'));
      final items = tester
          .widgetList<PopupMenuItem<String>>(find.byType(PopupMenuItem<String>))
          .toList();
      expect(items.first.value, 'share');
      expect(items.last.value, 'open');
      expect(find.text('取消'), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('分享访问链接'), findsNothing);
      await tap(tester, find.text('分享功能包文件'));
      await settle(tester);
      expect(calls.where((c) => c.method == 'shareFile'), hasLength(1));
      expect(state.shared, isFalse);
      await tap(tester, find.text('网络共享'));
      await settle(tester);
      await tap(tester, link);
      expect(find.text('此功能目前不分享，请先设置访问权限。'), findsOneWidget);
      expect(state.published, isEmpty);
      await tap(tester, find.text('取消'));
      expect(state.published, isEmpty);
      await tap(tester, link);
      await tap(tester, find.text('设置访问权限'));
      expect(
        tester
            .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
            .value,
        'private',
      );
      await selectPolicy(tester, '密码访问');
      await tester.enterText(find.byType(TextField), 'cancelled-password');
      await tap(tester, find.text('取消'));
      expect(state.published, isEmpty);
      expect(state.host.accessFor('gomoku'), PackAccess.public);
      expect(calls.where((c) => c.method == 'shareLink'), isEmpty);
      await tap(tester, link);
      await tap(tester, find.text('设置访问权限'));
      await selectPolicy(tester, '公开访问');
      await tap(tester, find.text('保存'));
      await completeOperation(tester);
      expect(state.published, contains('gomoku'));
      expect(calls.where((c) => c.method == 'shareLink'), isEmpty);
      await tap(tester, link);
      await settle(tester);
      Map sent() =>
          calls.lastWhere((c) => c.method == 'shareLink').arguments as Map;
      final publicUrl = Uri.parse(sent()['url'] as String);
      expect(publicUrl.scheme, 'http');
      expect(publicUrl.host, '192.168.240.11');
      expect(publicUrl.port, state.host.localUrl('gomoku').port);
      expect(find.text('复制链接'), findsOneWidget);
      expect(find.byType(SelectableText), findsOneWidget);
      expect(calls.where((c) => c.method == 'openWeb'), isEmpty);
      await tap(tester, find.text('完成'));
      await tester.runAsync(
        () => state.host.setAccess('gomoku', PackAccess.closed) as Future<void>,
      );
      state.updateUi(() {});
      await tester.pump();
      await tap(tester, link);
      expect(find.text('此功能的访客访问已关闭，请先设置访问权限。'), findsOneWidget);
      expect(calls.where((c) => c.method == 'shareLink'), hasLength(1));
      await tap(tester, find.text('取消'));
      await tap(tester, find.byTooltip('应用选项'));
      await tap(tester, find.text('访问权限与密码'));
      await selectPolicy(tester, '不分享');
      await tap(tester, find.text('保存'));
      await completeOperation(tester);
      expect(state.published, isEmpty);
      await tap(tester, link);
      await tap(tester, find.text('设置访问权限'));
      await selectPolicy(tester, '密码访问');
      await tester.enterText(find.byType(TextField), 'not-in-link');
      await tap(tester, find.text('保存'));
      await completeOperation(tester);
      expect(state.published, contains('gomoku'));
      expect(state.host.accessFor('gomoku'), PackAccess.password);
      expect(calls.where((c) => c.method == 'shareLink'), hasLength(1));
      await tap(tester, link);
      await settle(tester);
      final secureUrl = Uri.parse(sent()['url'] as String);
      expect(secureUrl.scheme, 'https');
      expect(secureUrl.host, '192.168.240.11');
      expect(secureUrl.port, state.host.secureUrl('gomoku').port);
      expect(secureUrl.userInfo, isEmpty);
      expect(secureUrl.query, isEmpty);
      expect(secureUrl.fragment, isEmpty);
      expect(secureUrl.toString(), isNot(contains('not-in-link')));
      expect(find.text('访问需要密码，链接不包含密码。'), findsOneWidget);
      await tap(tester, find.text('完成'));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(platform, (call) async {
            calls.add(call);
            if (call.method == 'shareLink') {
              throw PlatformException(code: 'UNAVAILABLE');
            }
            return null;
          });
      await tap(tester, link);
      expect(find.text('复制链接'), findsOneWidget);
      expect(find.byType(SelectableText), findsOneWidget);
      expect(state.error, isNull);
      await tap(tester, find.text('完成'));
      interfaces
        ..clear()
        ..addAll(['127.0.0.1', '::1', '8.8.8.8']);
      await tap(tester, link);
      expect(find.text('未找到局域网地址，请连接 Wi-Fi 或开启热点后重试。'), findsOneWidget);
      expect(calls.where((c) => c.method == 'shareLink'), hasLength(3));
      expect(calls.where((c) => c.method == 'openWeb'), isEmpty);
      await tap(tester, find.text('取消'));
      expect(tester.takeException(), isNull);
      await stop(tester);
    },
  );

  testWidgets(
    'private permission settings retain existing password on cancel and blank save',
    (tester) async {
      await start(tester, networkAddresses: ['192.168.240.11']);
      await tap(tester, find.text('本机').last);
      await tap(tester, find.text('网络共享'));
      await settle(tester);
      final dynamic state = tester.state(find.byType(Home));
      await tester.runAsync(
        () =>
            state.host.setAccess(
                  'gomoku',
                  PackAccess.password,
                  password: 'retained-password',
                )
                as Future<void>,
      );
      final policyFile = File('${directory.path}/packs/pack-access.json');
      final original = await tester.runAsync(policyFile.readAsString);
      final link = find.byTooltip('分享访问链接');
      await tap(tester, link);
      await tap(tester, find.text('设置访问权限'));
      expect(state.published, isEmpty);
      await selectPolicy(tester, '公开访问');
      await tap(tester, find.text('取消'));
      expect(state.published, isEmpty);
      expect(state.host.accessFor('gomoku'), PackAccess.password);
      expect(await tester.runAsync(policyFile.readAsString), original);
      await tap(tester, link);
      await tap(tester, find.text('设置访问权限'));
      await selectPolicy(tester, '密码访问');
      expect(find.text('新密码（留空保留）'), findsOneWidget);
      await tap(tester, find.text('保存'));
      await completeOperation(tester);
      expect(state.published, contains('gomoku'));
      expect(state.host.accessFor('gomoku'), PackAccess.password);
      expect(await tester.runAsync(policyFile.readAsString), original);
      expect(calls.where((c) => c.method == 'shareLink'), isEmpty);
      await tap(tester, link);
      await settle(tester);
      expect(
        Uri.parse(
          (calls.lastWhere((c) => c.method == 'shareLink').arguments
                  as Map)['url']
              as String,
        ).scheme,
        'https',
      );
      await tap(tester, find.text('完成'));
      await tap(tester, find.byTooltip('应用选项'));
      await tap(tester, find.text('访问权限与密码'));
      await selectPolicy(tester, '不分享');
      await tap(tester, find.text('保存'));
      await completeOperation(tester);
      expect(state.published, isEmpty);
      expect(state.host.accessFor('gomoku'), PackAccess.password);
      expect(await tester.runAsync(policyFile.readAsString), original);
      expect(tester.takeException(), isNull);
      await stop(tester);
    },
  );

  testWidgets('tabs start at top and preserve independent scroll positions', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final store = PackStore(Directory('${directory.path}/packs'));
      for (final name in ['file-album', 'live-im', 'snake-solo']) {
        await store.install(File('../tests/fixtures/catalog/packs/$name.zip'));
      }
    });
    await start(tester, height: 320);
    ScrollPosition position() => tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(Home),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    expect(position().pixels, 0);
    await tap(tester, find.text('本机').last);
    position().jumpTo(50);
    await tester.pump();
    await tap(tester, find.text('设置').last);
    expect(position().pixels, 0);
    position().jumpTo(30);
    await tester.pump();
    await tap(tester, find.text('首页').last);
    expect(position().pixels, 0);
    position().jumpTo(40);
    await tester.pump();
    await tap(tester, find.text('本机').last);
    expect(position().pixels, 50);
    await tap(tester, find.text('设置').last);
    expect(position().pixels, 30);
    await tap(tester, find.text('首页').last);
    expect(position().pixels, 40);
    expect(tester.takeException(), isNull);
    await stop(tester);
  });

  testWidgets(
    'custom manifest artwork wins over fallback in home and device rows',
    (tester) async {
      final installed = await tester.runAsync(
        () => PackStore(
          Directory('${directory.path}/packs'),
        ).install(File('../core/test/fixtures/manifest-icon.lanlet')),
      );
      await tester.runAsync(() async {
        await personal.remember(
          nodeId: 'local',
          packId: installed!.id,
          name: installed.name,
        );
        await personal.pin('local:custom.artwork', true);
      });
      await start(tester);
      final dynamic state = tester.state(find.byType(Home));
      PackIcon? decoded;
      state.iconResolver.resolve(installed!).then((PackIcon? icon) {
        decoded = icon;
      });
      for (var i = 0; i < 100 && decoded == null; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(decoded, isNotNull);
      await tester.pump();
      Finder custom() => find.byWidgetPredicate(
        (widget) => widget is PackGlyph && widget.id == 'custom.artwork',
      );
      Image image() => tester.widget<Image>(
        find.descendant(of: custom(), matching: find.byType(Image)),
      );
      expect(image().image, isA<MemoryImage>());
      expect((image().image as MemoryImage).bytes, decoded!.bytes);
      await tap(tester, find.text('本机').last);
      await tester.pump();
      expect(image().image, isA<MemoryImage>());
      expect(tester.takeException(), isNull);
      await stop(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: PackGlyph(id: 'gomoku', artwork: Future.value(decoded)),
        ),
      );
      await tester.pump();
      expect(
        tester.widget<Image>(find.byType(Image)).image,
        isA<MemoryImage>(),
      );
    },
  );

  testWidgets(
    'local device display nickname edits and resets independently of sharing name',
    (tester) async {
      await tester.runAsync(() => personal.pin('local:gomoku', true));
      await start(tester);
      final dynamic state = tester.state(find.byType(Home));
      final String sharedName = state.host.nodeName;
      await hold(tester, find.byKey(const ValueKey('favorite-local:gomoku')));
      await settle(tester);
      await tap(tester, find.text('修改设备别名'));
      await tester.enterText(find.byType(TextField), '阅读平板');
      await tap(tester, find.text('保存'));
      await completeOperation(tester);
      expect(find.text('@阅读平板'), findsOneWidget);
      expect(state.host.nodeName, sharedName);
      await tap(tester, find.text('局域网五子棋'));
      await settle(tester);
      expect(find.text('@阅读平板'), findsNWidgets(2));
      expect(
        (await tester.runAsync(personal.snapshot))!['nodeAliases'],
        containsPair('local', '阅读平板'),
      );
      await tap(tester, find.byTooltip('应用选项').last);
      await tap(tester, find.text('修改设备别名'));
      await tester.enterText(find.byType(TextField), '');
      await tap(tester, find.text('保存'));
      await completeOperation(tester);
      expect(find.text('@阅读平板'), findsNothing);
      expect(
        (await tester.runAsync(personal.snapshot))!['nodeAliases'],
        isNot(contains('local')),
      );
      expect(state.host.nodeName, sharedName);
      await stop(tester);
    },
  );

  testWidgets(
    'persistent startup conflict exposes retry and reuses loaded data on recovery',
    (tester) async {
      final blocker = await tester.runAsync(
        () => HttpServer.bind(InternetAddress.loopbackIPv4, 19430),
      );
      addTearDown(() async {
        await blocker?.close(force: true);
      });
      await tester.runAsync(() => personal.pin('local:gomoku', true));
      await start(tester);
      final dynamic state = tester.state(find.byType(Home));
      final existingStore = state.store, existingNodes = state.networkNodes;
      expect(state.host, isNull);
      expect(state.networkTimer, isNull);
      expect(find.byType(MaterialBanner), findsNothing);
      await tap(tester, find.text('本机').last);
      expect(find.text('重试'), findsOneWidget);
      expect(find.textContaining('本机服务尚未启动'), findsOneWidget);
      expect(find.text('局域网五子棋'), findsOneWidget);
      final before = calls.where((call) => call.method == 'hosting').length;
      await tester.runAsync(() => blocker!.close(force: true));
      final retry = tester.widget<TextButton>(
        find.ancestor(of: find.text('重试'), matching: find.byType(TextButton)),
      );
      await tester.runAsync(() async {
        retry.onPressed!();
        retry.onPressed!(); // A double tap shares one initialization.
        for (var i = 0; i < 100 && state.busy == true; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pump();
      expect(state.host, isNotNull);
      expect(identical(state.store, existingStore), isTrue);
      expect(identical(state.networkNodes, existingNodes), isTrue);
      expect(state.networkTimer.isActive, isTrue);
      expect(
        calls.where((call) => call.method == 'hosting').length - before,
        1,
      );
      expect(find.text('重试'), findsNothing);
      expect((await tester.runAsync(personal.snapshot))!['favorites'], [
        'local:gomoku',
      ]);
      expect(tester.takeException(), isNull);
      await stop(tester);
    },
  );

  testWidgets(
    'real local app favorite, alias, direct launch and file sending',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await start(tester);
      expect(find.text('暂无访问记录'), findsOneWidget);
      expect(find.text('局域网五子棋'), findsNothing);
      expect((await tester.runAsync(personal.snapshot))!['recents'], isEmpty);
      await tap(tester, find.byTooltip('添加常用'));
      await tap(tester, find.text('局域网五子棋'));
      await settle(tester);
      expect((await tester.runAsync(personal.snapshot))!['favorites'], [
        'local:gomoku',
      ]);
      await hold(tester, find.byKey(const ValueKey('favorite-local:gomoku')));
      await settle(tester);
      await tap(tester, find.text('修改应用别名'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.enterText(find.byType(TextField), '我的棋盘');
      await tap(tester, find.text('保存'));
      await completeOperation(tester);
      expect(find.text('我的棋盘'), findsOneWidget);
      await tap(tester, find.text('我的棋盘'));
      await settle(tester);
      final dynamic current = tester.state(find.byType(Home));
      expect(current.error, isNull, reason: 'Opening failed');
      expect(current.busy, false, reason: 'Opening stayed busy');
      final opened =
          calls.where((c) => c.method == 'openWeb').single.arguments as Map;
      expect(opened['packId'], 'gomoku');
      expect(opened['nodeId'], 'local');
      expect(opened['favorite'], true);
      expect((await tester.runAsync(personal.snapshot))!['recents'], [
        containsPair('key', 'local:gomoku'),
      ]);
      await tap(tester, find.text('本机').last);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('我的棋盘'), findsOneWidget);
      await tap(tester, find.byTooltip('应用选项').first);
      await tap(tester, find.text('分享功能包文件'));
      await settle(tester);
      expect(calls.where((c) => c.method == 'shareFile'), hasLength(1));
      expect(tester.takeException(), isNull);
      await stop(tester);
    },
  );
  for (final locale in ['zh', 'en']) {
    testWidgets('settings opens the offline scanner privacy notice ($locale)', (
      tester,
    ) async {
      await tester.runAsync(
        () => Preferences(
          language: locale,
          theme: 'light',
        ).save(File('${directory.path}/settings.json')),
      );
      await start(tester);
      final en = locale == 'en';
      await tap(tester, find.text(en ? 'Settings' : '设置').last);
      await tap(tester, find.text(en ? 'Scanner privacy' : '扫码隐私'));
      expect(
        find.textContaining(en ? 'usage and performance metrics' : '使用情况和性能指标'),
        findsOneWidget,
      );
      expect(
        find.textContaining(en ? 'per-installation identifier' : '每次安装的标识符'),
        findsOneWidget,
      );
      expect(calls.where((call) => call.method == 'openWeb'), isEmpty);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await stop(tester);
    });
  }
  testWidgets('large English layout keeps all four routes usable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(
      () => Preferences(
        language: 'en',
        theme: 'dark',
      ).save(File('${directory.path}/settings.json')),
    );
    await tester.runAsync(() => personal.pin('local:gomoku', true));
    await tester.runAsync(() async {
      await personal.aliasPack(
        'local:gomoku',
        '棋盘 Board · 一起玩 Long application name',
      );
      await personal.aliasNode('local', '工作室 Studio · Long device name');
    });
    await start(tester, scale: 1.6);
    expect(
      Theme.of(tester.element(find.byType(Home))).brightness,
      Brightness.dark,
    );
    for (final label in ['Discover', 'This device', 'Settings', 'Home']) {
      await tap(tester, find.text(label).last);
      await settle(tester);
      expect(tester.takeException(), isNull, reason: label);
    }
    await tap(tester, find.text('Edit'));
    expect(tester.takeException(), isNull);
    await tap(tester, find.text('Done'));
    await tap(tester, find.text('Settings').last);
    await tap(tester, find.text('Appearance'));
    await tap(tester, find.text('Light'));
    await settle(tester);
    expect(
      Theme.of(tester.element(find.byType(Home))).brightness,
      Brightness.light,
    );
    expect(tester.takeException(), isNull);
    await stop(tester);
  });
  testWidgets('corrupt favorites preserve file and allow local launch', (
    tester,
  ) async {
    final file = File('${directory.path}/packs/personal-desktop.json');
    await tester.runAsync(() => file.writeAsString('{broken'));
    await start(tester);
    await tap(tester, find.text('本机').last);
    await tester.pump(const Duration(milliseconds: 400));
    await tap(tester, find.text('局域网五子棋'));
    await settle(tester);
    final dynamic current = tester.state(find.byType(Home));
    expect(current.error, contains('常用记录无法读取'));
    expect(current.busy, false);
    expect(
      calls.where((c) => c.method == 'openWeb'),
      hasLength(1),
      reason: calls.toString(),
    );
    expect(await tester.runAsync(file.readAsString), '{broken');
    await stop(tester);
  });
  testWidgets(
    'remote favorite launches directly; password cancel creates no recent; closed pack stays unavailable',
    (tester) async {
      final id = 'a' * 64;
      final catalog = <String, dynamic>{
        'nodeId': id,
        'name': '工作室',
        'address': 'http://192.0.2.1:19430/',
        'packs': [
          <String, dynamic>{
            'id': 'remote',
            'name': '远端应用',
            'version': '1.0.0',
            'securePort': 12345,
            'access': 'public',
          },
        ],
      };
      final network = _CatalogNodes(
        File('${directory.path}/network-nodes-v1.json'),
        catalog,
      );
      await tester.runAsync(
        () => network.remember({
          ...catalog,
          'address': '${catalog['address']}?#',
        }),
      );
      await start(tester);
      final restored = (await tester.runAsync(personal.snapshot))!;
      expect(
        (restored['entries'] as Map)['$id:remote']['address'],
        catalog['address'],
      );
      expect(restored['recents'], isEmpty);
      await tester.runAsync(() => personal.pin('$id:remote', true));
      final updated = (await tester.runAsync(personal.snapshot))!;
      final dynamic state = tester.state(find.byType(Home));
      state.updateUi(() {
        state.desktop = updated;
      });
      state.networkNodes = network;
      await tap(tester, find.text('发现').last);
      expect(find.text('工作室'), findsOneWidget);
      expect(find.text('已保存的节点'), findsOneWidget);
      await tap(tester, find.text('工作室'));
      expect(find.byKey(ValueKey('app-row-$id:remote')), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey('discover-search')),
        '远端',
      );
      await tester.pump();
      expect(find.byKey(ValueKey('app-row-$id:remote')), findsOneWidget);
      final remoteRow = find.byKey(ValueKey('app-row-$id:remote'));
      expect(
        find.descendant(of: remoteRow, matching: find.text('工作室')),
        findsNothing,
      );
      final semantics = tester.ensureSemantics();
      try {
        await tester.pump();
        expect(
          find.bySemanticsLabel(RegExp('工作室.*远端应用', dotAll: true)),
          findsWidgets,
        );
      } finally {
        semantics.dispose();
      }
      await tap(tester, find.text('首页').last);
      await tap(tester, find.text('远端应用'));
      await settle(tester);
      expect(network.inspections, 1);
      expect(network.expected, id);
      expect(find.byType(AlertDialog), findsNothing);
      expect(calls.where((c) => c.method == 'openWeb'), hasLength(1));
      expect((await tester.runAsync(personal.snapshot))!['recents'], [
        containsPair('key', '$id:remote'),
      ]);
      await tester.runAsync(() => personal.removeRecent('$id:remote'));
      (catalog['packs'] as List).first['access'] = 'password';
      calls.clear();
      await tap(tester, find.text('远端应用').first);
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      await tap(tester, find.text('取消'));
      await settle(tester);
      expect(calls.where((c) => c.method == 'openWeb'), isEmpty);
      expect((await tester.runAsync(personal.snapshot))!['recents'], isEmpty);
      (catalog['packs'] as List).first['access'] = 'closed';
      await tap(tester, find.text('发现').last);
      await tap(tester, find.text('首页').last);
      await settle(tester);
      await tester.pump();
      expect(find.text('暂未开放'), findsNothing);
      expect(statusTooltip('暂未开放'), findsOneWidget);
      expect(find.byIcon(Icons.do_not_disturb_on_outlined), findsOneWidget);
      (catalog['packs'] as List).first['access'] = 'public';
      state.updateUi(() {
        state.packPresence.invalidate();
      });
      await tester.pump();
      expect(find.text('待确认'), findsNothing);
      expect(statusTooltip('待确认'), findsOneWidget);
      expect(find.byIcon(Icons.help_outline), findsOneWidget);
      await stop(tester);
    },
  );
}

class _CatalogNodes extends NetworkNodes {
  _CatalogNodes(super.file, this.catalog);
  final Map<String, dynamic> catalog;
  int inspections = 0;
  String? expected;
  @override
  Future<Map<String, dynamic>> inspect(
    Uri address, {
    String? expectedId,
    Duration? timeout,
  }) async {
    inspections++;
    expected = expectedId;
    return catalog;
  }

  bool reachable = true;
  @override
  Future<PackPresence> probePack(PackProbeTarget target) async => !reachable
      ? PackPresence.unreachable
      : switch (target.pack['access']) {
          'password' => PackPresence.locked,
          'closed' => PackPresence.closed,
          _ => PackPresence.available,
        };
  @override
  Future<Uri> open(
    Map<String, dynamic> node,
    Map<String, dynamic> pack,
    String? password, {
    Future<void> Function(int status)? onRevoked,
  }) async => Uri.parse('http://127.0.0.1:43001/');
}
