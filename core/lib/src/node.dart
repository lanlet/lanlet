import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:io';
import 'dart:isolate';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'store.dart';

/// The certificate fingerprint is the node identity. A name/IP is never proof.
class NodeIdentity {
  NodeIdentity._(this.certificatePem, this._privateKeyPem, this.name);
  final String certificatePem;
  final String _privateKeyPem;
  String name;
  String get nodeId => sha256
      .convert(CryptoUtils.getBytesFromPEMString(certificatePem))
      .toString();
  SecurityContext context() => SecurityContext()
    ..useCertificateChainBytes(utf8.encode(certificatePem))
    ..usePrivateKeyBytes(utf8.encode(_privateKeyPem));

  static Future<NodeIdentity> load(PackStore store) =>
      store.withHostMetadata(() async {
        final file = File(p.join(store.root.path, 'node-identity.json'));
        if (!await file.exists()) {
          final value = await Isolate.run(() {
            final pair = CryptoUtils.generateEcKeyPair();
            final private = pair.privateKey as ECPrivateKey;
            final csr = X509Utils.generateEccCsrPem(
              {'CN': 'Lanlet'},
              private,
              pair.publicKey as ECPublicKey,
            );
            return {
              'certificate': X509Utils.generateSelfSignedCertificate(
                private,
                csr,
                3650,
              ),
              'privateKey': CryptoUtils.encodeEcPrivateKeyToPem(private),
              'name': 'Lanlet',
            };
          });
          await writePrivateJson(file, value);
        }
        final value = jsonDecode(await file.readAsString()) as Map;
        return NodeIdentity._(
          value['certificate'] as String,
          value['privateKey'] as String,
          value['name'] as String,
        );
      });

  Future<void> rename(PackStore store, String value) async {
    value = value.trim();
    if (value.isEmpty ||
        value.length > 80 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
      throw ArgumentError('Node name must contain 1–80 printable characters');
    }
    await store.withHostMetadata(
      () => writePrivateJson(
        File(p.join(store.root.path, 'node-identity.json')),
        {
          'certificate': certificatePem,
          'privateKey': _privateKeyPem,
          'name': value,
        },
      ),
    );
    name = value;
  }
}

Future<void> writePrivateJson(File file, Object data) async {
  final temp = File('${file.path}.tmp');
  await temp.create();
  if (!Platform.isWindows) {
    final result = await Process.run('chmod', ['600', temp.path]);
    if (result.exitCode != 0)
      throw FileSystemException('Cannot protect node secrets', temp.path);
  }
  await temp.writeAsString(jsonEncode(data), flush: true);
  await temp.rename(file.path);
}

/// No credential is sent until TLS proves possession of the previously pinned
/// certificate. Redirects are deliberately disabled to keep the trust boundary.
class PinnedNodeClient {
  PinnedNodeClient(this.nodeId) {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(nodeId))
      throw ArgumentError('Invalid node ID');
    _client = HttpClient(context: SecurityContext(withTrustedRoots: false));
    _client.badCertificateCallback = (cert, host, port) =>
        sha256.convert(cert.der).toString() == nodeId;
    _client.connectionTimeout = const Duration(seconds: 10);
  }
  final String nodeId;
  late final HttpClient _client;

  Future<HttpClientResponse> request(
    Uri uri, {
    String method = 'GET',
    String? password,
  }) async {
    if (uri.scheme != 'https' || uri.userInfo.isNotEmpty)
      throw ArgumentError('Pinned requests require HTTPS');
    final request = await _client.openUrl(method, uri);
    request.followRedirects = false;
    if (password != null)
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Basic ${base64Encode(utf8.encode('lanlet:$password'))}',
      );
    return request.close();
  }

  Future<Map<String, dynamic>> describe(Uri catalog) async {
    Future<Map<String, dynamic>> read() async {
      final response = await request(catalog.resolve('/_lanlet/node'));
      if (response.statusCode != 200)
        throw const HttpException('Node description unavailable');
      final bytes = BytesBuilder();
      await for (final chunk in response) {
        if (bytes.length + chunk.length > 1024 * 1024)
          throw const FormatException('Node description exceeds 1 MiB');
        bytes.add(chunk);
      }
      final value = jsonDecode(utf8.decode(bytes.takeBytes()));
      if (value is! Map<String, dynamic> || value['nodeId'] != nodeId)
        throw const HandshakeException('Node identity mismatch');
      bool validPort(dynamic port) => port is int && port >= 1 && port <= 65535;
      bool label(dynamic value, int max) =>
          value is String &&
          value.isNotEmpty &&
          value.length <= max &&
          !RegExp(r'[\x00-\x1f\x7f]').hasMatch(value);
      if (value['protocol'] != 1 ||
          !label(value['name'], 80) ||
          !validPort(value['port']) ||
          !validPort(value['securePort']) ||
          value['packs'] is! List)
        throw const FormatException('Invalid node description');
      final ids = <String>{};
      for (final pack in value['packs'] as List) {
        if (pack is! Map ||
            !label(pack['id'], 96) ||
            !RegExp(
              r'^[a-z0-9]+(?:[.-][a-z0-9]+)*$',
            ).hasMatch(pack['id'] as String) ||
            !ids.add(pack['id'] as String) ||
            !label(pack['name'], 160) ||
            !label(pack['version'], 64) ||
            !validPort(pack['port']) ||
            !validPort(pack['securePort']) ||
            !['public', 'password', 'closed'].contains(pack['access']))
          throw const FormatException('Invalid node pack description');
      }
      return value;
    }

    try {
      return await read().timeout(const Duration(seconds: 10));
    } catch (_) {
      // Cancel a trickling/oversized response as well as the awaiting future.
      _client.close(force: true);
      rethrow;
    }
  }

  void close() => _client.close(force: true);
}
