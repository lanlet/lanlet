import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:lanlet_core/lanlet_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory root;
  late PackStore store;
  late LanletHost host;
  late HttpClient browser;
  late PinnedNodeClient pinned;
  Future<File> archive(String id) async {
    final zip = Archive();
    for (final entry in {
      'manifest.json': jsonEncode({
        'id': id,
        'name': id,
        'version': '1.0.0',
        'entry': 'index.html',
      }),
      'index.html': '<h1>$id secret</h1>',
      'asset.txt': 'private asset',
    }.entries) {
      final data = utf8.encode(entry.value);
      zip.addFile(ArchiveFile(entry.key, data.length, data));
    }
    return File('${root.path}/$id.zip').writeAsBytes(ZipEncoder().encode(zip));
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('lanlet-access-');
    store = PackStore(Directory('${root.path}/store'));
    await store.install(await archive('test.protected'));
    await store.install(await archive('test.public'));
    host = await LanletHost.start(store, port: 0);
    pinned = PinnedNodeClient(host.nodeId);
    browser = HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..badCertificateCallback = (cert, address, port) => true;
  });
  tearDown(() async {
    pinned.close();
    browser.close(force: true);
    await host.close();
    await root.delete(recursive: true);
  });
  Future<HttpClientResponse> get(
    Uri uri, {
    Cookie? cookie,
    String? origin,
  }) async {
    final request = await browser.getUrl(uri);
    request.followRedirects = false;
    if (cookie != null) request.cookies.add(cookie);
    if (origin != null) request.headers.set('Origin', origin);
    return request.close();
  }

  Future<int> status(Future<HttpClientResponse> response) async {
    final result = await response;
    await result.drain<void>();
    return result.statusCode;
  }

  test(
    'node identity survives restart and name changes; pin rejects another node and plaintext',
    () async {
      final original = host.nodeId;
      await host.setNodeName('Kitchen');
      final details = await pinned.describe(
        Uri.parse('https://127.0.0.1:${host.securePort}'),
      );
      expect(details['nodeId'], original);
      expect(details['name'], 'Kitchen');
      final wrong = PinnedNodeClient(List.filled(64, '0').join());
      addTearDown(wrong.close);
      await expectLater(
        wrong.request(host.secureUrl('test.public'), password: 'saved'),
        throwsA(isA<HandshakeException>()),
      );
      await expectLater(
        pinned.request(host.localUrl('test.public'), password: 'saved'),
        throwsArgumentError,
      );
      await host.close();
      host = await LanletHost.start(store, port: 0);
      expect(host.nodeId, original);
      expect(host.nodeName, 'Kitchen');
    },
  );

  test(
    'password protects page, asset, files, upload, original archive and WS; public stays open',
    () async {
      await host.setAccess(
        'test.protected',
        PackAccess.password,
        password: 'correct',
      );
      final uri = host.secureUrl('test.protected');
      final zip = Uri.parse(
        'https://127.0.0.1:${host.securePort}/packs/test.protected.zip',
      );
      for (final path in [
        '/',
        '/asset.txt',
        '/_lanlet/files',
        '/_lanlet/files/00000000000000000000000000000000',
        '/_lanlet/ws',
      ]) {
        expect(
          await status(pinned.request(uri.resolve(path))),
          401,
          reason: path,
        );
      }
      expect(
        await status(
          pinned.request(uri.resolve('/_lanlet/files'), method: 'POST'),
        ),
        401,
      );
      expect(await status(pinned.request(zip)), 401);
      expect(await status(pinned.request(uri, password: 'correct')), 200);
      expect(
        await status(
          pinned.request(uri.resolve('/asset.txt'), password: 'correct'),
        ),
        200,
      );
      expect(await status(pinned.request(zip, password: 'correct')), 200);
      expect(await status(get(host.localUrl('test.public'))), 200);
      expect(await status(get(host.localUrl('test.protected'))), 200);
      expect(
        await status(
          get(host.localUrl('test.protected'), origin: 'http://other.invalid'),
        ),
        307,
      );
      expect(
        await status(pinned.request(uri, password: 'wrong')),
        anyOf(401, 429),
      );
    },
  );

  test(
    'password-only form issues scoped session; tickets are single use and policy changes revoke',
    () async {
      await host.setAccess(
        'test.protected',
        PackAccess.password,
        password: 'correct',
      );
      final uri = host.secureUrl('test.protected');
      final loginPage = await get(uri.resolve('/asset.txt'));
      final html = await utf8.decoder.bind(loginPage).join();
      expect(html, contains('type="password"'));
      expect(html, isNot(contains('name="username"')));
      expect(loginPage.headers.value('www-authenticate'), isNull);
      final login = await browser.postUrl(
        uri.resolve('/_lanlet/login?return=/asset.txt'),
      );
      login.followRedirects = false;
      login.headers.contentType = ContentType(
        'application',
        'x-www-form-urlencoded',
      );
      login.headers.set('Origin', uri.origin);
      login.write('password=correct');
      final result = await login.close();
      expect(result.statusCode, 303);
      expect(result.headers.value('location'), '/asset.txt');
      final cookie = result.cookies.single;
      expect(cookie.secure && cookie.httpOnly, isTrue);
      expect(cookie.sameSite, SameSite.strict);
      await result.drain<void>();
      expect(await status(get(uri.resolve('/asset.txt'), cookie: cookie)), 200);
      await host.setAccess(
        'test.public',
        PackAccess.password,
        password: 'another',
      );
      expect(
        await status(get(host.secureUrl('test.public'), cookie: cookie)),
        401,
      );
      final session = await pinned.request(
        uri.resolve('/_lanlet/session'),
        method: 'POST',
        password: 'correct',
      );
      final ticket =
          (jsonDecode(await utf8.decoder.bind(session).join())
              as Map)['ticket'];
      expect(
        await status(get(uri.resolve('/_lanlet/open?ticket=$ticket'))),
        303,
      );
      expect(
        await status(get(uri.resolve('/_lanlet/open?ticket=$ticket'))),
        401,
      );
      await host.setAccess(
        'test.protected',
        PackAccess.password,
        password: 'changed',
      );
      expect(await status(get(uri, cookie: cookie)), 401);
      expect(await status(pinned.request(uri, password: 'correct')), 401);
      final wrongLogin = await browser.postUrl(
        uri.resolve('/_lanlet/login?return=/asset.txt'),
      );
      wrongLogin.followRedirects = false;
      wrongLogin.headers.contentType = ContentType(
        'application',
        'x-www-form-urlencoded',
      );
      wrongLogin.write('password=wrong');
      final retry = await wrongLogin.close();
      expect(retry.statusCode, 303);
      final retryPage = await get(
        uri.resolve(retry.headers.value('location')!),
      );
      expect(
        await utf8.decoder.bind(retryPage).join(),
        contains('role="alert"'),
      );
      await retry.drain<void>();
      await host.setAccess('test.protected', PackAccess.closed);
      expect(await status(pinned.request(uri, password: 'changed')), 403);
      expect(await status(get(host.localUrl('test.protected'))), 200);
      expect(
        await status(
          get(host.localUrl('test.protected'), origin: 'http://other.invalid'),
        ),
        403,
      );
    },
  );

  test(
    'LAN-facing HTTP has no local privilege and closed/password preserve local runtime',
    () async {
      final addresses =
          (await NetworkInterface.list(type: InternetAddressType.IPv4))
              .expand((interface) => interface.addresses)
              .where((address) => !address.isLoopback)
              .toList();
      if (addresses.isEmpty) {
        markTestSkipped('No LAN interface');
        return;
      }
      await host.close();
      host = await LanletHost.start(store, port: 0, shared: true);
      final local = host.localUrl('test.protected');
      final remote = local.replace(host: addresses.first.address);
      expect(await status(get(remote)), 200);
      await host.setAccess(
        'test.protected',
        PackAccess.password,
        password: 'secret',
      );
      final redirect = await get(remote.resolve('/asset.txt'));
      expect(redirect.statusCode, 307);
      expect(Uri.parse(redirect.headers.value('location')!).scheme, 'https');
      await redirect.drain<void>();
      final rejected = await browser.postUrl(remote.resolve('/_lanlet/files'));
      expect(await status(rejected.close()), 426);
      expect(await status(get(local)), 200);
      await host.setAccess('test.protected', PackAccess.closed);
      expect(await status(get(remote)), 403);
      expect(
        await status(
          get(
            Uri.parse(
              'http://${addresses.first.address}:${host.port}/packs/test.protected.zip',
            ),
          ),
        ),
        403,
      );
      expect(await status(get(local)), 200);
      expect(host.localUrl('test.protected'), local);
    },
  );

  test(
    'password change closes live websocket and survives host restart',
    () async {
      await host.setAccess(
        'test.protected',
        PackAccess.password,
        password: 'correct',
      );
      final uri = host.secureUrl('test.protected');
      final socket = await WebSocket.connect(
        uri.resolve('/_lanlet/ws').replace(scheme: 'wss').toString(),
        customClient: browser,
        headers: {
          'Authorization':
              'Basic ${base64Encode(utf8.encode('lanlet:correct'))}',
        },
      );
      final done = Completer<void>();
      socket.listen((_) {}, onDone: done.complete);
      await host.setAccess('test.protected', PackAccess.closed);
      await done.future.timeout(const Duration(seconds: 3));
      await host.close();
      host = await LanletHost.start(store, port: 0);
      expect(host.accessFor('test.protected'), PackAccess.closed);
      expect(
        await status(pinned.request(host.secureUrl('test.protected'))),
        403,
      );
      expect(await status(get(host.localUrl('test.protected'))), 200);
    },
  );
}
