import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:synchronized/synchronized.dart';
import 'package:uuid/uuid.dart';

import '../domain/models.dart';
import '../domain/repositories.dart';
import 'linux_download_store.dart';

class LocalSourceRepository implements SourceRepository {
  static const _key = 'source_catalog';
  @override
  Future<List<SourceConfig>> listSources() async {
    final raw = (await SharedPreferences.getInstance()).getString(_key);
    return raw == null ? const [] : SourceCatalog.fromJson(raw).sources;
  }

  @override
  Future<void> importConfiguration(String json) async {
    final parsed = SourceCatalog.fromJson(json);
    await (await SharedPreferences.getInstance()).setString(
      _key,
      jsonEncode({
        'sites': parsed.sources.map((source) => source.toJson()).toList(),
      }),
    );
  }

  @override
  Future<String> fetchConfiguration(
    Uri uri, {
    bool allowUntrustedCertificate = false,
  }) async {
    if (!_isConfigurationUrl(uri)) {
      throw const FormatException('请输入有效且不含凭证的 HTTP 或 HTTPS 配置 URL');
    }

    final client = HttpClient();
    final useCertificateException =
        allowUntrustedCertificate && uri.isScheme('https');
    if (useCertificateException) {
      final expectedHost = uri.host;
      final expectedPort = uri.port;
      client.badCertificateCallback = (_, host, port) =>
          host == expectedHost && port == expectedPort;
    }

    try {
      var requestUri = uri;
      for (var redirects = 0; ; redirects++) {
        final request = await client
            .getUrl(requestUri)
            .timeout(const Duration(seconds: 20));
        request.followRedirects = false;
        final response = await request.close().timeout(
          const Duration(seconds: 20),
        );

        if (response.isRedirect) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          await response.drain<void>().timeout(const Duration(seconds: 20));
          if (location == null) {
            throw const HttpException('配置服务器返回了无效重定向');
          }
          if (useCertificateException) {
            throw const HttpException(
              '证书例外只对输入的配置 URL 生效，不跟随重定向；请改用最终 HTTPS URL。',
            );
          }
          final redirectUri = requestUri.resolve(location);
          if (!_isConfigurationUrl(redirectUri)) {
            throw const HttpException('配置服务器返回了无效重定向');
          }
          if (redirects >= 5) {
            throw const HttpException('配置请求重定向次数过多');
          }
          requestUri = redirectUri;
          continue;
        }

        if (response.statusCode < 200 || response.statusCode >= 300) {
          throw HttpException('配置请求失败（HTTP ${response.statusCode}）');
        }
        return await response
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 20));
      }
    } on HandshakeException {
      throw const HttpException(
        '配置服务器证书验证失败。默认拒绝不受信任证书；仅在确认信任该 HTTPS 配置服务器时，可对本次配置 URL 启用例外。',
      );
    } finally {
      client.close(force: true);
    }
  }

  bool _isConfigurationUrl(Uri uri) =>
      (uri.isScheme('http') || uri.isScheme('https')) &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty;
}

class TvboxJsonCatalogRepository
    implements CatalogRepository, PlaybackResolver {
  static final Uri _cgHost = Uri.https('51cg1.com');
  static const int _maxItems = 40;
  final http.Client _client;
  TvboxJsonCatalogRepository([http.Client? client])
    : _client = client ?? http.Client();

  Future<Map<String, dynamic>> _get(
    SourceConfig source,
    Map<String, String> query,
  ) async {
    final uri = source.api.replace(
      queryParameters: {...source.api.queryParameters, ...query},
    );
    final response = await _client
        .get(uri)
        .timeout(const Duration(seconds: 20));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException('数据源请求失败（HTTP ${response.statusCode}）');
    }
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('数据源返回格式无效');
    }
    return decoded;
  }

  List<dynamic> _rows(Map<String, dynamic> data) {
    final payload = data['list'] ?? data['data'];
    if (payload is List) return payload;
    if (payload is Map<String, dynamic> && payload['list'] is List) {
      return payload['list'] as List;
    }
    return const [];
  }

  static bool _matches51cgV4(SourceConfig source) =>
      source.type == 3 &&
      source.key == '51cg' &&
      source.api.path.endsWith('/51cg-v4.js');

  Uri _safe51cgPath(String path) {
    final valid =
        path == '/' ||
        RegExp(r'^/\?s=[A-Za-z0-9._~%-]{1,750}$').hasMatch(path) ||
        RegExp(r'^/search/(?:[A-Za-z0-9._~-]|%[0-9a-fA-F]{2})+/$')
            .hasMatch(path) ||
        RegExp(r'^/archives/[A-Za-z0-9_-]+/?$').hasMatch(path) ||
        RegExp(r'^/category/[A-Za-z0-9_-]+(?:/[1-9][0-9]*)?/?$').hasMatch(path);
    if (!valid || path.length > 800) {
      throw const FormatException('51cg 请求路径不符合允许范围');
    }
    return _cgHost.resolve(path);
  }

  Future<dom.Document> _fetch51cg(String path) async {
    final response = await _client
        .get(_safe51cgPath(path), headers: const {'User-Agent': 'Mozilla/5.0'})
        .timeout(const Duration(seconds: 7));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException('51cg 请求失败（HTTP ${response.statusCode}）');
    }
    if (response.bodyBytes.length > 2000000) {
      throw const FormatException('51cg 页面超过大小限制');
    }
    return html_parser.parse(utf8.decode(response.bodyBytes));
  }

  String? _categoryPath(String href) {
    final uri = Uri.tryParse(href);
    final path = uri?.hasAuthority == true ? uri!.path : href;
    final match = RegExp(r'^/category/[A-Za-z0-9_-]+/?$').firstMatch(path);
    return match == null
        ? null
        : '${match.group(0)!.replaceFirst(RegExp(r'/$'), '')}/';
  }

  List<MediaItem> _cards51cg(dom.Document document) {
    final results = <MediaItem>[];
    for (final article in document.querySelectorAll('article')) {
      if (results.length >= _maxItems) break;
      final title =
          article.querySelector('.post-card-title')?.text.trim() ?? '';
      final href = article
          .querySelector('a[href*="/archives/"]')
          ?.attributes['href'];
      if (title.isEmpty || href == null) continue;
      final uri = Uri.tryParse(href);
      final path = uri?.hasAuthority == true ? uri!.path : href;
      if (!RegExp(r'^/archives/[A-Za-z0-9_-]+/?$').hasMatch(path)) continue;
      results.add(MediaItem(id: path, title: title));
    }
    return results;
  }

  String _searchPath51cg(String query) {
    final value = String.fromCharCodes(query.trim().runes.take(80));
    if (value.isEmpty) return '/';
    final encoded = Uri.encodeComponent(value)
        .replaceAll('!', '%21')
        .replaceAll("'", '%27')
        .replaceAll('(', '%28')
        .replaceAll(')', '%29')
        .replaceAll('*', '%2A');
    if (RegExp(r'^\.{1,2}$').hasMatch(value) ||
        value.contains('/') ||
        value.contains('\\')) {
      return '/?s=$encoded';
    }
    return '/search/$encoded/';
  }

  Future<dom.Document> _detail51cg(MediaItem item) async {
    final path = item.id;
    if (!RegExp(r'^/archives/[A-Za-z0-9_-]+/?$').hasMatch(path)) {
      throw const FormatException('51cg 条目路径无效');
    }
    return _fetch51cg(path);
  }

  @override
  Future<List<Category>> categories(SourceConfig source) async {
    if (_matches51cgV4(source)) {
      final document = await _fetch51cg('/');
      final navbar = document.querySelector('nav.navbar');
      final seen = <String>{};
      return (navbar?.querySelectorAll('a[href]') ?? const <dom.Element>[])
          .map((anchor) {
            final id = _categoryPath(anchor.attributes['href'] ?? '');
            final name = anchor.text.trim();
            if (id == null || name.isEmpty || !seen.add(id)) return null;
            return Category(id: id, name: name);
          })
          .whereType<Category>()
          .toList();
    }
    final data = await _get(source, {'ac': 'list'});
    final rows = data['class'] is List ? data['class'] as List : _rows(data);
    return rows
        .whereType<Map<String, dynamic>>()
        .map(
          (row) => Category(
            id: '${row['type_id'] ?? row['id'] ?? ''}',
            name: '${row['type_name'] ?? row['name'] ?? ''}',
          ),
        )
        .where((c) => c.id.isNotEmpty && c.name.isNotEmpty)
        .toList();
  }

  @override
  Future<List<MediaItem>> items(
    SourceConfig source, {
    String categoryId = '',
    int page = 1,
    String? query,
  }) async {
    if (_matches51cgV4(source)) {
      final path = query != null && query.trim().isNotEmpty
          ? _searchPath51cg(query)
          : categoryId.isEmpty
          ? '/'
          : _categoryPath(categoryId) ?? '/';
      final document = await _fetch51cg(path);
      final prefix = categoryId.isEmpty ? '/page/' : _categoryPath(categoryId)!;
      final pagePath = page <= 1
          ? path
          : categoryId.isEmpty
          ? '/page/$page/'
          : '$prefix$page/';
      final pageDocument = pagePath == path
          ? document
          : await _fetch51cg(pagePath);
      final cards = _cards51cg(pageDocument);
      return cards;
    }
    final params = <String, String>{'ac': 'list', 'pg': '$page'};
    if (categoryId.isNotEmpty) params['t'] = categoryId;
    if (query != null && query.trim().isNotEmpty) {
      params['ac'] = 'list';
      params['wd'] = query.trim();
    }
    final rows = _rows(await _get(source, params));
    return rows
        .map(
          (row) => MediaItem(
            id: '${row['vod_id'] ?? row['id'] ?? ''}',
            title: '${row['vod_name'] ?? row['name'] ?? '未命名'}',
            cover: '${row['vod_pic'] ?? ''}',
            description: '${row['vod_content'] ?? row['vod_remarks'] ?? ''}',
            categoryId: '${row['type_id'] ?? categoryId}',
          ),
        )
        .where((item) => item.id.isNotEmpty)
        .toList();
  }

  @override
  Future<MediaItem> detail(SourceConfig source, MediaItem item) async {
    if (_matches51cgV4(source)) {
      final document = await _detail51cg(item);
      final playerTag = document.querySelector('.dplayer[data-config]');
      final rawConfig = playerTag?.attributes['data-config'] ?? '';
      if (rawConfig.isEmpty || rawConfig.length > 100000) {
        throw const FormatException('51cg 页面没有有效播放配置');
      }
      final config = jsonDecode(rawConfig);
      final media =
          config is Map<String, dynamic> &&
              config['video'] is Map<String, dynamic>
          ? '${(config['video'] as Map<String, dynamic>)['url'] ?? ''}'
          : '';
      final mediaUri = Uri.tryParse(media);
      if (mediaUri == null ||
          mediaUri.scheme != 'https' ||
          !mediaUri.path.toLowerCase().endsWith('.m3u8')) {
        throw const FormatException('51cg 页面没有 HTTPS HLS 播放地址');
      }
      final title = document.querySelector('.post-card-title')?.text.trim();
      return MediaItem(
        id: item.id,
        title: title?.isNotEmpty == true ? title! : item.title,
        playUrl: '播放\$$media',
      );
    }
    final rows = _rows(await _get(source, {'ac': 'detail', 'ids': item.id}));
    if (rows.isEmpty) throw const FormatException('没有找到媒体详情');
    final row = rows.first as Map<String, dynamic>;
    return MediaItem(
      id: item.id,
      title: '${row['vod_name'] ?? item.title}',
      cover: '${row['vod_pic'] ?? item.cover}',
      description: '${row['vod_content'] ?? item.description}',
      categoryId: item.categoryId,
      playUrl: '${row['vod_play_url'] ?? ''}',
    );
  }

  @override
  Future<PlaybackAddress> resolve(
    SourceConfig source,
    MediaItem item,
    String episode,
  ) async {
    if (_matches51cgV4(source)) {
      final details = item.playUrl.isEmpty ? await detail(source, item) : item;
      final media = details.playUrl.split(r'$').last;
      final uri = Uri.tryParse(media);
      if (uri == null ||
          uri.scheme != 'https' ||
          !uri.path.toLowerCase().endsWith('.m3u8')) {
        throw const FormatException('51cg 页面没有 HTTPS HLS 播放地址');
      }
      return PlaybackAddress(uri: uri);
    }
    final details = item.playUrl.isEmpty ? await detail(source, item) : item;
    final episodes = details.playUrl
        .split('#')
        .where((value) => value.isNotEmpty);
    final selected = episode.isEmpty
        ? episodes.firstOrNull
        : episodes.firstWhere(
            (value) => value.split(r'$').first == episode,
            orElse: () => episodes.firstOrNull ?? '',
          );
    final episodeEntry = selected ?? '';
    final separator = episodeEntry.indexOf(r'$');
    final playUrl = separator >= 0
        ? episodeEntry.substring(separator + 1)
        : episodeEntry;
    final uri = Uri.tryParse(playUrl);
    final resolved = uri == null ? null : source.api.resolveUri(uri);
    if (resolved == null || resolved.scheme != 'https') {
      throw const FormatException('该条目没有可播放的 HTTPS 地址');
    }
    return PlaybackAddress(uri: resolved);
  }
}

class LocalLibraryRepository implements LibraryRepository {
  static const _favoritesKey = 'favorites';
  static const _historyKey = 'history';
  Map<String, dynamic> _mediaJson(MediaItem m) => {
    'id': m.id,
    'title': m.title,
    'cover': m.cover,
    'description': m.description,
    'categoryId': m.categoryId,
    'playUrl': m.playUrl,
  };
  MediaItem _media(Map<String, dynamic> m) => MediaItem(
    id: '${m['id']}',
    title: '${m['title']}',
    cover: '${m['cover'] ?? ''}',
    description: '${m['description'] ?? ''}',
    categoryId: '${m['categoryId'] ?? ''}',
    playUrl: '${m['playUrl'] ?? ''}',
  );
  @override
  Future<List<MediaItem>> favorites() async =>
      ((await SharedPreferences.getInstance()).getStringList(_favoritesKey) ??
              [])
          .map((s) => _media(jsonDecode(s) as Map<String, dynamic>))
          .toList();
  @override
  Future<void> toggleFavorite(MediaItem item) async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList(_favoritesKey) ?? [];
    final present = list.any(
      (s) => (jsonDecode(s) as Map<String, dynamic>)['id'] == item.id,
    );
    if (present) {
      list.removeWhere(
        (s) => (jsonDecode(s) as Map<String, dynamic>)['id'] == item.id,
      );
    } else {
      list.add(jsonEncode(_mediaJson(item)));
    }
    await prefs.setStringList(_favoritesKey, list);
  }

  @override
  Future<List<WatchRecord>> history() async =>
      ((await SharedPreferences.getInstance()).getStringList(_historyKey) ?? [])
          .map((s) {
            final j = jsonDecode(s) as Map<String, dynamic>;
            return WatchRecord(
              sourceKey: '${j['source']}',
              media: _media(j['media'] as Map<String, dynamic>),
              watchedAt: DateTime.parse('${j['time']}'),
            );
          })
          .toList();
  @override
  Future<void> recordWatch(WatchRecord record) async {
    final prefs = await SharedPreferences.getInstance();
    final rows = prefs.getStringList(_historyKey) ?? [];
    rows.removeWhere(
      (s) =>
          (jsonDecode(s) as Map<String, dynamic>)['media']['id'] ==
          record.media.id,
    );
    rows.insert(
      0,
      jsonEncode({
        'source': record.sourceKey,
        'media': _mediaJson(record.media),
        'time': record.watchedAt.toIso8601String(),
      }),
    );
    await prefs.setStringList(_historyKey, rows.take(100).toList());
  }
}

class LocalDownloadRepository implements DownloadRepository {
  static const _jobsKey = 'download_jobs';
  static const _interrupted = '应用关闭时下载中断，请重新下载';
  // POSIX record locks are process-scoped; serialize local table access too.
  static final _jobsLock = Lock();
  static final Set<String> _activeJobIds = {};
  final Directory? supportDirectory;
  final http.Client _client;

  LocalDownloadRepository({this.supportDirectory, http.Client? client})
    : _client = client ?? http.Client();

  Future<T> _withTable<T>(Future<T> Function(LinuxDownloadStore?) operation) =>
      _jobsLock.synchronized(() async {
        if (!Platform.isLinux) return operation(null);
        final store = LinuxDownloadStore(
          supportDirectory ?? await getApplicationSupportDirectory(),
        );
        return store.withTableLock(() => operation(store));
      });

  @override
  Future<List<DownloadJob>> jobs() async {
    final pending = <DownloadJob>[];
    final jobs = await _withTable((store) async {
      final rows = await _read(store);
      var recovered = false;
      final jobs = <DownloadJob>[];
      for (final row in rows) {
        final id = '${row['id']}';
        if (row['status'] == DownloadStatus.downloading.name &&
            !_activeJobIds.contains(id) &&
            (store == null || !await store.hasLiveOwner(id))) {
          row['status'] = DownloadStatus.failed.name;
          row['error'] = _interrupted;
          row['path'] = null;
          if (store != null) row['cleanupPending'] = true;
          recovered = true;
        }
        final job = _decodeJob(row);
        jobs.add(job);
        if (store != null && _needsCleanup(row)) pending.add(job);
      }
      if (recovered) await _save(rows, store);
      return jobs;
    });
    if (pending.isEmpty) return jobs;

    final support = supportDirectory ?? await getApplicationSupportDirectory();
    final folder = Directory('${support.path}/offline');
    final cleaned = <String>{};
    for (final job in pending) {
      if (await _cleanInterrupted(folder, job)) cleaned.add(job.id);
    }
    if (cleaned.isNotEmpty) {
      await _withTable((store) async {
        final rows = await _read(store);
        var changed = false;
        for (final row in rows) {
          if (cleaned.contains('${row['id']}') && _needsCleanup(row)) {
            row['cleanupPending'] = false;
            changed = true;
          }
        }
        if (changed) await _save(rows, store);
      });
    }
    return jobs;
  }

  // Older versions saved the interruption error before deleting the files.
  bool _needsCleanup(Map<String, dynamic> row) =>
      row['status'] == DownloadStatus.failed.name &&
      row['path'] == null &&
      (row['cleanupPending'] == true ||
          (row['cleanupPending'] == null && row['error'] == _interrupted));

  FileSystemEntity _offlineTarget(Directory folder, DownloadJob job) {
    final segments = job.url.pathSegments;
    final ext = segments.isEmpty ? 'mp4' : segments.last.split('.').last;
    if (ext.contains('/') || ext.contains(r'\') || ext.contains('\u0000')) {
      throw const FormatException('离线文件扩展名无效');
    }
    final stem = '${folder.path}/${job.id}';
    return ext.toLowerCase() == 'm3u8' ? Directory(stem) : File('$stem.$ext');
  }

  Future<bool> _cleanInterrupted(Directory folder, DownloadJob job) async {
    if (!Uuid.isValidUUID(fromString: job.id) &&
        !RegExp(r'^[0-9]+$').hasMatch(job.id)) {
      return false;
    }
    try {
      if (await FileSystemEntity.isLink(folder.path)) return false;
      final target = _offlineTarget(folder, job);
      try {
        // Recursive deletion is confined to the HLS job directory. Dart
        // unlinks any symlinks encountered instead of following them.
        final recursive =
            target is Directory &&
            await FileSystemEntity.type(target.path, followLinks: false) ==
                FileSystemEntityType.directory;
        await target.delete(recursive: recursive);
      } on PathNotFoundException {
        // Another window may have removed one child during recursive deletion.
        return await FileSystemEntity.type(target.path, followLinks: false) ==
            FileSystemEntityType.notFound;
      }
      return true;
    } on FileSystemException {
      // Leave the failed job readable and retry cleanup on the next read.
      return false;
    } on FormatException {
      return false;
    }
  }

  Future<List<Map<String, dynamic>>> _read(LinuxDownloadStore? store) =>
      store == null ? _readPreferences() : store.read(_readPreferences);

  Future<List<Map<String, dynamic>>> _readPreferences() async {
    final raw =
        (await SharedPreferences.getInstance()).getStringList(_jobsKey) ?? [];
    return raw.map((s) => jsonDecode(s) as Map<String, dynamic>).toList();
  }

  DownloadJob _decodeJob(Map<String, dynamic> j) => DownloadJob(
    id: '${j['id']}',
    title: '${j['title']}',
    source: '${j['source']}',
    url: Uri.parse('${j['url']}'),
    status: DownloadStatus.values.firstWhere((s) => s.name == j['status']),
    error: j['error'],
  );
  Map<String, dynamic> _encode(DownloadJob j, String? path) => {
    'id': j.id,
    'title': j.title,
    'source': j.source,
    'url': j.url.toString(),
    'status': j.status.name,
    'error': j.error,
    'path': path,
    'savedAt': DateTime.now().toIso8601String(),
  };
  @override
  Future<List<OfflineMedia>> offlineMedia() => _withTable(
    (store) async =>
        (await _read(store))
            .where((j) => j['status'] == 'completed' && j['path'] is String)
            .map(
              (j) => OfflineMedia(
                jobId: '${j['id']}',
                title: '${j['title']}',
                localPath: '${j['path']}',
                savedAt: DateTime.parse('${j['savedAt']}'),
              ),
            )
            .toList(),
  );

  Future<http.Response> _get(Uri uri, Map<String, String> headers) async {
    if (uri.scheme != 'https') {
      throw const FormatException('离线下载仅允许经过证书验证的 HTTPS 地址');
    }
    final response = await _client
        .get(uri, headers: headers)
        .timeout(const Duration(minutes: 2));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException('下载失败（HTTP ${response.statusCode}）');
    }
    return response;
  }

  Future<void> _downloadHls(
    Uri uri,
    Map<String, String> headers,
    Directory folder,
  ) async {
    var playlistUri = uri;
    var playlist = utf8.decode((await _get(playlistUri, headers)).bodyBytes);
    var lines = playlist.split(RegExp(r'\r?\n'));
    if (!playlist.startsWith('#EXTM3U')) {
      throw const FormatException('HLS 播放列表格式无效');
    }
    if (lines.any((line) => line.startsWith('#EXT-X-STREAM-INF'))) {
      final variant = lines
          .skipWhile((line) => !line.startsWith('#EXT-X-STREAM-INF'))
          .skip(1)
          .firstWhere(
            (line) => line.trim().isNotEmpty && !line.startsWith('#'),
            orElse: () => '',
          );
      if (variant.isEmpty) throw const FormatException('HLS 主列表没有可用码率');
      playlistUri = playlistUri.resolve(variant.trim());
      playlist = utf8.decode((await _get(playlistUri, headers)).bodyBytes);
      lines = playlist.split(RegExp(r'\r?\n'));
    }
    if (lines.any(
      (line) => line.startsWith('#EXT-X-KEY:') && !line.contains('METHOD=NONE'),
    )) {
      throw const FormatException('加密 HLS 暂不支持离线保存');
    }
    if (lines.any((line) {
      final normalized = line.toUpperCase();
      return normalized.contains('#EXT-X-BYTERANGE:') ||
          normalized.contains('BYTERANGE=');
    })) {
      throw const FormatException('HLS BYTERANGE 暂不支持离线下载');
    }
    if (lines.any((line) => line.startsWith('#EXT-X-MEDIA:'))) {
      throw const FormatException('含独立音轨/字幕的 HLS 暂不支持离线保存');
    }
    if (!lines.any((line) => line.trim() == '#EXT-X-ENDLIST')) {
      throw const FormatException('HLS 直播列表缺少 EXT-X-ENDLIST，暂不支持离线下载');
    }
    final rewritten = <String>[];
    var segmentIndex = 0;
    for (final line in lines) {
      final value = line.trim();
      if (value.startsWith('#EXT-X-MAP:')) {
        final match = RegExp(r'URI="([^"]+)"').firstMatch(value);
        if (match == null) throw const FormatException('HLS 初始化分片格式无效');
        final initUri = playlistUri.resolve(match.group(1)!);
        final response = await _get(initUri, headers);
        const name = 'init_segment.bin';
        await File('${folder.path}/$name').writeAsBytes(response.bodyBytes);
        rewritten.add(line.replaceFirst(match.group(1)!, name));
        continue;
      }
      if (value.isEmpty || value.startsWith('#')) {
        rewritten.add(line);
        continue;
      }
      if (segmentIndex >= 5000) throw const FormatException('HLS 分片数量超过上限');
      final segmentUri = playlistUri.resolve(value);
      final response = await _get(segmentUri, headers);
      final suffix = segmentUri.pathSegments.isEmpty
          ? 'bin'
          : segmentUri.pathSegments.last.split('.').last;
      final name = 'segment_${segmentIndex.toString().padLeft(5, '0')}.$suffix';
      await File('${folder.path}/$name').writeAsBytes(response.bodyBytes);
      rewritten.add(name);
      segmentIndex++;
    }
    if (segmentIndex == 0) throw const FormatException('HLS 播放列表没有媒体分片');
    await File('${folder.path}/index.m3u8').writeAsString(rewritten.join('\n'));
  }

  @override
  Future<DownloadJob> download({
    required String title,
    required String source,
    required PlaybackAddress address,
  }) async {
    final id = Platform.isLinux
        ? const Uuid().v4()
        : DateTime.now().microsecondsSinceEpoch.toString();
    final dir = supportDirectory ?? await getApplicationSupportDirectory();
    final folder = Directory('${dir.path}/offline');
    await folder.create(recursive: true);
    final job = DownloadJob(
      id: id,
      title: title,
      source: source,
      url: address.uri,
      status: DownloadStatus.downloading,
    );
    final linux = Platform.isLinux ? LinuxDownloadStore(dir) : null;
    final lease = await linux?.claim(id);
    _activeJobIds.add(id);
    FileSystemEntity? target;
    try {
      await _storeJob(job, null);
      target = _offlineTarget(folder, job);
      final String path;
      if (target is Directory) {
        await target.create();
        await _downloadHls(address.uri, address.headers, target);
        path = '${target.path}/index.m3u8';
      } else {
        final response = await _get(address.uri, address.headers);
        await (target as File).writeAsBytes(response.bodyBytes);
        path = target.path;
      }
      final completed = DownloadJob(
        id: id,
        title: title,
        source: source,
        url: address.uri,
        status: DownloadStatus.completed,
      );
      await _storeJob(completed, path);
      return completed;
    } catch (error) {
      if (target != null && await target.exists()) {
        await target.delete(recursive: target is Directory);
      }
      final failed = DownloadJob(
        id: id,
        title: title,
        source: source,
        url: address.uri,
        status: DownloadStatus.failed,
        error: error is FormatException ? error.message : '下载失败，请检查网络、证书或媒体权限',
      );
      await _storeJob(failed, null);
      return failed;
    } finally {
      try {
        if (lease != null) await linux!.release(id, lease);
      } finally {
        _activeJobIds.remove(id);
      }
    }
  }

  Future<void> _storeJob(DownloadJob job, String? path) =>
      _withTable((store) async {
        final rows = await _read(store);
        rows.removeWhere((row) => row['id'] == job.id);
        rows.add(_encode(job, path));
        await _save(rows, store);
      });

  Future<void> _save(
    List<Map<String, dynamic>> rows,
    LinuxDownloadStore? store,
  ) async {
    if (store != null) return store.write(rows);
    await (await SharedPreferences.getInstance()).setStringList(
      _jobsKey,
      rows.map(jsonEncode).toList(),
    );
  }
}
