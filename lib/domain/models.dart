import 'dart:convert';

enum SourceKind { json }

class SourceConfig {
  const SourceConfig({
    required this.key,
    required this.name,
    required this.api,
    this.type = 1,
    this.searchable = true,
    this.categories = const [],
  });
  final String key;
  final String name;
  final Uri api;
  final int type;
  final bool searchable;
  final List<Category> categories;

  factory SourceConfig.fromJson(Map<String, dynamic> json) {
    final api = Uri.tryParse('${json['api'] ?? ''}');
    final type = json['type'] is int ? json['type'] as int : 1;
    if ('${json['key'] ?? ''}'.trim().isEmpty ||
        api == null ||
        !api.hasAuthority ||
        api.scheme != 'https' ||
        !isSupported(type, '${json['key']}', api)) {
      throw const FormatException('仅支持 HTTPS 的 TVBox type=1 JSON 源和 51cg v4 源');
    }
    return SourceConfig(
      key: '${json['key']}',
      name: '${json['name'] ?? json['key']}',
      api: api,
      type: type,
      searchable: json['searchable'] != 0,
    );
  }

  static bool isSupported(int type, String key, Uri api) =>
      type == 1 ||
      (type == 3 && key == '51cg' && api.path.endsWith('/51cg-v4.js'));

  Map<String, Object?> toJson() => {
    'key': key,
    'name': name,
    'api': api.toString(),
    'type': type,
    'searchable': searchable ? 1 : 0,
  };
}

class SourceCatalog {
  const SourceCatalog(this.sources);
  final List<SourceConfig> sources;
  factory SourceCatalog.fromJson(String text) {
    final root = jsonDecode(text);
    if (root is! Map<String, dynamic> || root['sites'] is! List) {
      throw const FormatException('配置需包含 sites 数组');
    }
    final sources = (root['sites'] as List)
        .whereType<Map<String, dynamic>>()
        .where((site) {
          final api = Uri.tryParse('${site['api'] ?? ''}');
          final type = site['type'] is int ? site['type'] as int : 1;
          return api != null &&
              SourceConfig.isSupported(type, '${site['key'] ?? ''}', api);
        })
        .map(SourceConfig.fromJson)
        .toList();
    if (sources.isEmpty) {
      throw const FormatException('配置中没有可用的 JSON 数据源');
    }
    return SourceCatalog(sources);
  }
}

class Category {
  const Category({required this.id, required this.name});
  final String id;
  final String name;
}

class MediaItem {
  const MediaItem({
    required this.id,
    required this.title,
    this.cover = '',
    this.description = '',
    this.categoryId = '',
    this.playUrl = '',
  });
  final String id;
  final String title;
  final String cover;
  final String description;
  final String categoryId;
  final String playUrl;
}

class PlaybackAddress {
  const PlaybackAddress({required this.uri, this.headers = const {}});
  final Uri uri;
  final Map<String, String> headers;
}

class DownloadJob {
  const DownloadJob({
    required this.id,
    required this.title,
    required this.source,
    required this.url,
    required this.status,
    this.error,
  });
  final String id;
  final String title;
  final String source;
  final Uri url;
  final DownloadStatus status;
  final String? error;
}

enum DownloadStatus { queued, downloading, completed, failed }

class OfflineMedia {
  const OfflineMedia({
    required this.jobId,
    required this.title,
    required this.localPath,
    required this.savedAt,
  });
  final String jobId;
  final String title;
  final String localPath;
  final DateTime savedAt;
}

class WatchRecord {
  const WatchRecord({
    required this.sourceKey,
    required this.media,
    required this.watchedAt,
    this.position = Duration.zero,
  });
  final String sourceKey;
  final MediaItem media;
  final DateTime watchedAt;
  final Duration position;
}
