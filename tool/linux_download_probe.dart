// Build with --target tool/linux_download_probe.dart for the two-process regression.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_kit/media_kit.dart';

import 'package:tvbox_flutter/data/repositories.dart';
import 'package:tvbox_flutter/domain/models.dart';
import 'package:tvbox_flutter/player/playback_dialog.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final role = args.single;
  final signals = Directory(Platform.environment['TVBOX_PROBE_DIR']!);
  File marker(String name) => File('${signals.path}/$name');
  Future<void> report(String name, Object value) async {
    final temp = marker('$name.tmp');
    await temp.writeAsString(jsonEncode(value));
    await temp.rename(marker(name).path);
  }

  Future<void> waitFor(String name) async {
    while (!await marker(name).exists()) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
  }

  final client = MockClient((r) async {
    switch (r.url.path) {
      case '/vod.m3u8':
        final segments =
            '#EXTINF:1,\none.ts\n' * (role == 'many-hls' ? 4096 : 1);
        return http.Response(
          '#EXTM3U\n$segments#EXTINF:1,\ntwo.ts\n#EXT-X-ENDLIST',
          200,
        );
      case '/one.ts':
        return http.Response('first segment', 200);
      case '/two.ts':
        await report('waiting', true);
        await waitFor('fail-segment');
        return http.Response('', 503);
      case '/movie.mp4':
        if (role == 'hold-mp4') {
          await report('waiting', true);
          await waitFor('release-mp4');
        }
        return http.Response.bytes(
          await File('test/fixtures/offline-bars.mp4').readAsBytes(),
          200,
        );
      default:
        throw StateError('Unexpected request');
    }
  });
  final repo = LocalDownloadRepository(client: client);
  Future<Map<String, String>> states() async => {
    for (final job in await repo.jobs()) job.title: job.status.name,
  };
  await report('$role-start', await states());
  if (role == 'cold') {
    final jobs = await repo.jobs();
    await report('cold-errors', {for (final j in jobs) j.title: j.error});
    final media = await repo.offlineMedia();
    await report('cold-media', [for (final m in media) m.localPath]);
    if (media.isNotEmpty) {
      MediaKit.ensureInitialized();
      runApp(
        MaterialApp(
          home: Scaffold(
            body: PlaybackDialog(
              address: PlaybackAddress(uri: Uri.file(media.single.localPath)),
            ),
          ),
        ),
      );
    }
  } else {
    final hls = role == 'A' || role == 'many-hls';
    final job = await repo.download(
      title: hls ? 'HLS' : 'MP4',
      source: 'fixture',
      address: PlaybackAddress(
        uri: Uri.https('media.example', hls ? '/vod.m3u8' : '/movie.mp4'),
      ),
    );
    final media = await repo.offlineMedia();
    await report('$role-finished', {
      'status': job.status.name,
      'playable': [for (final m in media) m.title],
    });
  }
  await waitFor('close-$role');
  exit(0);
}
