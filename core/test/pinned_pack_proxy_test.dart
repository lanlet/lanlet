import 'dart:convert';
import 'dart:io';
import 'package:lanlet_core/lanlet_core.dart';
import 'package:test/test.dart';

void main() {
  test(
    'only completed top-level HTML navigation reports a launch; bootstrap, fetch, failure and downloads do not',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'proxy-navigation-',
      );
      final identity = await NodeIdentity.load(PackStore(directory));
      final upstream = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        identity.context(),
      );
      var status = 200;
      var attachment = false;
      var navigations = 0;
      upstream.listen((request) async {
        expect(
          request.headers.value('authorization'),
          'Basic ${base64Encode(utf8.encode('lanlet:secret'))}',
        );
        request.response.statusCode = status;
        request.response.headers.contentType = ContentType.html;
        if (attachment)
          request.response.headers.set(
            'content-disposition',
            'attachment; filename="page.html"',
          );
        request.response.write('<h1>Protected app</h1>');
        await request.response.close();
      });
      final proxy = await PinnedPackProxy.start(
        Uri(scheme: 'https', host: '127.0.0.1', port: upstream.port),
        identity.nodeId,
        'secret',
        port: 0,
        browserBootstrap: true,
        onNavigation: () async {
          navigations++;
        },
      );
      final browser = HttpClient();
      Future<HttpClientResponse> page(
        String cookie, {
        bool navigation = true,
      }) async {
        final request = await browser.getUrl(proxy.url);
        request.headers.set('cookie', cookie);
        if (navigation) {
          request.headers.set('sec-fetch-mode', 'navigate');
          request.headers.set('sec-fetch-dest', 'document');
          request.headers.set('sec-fetch-site', 'same-origin');
        }
        return request.close();
      }

      try {
        expect(navigations, 0);
        final request = await browser.getUrl(proxy.launchUrl);
        request.headers.set(
          'sec-fetch-site',
          'same-site',
        ); // Manager has a separate port.
        final bootstrap = await request.close();
        expect(bootstrap.statusCode, 200);
        final cookie =
            '${bootstrap.cookies.single.name}=${bootstrap.cookies.single.value}';
        expect(bootstrap.cookies.single.httpOnly, true);
        await bootstrap.drain<void>();
        expect(navigations, 0);
        await (await page(cookie, navigation: false)).drain<void>();
        expect(navigations, 0);
        status = 500;
        await (await page(cookie)).drain<void>();
        expect(navigations, 0);
        status = 200;
        attachment = true;
        await (await page(cookie)).drain<void>();
        expect(navigations, 0);
        attachment = false;
        await (await page(cookie)).drain<void>();
        await Future<void>.delayed(Duration.zero);
        expect(navigations, 1);
        await (await page(cookie)).drain<void>();
        expect(navigations, 1);
      } finally {
        browser.close(force: true);
        await proxy.close();
        await upstream.close(force: true);
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'failed pinned handshake sends no credentials and reports no navigation',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'proxy-pin-navigation-',
      );
      final identity = await NodeIdentity.load(PackStore(directory));
      final upstream = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        identity.context(),
      );
      var requests = 0, navigations = 0;
      upstream.listen((request) async {
        requests++;
        await request.response.close();
      });
      final proxy = await PinnedPackProxy.start(
        Uri(scheme: 'https', host: '127.0.0.1', port: upstream.port),
        '0' * 64,
        'secret',
        port: 0,
        onNavigation: () async {
          navigations++;
        },
      );
      final browser = HttpClient();
      try {
        final bootstrapRequest = await browser.getUrl(proxy.launchUrl);
        bootstrapRequest.followRedirects = false;
        final bootstrap = await bootstrapRequest.close();
        final cookie = bootstrap.cookies.single;
        await bootstrap.drain<void>();
        final request = await browser.getUrl(proxy.url);
        request.headers.set('cookie', '${cookie.name}=${cookie.value}');
        request.headers.set('sec-fetch-mode', 'navigate');
        request.headers.set('sec-fetch-dest', 'document');
        final response = await request.close();
        expect(response.statusCode, 502);
        await response.drain<void>();
        expect(requests, 0);
        expect(navigations, 0);
      } finally {
        browser.close(force: true);
        await proxy.close();
        await upstream.close(force: true);
        await directory.delete(recursive: true);
      }
    },
  );
}
