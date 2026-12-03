import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import 'data/repositories.dart';
import 'domain/models.dart';
import 'domain/repositories.dart';
import 'player/playback_dialog.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(const TvboxApp());
}

class TvboxApp extends StatelessWidget {
  const TvboxApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'TVBox',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xff66d9b2),
        brightness: Brightness.dark,
      ),
      scaffoldBackgroundColor: const Color(0xff101311),
      useMaterial3: true,
    ),
    home: const TvboxHome(),
  );
}

class TvboxHome extends StatefulWidget {
  const TvboxHome({super.key});

  @override
  State<TvboxHome> createState() => _TvboxHomeState();
}

class _TvboxHomeState extends State<TvboxHome> {
  final SourceRepository sourcesRepo = LocalSourceRepository();
  final TvboxJsonCatalogRepository catalogRepo = TvboxJsonCatalogRepository();
  final LibraryRepository library = LocalLibraryRepository();
  final DownloadRepository downloads = LocalDownloadRepository();
  final TextEditingController _pasteController = TextEditingController();
  final TextEditingController _urlController = TextEditingController();
  List<SourceConfig> sources = [];
  List<Category> categories = [];
  List<MediaItem> items = [];
  List<MediaItem> favorites = [];
  List<WatchRecord> history = [];
  List<DownloadJob> downloadJobs = [];
  List<OfflineMedia> offline = [];
  SourceConfig? activeSource;
  String categoryId = '';
  String error = '';
  bool loading = false;
  int section = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _pasteController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  String _message(Object e) => e
      .toString()
      .replaceFirst('HttpException: ', '')
      .replaceFirst('HandshakeException: ', '')
      .replaceFirst('FormatException: ', '')
      .replaceFirst('Exception: ', '');

  Future<void> _load() async {
    try {
      final savedSources = await sourcesRepo.listSources();
      favorites = await library.favorites();
      history = await library.history();
      downloadJobs = await downloads.jobs();
      offline = await downloads.offlineMedia();
      if (!mounted) return;
      sources = savedSources;
      if (savedSources.isNotEmpty) {
        await _selectSource(savedSources.first);
      }
    } catch (e) {
      error = _message(e);
    }
    if (mounted) setState(() {});
  }

  Future<void> _selectSource(SourceConfig source) async {
    setState(() {
      activeSource = source;
      categoryId = '';
      categories = [];
      items = [];
      loading = true;
      error = '';
    });
    try {
      final loadedCategories = await catalogRepo.categories(source);
      if (!mounted || activeSource != source) return;
      categories = loadedCategories;
      await _loadItems();
    } catch (e) {
      if (!mounted || activeSource != source) return;
      setState(() {
        error = _message(e);
        loading = false;
      });
    }
  }

  Future<void> _loadItems() async {
    final source = activeSource;
    if (source == null) return;
    final requestedCategory = categoryId;
    setState(() {
      loading = true;
      error = '';
    });
    try {
      final loadedItems = await catalogRepo.items(
        source,
        categoryId: requestedCategory,
      );
      if (!mounted ||
          activeSource != source ||
          categoryId != requestedCategory) {
        return;
      }
      setState(() {
        items = loadedItems;
        loading = false;
      });
    } catch (e) {
      if (!mounted ||
          activeSource != source ||
          categoryId != requestedCategory) {
        return;
      }
      setState(() {
        error = _message(e);
        loading = false;
      });
    }
  }

  Future<void> _import() async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        var allowUntrustedCertificate = false;
        var importError = '';
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) => AlertDialog(
            title: const Text('导入数据源'),
            content: SizedBox(
              width: 520,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: _urlController,
                    decoration: const InputDecoration(
                      labelText: '配置 URL（HTTP 或 HTTPS）',
                      hintText: 'https://example.com/config.json',
                    ),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: allowUntrustedCertificate,
                    onChanged: (value) =>
                        setDialogState(() => allowUntrustedCertificate = value),
                    title: const Text('仅本次允许不受信任证书'),
                    subtitle: const Text('仅用于本次 HTTPS 配置请求。请在确认信任该服务器时开启。'),
                  ),
                  if (importError.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        importError,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _pasteController,
                    maxLines: 5,
                    decoration: const InputDecoration(
                      labelText: '或粘贴 TVBox 配置 JSON',
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () async {
                  final result = await FilePicker.pickFiles(
                    type: FileType.custom,
                    allowedExtensions: ['json'],
                  );
                  final path = result.isEmpty ? null : result.first.path;
                  if (path != null) {
                    _pasteController.text = await File(path).readAsString();
                  }
                },
                child: const Text('选择文件'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () async {
                  setDialogState(() => importError = '');
                  try {
                    final pasted = _pasteController.text.trim();
                    final raw = pasted.isNotEmpty
                        ? pasted
                        : await sourcesRepo.fetchConfiguration(
                            Uri.parse(_urlController.text.trim()),
                            allowUntrustedCertificate:
                                allowUntrustedCertificate,
                          );
                    await sourcesRepo.importConfiguration(raw);
                    _pasteController.clear();
                    _urlController.clear();
                    if (dialogContext.mounted) {
                      Navigator.pop(dialogContext);
                    }
                    await _load();
                  } catch (e) {
                    if (dialogContext.mounted) {
                      setDialogState(() => importError = _message(e));
                    }
                  }
                },
                child: const Text('导入'),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _search() async {
    final controller = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('搜索'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: '输入片名'),
          onSubmitted: (_) async {
            Navigator.pop(dialogContext);
            await _runSearch(controller.text);
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.pop(dialogContext);
              await _runSearch(controller.text);
            },
            child: const Text('搜索'),
          ),
        ],
      ),
    );
    controller.dispose();
  }

  Future<void> _runSearch(String query) async {
    if (activeSource == null || query.trim().isEmpty) return;
    setState(() {
      section = 0;
      loading = true;
      error = '';
    });
    try {
      items = await catalogRepo.items(activeSource!, query: query);
    } catch (e) {
      error = _message(e);
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> _openItem(MediaItem item) async {
    if (activeSource == null) return;
    try {
      final detail = await catalogRepo.detail(activeSource!, item);
      if (!mounted) return;
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(detail.title),
          content: SizedBox(
            width: 500,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    detail.description.isEmpty ? '暂无简介' : detail.description,
                  ),
                  if (detail.playUrl.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    const Text(
                      '选集',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: detail.playUrl
                          .split('#')
                          .where((entry) => entry.isNotEmpty)
                          .take(40)
                          .map((entry) {
                            final separator = entry.indexOf(r'$');
                            final episode = separator < 0
                                ? entry
                                : entry.substring(0, separator);
                            return ActionChip(
                              label: Text(episode),
                              onPressed: () async {
                                Navigator.pop(ctx);
                                await _play(detail, episode: episode);
                              },
                            );
                          })
                          .toList(),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton.icon(
              onPressed: () async {
                await library.toggleFavorite(detail);
                favorites = await library.favorites();
                if (mounted) setState(() {});
              },
              icon: const Icon(Icons.favorite_border),
              label: const Text('收藏'),
            ),
            TextButton.icon(
              onPressed: () => _download(detail),
              icon: const Icon(Icons.download),
              label: const Text('下载'),
            ),
            FilledButton.icon(
              onPressed: () async {
                Navigator.pop(ctx);
                await _play(detail);
              },
              icon: const Icon(Icons.play_arrow),
              label: const Text('播放'),
            ),
          ],
        ),
      );
    } catch (e) {
      setState(() => error = _message(e));
    }
  }

  Future<void> _play(
    MediaItem item, {
    String? localPath,
    String episode = '',
  }) async {
    if (activeSource == null && localPath == null) return;
    try {
      final address = localPath == null
          ? await catalogRepo.resolve(activeSource!, item, episode)
          : PlaybackAddress(uri: Uri.file(localPath));
      if (activeSource != null) {
        await library.recordWatch(
          WatchRecord(
            sourceKey: activeSource!.key,
            media: item,
            watchedAt: DateTime.now(),
          ),
        );
        history = await library.history();
      }
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (_) => PlaybackDialog(address: address),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(_message(e))));
      }
    }
  }

  Future<void> _download(MediaItem item) async {
    if (activeSource == null) return;
    try {
      final address = await catalogRepo.resolve(activeSource!, item, '');
      final pending = downloads.download(
        title: item.title,
        source: activeSource!.name,
        address: address,
      );
      downloadJobs = await downloads.jobs();
      if (mounted) setState(() {});
      final job = await pending;
      downloadJobs = await downloads.jobs();
      offline = await downloads.offlineMedia();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              job.status == DownloadStatus.completed
                  ? '已保存到离线媒体'
                  : job.error ?? '下载失败',
            ),
          ),
        );
        setState(() {});
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(_message(e))));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width > 760;
    return Scaffold(
      body: SafeArea(
        child: Row(
          children: [
            if (wide) _rail(),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
                    child: Row(
                      children: [
                        Text(
                          ['发现', '收藏', '历史', '离线'][section],
                          style: Theme.of(context).textTheme.headlineMedium
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const Spacer(),
                        if (sources.isNotEmpty)
                          DropdownButton<SourceConfig>(
                            value: activeSource,
                            hint: const Text('选择源'),
                            items: sources
                                .map(
                                  (s) => DropdownMenuItem(
                                    value: s,
                                    child: Text(s.name),
                                  ),
                                )
                                .toList(),
                            onChanged: (source) {
                              if (source != null) _selectSource(source);
                            },
                          ),
                        if (activeSource?.searchable == true)
                          IconButton(
                            onPressed: _search,
                            icon: const Icon(Icons.search),
                            tooltip: '搜索',
                          ),
                        IconButton(
                          onPressed: _import,
                          icon: const Icon(Icons.add_link),
                          tooltip: '导入数据源',
                        ),
                      ],
                    ),
                  ),
                  if (!wide) _mobileNav(),
                  if (section == 0) _categoryBar(),
                  if (error.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(
                        error,
                        style: const TextStyle(color: Colors.orangeAccent),
                      ),
                    ),
                  Expanded(
                    child: loading
                        ? const Center(child: CircularProgressIndicator())
                        : _body(),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      floatingActionButton: sources.isEmpty && section == 0
          ? FloatingActionButton.extended(
              onPressed: _import,
              icon: const Icon(Icons.add),
              label: const Text('导入配置'),
            )
          : null,
    );
  }

  Widget _rail() => NavigationRail(
    selectedIndex: section,
    onDestinationSelected: (i) => setState(() => section = i),
    labelType: NavigationRailLabelType.all,
    leading: const Padding(
      padding: EdgeInsets.only(bottom: 28, top: 18),
      child: Icon(Icons.ondemand_video, color: Color(0xff66d9b2), size: 32),
    ),
    destinations: const [
      NavigationRailDestination(
        icon: Icon(Icons.explore_outlined),
        selectedIcon: Icon(Icons.explore),
        label: Text('发现'),
      ),
      NavigationRailDestination(
        icon: Icon(Icons.favorite_border),
        selectedIcon: Icon(Icons.favorite),
        label: Text('收藏'),
      ),
      NavigationRailDestination(icon: Icon(Icons.history), label: Text('历史')),
      NavigationRailDestination(
        icon: Icon(Icons.download_outlined),
        label: Text('离线'),
      ),
    ],
  );

  Widget _mobileNav() => NavigationBar(
    height: 66,
    selectedIndex: section,
    onDestinationSelected: (i) => setState(() => section = i),
    destinations: const [
      NavigationDestination(icon: Icon(Icons.explore_outlined), label: '发现'),
      NavigationDestination(icon: Icon(Icons.favorite_border), label: '收藏'),
      NavigationDestination(icon: Icon(Icons.history), label: '历史'),
      NavigationDestination(icon: Icon(Icons.download_outlined), label: '离线'),
    ],
  );

  Widget _categoryBar() => SizedBox(
    height: 52,
    child: ListView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 5),
          child: ChoiceChip(
            label: const Text('推荐'),
            selected: categoryId.isEmpty,
            onSelected: (_) {
              categoryId = '';
              _loadItems();
            },
          ),
        ),
        ...categories.map(
          (c) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: 5),
            child: ChoiceChip(
              label: Text(c.name),
              selected: categoryId == c.id,
              onSelected: (_) {
                categoryId = c.id;
                _loadItems();
              },
            ),
          ),
        ),
      ],
    ),
  );

  Widget _body() {
    if (section == 1) return _grid(favorites);
    if (section == 2) return _grid(history.map((h) => h.media).toList());
    if (section == 3) {
      return ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 8, 20, 4),
            child: Text('下载任务', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
          if (downloadJobs.isEmpty) const ListTile(title: Text('暂无下载任务')),
          ...downloadJobs.map(
            (job) => ListTile(
              leading: Icon(
                job.status == DownloadStatus.completed
                    ? Icons.check_circle_outline
                    : job.status == DownloadStatus.failed
                    ? Icons.error_outline
                    : Icons.downloading,
              ),
              title: Text(job.title),
              subtitle: Text(
                job.error == null
                    ? _downloadStatusText(job.status)
                    : '${_downloadStatusText(job.status)} · ${job.error}',
              ),
            ),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 20, 20, 4),
            child: Text('离线媒体', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
          if (offline.isEmpty) const ListTile(title: Text('暂无可离线播放的媒体')),
          ...offline.map(
            (media) => ListTile(
              leading: const Icon(Icons.video_file),
              title: Text(media.title),
              subtitle: const Text('设备本地文件'),
              trailing: IconButton(
                icon: const Icon(Icons.play_arrow),
                onPressed: () => _play(
                  MediaItem(id: media.jobId, title: media.title),
                  localPath: media.localPath,
                ),
              ),
            ),
          ),
        ],
      );
    }
    return _grid(items);
  }

  String _downloadStatusText(DownloadStatus status) => switch (status) {
    DownloadStatus.queued => '等待下载',
    DownloadStatus.downloading => '前台下载中（无进度百分比）',
    DownloadStatus.completed => '已完成',
    DownloadStatus.failed => '失败',
  };

  Widget _grid(List<MediaItem> list) => LayoutBuilder(
    builder: (context, box) {
      final count = (box.maxWidth / 180).floor().clamp(2, 8);
      if (list.isEmpty) {
        return Center(
          child: Text(sources.isEmpty ? '导入 TVBox JSON 配置以开始' : '暂无内容'),
        );
      }
      return GridView.builder(
        padding: const EdgeInsets.all(20),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: count,
          childAspectRatio: .68,
          crossAxisSpacing: 16,
          mainAxisSpacing: 18,
        ),
        itemCount: list.length,
        itemBuilder: (context, i) {
          final item = list[i];
          return InkWell(
            onTap: () => _openItem(item),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Container(
                      width: double.infinity,
                      color: const Color(0xff252b27),
                      child: item.cover.isEmpty
                          ? const Center(
                              child: Icon(Icons.movie_outlined, size: 42),
                            )
                          : Image.network(
                              item.cover,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => const Center(
                                child: Icon(Icons.broken_image_outlined),
                              ),
                            ),
                    ),
                  ),
                ),
                const SizedBox(height: 9),
                Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        item.description.replaceAll('\n', ' '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: () => _download(item),
                      icon: const Icon(Icons.download, size: 18),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      );
    },
  );
}
