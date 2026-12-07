import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:tvbox_flutter/data/repositories.dart';
import 'package:tvbox_flutter/domain/models.dart';

void main() {
  group('SourceCatalog', () {
    test('maps type=1 JSON categories, cards, detail, and playback URL', () async {
      final source = SourceCatalog.fromJson('''
        {"sites":[{"key":"json-fixture","name":"JSON fixture","type":1,
          "api":"https://api.fixture.test/api.php","searchable":1}]}
      ''').sources.single;
      final client = MockClient((request) async {
        expect(request.url.scheme, 'https');
        switch (request.url.queryParameters['ac']) {
          case 'list' when !request.url.queryParameters.containsKey('t'):
            return http.Response(
              jsonEncode({
                'class': [
                  {'type_id': 7, 'type_name': 'Fixture category'},
                ],
              }),
              200,
            );
          case 'list':
            expect(request.url.queryParameters['t'], '7');
            return http.Response(
              jsonEncode({
                'list': [
                  {
                    'vod_id': 42,
                    'vod_name': 'Fixture video',
                    'vod_content': 'Generated media only',
                    'type_id': 7,
                  },
                ],
              }),
              200,
            );
          case 'detail':
            expect(request.url.queryParameters['ids'], '42');
            return http.Response(
              jsonEncode({
                'list': [
                  {
                    'vod_id': 42,
                    'vod_name': 'Fixture video detail',
                    'vod_content': 'Local source contract fixture',
                    'vod_play_url': 'MP4\$/media/test.mp4',
                  },
                ],
              }),
              200,
            );
          default:
            return http.Response('Unexpected API action', 400);
        }
      });
      addTearDown(client.close);
      final repository = TvboxJsonCatalogRepository(client);

      final categories = await repository.categories(source);
      expect(categories, hasLength(1));
      expect(categories.single, isA<Category>());
      expect(categories.single.id, '7');
      expect(categories.single.name, 'Fixture category');
      final items = await repository.items(source, categoryId: '7');
      expect(items, hasLength(1));
      expect(items.single.title, 'Fixture video');
      final detail = await repository.detail(source, items.single);
      expect(detail.title, 'Fixture video detail');
      expect(
        (await repository.resolve(source, detail, 'MP4')).uri,
        Uri.https('api.fixture.test', '/media/test.mp4'),
      );
    });

    test('accepts sources with different integer types', () {
      final catalog = SourceCatalog.fromJson('''
        {"sites":[
          {"key":"script","name":"Script source","type":3,
           "api":"https://catalog.example/provider.js","searchable":1},
          {"key":"xml","type":0,"api":"https://example.com/xml"},
          {"key":"custom","type":99,"api":"https://example.com/custom"}
        ]}
      ''');

      expect(catalog.sources.map((source) => source.type), [3, 0, 99]);
      expect(catalog.sources.first.key, 'script');
      expect(catalog.sources.first.searchable, isTrue);
    });

    test('persists HTTP and custom source API references', () async {
      SharedPreferences.setMockInitialValues({});
      final repository = LocalSourceRepository();
      await repository.importConfiguration('''
        {"sites":[
          {"key":"http","type":1,"api":"http://catalog.example:8080/api.php"},
          {"key":"custom","type":3,"api":"csp_Custom"},
          {"key":"relative","type":1,"api":"./feeds/catalog.json"},
          {"key":"scheme","type":1,"api":"custom://catalog/feed"}
        ]}
      ''');

      final reloaded = await repository.listSources();
      expect(reloaded.map((source) => source.api.toString()), [
        'http://catalog.example:8080/api.php',
        'csp_Custom',
        'feeds/catalog.json',
        'custom://catalog/feed',
      ]);
      expect(reloaded.map((source) => source.type), [1, 3, 1, 1]);
    });

    test('only persists valid sites in mixed configurations', () async {
      SharedPreferences.setMockInitialValues({});
      await LocalSourceRepository().importConfiguration('''
        {"sites":[
          {"key":"placeholder","type":3},
          {"key":"legacy","type":1,"api":"https://catalog.example/api.php"},
          {"type":1,"api":"https://catalog.example/no-key"},
          {"key":"blank-api","api":"  "},
          {"key":"custom","type":99,"api":"custom://catalog/feed"},
          {"key":"boolean-false","type":3,"api":false},
          {"key":"relative-false","type":-8,"api":"false"},
          {"key":"boolean-true","type":3,"api":true},
          {"key":"relative-true","type":4,"api":"true"},
          {"key":"broken-uri","api":"http://["},
          {"key":"  ","api":"https://catalog.example/blank-key"},
          {"key":"http","type":0,"api":"http://catalog.example/list"}
        ]}
      ''');
      await (await SharedPreferences.getInstance()).reload();

      final reloaded = await LocalSourceRepository().listSources();
      expect(reloaded.map((source) => source.key), [
        'legacy',
        'custom',
        'relative-false',
        'relative-true',
        'http',
      ]);
      expect(reloaded.map((source) => source.type), [1, 99, -8, 4, 0]);
      expect(reloaded.map((source) => source.api.toString()), [
        'https://catalog.example/api.php',
        'custom://catalog/feed',
        'false',
        'true',
        'http://catalog.example/list',
      ]);
    });

    test('keeps saved sites when all new sites are invalid', () async {
      SharedPreferences.setMockInitialValues({});
      final repository = LocalSourceRepository();
      await repository.importConfiguration('''
        {"sites":[{"key":"saved","api":"https://catalog.example/api.php"}]}
      ''');
      final saved = (await repository.listSources()).single.toJson();
      final preferences = await SharedPreferences.getInstance();

      const invalidConfigurations = [
        '''
          {"sites":[
            {"key":"placeholder","type":3},
            {"api":"https://catalog.example/no-key"},
            {"key":"broken-uri","api":"http://["}
          ]}
        ''',
        '{"sites":[{"key":"boolean-false","type":3,"api":false}]}',
      ];
      for (final invalid in invalidConfigurations) {
        await expectLater(
          repository.importConfiguration(invalid),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              '配置中没有可导入的数据源',
            ),
          ),
        );
        await preferences.reload();
        final reloaded = (await LocalSourceRepository().listSources()).single;
        expect(reloaded.toJson(), saved);
      }
    });

    test('imports and uses two configured type=3 JSON APIs', () async {
      SharedPreferences.setMockInitialValues({});
      await LocalSourceRepository().importConfiguration('''
        {"sites":[
          {"key":"51cg","type":3,
           "api":"https://catalog-a.example/51cg-v4.js?profile=alpha"},
          {"key":"other","type":3,
           "api":"http://catalog-b.example:8080/api.php?profile=beta"}
        ]}
      ''');
      await (await SharedPreferences.getInstance()).reload();

      final sources = await LocalSourceRepository().listSources();
      expect(sources.map((source) => source.type), [3, 3]);
      expect(sources.map((source) => source.api.toString()), [
        'https://catalog-a.example/51cg-v4.js?profile=alpha',
        'http://catalog-b.example:8080/api.php?profile=beta',
      ]);

      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        final query = request.url.queryParameters;
        return switch (query['ac']) {
          'list' when !query.containsKey('pg') => http.Response(
            '{"class":[{"type_id":7,"type_name":"Fixture category"}]}',
            200,
          ),
          'list' => http.Response(
            '{"list":[{"vod_id":42,"vod_name":"Fixture video"}]}',
            200,
          ),
          'detail' => http.Response(
            jsonEncode({
              'list': [
                {
                  'vod_name': 'Fixture detail',
                  'vod_play_url': request.url.host == 'catalog-a.example'
                      ? r'播放$/videos/alpha.mp4'
                      : r'播放$https://media-b.example/videos/beta.m3u8',
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
          _ => http.Response('Unexpected API action', 400),
        };
      });
      addTearDown(client.close);
      final repository = TvboxJsonCatalogRepository(client);

      final playbackUrls = <Uri>[];
      for (final source in sources) {
        final category = (await repository.categories(source)).single;
        expect(category.id, '7');
        final items = await repository.items(
          source,
          categoryId: category.id,
          query: 'fixture',
        );
        expect(items.single.id, '42');
        final detail = await repository.detail(source, items.single);
        expect(detail.title, 'Fixture detail');
        playbackUrls.add((await repository.resolve(source, detail, '播放')).uri);
      }
      expect(playbackUrls, [
        Uri.https('catalog-a.example', '/videos/alpha.mp4'),
        Uri.https('media-b.example', '/videos/beta.m3u8'),
      ]);
      expect(requests.map((uri) => uri.toString()), [
        'https://catalog-a.example/51cg-v4.js?profile=alpha&ac=list',
        'https://catalog-a.example/51cg-v4.js?profile=alpha&ac=list&pg=1&t=7&wd=fixture',
        'https://catalog-a.example/51cg-v4.js?profile=alpha&ac=detail&ids=42',
        'http://catalog-b.example:8080/api.php?profile=beta&ac=list',
        'http://catalog-b.example:8080/api.php?profile=beta&ac=list&pg=1&t=7&wd=fixture',
        'http://catalog-b.example:8080/api.php?profile=beta&ac=detail&ids=42',
      ]);
    });

    final missingPlaybackUrl = throwsA(
      isA<FormatException>().having(
        (error) => error.message,
        'message',
        contains('没有播放地址'),
      ),
    );

    test('rejects blank and resolves relative episode URLs', () async {
      final source = SourceConfig(
        key: 'fixture',
        name: 'Fixture',
        type: 3,
        api: Uri.https('catalog.example', '/api/catalog'),
      );
      final client = MockClient(
        (_) async => fail('Unexpected catalog request'),
      );
      addTearDown(client.close);
      final repository = TvboxJsonCatalogRepository(client);
      const episodes = r'EP1$/media/ep1.m3u8#EP2$';

      for (final address in ['', ' \t ']) {
        final item = MediaItem(
          id: '42',
          title: 'Fixture',
          playUrl: '$episodes$address',
        );
        await expectLater(
          repository.resolve(source, item, 'EP2'),
          missingPlaybackUrl,
        );
        expect(
          (await repository.resolve(source, item, 'EP1')).uri,
          Uri.https('catalog.example', '/media/ep1.m3u8'),
        );
      }
    });

    test('rejects detail without a playback URL', () async {
      final source = SourceConfig(
        key: 'fixture',
        name: 'Fixture',
        api: Uri.https('catalog.example', '/api/catalog'),
      );
      final client = MockClient((request) async {
        expect(
          request.url,
          Uri.https('catalog.example', '/api/catalog', {
            'ac': 'detail',
            'ids': '42',
          }),
        );
        return http.Response(
          '{"list":[{"vod_id":42,"vod_name":"Fixture"}]}',
          200,
        );
      });
      addTearDown(client.close);

      await expectLater(
        TvboxJsonCatalogRepository(client)
            .resolve(source, const MediaItem(id: '42', title: 'Fixture'), ''),
        missingPlaybackUrl,
      );
    });

    test('reports type=3 sources that require a script handler', () async {
      final sources = SourceCatalog.fromJson('''
        {"sites":[
          {"key":"spider","type":3,"api":"csp_Custom"},
          {"key":"script","type":3,"api":"https://scripts.example/provider.js"}
        ]}
      ''').sources;
      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        return http.Response('export default {};', 200);
      });
      addTearDown(client.close);
      final repository = TvboxJsonCatalogRepository(client);

      for (final source in sources) {
        await expectLater(
          repository.categories(source),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains('type=3'),
            ),
          ),
        );
      }
      expect(requests, [
        Uri.https('scripts.example', '/provider.js', {'ac': 'list'}),
      ]);
    });
  });
}
