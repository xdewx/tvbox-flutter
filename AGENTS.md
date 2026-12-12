# Flutter 客户端

本仓独立构建和发布。与其他客户端对齐行为时保留可复现的输入、输出及失败样例，在本端验证，避免依赖相邻工程的源码路径。

## 选择改动位置

- [模型](lib/domain/models.dart) 与 [仓储契约](lib/domain/repositories.dart) 定义数据和行为边界。具体读写看 [仓储实现](lib/data/repositories.dart)，Linux 下载持久化另查 [本地存储](lib/data/linux_download_store.dart)。
- 播放交互看 `lib/player/`。Android 桥接从 [Dart 入口](lib/player/android_playback.dart) 追到 [原生视图](android/app/src/main/kotlin/com/xdewx/tvbox/tvbox_flutter/PlaybackView.kt)。同时核对参数、生命周期与异常返回。
- 配置与来源解析优先用 [契约测试](test/source_contract_test.dart) 和 [配置测试](test/configuration_tls_test.dart) 复现。新增样例使用脱敏数据，保留平台差异。

## 验证

按 [Flutter CI](.github/workflows/flutter-build.yml) 确认工具链和锁文件。已有依赖环境可执行 `flutter analyze --no-pub` 与 `flutter test --no-pub`，首次准备依赖时参考 `flutter pub get --enforce-lockfile`。

改动下载逻辑时重点看 `test/download_persistence_test.dart` 和 `test/hls_byterange_test.dart`。控件回归见 `test/playback_controls_test.dart`。涉及原生播放器或平台存储时，分别说明模拟测试和实际平台验证范围。
