import 'models.dart';

abstract interface class SourceRepository {
  Future<List<SourceConfig>> listSources();
  Future<void> importConfiguration(String json);
  Future<String> fetchConfiguration(
    Uri uri, {
    bool allowUntrustedCertificate = false,
  });
}

abstract interface class CatalogRepository {
  Future<List<Category>> categories(SourceConfig source);
  Future<List<MediaItem>> items(
    SourceConfig source, {
    String categoryId = '',
    int page = 1,
    String? query,
  });
  Future<MediaItem> detail(SourceConfig source, MediaItem item);
}

abstract interface class PlaybackResolver {
  Future<PlaybackAddress> resolve(
    SourceConfig source,
    MediaItem item,
    String episode,
  );
}

abstract interface class LibraryRepository {
  Future<List<MediaItem>> favorites();
  Future<void> toggleFavorite(MediaItem item);
  Future<List<WatchRecord>> history();
  Future<void> recordWatch(WatchRecord record);
}

abstract interface class DownloadRepository {
  Future<List<DownloadJob>> jobs();
  Future<List<OfflineMedia>> offlineMedia();
  Future<DownloadJob> download({
    required String title,
    required String source,
    required PlaybackAddress address,
  });
}
