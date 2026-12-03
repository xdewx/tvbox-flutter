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

  bool get is51cgV4 =>
      type == 3 && key == '51cg' && api.path.endsWith('/51cg-v4.js');

  factory SourceConfig.fromJson(Map<String, dynamic> json) {
    final source = _tryFromJson(json);
    if (source == null) {
      throw const FormatException('数据源需包含有效的 key 和 api');
    }
    return source;
  }

  static SourceConfig? _tryFromJson(Map<String, dynamic> json) {
    final key = '${json['key'] ?? ''}';
    final apiText = json['api'];
    if (key.trim().isEmpty || apiText is! String || apiText.trim().isEmpty) {
      return null;
    }
    final api = Uri.tryParse(apiText);
    if (api == null) return null;

    final type = json['type'];
    return SourceConfig(
      key: key,
      name: '${json['name'] ?? key}',
      api: api,
      type: type is int ? type : 1,
      searchable: json['searchable'] != 0,
    );
  }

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
        .map(SourceConfig._tryFromJson)
        .nonNulls
        .toList();
    if (sources.isEmpty) {
      throw const FormatException('配置中没有可导入的数据源');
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
