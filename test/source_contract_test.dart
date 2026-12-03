import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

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

    test('accepts Android IPA-366 51cg v4 source contract', () {
      final catalog = SourceCatalog.fromJson('''
        {"sites":[
          {"key":"51cg","name":"51cg（用户自选）","type":3,
           "api":"https://lgs-rustfs.self-hosted.top/tvbox/sources/51cg-v4.js",
           "searchable":1,"quickSearch":1,"filterable":0},
          {"key":"unsupported","type":0,"api":"https://example.com/xml"}
        ]}
      ''');

      expect(catalog.sources, hasLength(1));
      expect(catalog.sources.single.key, '51cg');
      expect(catalog.sources.single.type, 3);
      expect(catalog.sources.single.searchable, isTrue);
    });

    test('rejects insecure 51cg script URLs', () {
      expect(
        () => SourceCatalog.fromJson('''
          {"sites":[{"key":"51cg","type":3,
            "api":"http://example.com/51cg-v4.js"}]}
        '''),
        throwsFormatException,
      );
    });

    test(
      'maps 51cg categories, article cards, and HLS detail contract',
      () async {
        final source = SourceCatalog.fromJson('''
        {"sites":[{"key":"51cg","type":3,
          "api":"https://cdn.example/config/51cg-v4.js","searchable":1}]}
      ''').sources.single;
        final client = MockClient((request) async {
          if (request.url.path == '/') {
            return http.Response.bytes(
              utf8.encode('''
            <nav class="navbar"><a href="/category/movies/">电影</a></nav>
            <article><h2 class="post-card-title">Fixture Title</h2>
              <a href="/archives/fixture-1/"></a></article>
          '''),
              200,
              headers: {'content-type': 'text/html; charset=utf-8'},
            );
          }
          if (request.url.path == '/category/movies/') {
            return http.Response.bytes(
              utf8.encode('''
            <article><h2 class="post-card-title">Fixture Title</h2>
              <a href="https://51cg1.com/archives/fixture-1/"></a></article>
          '''),
              200,
              headers: {'content-type': 'text/html; charset=utf-8'},
            );
          }
          if (request.url.path == '/archives/fixture-1/') {
            return http.Response.bytes(
              utf8.encode('''
            <h1 class="post-card-title">Fixture Detail</h1>
            <div class="dplayer" data-config='{"video":{"url":"https://media.example/video/index.m3u8"}}'></div>
          '''),
              200,
              headers: {'content-type': 'text/html; charset=utf-8'},
            );
          }
          return http.Response('Not found', 404);
        });
        addTearDown(client.close);
        final repository = TvboxJsonCatalogRepository(client);

        final categories = await repository.categories(source);
        expect(categories, hasLength(1));
        expect(categories.single.id, '/category/movies/');
        expect(categories.single.name, '电影');
        final items = await repository.items(
          source,
          categoryId: '/category/movies/',
        );
        expect(items.single.id, '/archives/fixture-1/');
        expect(items.single.title, 'Fixture Title');
        final detail = await repository.detail(source, items.single);
        expect(detail.title, 'Fixture Detail');
        expect(
          (await repository.resolve(source, detail, '')).uri,
          Uri.https('media.example', '/video/index.m3u8'),
        );
      },
    );

    test('maps a 51cg search query to fixture article cards', () async {
      final source = SourceCatalog.fromJson('''
        {"sites":[{"key":"51cg","type":3,
          "api":"https://cdn.example/config/51cg-v4.js","searchable":1}]}
      ''').sources.single;
      final client = MockClient((request) async {
        expect(request.url.host, '51cg1.com');
        expect(request.url.path, '/search/fixture/');
        return http.Response.bytes(
          utf8.encode('''
            <article><h2 class="post-card-title">Search Fixture Article</h2>
              <a href="/archives/search-fixture-1/"></a></article>
          '''),
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      });
      addTearDown(client.close);
      final repository = TvboxJsonCatalogRepository(client);

      final results = await repository.items(source, query: 'fixture');

      expect(results, hasLength(1));
      expect(results.single.id, '/archives/search-fixture-1/');
      expect(results.single.title, 'Search Fixture Article');
    });
  });
}
