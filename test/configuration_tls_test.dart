import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tvbox_flutter/data/repositories.dart';
import 'package:tvbox_flutter/domain/models.dart';

void main() {
  test('downloads and saves a configuration from an HTTP URL', () async {
    SharedPreferences.setMockInitialValues({});
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      request.response.write('''
        {"sites":[{"key":"fixture","type":1,
          "api":"https://catalog.example/api.php"}]}
      ''');
      unawaited(request.response.close());
    });
    final uri = Uri.http('127.0.0.1:${server.port}', '/feeds/config.json');
    final repository = LocalSourceRepository();

    await repository.importConfiguration(
      await repository.fetchConfiguration(uri),
    );

    expect((await repository.listSources()).single.key, 'fixture');
  });

  test('follows a configuration redirect to a different HTTP origin', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final destination = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => destination.close(force: true));
    final target = Uri.http('127.0.0.1:${destination.port}', '/feed.json');
    server.listen((request) {
      unawaited(request.response.redirect(target));
    });
    destination.listen((request) {
      request.response.write('{"fixture":"redirected"}');
      unawaited(request.response.close());
    });

    expect(
      await LocalSourceRepository().fetchConfiguration(
        Uri.http('127.0.0.1:${server.port}', '/config.json'),
      ),
      '{"fixture":"redirected"}',
    );
  });

  test(
    'configuration URL rejects an untrusted certificate by default',
    () async {
      final fixture = await _TlsFixture.start();
      addTearDown(fixture.close);

      await expectLater(
        LocalSourceRepository().fetchConfiguration(fixture.uri),
        throwsA(
          isA<HttpException>().having(
            (error) => error.message,
            'message',
            contains('证书验证失败'),
          ),
        ),
      );
    },
  );

  test(
    'an explicit exception fetches the supplied HTTPS configuration URL',
    () async {
      final fixture = await _TlsFixture.start();
      addTearDown(fixture.close);

      final body = await LocalSourceRepository().fetchConfiguration(
        fixture.uri,
        allowUntrustedCertificate: true,
      );

      expect(body, '{"fixture":"configuration"}');
    },
  );

  test(
    'certificate exception rejects a cross-origin redirect before following it',
    () async {
      final fixture = await _TlsFixture.start(
        redirectTo: Uri.https('other.example', '/config.json'),
      );
      addTearDown(fixture.close);

      await expectLater(
        LocalSourceRepository().fetchConfiguration(
          fixture.uri,
          allowUntrustedCertificate: true,
        ),
        throwsA(
          isA<HttpException>().having(
            (error) => error.message,
            'message',
            contains('不跟随重定向'),
          ),
        ),
      );
      expect(fixture.requestCount, 1);
    },
  );

  test(
    'certificate exception does not extend to a different URL path',
    () async {
      final fixture = await _TlsFixture.start(sameOriginRedirect: true);
      addTearDown(fixture.close);

      await expectLater(
        LocalSourceRepository().fetchConfiguration(
          fixture.uri,
          allowUntrustedCertificate: true,
        ),
        throwsA(
          isA<HttpException>().having(
            (error) => error.message,
            'message',
            contains('不跟随重定向'),
          ),
        ),
      );
      expect(fixture.requestCount, 1);
    },
  );

  test(
    'configuration exception does not change catalog TLS verification',
    () async {
      final fixture = await _TlsFixture.start();
      addTearDown(fixture.close);
      await LocalSourceRepository().fetchConfiguration(
        fixture.uri,
        allowUntrustedCertificate: true,
      );

      final client = IOClient(HttpClient());
      addTearDown(client.close);
      final catalog = TvboxJsonCatalogRepository(client);
      final source = SourceConfig(
        key: 'tls-fixture',
        name: 'TLS fixture',
        api: fixture.uri,
      );

      await expectLater(
        catalog.categories(source),
        throwsA(isA<HandshakeException>()),
      );
    },
  );
}

class _TlsFixture {
  _TlsFixture(
    this._directory,
    this._server,
    this._subscription,
    this._requestCount,
  );

  final Directory _directory;
  final HttpServer _server;
  final StreamSubscription<HttpRequest> _subscription;
  final int Function() _requestCount;

  Uri get uri => Uri.https('127.0.0.1:${_server.port}', '/config.json');
  int get requestCount => _requestCount();

  static Future<_TlsFixture> start({
    Uri? redirectTo,
    bool sameOriginRedirect = false,
  }) async {
    final directory = await Directory.systemTemp.createTemp(
      'tvbox-config-tls-test-',
    );
    final certificatePath = '${directory.path}/server.crt';
    final keyPath = '${directory.path}/server.key';
    final result = await Process.run('openssl', [
      'req',
      '-x509',
      '-newkey',
      'rsa:2048',
      '-keyout',
      keyPath,
      '-out',
      certificatePath,
      '-days',
      '1',
      '-nodes',
      '-subj',
      '/CN=127.0.0.1',
    ]);
    if (result.exitCode != 0) {
      await directory.delete(recursive: true);
      throw StateError('无法为 HTTPS 测试创建临时证书');
    }

    final context = SecurityContext()
      ..useCertificateChain(certificatePath)
      ..usePrivateKey(keyPath);
    final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      context,
    );
    var requestCount = 0;
    final subscription = server.listen((request) {
      requestCount++;
      if (redirectTo != null || sameOriginRedirect) {
        request.response
          ..statusCode = HttpStatus.found
          ..headers.set(
            HttpHeaders.locationHeader,
            (sameOriginRedirect
                    ? request.requestedUri.replace(path: '/redirected.json')
                    : redirectTo!)
                .toString(),
          );
      } else {
        request.response
          ..headers.contentType = ContentType.json
          ..write('{"fixture":"configuration"}');
      }
      unawaited(request.response.close());
    });
    return _TlsFixture(directory, server, subscription, () => requestCount);
  }

  Future<void> close() async {
    await _subscription.cancel();
    await _server.close(force: true);
    await _directory.delete(recursive: true);
  }
}
