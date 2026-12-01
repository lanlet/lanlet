import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:lanlet_core/src/host.dart';
import 'package:lanlet_core/src/store.dart';
import 'package:test/test.dart';

void main() {
  late Directory directory;
  late PackStore store;
  late HttpClient client;
  LanletHost? host;

  Future<File> archive(
    String id, {
    String version = '1.0.0',
    String entry = 'index.html',
  }) async {
    final zip = Archive();
    for (final item in {
      'manifest.json': jsonEncode({
        'id': id,
        'name': id,
        'version': version,
        'entry': entry,
      }),
      entry: '<!doctype html><title>$id $version</title>',
      'assets/data.txt': '0123456789',
    }.entries) {
      final bytes = utf8.encode(item.value);
      zip.addFile(ArchiveFile(item.key, bytes.length, bytes));
    }
    return File(
      '${directory.path}/$id-$version.zip',
    ).writeAsBytes(ZipEncoder().encode(zip));
  }

  Future<HttpClientResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
  }) async {
    final request = await client.getUrl(uri);
    headers.forEach(request.headers.set);
    return request.close();
  }

  Future<HttpClientResponse> upload(
    Uri origin,
    String name,
    String content, {
    String? browserOrigin,
    String type = 'application/octet-stream',
  }) async {
    final request = await client.postUrl(
      origin.resolve('/_lanlet/files').replace(queryParameters: {'name': name}),
    );
    request.headers.set('content-type', type);
    if (browserOrigin != null) request.headers.set('origin', browserOrigin);
    request.write(content);
    return request.close();
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('lanlet-host-test-');
    store = PackStore(Directory('${directory.path}/store'));
    client = HttpClient();
    await store.install(await archive('test.one'));
    await store.install(await archive('test.two'));
  });
  tearDown(() async {
    client.close(force: true);
    await host?.close();
    host = null;
    await directory.delete(recursive: true);
  });

  test(
    'simultaneous packs preserve their origins through update and restart',
    () async {
      host = await LanletHost.start(store, port: 0);
      final first = host!.localUrl('test.one');
      final second = host!.localUrl('test.two');
      expect(first.origin, isNot(second.origin));
      expect(
        await utf8.decoder.bind(await get(first)).join(),
        contains('test.one 1.0.0'),
      );
      expect(
        await utf8.decoder.bind(await get(second)).join(),
        contains('test.two 1.0.0'),
      );
      await store.install(await archive('test.one', version: '1.1.0'));
      await host!.refresh();
      expect(host!.localUrl('test.one'), first);
      expect(
        await utf8.decoder.bind(await get(first)).join(),
        contains('test.one 1.1.0'),
      );
      await host!.close();
      host = await LanletHost.start(store, port: 0);
      expect(host!.localUrl('test.one'), first);
    },
  );

  test(
    'refresh rolls back staged listeners and revisions when a new port is occupied',
    () async {
      host = await LanletHost.start(store, port: 0);
      final original = host!.localUrl('test.one');
      await store.install(await archive('test.one', version: '1.1.0'));
      final staged = await store.install(await archive('test.three'));
      final blocked = await store.install(await archive('test.four'));
      final blocker = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        blocked.port,
      );
      try {
        await expectLater(host!.refresh(), throwsA(isA<SocketException>()));
        expect(
          await utf8.decoder.bind(await get(original)).join(),
          contains('1.0.0'),
        );
        expect(() => host!.localUrl('test.three'), throwsArgumentError);
        final free = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          staged.port,
        );
        await free.close();
      } finally {
        await blocker.close();
      }
      await host!.refresh();
      expect(
        await utf8.decoder.bind(await get(original)).join(),
        contains('1.1.0'),
      );
      expect(
        await utf8.decoder.bind(await get(host!.localUrl('test.three'))).join(),
        contains('test.three'),
      );
    },
  );

  test(
    'nested entries and directory indexes redirect to preserve relative asset paths',
    () async {
      await store.install(
        await archive('test.nested', entry: 'site/index.html'),
      );
      host = await LanletHost.start(store, port: 0);
      final origin = host!.localUrl('test.nested');
      for (final route in ['/', '/site']) {
        final request = await client.getUrl(origin.resolve(route));
        request.followRedirects = false;
        final response = await request.close();
        expect(response.statusCode, 307);
        expect(
          response.headers.value('location'),
          route == '/' ? '/site/index.html' : '/site/',
        );
        await response.drain<void>();
      }
      expect(
        await utf8.decoder.bind(await get(origin)).join(),
        contains('test.nested'),
      );
      expect(
        await utf8.decoder.bind(await get(origin.resolve('/site'))).join(),
        contains('test.nested'),
      );
    },
  );

  test(
    'startup clears interrupted uploads and catalog explains empty and private states',
    () async {
      final uploads = (await store.list())
          .firstWhere((pack) => pack.id == 'test.one')
          .sharedFiles;
      await uploads.create(recursive: true);
      await File('${uploads.path}/unfinished.part').writeAsString('partial');
      await File('${uploads.path}/orphan.bin').writeAsString('orphan');
      host = await LanletHost.start(store, port: 0);
      expect(await uploads.list().toList(), isEmpty);
      final catalog = Uri.parse('http://127.0.0.1:${host!.port}/');
      final response = await get(catalog);
      expect(
        response.headers.value('content-security-policy'),
        contains("style-src 'unsafe-inline'"),
      );
      final page = await utf8.decoder.bind(response).join();
      expect(page, contains('仅自己使用'));
      expect(page, contains('版本 1.0.0'));
      expect(page, contains('下载功能包'));
      await store.remove('test.one');
      await store.remove('test.two');
      await host!.refresh();
      expect(
        await utf8.decoder.bind(await get(catalog)).join(),
        contains('这里还在准备中'),
      );
      await host!.close();
      await host!.close();
    },
  );

  test(
    'streamed files persist, support ranges, and isolate packs and active content',
    () async {
      host = await LanletHost.start(store, port: 0);
      final origin = host!.localUrl('test.one');
      final other = host!.localUrl('test.two');
      final response = await upload(
        origin,
        'photo.png',
        '0123456789',
        browserOrigin: origin.origin,
      );
      expect(response.statusCode, 201);
      final record =
          jsonDecode(await utf8.decoder.bind(response).join()) as Map;
      expect(record['size'], 10);
      final file = origin.resolve('/_lanlet/files/${record['id']}');
      final range = await get(file, headers: {'range': 'bytes=2-5'});
      expect(range.statusCode, 206);
      expect(range.headers.value('content-range'), 'bytes 2-5/10');
      expect(await utf8.decoder.bind(range).join(), '2345');
      final suffix = await get(file, headers: {'range': 'bytes=-3'});
      expect(await utf8.decoder.bind(suffix).join(), '789');
      final invalid = await get(file, headers: {'range': 'bytes=999-'});
      expect(invalid.statusCode, 416);
      await invalid.drain<void>();
      final forbidden = await get(file, headers: {'origin': other.origin});
      expect(forbidden.statusCode, 403);
      await forbidden.drain<void>();
      final sameSite = await get(
        file,
        headers: {'sec-fetch-site': 'same-site'},
      );
      expect(sameSite.statusCode, 403);
      await sameSite.drain<void>();
      final missing = await get(other.resolve(file.path));
      expect(missing.statusCode, 404);
      await missing.drain<void>();
      final otherFiles = await get(other.resolve('/_lanlet/files'));
      expect(jsonDecode(await utf8.decoder.bind(otherFiles).join()), isEmpty);
      final script = await upload(
        origin,
        'evil.html',
        '<script>alert(1)</script>',
      );
      final scriptRecord =
          jsonDecode(await utf8.decoder.bind(script).join()) as Map;
      final scriptResponse = await get(
        origin.resolve('/_lanlet/files/${scriptRecord['id']}'),
      );
      expect(
        scriptResponse.headers.contentType!.mimeType,
        'application/octet-stream',
      );
      expect(
        scriptResponse.headers.value('content-disposition'),
        startsWith('attachment;'),
      );
      expect(
        scriptResponse.headers.value('content-security-policy'),
        contains('sandbox'),
      );
      await scriptResponse.drain<void>();
      await host!.close();
      host = await LanletHost.start(store, port: 0);
      final list = await get(origin.resolve('/_lanlet/files'));
      expect(jsonDecode(await utf8.decoder.bind(list).join()), hasLength(2));
    },
  );

  for (final legacy in [false, true]) {
    test(
      'updates retain shared files; uninstall and rapid reinstall clear files and old uploads (legacy=$legacy)',
      () async {
        if (legacy) {
          final indexFile = File('${store.root.path}/installed.json');
          final index = jsonDecode(await indexFile.readAsString()) as Map;
          (index['test.one'] as Map).remove('installationId');
          await indexFile.writeAsString(jsonEncode(index));
        }
        host = await LanletHost.start(store, port: 0);
        final origin = host!.localUrl('test.one');
        final initial = (await store.list()).firstWhere(
          (pack) => pack.id == 'test.one',
        );
        final uploaded = await upload(
          origin,
          'keep.txt',
          'private shared content',
        );
        expect(uploaded.statusCode, 201);
        final record =
            jsonDecode(await utf8.decoder.bind(uploaded).join()) as Map;
        final update = await store.install(
          await archive('test.one', version: '1.1.0'),
        );
        await host!.refresh();
        expect(update.sharedFiles.path, initial.sharedFiles.path);
        expect(
          await utf8.decoder
              .bind(await get(origin.resolve('/_lanlet/files/${record['id']}')))
              .join(),
          'private shared content',
        );
        expect(
          await initial.web.exists(),
          isTrue,
          reason: 'A running Host may still serve an older revision',
        );

        final socket = await Socket.connect(origin.host, origin.port);
        final reply = utf8.decoder.bind(socket).join();
        socket.write(
          'POST /_lanlet/files?name=late.txt HTTP/1.1\r\nHost: ${origin.host}:${origin.port}\r\nContent-Type: application/octet-stream\r\nContent-Length: 10\r\nConnection: close\r\n\r\n01234',
        );
        await socket.flush();
        final deadline = DateTime.now().add(const Duration(seconds: 3));
        while (!(await initial.sharedFiles.list().toList()).any(
          (file) => file.path.endsWith('.part'),
        )) {
          if (DateTime.now().isAfter(deadline)) fail('Upload did not start');
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        await store.remove('test.one');
        final remaining = await initial.sharedFiles.exists()
            ? await initial.sharedFiles.list(recursive: true).toList()
            : <FileSystemEntity>[];
        expect(
          remaining.whereType<File>().every(
            (file) => file.path.endsWith('.part'),
          ),
          isTrue,
        );
        expect(
          await File(
            '${initial.sharedFiles.path}/${record['id']}.bin',
          ).exists(),
          isFalse,
        );
        expect(
          await File(
            '${initial.sharedFiles.path}/${record['id']}.json',
          ).exists(),
          isFalse,
        );
        final reinstalled = await store.install(await archive('test.one'));
        expect(reinstalled.port, initial.port);
        expect(reinstalled.installationId, isNot(initial.installationId));
        await host!.refresh();
        // Publish into the new installation while the old upload is still open.
        final fresh = await upload(origin, 'fresh.txt', 'new');
        expect(fresh.statusCode, 201);
        final freshRecord =
            jsonDecode(await utf8.decoder.bind(fresh).join()) as Map;
        socket.write('56789');
        await socket.flush();
        expect(
          await reply.timeout(const Duration(seconds: 5)),
          contains('410'),
        );
        socket.destroy();
        final records =
            jsonDecode(
                  await utf8.decoder
                      .bind(await get(origin.resolve('/_lanlet/files')))
                      .join(),
                )
                as List;
        expect(records.map((record) => record['id']), [freshRecord['id']]);
        expect(
          await utf8.decoder
              .bind(
                await get(
                  origin.resolve('/_lanlet/files/${freshRecord['id']}'),
                ),
              )
              .join(),
          'new',
        );
        expect(
          await initial.sharedFiles.exists()
              ? (await initial.sharedFiles.list(recursive: true).toList())
                    .whereType<File>()
                    .any((file) => file.path.endsWith('.part'))
              : false,
          isFalse,
        );
        if (!legacy) expect(await initial.sharedFiles.exists(), isFalse);
        final stale = await get(
          origin.resolve('/_lanlet/files/${record['id']}'),
        );
        expect(stale.statusCode, 404);
        await stale.drain<void>();
      },
    );
  }

  test(
    'shutdown prunes stale immutable code revisions after requests have stopped',
    () async {
      host = await LanletHost.start(store, port: 0);
      final first = (await store.list()).firstWhere(
        (pack) => pack.id == 'test.one',
      );
      final next = await store.install(
        await archive('test.one', version: '1.1.0'),
      );
      expect(await first.web.exists(), isTrue);
      await host!.refresh();
      expect(await first.web.exists(), isTrue);
      await host!.close();
      expect(await first.web.exists(), isFalse);
      expect(await next.web.exists(), isTrue);
    },
  );

  test(
    'rejects rebinding, cross-origin forms, unsafe names, and oversize bodies',
    () async {
      host = await LanletHost.start(store, port: 0);
      final origin = host!.localUrl('test.one');
      for (final response in [
        await get(origin, headers: {'host': 'evil.example:${origin.port}'}),
        await upload(
          origin,
          'a.txt',
          'bad',
          browserOrigin: 'https://evil.example',
        ),
      ]) {
        expect(response.statusCode, 403);
        await response.drain<void>();
      }
      final form = await upload(origin, 'a.txt', 'bad', type: 'text/plain');
      expect(form.statusCode, 415);
      await form.drain<void>();
      final name = await upload(origin, '../bad', 'bad');
      expect(name.statusCode, 400);
      await name.drain<void>();
      // Header limit is rejected before the host waits for the large body.
      final socket = await Socket.connect(origin.host, origin.port);
      socket.write(
        'POST /_lanlet/files?name=large.bin HTTP/1.1\r\nHost: ${origin.host}:${origin.port}\r\nContent-Type: application/octet-stream\r\nContent-Length: 1073741825\r\nConnection: close\r\n\r\n',
      );
      await socket.flush();
      final reply = await utf8.decoder
          .bind(socket)
          .join()
          .timeout(const Duration(seconds: 5));
      expect(reply, contains('413'));
      socket.destroy();
    },
  );

  test(
    'WebSocket peers broadcast, target, leave, and isolate channels',
    () async {
      host = await LanletHost.start(store, port: 0);
      final origin = host!.localUrl('test.one');
      final uri = origin
          .resolve('/_lanlet/ws?channel=chat')
          .replace(scheme: 'ws');
      final one = await WebSocket.connect(
        uri.toString(),
        headers: {'Origin': origin.origin},
      );
      final first = StreamIterator<dynamic>(one);
      await first.moveNext();
      final firstId = (jsonDecode(first.current as String) as Map)['id'];
      final two = await WebSocket.connect(
        uri.toString(),
        headers: {'Origin': origin.origin},
      );
      final second = StreamIterator<dynamic>(two);
      await second.moveNext();
      final welcome = jsonDecode(second.current as String) as Map;
      expect(welcome['peers'], [firstId]);
      final secondId = welcome['id'];
      await first.moveNext();
      expect(jsonDecode(first.current as String), {
        'type': 'join',
        'id': secondId,
      });
      one.add(
        jsonEncode({
          'type': 'send',
          'data': {'hello': true},
        }),
      );
      await second.moveNext();
      expect(jsonDecode(second.current as String), {
        'type': 'message',
        'from': firstId,
        'data': {'hello': true},
      });
      two.add(jsonEncode({'type': 'send', 'to': firstId, 'data': 'direct'}));
      await first.moveNext();
      expect((jsonDecode(first.current as String) as Map)['data'], 'direct');
      final isolated = await WebSocket.connect(
        uri.replace(query: 'channel=other').toString(),
      );
      final isolatedEvents = StreamIterator<dynamic>(isolated);
      await isolatedEvents.moveNext();
      expect(
        (jsonDecode(isolatedEvents.current as String) as Map)['peers'],
        isEmpty,
      );
      await two.close();
      await first.moveNext();
      expect(jsonDecode(first.current as String), {
        'type': 'leave',
        'id': secondId,
      });
      await first.cancel();
      await second.cancel();
      await isolatedEvents.cancel();
      await one.close();
      await isolated.close();
    },
  );

  test(
    'LAN catalog publishes only selected packs and the original downloadable ZIP',
    () async {
      final addresses =
          (await NetworkInterface.list(type: InternetAddressType.IPv4))
              .expand((nic) => nic.addresses)
              .where((address) => !address.isLoopback)
              .toList();
      if (addresses.isEmpty) return;
      final apk = await File(
        '${directory.path}/fixture.apk',
      ).writeAsBytes([1, 2, 3, 4]);
      host = await LanletHost.start(
        store,
        port: 0,
        shared: true,
        published: {'test.one'},
        apk: apk,
      );
      final catalog = Uri(
        scheme: 'http',
        host: addresses.first.address,
        port: host!.port,
      );
      final page = await utf8.decoder.bind(await get(catalog)).join();
      expect(page, contains('test.one'));
      expect(page, isNot(contains('test.two')));
      expect(page, contains('下载 Lanlet APK'));
      final apkDownload = await get(catalog.resolve('/lanlet.apk'));
      expect(
        apkDownload.headers.contentType!.mimeType,
        'application/vnd.android.package-archive',
      );
      expect(
        await apkDownload.fold<List<int>>(
          [],
          (bytes, chunk) => bytes..addAll(chunk),
        ),
        [1, 2, 3, 4],
      );
      final packs = await store.list();
      final first = packs.firstWhere((pack) => pack.id == 'test.one');
      final app = catalog.replace(port: first.port);
      expect(
        await utf8.decoder.bind(await get(app)).join(),
        contains('test.one'),
      );
      final download = await get(catalog.resolve('/packs/test.one.zip'));
      expect(
        await download.fold<List<int>>(
          [],
          (bytes, chunk) => bytes..addAll(chunk),
        ),
        await first.archive.readAsBytes(),
      );
      final privateDownload = await get(catalog.resolve('/packs/test.two.zip'));
      expect(privateDownload.statusCode, 404);
      await privateDownload.drain<void>();
      final privatePack = packs.firstWhere((pack) => pack.id == 'test.two');
      await expectLater(
        get(catalog.replace(port: privatePack.port)),
        throwsA(isA<SocketException>()),
      );
    },
  );
}
