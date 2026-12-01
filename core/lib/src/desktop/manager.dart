import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:path/path.dart' as p;
import '../host.dart';
import '../store.dart';
import '../pack_icon.dart';
import '../personal_desktop.dart';
import 'discovery.dart';
import 'client.dart';
import 'vault.dart';
import 'preloads.dart';
import 'startup.dart';

const desktopVersion = String.fromEnvironment(
  'LANLET_DESKTOP_VERSION',
  defaultValue: '0.4.7',
);

/// Separate from pack/catalog listeners; no management route binds to the LAN.
class DesktopManager {
  DesktopManager._(this.store, this.assets, this.catalogPort, this.token)
    : discovery = DesktopDiscovery(assets);
  late final client = DesktopClient(
    store.root,
    DesktopVault(assets, store.root.path),
  );
  final PackStore store;
  final _icons = PackIconResolver();
  late final personal = PersonalDesktop(store);
  final Map<String, ({String key, DateTime expires})> _launches = {};
  String? _personalError;
  String? _runtimeError;
  String? _firstLaunch;
  static final _activeProfiles = <String>{};
  String? _leasedProfile;
  RandomAccessFile? _profileLock;
  final String assets;
  final int catalogPort;
  final String token;
  final DesktopDiscovery discovery;
  late final DesktopStartupControl startup;
  late HttpServer _server;
  LanletHost? _host;
  bool _shared = false;
  String? _community;
  bool _serving = false;
  bool _scanning = false;
  bool _schedulingChecks = false;
  final _checkingPacks = <String>{};
  final _packChecks = <Future<void>>{};
  final _lastPackCheck = <String, DateTime>{};
  Set<String> _discoveredAddresses = {};
  int _ticks = 0;
  Set<String> _published = {};
  Future<void> _queue = Future.value();
  final done = Completer<void>();
  Timer? _refresh;
  bool _closed = false;
  int get port => _server.port;
  String get origin => 'http://127.0.0.1:$port';
  String get url => '$origin/#$token';
  static Future<DesktopManager> start(
    PackStore store, {
    required String assets,
    int port = 19431,
    int catalogPort = 19430,
    DesktopStartupControl? startup,
  }) async {
    final random = Random.secure();
    final manager = DesktopManager._(
      store,
      assets,
      catalogPort,
      base64Url.encode(List.generate(32, (_) => random.nextInt(256))),
    );
    manager._server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    try {
      await manager._lockProfile();
      // An old manager may have no preload ledger, including an empty library.
      final hasProfile =
          await File(p.join(store.root.path, 'node-identity.json')).exists() ||
          await File(p.join(store.root.path, 'installed.json')).exists();
      final file = File(p.join(store.root.path, 'desktop-settings.json'));
      if (await file.exists()) {
        final config = jsonDecode(await file.readAsString()) as Map;
        manager._shared = config['shared'] == true;
        manager._community = config['communityUrl'] as String?;
        manager._published = (config['published'] as List)
            .cast<String>()
            .toSet();
      }
      // Claim catalog and existing pack origins first. A legacy host has no
      // profile lock, but its listeners still protect it during an upgrade.
      await manager._startHost();
      manager.startup =
          startup ??
          NativeDesktopStartup.forCurrentPlatform(
            assets: assets,
            data: store.root,
            managerPort: manager.port,
            catalogPort: manager._host!.port,
          );
      manager._firstLaunch = await applyDesktopPreloads(
        store,
        assets,
        allowFirstLaunch: !hasProfile,
      );
      await manager._host!.refresh();
      manager._server.listen(manager._handle);
      manager._refresh = Timer.periodic(const Duration(seconds: 2), (_) {
        manager._invalidateDiscoveryChanges();
        unawaited(manager._schedulePersonalChecks());
        if (++manager._ticks % 5 == 0) unawaited(manager._scanNodes());
        manager
            ._enqueue(() async {
              await manager._host?.refresh();
            })
            .catchError((Object e) {
              stderr.writeln('Refresh: $e');
            });
      });
      return manager;
    } catch (_) {
      await manager.close();
      rethrow;
    }
  }

  Future<void> _lockProfile() async {
    await store.root.create(recursive: true);
    final path = await store.root.resolveSymbolicLinks();
    final key = Platform.isWindows ? path.toLowerCase() : path;
    const inUse =
        'This Lanlet profile is in use. Quit the running Lanlet '
        'from its tray or service before opening another edition.';
    if (!_activeProfiles.add(key)) throw StateError(inUse);
    _leasedProfile = key;
    _profileLock = await File(
      p.join(path, 'desktop-manager.lock'),
    ).open(mode: FileMode.append);
    try {
      await _profileLock!.lock(FileLock.exclusive);
    } on FileSystemException catch (e) {
      if ([11, 13, 33].contains(e.osError?.errorCode)) throw StateError(inUse);
      rethrow;
    }
  }

  void _invalidateDiscoveryChanges() {
    final current = <String>{
      for (final node in discovery.nodes.values)
        if (InternetAddress.tryParse('${node['host']}') != null &&
            node['port'] is int)
          Uri(
            scheme: 'http',
            host: '${node['host']}',
            port: node['port'] as int,
            path: '/',
          ).toString(),
    };
    for (final address in {
      ..._discoveredAddresses.difference(current),
      ...current.difference(_discoveredAddresses),
    }) {
      // DNS-SD loss/reappearance invalidates evidence; it is not proof of failure.
      client.invalidateAddress(address);
    }
    _discoveredAddresses = current;
  }

  /// Personal Home entries are verified independently from management mutations.
  /// Two bounded network jobs at most; an unreachable peer cannot block the UI.
  Future<void> _schedulePersonalChecks() async {
    if (_closed || _schedulingChecks || _checkingPacks.length >= 2) return;
    _schedulingChecks = true;
    try {
      final snapshot = await personal.snapshot();
      final entries = snapshot['entries'] as Map;
      final nodes = {
        for (final node in await client.cached()) node['nodeId']: node,
      };
      final keys = <String>{
        ...(snapshot['favorites'] as List).cast<String>(),
        for (final recent in snapshot['recents'] as List)
          recent['key'] as String,
      };
      final now = DateTime.now();
      for (final key in keys) {
        if (_closed || _checkingPacks.length >= 2) break;
        final entry = entries[key] as Map?;
        if (entry == null ||
            entry['nodeId'] == 'local' ||
            _checkingPacks.contains(key))
          continue;
        final nodeId = entry['nodeId'] as String,
            packId = entry['packId'] as String;
        final node = nodes[nodeId] as Map?;
        final address =
            node?['address'] as String? ?? entry['address'] as String?;
        if (address == null) continue;
        final last = _lastPackCheck[key];
        final age = last == null
            ? const Duration(days: 1)
            : now.difference(last);
        final invalidated = client.status(nodeId, packId)['checkedAt'] == null;
        if (age < const Duration(seconds: 15) &&
            !(invalidated && age >= const Duration(seconds: 2)))
          continue;
        _lastPackCheck[key] = now;
        _checkingPacks.add(key);
        final work = client
            .verify(address, nodeId, packId)
            .then<void>((_) {})
            .catchError((Object _) {});
        _packChecks.add(work);
        unawaited(
          work.whenComplete(() {
            _checkingPacks.remove(key);
            _packChecks.remove(work);
          }),
        );
      }
      _lastPackCheck.removeWhere((key, _) => !keys.contains(key));
    } catch (_) {
      // Corrupt personal data is reported by /state; installed apps remain usable.
    } finally {
      _schedulingChecks = false;
    }
  }

  Future<void> _scanNodes() async {
    if (_scanning || _closed) return;
    _scanning = true;
    try {
      for (final node in discovery.nodes.values.toList()) {
        if (_closed) break;
        try {
          await client.probe('http://${node['host']}:${node['port']}/');
        } catch (_) {
          /* Retain cached offline nodes. */
        }
      }
    } finally {
      _scanning = false;
    }
  }

  String get _discoveryName {
    final host = _host!;
    var label = '';
    for (final rune in host.nodeName.runes) {
      final next = label + String.fromCharCode(rune);
      if (utf8.encode(next).length > 48) break;
      label = next;
    }
    return '$label-${host.nodeId.substring(0, 6)}';
  }

  Future<void> _startHost() async {
    if (_serving && _host != null) return;
    await _host?.close();
    _host = await LanletHost.start(
      store,
      port: catalogPort,
      shared: _shared,
      published: _published,
    );
    _serving = true;
    await discovery.start(
      port: _shared ? _host!.port : null,
      label: _discoveryName,
    );
  }

  Future<void> _stopHost() async {
    await discovery.stop();
    await _host?.close();
    _host = await LanletHost.start(
      store,
      port: catalogPort,
      shared: false,
      published: {},
    );
    _serving = false;
    await discovery.start();
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final next = _queue.then((_) async {
      if (_closed) throw StateError('Desktop closed');
      await action();
    });
    _queue = next.catchError((Object _) {});
    return next;
  }

  bool _authorized(HttpRequest request) {
    // Exact numeric authority prevents DNS rebinding. Origin is mandatory for
    // mutations; browser fetches supply it. CLI clients explicitly send it.
    if (request.connectionInfo?.remoteAddress.isLoopback != true ||
        request.headers.value('host') != '127.0.0.1:$port') {
      return false;
    }
    final originHeader = request.headers.value('origin');
    if (originHeader != null && originHeader != origin) return false;
    if (request.method != 'GET' && originHeader != origin) return false;
    return true;
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    response.headers.set('Cache-Control', 'no-store');
    response.headers.set('X-Content-Type-Options', 'nosniff');
    response.headers.set('Referrer-Policy', 'no-referrer');
    response.headers.set(
      'Content-Security-Policy',
      "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' blob: data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
    );
    try {
      if (!_authorized(request)) {
        response.statusCode = 403;
        return;
      }
      final route = request.uri.path;
      if (request.method == 'GET' &&
          ['/', '/app.js', '/style.css'].contains(route)) {
        response.headers.contentType = ContentType.parse(
          route == '/app.js'
              ? 'text/javascript; charset=utf-8'
              : route == '/style.css'
              ? 'text/css; charset=utf-8'
              : 'text/html; charset=utf-8',
        );
        await response.addStream(
          File(
            p.join(assets, route == '/' ? 'index.html' : route.substring(1)),
          ).openRead(),
        );
        return;
      }
      if (request.method == 'GET' &&
          const {
            '/brand/identity/lockup-en.svg',
            '/brand/identity/lockup-en-dark.svg',
            '/brand/identity/mark.svg',
            '/brand/identity/mark-dark.svg',
            '/brand/identity/favicon.svg',
          }.contains(route)) {
        final file = File(p.join(assets, route.substring(1)));
        if (!await file.exists() ||
            !p.isWithin(
              await Directory(assets).resolveSymbolicLinks(),
              await file.resolveSymbolicLinks(),
            )) {
          response.statusCode = 404;
          return;
        }
        response.headers.contentType = ContentType.parse(
          route.endsWith('.svg')
              ? 'image/svg+xml'
              : route.endsWith('.ico')
              ? 'image/x-icon'
              : route.endsWith('.webp')
              ? 'image/webp'
              : 'image/png',
        );
        await response.addStream(file.openRead());
        return;
      }
      if (request.headers.value('Authorization') != 'Bearer $token') {
        response.statusCode = 401;
        return;
      }
      response.headers.contentType = ContentType.json;
      if (route == '/api/state' && request.method == 'GET') {
        await _enqueue(() async {
          try {
            await _host?.refresh();
            _runtimeError = null;
          } catch (e) {
            _runtimeError = '$e';
          }
        });
        final packs = await store.list();
        final knownNodes = (await client.cached())
            .where((node) => node['nodeId'] != _host?.nodeId)
            .toList();
        await _remember(packs, knownNodes);
        unawaited(_schedulePersonalChecks());
        response.write(
          jsonEncode({
            'desktopVersion': desktopVersion,
            'firstLaunchPending': _firstLaunch != null,
            'personal': await _personalSnapshot(),
            'personalError': _personalError,
            'runtimeError': _runtimeError,
            'running': _serving,
            'nodeId': _host?.nodeId,
            'nodeName': _host?.nodeName,
            'shared': _shared,
            'communityUrl': _community,
            'published': _published.toList(),
            'catalog': _host == null
                ? null
                : 'http://127.0.0.1:${_host!.port}/',
            'discoveryError': discovery.error,
            'nodes': discovery.nodes.values.toList(),
            'knownNodes': [
              for (final node in knownNodes)
                {
                  ...node as Map,
                  'packs': [
                    for (final pack in node['packs'] as List)
                      {
                        ...pack as Map,
                        'key': PersonalDesktop.key(
                          node['nodeId'] as String,
                          pack['id'] as String,
                        ),
                        ...client.status(
                          node['nodeId'] as String,
                          pack['id'] as String,
                        ),
                      },
                  ],
                },
            ],
            'packs': [
              for (final pack in packs)
                {
                  'key': PersonalDesktop.key('local', pack.id),
                  'nodeId': 'local',
                  ..._localPackState(pack),
                  'iconRevision': pack.digest,
                  'iconUrl': await _icons.resolve(pack) == null
                      ? null
                      : '/api/icon?id=${Uri.encodeQueryComponent(pack.id)}',
                  'id': pack.id,
                  'name': pack.name,
                  'version': pack.version,
                },
            ],
          }),
        );
      } else if (route == '/api/startup' && request.method == 'GET') {
        late DesktopStartupStatus status;
        await _enqueue(() async {
          status = await startup.status();
        });
        response.write(jsonEncode(status.toJson()));
      } else if (route == '/api/share-link' && request.method == 'GET') {
        await _enqueue(() => _writeShareLink(request));
      } else if (route == '/api/icon' && request.method == 'GET') {
        final id = request.uri.queryParameters['id'];
        final pack = (await store.list())
            .where((pack) => pack.id == id)
            .firstOrNull;
        final icon = pack == null ? null : await _icons.resolve(pack);
        if (icon == null) {
          response.statusCode = 404;
          return;
        }
        response.headers.contentType = ContentType('image', 'png');
        response.add(icon.bytes);
      } else if (route == '/api/export' && request.method == 'GET') {
        final id = request.uri.queryParameters['id'];
        final pack = (await store.list())
            .where((pack) => pack.id == id)
            .firstOrNull;
        if (pack == null) throw FormatException('Unknown pack');
        response.headers.contentType = ContentType('application', 'zip');
        await response.addStream(pack.archive.openRead());
      } else if (request.method == 'POST') {
        await _enqueue(() async {
          if (route == '/api/install') {
            final stage = await Directory.systemTemp.createTemp(
              'lanlet-desktop-install-',
            );
            try {
              final file = File(p.join(stage.path, 'pack.zip'));
              final sink = file.openWrite();
              var size = 0;
              try {
                await sink.addStream(
                  request.map((data) {
                    size += data.length;
                    if (size > 64 * 1024 * 1024) {
                      throw FormatException('Pack exceeds 64 MiB');
                    }
                    return data;
                  }),
                );
              } finally {
                await sink.close();
              }
              final name =
                  request.uri.queryParameters['name'] ?? 'Web app.lanlet';
              final safeName = p.posix.basename(name.replaceAll('\\', '/'));
              await store.install(file, fallbackName: safeName);
              await _host?.refresh();
            } finally {
              await stage.delete(recursive: true);
            }
          } else {
            final bytes = <int>[];
            await for (final data in request) {
              bytes.addAll(data);
              if (bytes.length > 16384) {
                throw FormatException('Request too large');
              }
            }
            final body = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
            switch (route) {
              case '/api/startup':
                if (body.length != 2 ||
                    body['userAction'] != true ||
                    body['enabled'] is! bool) {
                  throw FormatException(
                    'Startup changes require an explicit user action',
                  );
                }
                final status = await startup.setEnabled(
                  body['enabled'] as bool,
                );
                response.write(jsonEncode(status.toJson()));
                return;
              case '/api/personal/preferences':
                await personal.preferences(
                  theme: body['theme'] as String?,
                  language: body['language'] as String?,
                );
              case '/api/personal/pin':
                await personal.pin(
                  body['key'] as String,
                  body['pinned'] == true,
                );
              case '/api/personal/promote':
                await personal.promote(body['key'] as String);
              case '/api/personal/reorder':
                await personal.reorder((body['keys'] as List).cast<String>());
              case '/api/personal/remove-recent':
                await personal.removeRecent(body['key'] as String);
              case '/api/personal/alias-pack':
                await personal.aliasPack(
                  body['key'] as String,
                  body['alias'] as String?,
                );
              case '/api/personal/alias-node':
                await personal.aliasNode(
                  body['nodeId'] as String,
                  body['alias'] as String?,
                );
              case '/api/launch/confirm':
                final launch = _launches.remove(body['launchId']);
                if (launch == null || DateTime.now().isAfter(launch.expires)) {
                  throw StateError('Launch expired');
                }
                await _recordLaunch(launch.key);
                final split = launch.key.split(':');
                await client.recordLaunch(split[0], split[1]);
              case '/api/community':
                final value = (body['url'] as String).trim();
                final uri = Uri.tryParse(value);
                if (value.isNotEmpty &&
                    (uri == null ||
                        uri.scheme != 'https' ||
                        uri.host.isEmpty ||
                        uri.userInfo.isNotEmpty)) {
                  throw FormatException(
                    'Community URL must use HTTPS without credentials',
                  );
                }
                _community = value.isEmpty ? null : uri.toString();
                await _saveSettings();
              case '/api/activate':
                final kind = body['kind'];
                if (kind != 'home' && kind != 'edition') {
                  throw FormatException('Unknown desktop activation kind');
                }
                final owner = body['owner'];
                if (owner != null && owner is! bool) {
                  throw FormatException('Invalid desktop activation owner');
                }
                InstalledPack? selected;
                if (kind == 'edition') {
                  final editionAssets = body['assetsPath'];
                  if (editionAssets is! String) {
                    throw FormatException(
                      'Edition activation requires an assets path',
                    );
                  }
                  selected = await applyDesktopEdition(store, editionAssets);
                  if (selected != null) await _host?.refresh();
                }
                final pending = _firstLaunch;
                if (selected != null && (pending != null || owner == true)) {
                  // Keep a manager tab behind a cold edition launch. Its
                  // authenticated startup claims this fallback and opens the
                  // selected app once; later refreshes see no pending launch.
                  if (pending != selected.id) {
                    await setDesktopFirstLaunch(store, selected.id);
                    _firstLaunch = selected.id;
                  }
                  response.write(jsonEncode({'kind': 'home'}));
                  return;
                }
                if (pending != null) {
                  // Native activation has claimed startup. A later management
                  // tab must not dispatch the browser fallback a second time.
                  await setDesktopFirstLaunch(store, null);
                  _firstLaunch = null;
                }
                if (selected == null) {
                  response.write(jsonEncode({'kind': 'home'}));
                  return;
                }
                try {
                  await _openLocal(selected.id);
                } on ProcessException {
                  if (pending != null) {
                    await setDesktopFirstLaunch(store, pending);
                    _firstLaunch = pending;
                  }
                  rethrow;
                }
                response.write(
                  jsonEncode({
                    'kind': 'edition',
                    'packId': selected.id,
                    'version': selected.version,
                  }),
                );
                return;
              case '/api/local/open':
                await _openLocal(body['id'] as String);
              case '/api/first-launch':
                final packId = _firstLaunch;
                if (packId != null) {
                  // Serialized with installs, removals and other browser tabs.
                  // Persist the claim before dispatch to the native opener.
                  await setDesktopFirstLaunch(store, null);
                  _firstLaunch = null;
                  try {
                    await _openLocal(packId);
                  } on ProcessException {
                    // No browser accepted the request; retry on the next open.
                    await setDesktopFirstLaunch(store, packId);
                    _firstLaunch = packId;
                    rethrow;
                  }
                }
              case '/api/node/probe':
                final node = await client.probe(body['address'] as String);
                if (node['legacy'] != true) await _remember([], [node]);
                response.write(jsonEncode(node));
                return;
              case '/api/node/verify':
                response.write(
                  jsonEncode(
                    await client.verify(
                      body['address'] as String,
                      body['nodeId'] as String,
                      body['packId'] as String,
                    ),
                  ),
                );
                return;
              case '/api/node/forget':
                await client.forget(
                  body['nodeId'] as String,
                  body['packId'] as String,
                );
              case '/api/node/trust':
                await client.trust(
                  body['address'] as String,
                  body['nodeId'] as String,
                );
              case '/api/node/export':
                final result = await client.download(body);
                if (result['bytes'] != null) {
                  response.headers.contentType = ContentType(
                    'application',
                    'zip',
                  );
                  response.headers.set(
                    'Content-Disposition',
                    'attachment; filename="${body['packId']}.lanlet"',
                  );
                  response.add(result['bytes'] as List<int>);
                } else {
                  response.write(jsonEncode(result));
                }
                return;
              case '/api/node/open':
                final result = await client.open(
                  body,
                  onNavigation: () async {
                    if (_closed) return;
                    await _recordLaunch(
                      PersonalDesktop.key(
                        body['nodeId'] as String,
                        body['packId'] as String,
                      ),
                    );
                    await client.recordLaunch(
                      body['nodeId'] as String,
                      body['packId'] as String,
                    );
                  },
                );
                if (result['url'] != null) {
                  await _remember([], await client.cached());
                  if (result['launchTracked'] != true) {
                    _launches.removeWhere(
                      (_, value) => DateTime.now().isAfter(value.expires),
                    );
                    final launchId = base64Url.encode(
                      List.generate(24, (_) => Random.secure().nextInt(256)),
                    );
                    _launches[launchId] = (
                      key: PersonalDesktop.key(
                        body['nodeId'] as String,
                        body['packId'] as String,
                      ),
                      expires: DateTime.now().add(const Duration(minutes: 5)),
                    );
                    result['launchId'] = launchId;
                  }
                }
                response.write(jsonEncode(result));
                return;
              case '/api/name':
                if (_host == null) throw StateError('Start Host first');
                await _host!.setNodeName(body['name'] as String);
                await discovery.start(
                  port: _serving && _shared ? _host!.port : null,
                  label: _discoveryName,
                );
              case '/api/access':
                if (_host == null) throw StateError('Start Host first');
                await _host!.setAccess(
                  body['id'] as String,
                  PackAccess.values.byName(body['access'] as String),
                  password: body['password'] as String?,
                );

              case '/api/start':
                await _startHost();
              case '/api/stop':
                await _stopHost();
              case '/api/remove':
                await store.remove(body['id'] as String);
                await _host?.refresh();
              case '/api/publish':
                final selected = (body['published'] as List)
                    .cast<String>()
                    .toSet();
                final installed = (await store.list()).map((p) => p.id).toSet();
                if (!installed.containsAll(selected)) {
                  throw FormatException('Unknown pack');
                }
                _shared = body['shared'] == true;
                _published = selected;
                await _saveSettings();
                await _stopHost();
                await _startHost();
              case '/api/quit':
                if (!done.isCompleted) done.complete();
              default:
                response.statusCode = 404;
            }
          }
          response.write('{}');
        });
      } else {
        response.statusCode = 404;
      }
    } catch (e) {
      response.statusCode = 400;
      response.write(jsonEncode({'error': '$e'}));
    } finally {
      await response.close();
    }
  }

  Future<void> _openLocal(String packId) async {
    final host = _host;
    if (host == null) throw StateError('Local runtime unavailable');
    final url = host.localUrl(packId).toString();
    await _remember(await store.list(), []);
    var executable = Platform.isWindows
        ? p.join(assets, 'Lanlet.Native.exe')
        : 'xdg-open';
    var args = [if (Platform.isWindows) '--open', url];
    ProcessResult launched;
    try {
      launched = await Process.run(executable, args);
    } on ProcessException catch (e) {
      if (!Platform.isLinux || e.errorCode != 2) rethrow;
      executable = 'gio';
      args = ['open', url];
      launched = await Process.run(executable, args);
    }
    if (launched.exitCode != 0) {
      throw ProcessException(
        executable,
        args,
        'Could not open a local browser: ${launched.stderr}',
        launched.exitCode,
      );
    }
    await _recordLaunch(PersonalDesktop.key('local', packId));
  }

  /// Return the published pack endpoint; never publish or mint a login session here.
  Future<void> _writeShareLink(HttpRequest request) async {
    final response = request.response;
    final id = request.uri.queryParameters['id'];
    void fail(int status, String code) {
      response.statusCode = status;
      response.write(jsonEncode({'code': code, 'error': code}));
    }

    if (id == null || !(await store.list()).any((pack) => pack.id == id)) {
      return fail(HttpStatus.notFound, 'pack-not-found');
    }
    final host = _host;
    if (host == null || !_serving || !host.shared) {
      return fail(HttpStatus.conflict, 'sharing-disabled');
    }
    if (host.published != null && !host.published!.contains(id)) {
      return fail(HttpStatus.conflict, 'pack-not-published');
    }
    await host.refresh();
    final mode = host.accessFor(id);
    if (mode == PackAccess.closed) {
      return fail(HttpStatus.conflict, 'access-closed');
    }
    final template = mode == PackAccess.password
        ? host.secureUrl(id)
        : host.localUrl(id);
    final networks = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    );
    int preference(NetworkInterface net) {
      final name = net.name.toLowerCase();
      if (RegExp(r'wi-?fi|wlan|wireless|^wl').hasMatch(name)) return 0;
      if (RegExp(r'^ethernet|^eth|^en').hasMatch(name)) return 1;
      return 2;
    }

    networks.sort((a, b) => preference(a).compareTo(preference(b)));
    final urls = <String>{
      for (final network in networks)
        for (final ip in network.addresses)
          if (isLocalShareAddress(ip))
            template.replace(host: ip.address).toString(),
    };
    if (urls.isEmpty) return fail(HttpStatus.conflict, 'no-lan-address');
    response.write(jsonEncode({'url': urls.first, 'urls': urls.toList()}));
  }

  Map<String, dynamic> _localPackState(InstalledPack pack) {
    final host = _host;
    if (host == null) return {'status': 'offline', 'url': null, 'access': null};
    try {
      final url = host.localUrl(pack.id).toString();
      return {
        'status': 'available',
        'url': url,
        'access': host.accessFor(pack.id).name,
      };
    } on ArgumentError {
      // An external CLI installation may arrive after the refresh snapshot.
      return {'status': 'unknown', 'url': null, 'access': null};
    }
  }

  Future<Map<String, dynamic>> _personalSnapshot() async {
    try {
      return await personal.snapshot();
    } on FormatException catch (e) {
      _personalError = '$e';
    } on FileSystemException catch (e) {
      _personalError = '$e';
    }
    return {
      'version': 1,
      'entries': {},
      'favorites': [],
      'recents': [],
      'packAliases': {},
      'nodeAliases': {},
    };
  }

  Future<void> _recordLaunch(String key) async {
    try {
      await personal.launched(key);
    } on FormatException catch (e) {
      _personalError = '$e';
    } on FileSystemException catch (e) {
      _personalError = '$e';
    }
  }

  Future<void> _remember(List<InstalledPack> packs, List<dynamic> nodes) async {
    try {
      await personal.rememberAll([
        for (final pack in packs)
          {
            'nodeId': 'local',
            'packId': pack.id,
            'name': pack.name,
            'nodeName': _host?.nodeName ?? 'Lanlet',
            'version': pack.version,
          },
        for (final node in nodes)
          if (node['legacy'] != true)
            for (final pack in node['packs'] as List)
              {
                'nodeId': node['nodeId'],
                'packId': pack['id'],
                'name': pack['name'],
                'version': pack['version'],
                'nodeName': node['name'],
                'address': node['address'],
              },
      ]);
      _personalError = null;
    } on FormatException catch (e) {
      _personalError = '$e';
    } on FileSystemException catch (e) {
      _personalError = '$e';
    }
  }

  Future<void> _saveSettings() async {
    final settings = File(p.join(store.root.path, 'desktop-settings.json'));
    await settings.parent.create(recursive: true);
    final temporary = File('${settings.path}.tmp');
    await temporary.writeAsString(
      jsonEncode({
        'shared': _shared,
        'published': _published.toList(),
        'communityUrl': _community,
      }),
      flush: true,
    );
    await temporary.rename(settings.path);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _refresh?.cancel();
    try {
      await _queue;
      await client.close();
      await Future.wait(_packChecks.toList());
      await discovery.stop();
      await _host?.close();
    } finally {
      try {
        await _server.close(force: true);
      } finally {
        await _profileLock?.close();
        _activeProfiles.remove(_leasedProfile);
      }
    }
  }
}

/// Addresses usable on a private IPv4 LAN, including link-local networks.
bool isLocalShareAddress(InternetAddress ip) {
  if (ip.type != InternetAddressType.IPv4 || ip.isLoopback) return false;
  final b = ip.rawAddress;
  return b[0] == 10 ||
      (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
      (b[0] == 192 && b[1] == 168) ||
      (b[0] == 169 && b[1] == 254);
}
