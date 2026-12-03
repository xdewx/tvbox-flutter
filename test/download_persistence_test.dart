import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:tvbox_flutter/data/repositories.dart';
import 'package:tvbox_flutter/domain/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'persists a completed single-file download for offline playback',
    () async {
      final supportDirectory = await Directory.systemTemp.createTemp(
        'tvbox-offline-test-',
      );
      addTearDown(() => supportDirectory.delete(recursive: true));
      final client = MockClient((request) async {
        expect(request.url, Uri.https('media.example', '/movie.mp4'));
        return http.Response('authorized-test-media', 200);
      });
      addTearDown(client.close);
      final repository = LocalDownloadRepository(
        supportDirectory: supportDirectory,
        client: client,
      );

      final job = await repository.download(
        title: 'Authorized fixture',
        source: 'fixture',
        address: PlaybackAddress(uri: Uri.https('media.example', '/movie.mp4')),
      );
      final restoredRepository = LocalDownloadRepository(
        supportDirectory: supportDirectory,
        client: client,
      );

      expect(job.status, DownloadStatus.completed);
      expect(
        (await restoredRepository.jobs()).single.status,
        DownloadStatus.completed,
      );
      final offlineMedia = (await restoredRepository.offlineMedia()).single;
      expect(offlineMedia.title, 'Authorized fixture');
      expect(
        await File(offlineMedia.localPath).readAsString(),
        'authorized-test-media',
      );
    },
  );

  test(
    'keeps a completed MP4 when an overlapping HLS download fails',
    () async {
      final dir = await Directory.systemTemp.createTemp('tvbox-overlap-');
      addTearDown(() => dir.delete(recursive: true));
      final mp4Bytes = await File('test/fixtures/offline-bars.mp4')
          .readAsBytes();
      final requestedLastSegment = Completer<void>();
      final lastSegment = Completer<http.Response>();
      final client = MockClient((request) async {
        switch (request.url.path) {
          case '/index.m3u8':
            return http.Response(
              '#EXTM3U\n#EXTINF:1,\none.ts\n#EXTINF:1,\ntwo.ts\n#EXT-X-ENDLIST',
              200,
            );
          case '/one.ts':
            return http.Response('first segment', 200);
          case '/two.ts':
            requestedLastSegment.complete();
            return lastSegment.future;
          case '/movie.mp4':
            return http.Response.bytes(mp4Bytes, 200);
          default:
            throw StateError('Unexpected fixture request: ${request.url}');
        }
      });
      addTearDown(client.close);
      final repository = LocalDownloadRepository(
        supportDirectory: dir,
        client: client,
      );
      final hls = repository.download(
        title: 'HLS',
        source: 'fixture',
        address: PlaybackAddress(
          uri: Uri.https('media.example', '/index.m3u8'),
        ),
      );
      await requestedLastSegment.future;
      final mp4 = await repository.download(
        title: 'MP4',
        source: 'fixture',
        address: PlaybackAddress(uri: Uri.https('media.example', '/movie.mp4')),
      );
      final beforeFailure = await repository.offlineMedia();
      final concurrentJobs = await LocalDownloadRepository(
        supportDirectory: dir,
        client: client,
      ).jobs();
      final offlineDir = Directory('${dir.path}/offline');
      final partialSegments = await offlineDir
          .list(recursive: true)
          .where((entry) => entry.path.endsWith('segment_00000.ts'))
          .toList();
      lastSegment.complete(http.Response('', 503));
      final failed = await hls;

      expect(mp4.status, DownloadStatus.completed);
      expect(beforeFailure.single.jobId, mp4.id);
      expect(partialSegments, hasLength(1));
      expect(failed.status, DownloadStatus.failed);
      final reopened = LocalDownloadRepository(
        supportDirectory: dir,
        client: client,
      );
      final media = await reopened.offlineMedia();
      expect(media.map((item) => item.jobId), [mp4.id]);
      expect(await File(media.single.localPath).readAsBytes(), mp4Bytes);
      final jobs = await reopened.jobs();
      expect(
        {for (final job in jobs) job.id: job.status},
        {mp4.id: DownloadStatus.completed, failed.id: DownloadStatus.failed},
      );
      expect(
        jobs.singleWhere((job) => job.id == failed.id).error,
        '下载失败，请检查网络、证书或媒体权限',
      );
      expect(
        concurrentJobs.singleWhere((job) => job.id == failed.id).status,
        DownloadStatus.downloading,
      );
      expect(await offlineDir.list().map((entry) => entry.path).toList(), [
        media.single.localPath,
      ]);
    },
  );

  test(
    'Linux imports legacy tasks once and retains their offline paths',
    () async {
      final dir = await Directory.systemTemp.createTemp('tvbox-legacy-');
      addTearDown(() => dir.delete(recursive: true));
      final original = await File('test/fixtures/offline-bars.mp4')
          .copy('${dir.path}/original.mp4');
      final saved = DateTime.utc(2026, 1, 1);
      final rows = [
        jsonEncode({
          'id': 'old-mp4',
          'title': 'original',
          'source': 'fixture',
          'url': 'https://media.example/old.mp4',
          'status': 'completed',
          'path': original.path,
          'savedAt': saved.toIso8601String(),
        }),
      ];
      SharedPreferences.setMockInitialValues({'download_jobs': rows});
      final bytes = await original.readAsBytes();
      final client = MockClient((_) async => http.Response.bytes(bytes, 200));
      addTearDown(client.close);
      LocalDownloadRepository open() =>
          LocalDownloadRepository(supportDirectory: dir, client: client);
      final imported = (await open().offlineMedia()).single;
      expect(imported.jobId, 'old-mp4');
      expect(imported.localPath, original.path);
      expect(imported.savedAt, saved);
      final next = await open().download(
        title: 'next',
        source: 'fixture',
        address: PlaybackAddress(uri: Uri.https('media.example', '/next.mp4')),
      );
      expect(
        (await SharedPreferences.getInstance()).getStringList('download_jobs'),
        rows,
      );
      expect((await open().offlineMedia()).map((m) => m.jobId), [
        'old-mp4',
        next.id,
      ]);
      expect(await original.readAsBytes(), bytes);
    },
    skip: !Platform.isLinux,
  );

  test(
    'marks an interrupted persisted job failed after repository restart',
    () async {
      final supportDirectory = await Directory.systemTemp.createTemp(
        'tvbox-resume-test-',
      );
      addTearDown(() => supportDirectory.delete(recursive: true));
      SharedPreferences.setMockInitialValues({
        'download_jobs': [
          jsonEncode({
            'id': 'interrupted-1',
            'title': 'Interrupted fixture',
            'source': 'fixture',
            'url': 'https://media.example/movie.mp4',
            'status': 'downloading',
            'path': null,
            'savedAt': DateTime.utc(2026, 12, 3).toIso8601String(),
          }),
        ],
      });
      final client = MockClient((_) async => http.Response('', 200));
      addTearDown(client.close);
      final repository = LocalDownloadRepository(
        supportDirectory: supportDirectory,
        client: client,
      );

      final jobs = await repository.jobs();
      final restartedRepository = LocalDownloadRepository(
        supportDirectory: supportDirectory,
        client: client,
      );

      expect(jobs.single.status, DownloadStatus.failed);
      expect(jobs.single.error, contains('中断'));
      expect(
        (await restartedRepository.jobs()).single.status,
        DownloadStatus.failed,
      );
      expect(await repository.offlineMedia(), isEmpty);
    },
  );

  group('Linux interrupted cleanup', () {
    late Directory support;
    late Directory offline;
    LocalDownloadRepository open() =>
        LocalDownloadRepository(supportDirectory: support);

    Map<String, dynamic> row(String id, String name) => {
      'id': id,
      'title': id,
      'source': 'fixture',
      'url': 'https://media.example/$name',
      'status': 'downloading',
      'path': null,
    };

    void seed(List<Map<String, dynamic>> rows) {
      SharedPreferences.setMockInitialValues({
        'download_jobs': rows.map(jsonEncode).toList(),
      });
    }

    setUp(() async {
      support = await Directory.systemTemp.createTemp('tvbox-cleanup-');
      addTearDown(() => support.delete(recursive: true));
      offline = Directory('${support.path}/offline');
    });

    test(
      'retries old failed rows and does not follow directory links',
      () async {
        // A previous release persisted the error before deleting this HLS.
        seed([
          row('123', 'index.M3U8')
            ..['status'] = 'failed'
            ..['error'] = '应用关闭时下载中断，请重新下载',
        ]);
        final outside = await Directory('${support.path}/outside/123')
            .create(recursive: true);
        final keep = await File('${outside.path}/keep.ts')
            .writeAsString('keep');
        final rootLink = await Link(offline.path).create(outside.parent.path);
        expect((await open().jobs()).single.status, DownloadStatus.failed);
        expect(await keep.readAsString(), 'keep');

        await rootLink.delete();
        final partial = await Directory('${offline.path}/123')
            .create(recursive: true);
        await Link('${partial.path}/linked').create(outside.path);
        final neighbor = await File('${offline.path}/1234.mp4')
            .writeAsString('other');
        for (var i = 0; i < 2; i++) {
          expect((await open().jobs()).single.error, contains('中断'));
          expect(await partial.exists(), isFalse);
          expect(await keep.readAsString(), 'keep');
          expect(await neighbor.readAsString(), 'other');
        }
      },
    );

    test(
      'confines deletion to an exact job target of the expected kind',
      () async {
        final outside = await File('${support.path}/keep.mp4')
            .writeAsString('outside');
        final wrongType = await Directory('${offline.path}/12.mp4')
            .create(recursive: true);
        final child = await File('${wrongType.path}/keep')
            .writeAsString('inside');
        final nested = await Directory('${offline.path}/34.mp').create();
        final other = await File('${nested.path}/keep').writeAsString('nested');
        final real = await File('${offline.path}/56.MP4')
            .writeAsString('incomplete');
        final nonFolder = await File('${offline.path}/78')
            .writeAsString('unrelated');
        seed([
          row('78', 'index.m3u8'),
          row('../keep', 'movie.mp4'),
          row('12', 'movie.mp4'),
          row('34', 'movie.mp%2Fkeep'),
          row('56', 'movie.MP4')..['path'] = outside.path,
        ]);
        final jobs = await open().jobs();
        expect(jobs, hasLength(5));
        expect(await nonFolder.readAsString(), 'unrelated');
        expect(jobs.every((j) => j.status == DownloadStatus.failed), isTrue);
        expect(await outside.readAsString(), 'outside');
        expect(await child.readAsString(), 'inside');
        expect(await other.readAsString(), 'nested');
        expect(await real.exists(), isFalse);
      },
    );
  }, skip: !Platform.isLinux);
}
