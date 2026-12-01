import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:lanlet_core/lanlet_core.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'hosting.dart';
import 'failures.dart';
import 'discovery_session.dart';
import 'pack_import.dart';
import 'pack_presence.dart';
import 'preferences.dart';
import 'preloads.dart';
import 'network_nodes.dart';
import 'visit_routing.dart';

part 'experience.dart';
part 'scan_privacy.dart';

final appearance = ValueNotifier<(String, String)>(('system', 'system'));
bool get english =>
    appearance.value.$1 == 'en' ||
    (appearance.value.$1 == 'system' &&
        WidgetsBinding.instance.platformDispatcher.locale.languageCode != 'zh');
String tr(String zh, String en) => english ? en : zh;

const platform = MethodChannel('lanlet/platform');
const nsd = MethodChannel('lanlet/nsd');
String get networkConnectionHelp => tr(
  '无法连接？当前 Wi-Fi 可能禁止设备互访。可连接同一个手机热点后重试。',
  'Cannot connect? This Wi-Fi may block device-to-device traffic. Try connecting both devices to the same hotspot.',
);

List<String> sortInviteAddresses(
  Iterable<({String interfaceName, String address})> candidates,
) {
  int priority(String name) {
    final lower = name.toLowerCase();
    if (lower.contains('wlan') ||
        lower.contains('wifi') ||
        lower.contains('hotspot') ||
        lower.contains('softap') ||
        lower == 'ap0') {
      return 0;
    }
    if (lower.startsWith('eth') || lower.startsWith('en')) return 1;
    if (lower.contains('rmnet') ||
        lower.contains('wwan') ||
        lower.contains('cell') ||
        lower.contains('ccmni') ||
        lower.contains('pdp')) {
      return 3;
    }
    return 2;
  }

  final sorted = candidates.toList()
    ..sort((a, b) {
      final byPriority = priority(
        a.interfaceName,
      ).compareTo(priority(b.interfaceName));
      if (byPriority != 0) return byPriority;
      final byInterface = a.interfaceName.compareTo(b.interfaceName);
      if (byInterface != 0) return byInterface;
      return a.address.compareTo(b.address);
    });
  return sorted.map((candidate) => candidate.address).toList();
}

Uri? visitAddress(String value) {
  final text = value.trim();
  final uri = Uri.tryParse(text.contains('://') ? text : 'http://$text');
  if (uri == null ||
      !['http', 'https'].contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.port < 1 ||
      uri.port > 65535) {
    return null;
  }
  return uri;
}

/// Accepts only an explicit Web URL from a scanned QR value.
///
/// Manual entry intentionally accepts a bare LAN address through
/// [visitAddress], while a scanner must not turn arbitrary text into a URL.
Uri? scannedWebAddress(String value) {
  final uri = Uri.tryParse(value.trim());
  if (uri == null || !['http', 'https'].contains(uri.scheme)) return null;
  return visitAddress(uri.toString());
}

String inviteAddress(String address, int port) => 'http://$address:$port/';

Future<void> copyExactText(String value) =>
    Clipboard.setData(ClipboardData(text: value));

Future<void> _openWebWindow(
  BuildContext context,
  Uri uri,
  String title, {
  String? nodeId,
  String? packId,
  bool favorite = false,
}) => platform.invokeMethod<void>('openWeb', {
  'url': uri.toString(),
  'title': title,
  'nodeId': nodeId,
  'packId': packId,
  'favorite': favorite,
  'dark': Theme.of(context).brightness == Brightness.dark,
  'english': english,
});

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const LanletApp());
}

class LanletApp extends StatelessWidget {
  const LanletApp({super.key});
  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<(String, String)>(
        valueListenable: appearance,
        builder: (context, value, _) => MaterialApp(
          title: 'Lanlet',
          debugShowCheckedModeBanner: false,
          locale: value.$1 == 'system' ? null : Locale(value.$1),
          supportedLocales: const [Locale('en'), Locale('zh')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: lanletTheme(Brightness.light),
          darkTheme: lanletTheme(Brightness.dark),
          themeMode: value.$2 == 'dark'
              ? ThemeMode.dark
              : value.$2 == 'light'
              ? ThemeMode.light
              : ThemeMode.system,
          home: const Home(),
        ),
      );
}

class Home extends StatefulWidget {
  const Home({super.key, this.directory, this.addressLoader});
  final Directory? directory;
  final Future<List<String>> Function()? addressLoader;
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with WidgetsBindingObserver {
  void updateUi(VoidCallback action) => setState(action);
  PackStore? store;
  PersonalDesktop? personal;
  final iconResolver = PackIconResolver();
  Map<String, dynamic> desktop = {};
  final packPresence = PackPresenceCache();
  bool editingFavorites = false, searchingHome = false, showAllRecent = false;
  String homeQuery = '', discoverQuery = '';
  final expandedNodes = <String>{}, collapsedNodes = <String>{};
  int? errorTab = 0;
  final deviceScrollController = ScrollController();
  LanletHost? host;
  File? settings;
  NetworkNodes? networkNodes;
  String? communityUrl;
  List<InstalledPack> packs = [];
  Set<String> published = {};
  bool shared = false, shareApk = false, busy = true;
  int tab = 0;
  bool appForeground = true;
  List<String> addresses = [];
  final nearby = <String, Map<String, dynamic>>{};
  StreamSubscription<dynamic>? discovery;
  late final DiscoverySession discoverySession;
  Timer? networkTimer;
  Future<void>? initialization;
  bool dataReady = false;
  String? pendingFirstLaunch;
  String? error;
  bool drainingPacks = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    appForeground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    discoverySession = DiscoverySession(
      start: startNearbyDiscovery,
      stop: stopNearbyDiscovery,
    );
    platform.setMethodCallHandler((call) async {
      if (call.method == 'packsAvailable') unawaited(drainPacks());
      if (call.method == 'toggleFavorite') {
        final args = Map<String, dynamic>.from(call.arguments as Map);
        final key = PersonalDesktop.key(
          args['nodeId'] as String,
          args['packId'] as String,
        );
        final value = !favorites.contains(key);
        await personal!.pin(key, value);
        await refreshPersonal();
        return value;
      }
    });
    unawaited(run(initialize));
  }

  Future<void> initialize() {
    if (initialization != null) return initialization!;
    initialization = initializeOnce().whenComplete(() => initialization = null);
    return initialization!;
  }

  Future<void> initializeOnce() async {
    networkTimer?.cancel();
    networkTimer = null;
    if (!dataReady) {
      final dir = widget.directory ?? await getApplicationSupportDirectory();
      if (!mounted) return;
      store ??= PackStore(Directory('${dir.path}/packs'));
      settings ??= File('${dir.path}/settings.json');
      final saved = await Preferences.load(settings!);
      if (!mounted) return;
      appearance.value = (saved.language, saved.theme);
      personal ??= PersonalDesktop(store!);
      published = saved.published;
      shareApk = saved.shareApk;
      communityUrl = saved.communityUrl;
      networkNodes ??= NetworkNodes(File('${dir.path}/network-nodes-v1.json'));
      await networkNodes!.load();
      if (!mounted) return;
      for (final node in networkNodes!.nodes.values) {
        await personalOperation(() => rememberNode(node));
      }
      if (networkNodes!.recovered) error = '访问历史无法读取，已恢复空历史；本机应用仍保留。';
      if (saved.recovered) error = '偏好文件无法读取，已恢复安全默认设置；已有应用仍保留。';
      if (!mounted) return;
      pendingFirstLaunch ??= await Preloads(store!, dir).apply();
      if (!mounted) return;
      dataReady = true;
    }
    if (!mounted) return;
    packs = await store!.list();
    await rememberLocalPacks();
    await refreshPersonal();
    if (!mounted) return;
    await restartHost(retryInitialBind: true);
    if (!mounted) return;
    if (pendingFirstLaunch != null) {
      final found = packs.where((pack) => pack.id == pendingFirstLaunch);
      if (found.isNotEmpty) await openLocal(found.first);
      pendingFirstLaunch = null;
    }
    await refreshAddresses();
    if (!mounted) return;
    unawaited(refreshPackPresence());
    networkTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) => unawaited(() async {
        await refreshAddresses();
        if (mounted && appForeground) setState(() {});
        await refreshPackPresence();
      }()),
    );
  }

  Future<void> startNearbyDiscovery(int id) async {
    nearby.clear();

    await discovery?.cancel();
    discovery = const EventChannel('lanlet/nsd/events').receiveBroadcastStream().listen(
      (event) {
        final entry = Map<String, dynamic>.from(event as Map);
        if (entry['scanId'] != id || !mounted) return;
        setState(() {
          if (entry['event'] == 'found') {
            nearby[entry['name'] as String] = entry;
            unawaited(cacheNearbyNode(entry));
          }
          if (entry['event'] == 'lost') {
            final removed = nearby.remove(entry['name']);
            if (removed?['nodeId'] is String) {
              packPresence.invalidateNode(removed!['nodeId'] as String);
            }
          }
          if (entry['event'] == 'error' && entry['fatal'] == true) {
            errorTab = 1;
            error = tr(
              '附近发现暂不可用，可稍后重试或输入地址。',
              'Nearby discovery is unavailable. Retry later or enter an address.',
            );
          }
        });
      },
      onError: (Object e) {
        if (mounted) {
          setState(() {
            errorTab = 1;
            error = tr(
              '附近发现不可用，可扫码或输入地址。',
              'Nearby discovery is unavailable. Scan a code or enter an address.',
            );
          });
        }
      },
    );
    try {
      await nsd.invokeMethod<void>('startDiscovery', {'scanId': id});
    } catch (_) {
      await discovery?.cancel();
      discovery = null;
      rethrow;
    }
  }

  Future<void> stopNearbyDiscovery(int id) async {
    try {
      await nsd.invokeMethod<void>('stopDiscovery', {'scanId': id});
    } finally {
      await discovery?.cancel();
      discovery = null;
      nearby.clear();

      if (mounted) setState(() {});
    }
  }

  Future<void> syncNearbyDiscovery() => discoverySession.setWanted(
    wantsNearbyDiscovery(tab: tab, foreground: appForeground),
  );

  Future<void> syncNearbyDiscoveryWithFeedback() async {
    try {
      await syncNearbyDiscovery();
    } catch (e) {
      if (mounted) {
        setState(() {
          error = failureMessage(e, english: english);
          errorTab = 1;
        });
      }
    }
  }

  Future<void> run(Future<void> Function() action) async {
    final operationTab = tab;
    if (mounted) {
      setState(() {
        busy = true;
        error = null;
      });
    }
    try {
      await action();
    } catch (e) {
      if (mounted) {
        setState(() {
          error = failureMessage(e, english: english);
          errorTab = operationTab;
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
        unawaited(drainPacks());
      }
    }
  }

  Future<void> save() => Preferences(
    published: published,
    shareApk: shareApk,
    communityUrl: communityUrl,
    language: appearance.value.$1,
    theme: appearance.value.$2,
  ).save(settings!);
  Future<void> restartHost({bool retryInitialBind = false}) async {
    final previous = host;
    host = null;
    try {
      final result = await replaceHost(
        store: store!,
        retryInitialBind: retryInitialBind,
        shouldContinue: () => mounted,
        previous: previous,
        shared: shared,
        published: published,
        apk: () async => shared && shareApk
            ? File((await platform.invokeMethod<String>('apk'))!)
            : null,
        stopAdvertising: () => nsd.invokeMethod<void>('stopAdvertising'),
        advertise: (running) => nsd.invokeMethod<void>('advertise', {
          'port': running.port,
          'nodeId': running.nodeId,
          'nodeName': running.nodeName,
          'securePort': running.securePort,
        }),
        setHosting: (enabled) =>
            platform.invokeMethod<void>('hosting', {'enabled': enabled}),
      );
      if (!mounted) {
        await result.host.close();
        return;
      }
      host = result.host;
      shared = host!.shared;
      await save();
      if (result.error != null) throw result.error!;
    } catch (error, stack) {
      debugPrint(
        'Lanlet local Host startup failed: ${localHostDiagnostic(error)}',
      );
      debugPrintStack(stackTrace: stack, maxFrames: 12);
      shared = false;
      rethrow;
    }
  }

  Future<void> refreshAddresses({bool restartDiscovery = true}) async {
    if (!mounted) return;
    try {
      final List<String> next;
      if (widget.addressLoader != null) {
        next = await widget.addressLoader!();
      } else {
        final interfaces = await NetworkInterface.list(
          type: InternetAddressType.IPv4,
        );
        if (!mounted) return;
        next = sortInviteAddresses(
          interfaces.expand(
            (interface) => interface.addresses
                .where((address) => !address.address.startsWith('127.'))
                .map(
                  (address) =>
                      (interfaceName: interface.name, address: address.address),
                ),
          ),
        );
      }
      if (!mounted) return;
      if (next.join() != addresses.join()) {
        if (mounted) {
          setState(() {
            addresses = next;
            nearby.clear();
            packPresence.invalidate();
          });
        }
        if (shared && host != null && !busy) {
          await nsd.invokeMethod<void>('stopAdvertising');
          await nsd.invokeMethod<void>('advertise', {
            'port': host!.port,
            'nodeId': host!.nodeId,
            'nodeName': host!.nodeName,
            'securePort': host!.securePort,
          });
        }
        if (restartDiscovery) await discoverySession.restartIfWanted();
      }
    } catch (_) {
      /* A temporary interface transition is retried next tick. */
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    appForeground = state == AppLifecycleState.resumed;
    if (state == AppLifecycleState.resumed) {
      unawaited(() async {
        await refreshAddresses();
        await syncNearbyDiscoveryWithFeedback();
        await refreshPackPresence();
      }());
      unawaited(drainPacks());
    } else {
      packPresence.pause();
      unawaited(syncNearbyDiscoveryWithFeedback());
    }
  }

  Future<void> open(
    Uri uri,
    String title, {
    String? nodeId,
    String? packId,
  }) async {
    final key = nodeId != null && packId != null
        ? PersonalDesktop.key(nodeId, packId)
        : null;
    await _openWebWindow(
      context,
      uri,
      title,
      nodeId: nodeId,
      packId: packId,
      favorite: key != null && favorites.contains(key),
    );
    if (key != null) {
      await personalOperation(() => personal!.launched(key));
      await refreshPersonal();
    }
  }

  Future<void> openLocal(InstalledPack pack) => open(
    host!.localUrl(pack.id),
    packName('local', pack.id, pack.name),
    nodeId: 'local',
    packId: pack.id,
  );

  Future<void> visitWeb(Uri uri) => routeWebVisit<Map<String, dynamic>>(
    address: uri,
    inspectNode: (address) => networkNodes!.inspect(address),
    openNode: (node) => visitNode(uri, verified: node),
    openWeb: (address) => open(address, tr('网页', 'Web page')),
  );
  bool get foreground => appForeground;

  Future<void> drainPacks() async {
    if (!mounted || busy || drainingPacks || !foreground || host == null) {
      return;
    }
    drainingPacks = true;
    try {
      while (mounted && foreground) {
        setState(() {
          busy = true;
        });
        final message = await platform.invokeMapMethod<String, dynamic>(
          'takePack',
        );
        if (message == null) break;
        await run(() async {
          try {
            if (message['error'] != null) {
              throw FormatException(message['error'] as String);
            }
            await receivePack(
              File(message['path'] as String),
              fallbackName: message['displayName'] as String?,
            );
          } finally {
            await platform.invokeMethod<void>('finishPack', {
              'token': message['token'],
            });
          }
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          error = failureMessage(e, english: english);
        });
      }
    } finally {
      drainingPacks = false;
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Future<void> importPack() async {
    final path = await platform.invokeMethod<String>('pickPack');
    if (path != null) await receivePack(File(path));
  }

  Future<void> receivePack(File file, {String? fallbackName}) async {
    final installed = await importConfirmedPack(
      source: file,
      store: store!,
      fallbackName: fallbackName,
      confirm: (info, existing) async {
        if (!mounted) return false;
        final action = packImportAction(info, existing);
        final title = switch (action) {
          PackImportAction.install => tr('导入并打开应用？', 'Import and open app?'),
          PackImportAction.update => tr('更新并打开应用？', 'Update and open app?'),
          PackImportAction.openExisting => tr('应用已安装', 'App already installed'),
          PackImportAction.keepExisting => tr(
            '保留已安装版本',
            'Keep installed version',
          ),
        };
        final description = switch (action) {
          PackImportAction.install => tr(
            '保存在本机，之后可随时再次打开。',
            'Saved on this device, ready to open again.',
          ),
          PackImportAction.update => tr(
            '将替换 ${existing!.name} 的版本 ${existing.version}，保留此应用的本机数据。',
            'Replaces ${existing.name} ${existing.version} and keeps its local data.',
          ),
          PackImportAction.openExisting => tr(
            '此版本已安装，可以直接打开。',
            'This version is already installed and ready to open.',
          ),
          PackImportAction.keepExisting => tr(
            '本机已安装 ${existing!.name} ${existing.version}。此文件无法用于更新，将保留已有版本与数据。',
            '${existing.name} ${existing.version} is installed. This file cannot update it. The existing version and data will be kept.',
          ),
        };
        final button = switch (action) {
          PackImportAction.install => tr('导入并打开', 'Import and open'),
          PackImportAction.update => tr('更新并打开', 'Update and open'),
          _ => tr('打开已安装应用', 'Open installed app'),
        };
        return await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: Text(title),
                content: Text(
                  '${info.name} · ${info.version}\n\n$description\n\n${tr('仅打开你信任来源的应用。', 'Only open apps from sources you trust.')}',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: Text(tr('取消', 'Cancel')),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: Text(button),
                  ),
                ],
              ),
            ) ==
            true;
      },
    );
    if (installed == null) return;
    packs = await store!.list();
    await host!.refresh();
    if (!mounted) return;
    setState(() {
      tab = 0;
    });
    await rememberLocalPacks();
    await refreshPersonal();
    await openLocal(installed);
  }

  Future<void> export(File file, String name, {bool apk = false}) async {
    final saved = await platform.invokeMethod<String>('export', {
      'path': file.path,
      'name': name,
      'mime': apk
          ? 'application/vnd.android.package-archive'
          : 'application/vnd.lanlet.pack+zip',
    });
    if (saved != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('已保存，可通过任意渠道分享', 'File saved'))),
      );
    }
  }

  Future<void> manualVisit() async {
    final controller = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('访问朋友的 Lanlet', 'Open an address')),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            labelText: tr('网页地址', 'Web address'),
            hintText: 'http://192.0.2.2:19430',
          ),
          onSubmitted: (value) => Navigator.pop(ctx, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('取消', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: Text(tr('访问', 'Open')),
          ),
        ],
      ),
    );
    // Dialog animations may still reference its controller until the route is disposed.
    if (result == null) return;
    final uri = visitAddress(result);
    if (uri == null) {
      throw FormatException(
        tr('请输入有效的 HTTP 或 HTTPS 地址', 'Enter a valid HTTP or HTTPS address'),
      );
    }
    await visitWeb(uri);
  }

  Future<void> scan() async {
    final value = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const ScanPage()),
    );
    if (value == null) return;
    final uri = scannedWebAddress(value);
    if (uri == null) return;
    await visitWeb(uri);
  }

  Future<String?> editText(
    String title,
    String initial, {
    String? hint,
    bool secret = false,
  }) async {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          obscureText: secret,
          decoration: InputDecoration(hintText: hint),
          onSubmitted: (text) => Navigator.pop(ctx, text),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('取消', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: Text(tr('保存', 'Save')),
          ),
        ],
      ),
    );
  }

  Future<void> configureAccess(InstalledPack pack) async {
    final originalMode = host!.accessFor(pack.id);
    var choice =
        !published.contains(pack.id) || originalMode == PackAccess.closed
        ? 'private'
        : originalMode.name;
    final controller = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: Text(
            tr(
              '${packName('local', pack.id, pack.name)} · 访问权限',
              '${packName('local', pack.id, pack.name)} · Access',
            ),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButton<String>(
                  isExpanded: true,
                  value: choice,
                  items: [
                    DropdownMenuItem(
                      value: 'private',
                      child: Text(tr('不分享', 'Not shared')),
                    ),
                    DropdownMenuItem(
                      value: 'public',
                      child: Text(tr('公开访问', 'Public access')),
                    ),
                    DropdownMenuItem(
                      value: 'password',
                      child: Text(tr('密码访问', 'Password access')),
                    ),
                  ],
                  onChanged: (value) => update(() => choice = value!),
                ),
                if (choice == 'password')
                  TextField(
                    controller: controller,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: originalMode == PackAccess.password
                          ? tr(
                              '新密码（留空保留）',
                              'New password (leave empty to keep)',
                            )
                          : tr('设置新密码', 'New password'),
                    ),
                  ),
                const SizedBox(height: 12),
                Text(
                  tr(
                    '选择访问权限并保存。网络共享开启后，其他设备才能连接。修改权限会结束已有访客会话。',
                    'Choose an access policy and save. Visitors can connect while network sharing is on. Changing access ends existing visitor sessions.',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('取消', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, choice),
              child: Text(tr('保存', 'Save')),
            ),
          ],
        ),
      ),
    );
    if (result == null) return;
    if (result == 'private') {
      // Making a pack private must not erase its retained password policy.
      published.remove(pack.id);
    } else {
      final mode = result == 'password'
          ? PackAccess.password
          : PackAccess.public;
      if (mode != originalMode ||
          (mode == PackAccess.password && controller.text.isNotEmpty)) {
        await host!.setAccess(
          pack.id,
          mode,
          password: mode == PackAccess.password ? controller.text : null,
        );
      }
      published.add(pack.id);
    }
    if (shared) {
      await restartHost();
    } else {
      await save();
    }
  }

  final Set<String> cachingNodes = {};
  Future<void> cacheNearbyNode(Map<String, dynamic> entry) async {
    if (networkNodes == null) return;
    final key = '${entry['host']}:${entry['port']}';
    if (!cachingNodes.add(key)) return;
    try {
      final node = await networkNodes!.inspect(
        Uri(
          scheme: 'http',
          host: entry['host'] as String,
          port: entry['port'] as int,
        ),
        expectedId: entry['nodeId'] as String?,
      );
      await networkNodes!.remember(node);
      await rememberNode(node);
      unawaited(refreshPackPresence());
      if (mounted) setState(() {});
    } catch (_) {
      /* An unverified discovery hint is not trusted or cached. */
    } finally {
      cachingNodes.remove(key);
    }
  }

  Future<void> visitNode(
    Uri address, {
    String? expectedId,
    Map<String, dynamic>? verified,
    String? selectedPackId,
  }) async {
    final node =
        verified ??
        await networkNodes!.inspect(address, expectedId: expectedId);
    final id = node['nodeId'] as String;
    await networkNodes!.remember(node);
    await rememberNode(node);
    if (!mounted) return;
    final available = (node['packs'] as List)
        .whereType<Map>()
        .where((p) => p['id'] == selectedPackId)
        .toList();
    if (selectedPackId != null &&
        (available.isEmpty || available.first['access'] == 'closed')) {
      throw FormatException(tr('此应用暂未开放', 'This app is no longer available'));
    }
    final selected = selectedPackId != null
        ? Map<String, dynamic>.from(available.first)
        : await showDialog<Map<String, dynamic>>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Text(nodeName(id, node['name'] as String)),
              content: SizedBox(
                width: 360,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if ((node['packs'] as List).isEmpty)
                        Text(
                          tr('这个节点暂未分享功能包。', 'This device has no shared apps.'),
                        ),
                      for (final value in node['packs'] as List)
                        ListTile(
                          leading: Icon(
                            value['access'] == 'password'
                                ? Icons.lock_outline
                                : Icons.apps,
                          ),
                          title: Text(
                            packName(
                              id,
                              value['id'] as String,
                              value['name'] as String,
                            ),
                          ),
                          subtitle: Text(
                            value['access'] == 'closed'
                                ? tr('暂未开放访问', 'Access closed')
                                : '版本 ${value['version']}',
                          ),
                          onTap: value['access'] == 'closed'
                              ? null
                              : () => Navigator.pop(
                                  ctx,
                                  Map<String, dynamic>.from(value as Map),
                                ),
                        ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(tr('关闭', 'Close')),
                ),
              ],
            ),
          );
    if (selected == null) return;
    String? password;
    var remember = false;
    if (selected['access'] == 'password') {
      password = await platform.invokeMethod<String>('getCredential', {
        'nodeId': id,
        'packId': selected['id'],
      });
      if (password == null) {
        if (!mounted) return;
        final controller = TextEditingController();
        final entered = await showDialog<String>(
          context: context,
          builder: (ctx) => StatefulBuilder(
            builder: (ctx, update) => AlertDialog(
              title: Text(
                tr(
                  '${packName(id, selected['id'] as String, selected['name'] as String)} · 访问密码',
                  '${packName(id, selected['id'] as String, selected['name'] as String)} · Password',
                ),
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      tr(
                        '来自 ${nodeName(id, node['name'] as String)}',
                        'From ${nodeName(id, node['name'] as String)}',
                      ),
                    ),
                    ExpansionTile(
                      title: Text(tr('核对节点身份', 'Verify device identity')),
                      children: [SelectableText(id)],
                    ),
                    TextField(
                      controller: controller,
                      obscureText: true,
                      autofocus: true,
                      decoration: InputDecoration(
                        labelText: tr('密码', 'Password'),
                      ),
                    ),
                    CheckboxListTile(
                      value: remember,
                      onChanged: (value) => update(() => remember = value!),
                      title: Text(tr('在这台设备上记住密码', 'Remember on this device')),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(tr('取消', 'Cancel')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, controller.text),
                  child: Text(tr('连接', 'Connect')),
                ),
              ],
            ),
          ),
        );
        if (entered == null) return;
        password = entered;
      }
      final client = PinnedNodeClient(id);
      try {
        final response = await client.request(
          Uri(
            scheme: 'https',
            host: address.host,
            port: selected['securePort'] as int,
            path: '/_lanlet/files',
          ),
          password: password,
        );
        final status = response.statusCode;
        await response.drain<void>().timeout(const Duration(seconds: 10));
        if (status != 200) {
          await platform.invokeMethod<void>('forgetCredentials', {
            'nodeId': id,
            'packId': selected['id'],
          });
          throw FormatException(
            tr(
              '密码不正确或访问权限已改变。请重新连接并输入密码。',
              'Incorrect password or access changed. Reopen the app and enter its password.',
            ),
          );
        }
      } finally {
        client.close();
      }
      if (remember) {
        await platform.invokeMethod<void>('saveCredential', {
          'nodeId': id,
          'packId': selected['id'],
          'password': password,
        });
      }
    }
    final local = await networkNodes!.open(
      node,
      selected,
      password,
      onRevoked: (status) async {
        try {
          if (status == 401) {
            await platform.invokeMethod<void>('forgetCredentials', {
              'nodeId': id,
              'packId': selected['id'],
            });
          }
        } finally {
          await platform.invokeMethod<void>('accessRevoked', {
            'nodeId': id,
            'packId': selected['id'],
            'status': status,
          });
        }
      },
    );
    await open(
      local,
      packName(id, selected['id'] as String, selected['name'] as String),
      nodeId: id,
      packId: selected['id'] as String,
    );
  }

  Future<void> copy(String value) async {
    await copyExactText(value);
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(tr('已复制完整地址', 'Address copied'))));
  }

  Future<void> invite() async {
    await refreshAddresses();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('请朋友扫码加入', 'Connect to this device')),
        content: SizedBox(
          width: 290,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  tr(
                    '连接同一个 Wi-Fi 或手机热点，用浏览器扫码即可使用。',
                    'Connect to the same Wi-Fi or hotspot, then scan the code.',
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    networkConnectionHelp,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                if (addresses.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      tr(
                        '暂未找到局域网地址，请先连接 Wi-Fi 或开启热点。',
                        'No local network address. Connect to Wi-Fi or enable a hotspot.',
                      ),
                    ),
                  ),
                for (final address in addresses) ...[
                  const SizedBox(height: 16),
                  InviteAddressCard(
                    address: inviteAddress(address, host!.port),
                    onCopy: copy,
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('完成', 'Done')),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    platform.setMethodCallHandler(null);
    networkTimer?.cancel();
    packPresence.close();
    unawaited(discoverySession.close());
    unawaited(nsd.invokeMethod<void>('stopAdvertising'));
    unawaited(host?.close());
    unawaited(networkNodes?.close());
    unawaited(platform.invokeMethod<void>('hosting', {'enabled': false}));
    deviceScrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => buildExperience(context);
}

class ScanPage extends StatefulWidget {
  const ScanPage({super.key});
  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> {
  bool cameraOpened = false;
  String? result;

  Future<void> copyScanResult(String value) async {
    await copyExactText(value);
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(tr('已复制扫码原文', 'QR text copied'))));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('扫描二维码', 'Scan a QR code'))),
    body: !cameraOpened
        ? SafeArea(
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: [
                Text(_scanPrivacySummary),
                const SizedBox(height: 12),
                TextButton(
                  onPressed: () => _showScanPrivacy(context),
                  child: Text(_scanPrivacyTitle),
                ),
                FilledButton.icon(
                  icon: const Icon(Icons.photo_camera_outlined),
                  label: Text(tr('打开相机', 'Open camera')),
                  onPressed: () => setState(() => cameraOpened = true),
                ),
              ],
            ),
          )
        : result == null
        ? MobileScanner(
            onDetect: (capture) {
              if (result != null) return;
              final codes = capture.barcodes
                  .map((code) => code.rawValue)
                  .whereType<String>();
              if (codes.isEmpty) return;
              setState(() {
                result = codes.first;
              });
            },
          )
        : ScanResultView(
            value: result!,
            onOpen: () => Navigator.pop(context, result!),
            onCopy: copyScanResult,
            onContinue: () => setState(() => result = null),
            onClose: () => Navigator.pop(context),
          ),
  );
}

class InviteAddressCard extends StatelessWidget {
  const InviteAddressCard({
    super.key,
    required this.address,
    required this.onCopy,
  });

  final String address;
  final Future<void> Function(String value) onCopy;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      QrImageView(data: address, size: 220, backgroundColor: Colors.white),
      SelectableText(address, onTap: () => onCopy(address)),
      Text(
        tr(
          '也可以将完整地址输入浏览器访问。',
          'You can also open the full address in a browser.',
        ),
      ),
      TextButton.icon(
        onPressed: () => onCopy(address),
        icon: const Icon(Icons.copy),
        label: Text(tr('复制完整地址', 'Copy address')),
      ),
    ],
  );
}

class ScanResultView extends StatelessWidget {
  const ScanResultView({
    super.key,
    required this.value,
    required this.onOpen,
    required this.onCopy,
    required this.onContinue,
    required this.onClose,
  });

  final String value;
  final VoidCallback onOpen;
  final Future<void> Function(String value) onCopy;
  final VoidCallback onContinue;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final url = scannedWebAddress(value);
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr('扫码内容', 'QR code content'),
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          Text(tr('完整原文如下，可检查或复制：', 'Review or copy the original text:')),
          const SizedBox(height: 8),
          Expanded(child: SingleChildScrollView(child: SelectableText(value))),
          TextButton.icon(
            onPressed: () => onCopy(value),
            icon: const Icon(Icons.copy),
            label: Text(tr('复制原文', 'Copy text')),
          ),
          if (url != null)
            FilledButton.icon(
              onPressed: onOpen,
              icon: const Icon(Icons.open_in_browser),
              label: Text(tr('打开网页', 'Open webpage')),
            ),
          TextButton(
            onPressed: onContinue,
            child: Text(tr('继续扫码', 'Scan another')),
          ),
          TextButton(onPressed: onClose, child: Text(tr('关闭', 'Close'))),
        ],
      ),
    );
  }
}
