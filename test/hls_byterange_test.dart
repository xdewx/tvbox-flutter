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
    'fails HLS byte-range downloads instead of saving incorrect segments',
    () async {
      final supportDirectory = await Directory.systemTemp.createTemp(
        'tvbox-range-test-',
      );
      addTearDown(() => supportDirectory.delete(recursive: true));
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        return http.Response(
          '#EXTM3U\n#EXT-X-TARGETDURATION:8\n#EXT-X-BYTERANGE:100@0\nsegment.ts\n#EXT-X-ENDLIST\n',
          200,
        );
      });
      addTearDown(client.close);
      final repository = LocalDownloadRepository(
        supportDirectory: supportDirectory,
        client: client,
      );

      final job = await repository.download(
        title: 'Byte range fixture',
        source: 'fixture',
        address: PlaybackAddress(
          uri: Uri.https('media.example', '/index.m3u8'),
        ),
      );

      expect(job.status, DownloadStatus.failed);
      expect(job.error, contains('BYTERANGE'));
      expect(
        requests,
        1,
        reason: 'segments must not be downloaded without range slicing',
      );
      expect(await repository.offlineMedia(), isEmpty);
    },
  );

  test('rejects live HLS before downloading any media segment', () async {
    final supportDirectory = await Directory.systemTemp.createTemp(
      'tvbox-live-test-',
    );
    addTearDown(() => supportDirectory.delete(recursive: true));
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      return http.Response(
        '#EXTM3U\n#EXT-X-TARGETDURATION:8\n#EXTINF:8,\nsegment.ts\n',
        200,
      );
    });
    addTearDown(client.close);
    final repository = LocalDownloadRepository(
      supportDirectory: supportDirectory,
      client: client,
    );

    final job = await repository.download(
      title: 'Live playlist fixture',
      source: 'fixture',
      address: PlaybackAddress(uri: Uri.https('media.example', '/live.m3u8')),
    );
    final restoredRepository = LocalDownloadRepository(
      supportDirectory: supportDirectory,
      client: client,
    );

    expect(job.status, DownloadStatus.failed);
    expect(job.error, contains('EXT-X-ENDLIST'));
    expect(requests, 1, reason: 'live segments must not be downloaded');
    expect((await restoredRepository.jobs()).single.status, DownloadStatus.failed);
    expect(await restoredRepository.offlineMedia(), isEmpty);
    expect(await Directory('${supportDirectory.path}/offline').list().toList(), isEmpty);
  });
}
