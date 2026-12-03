# TVBox Flutter

TVBox 的独立 Flutter 实现，支持 Android、iOS 和 Linux。要求 Flutter 3.47 或更高版本和 Dart 3.13 或更高版本。

## 配置导入

首页可粘贴配置 JSON、输入 HTTP 或 HTTPS 配置 URL，或从设备选择 JSON 文件。导入接受任意整数 `type` 和有效的 `api` URI 引用。浏览和播放支持以下数据源：

- TVBox HTTP 或 HTTPS JSON API，常用 `ac=list`、`ac=detail&ids=...` 和 `class`、`list`、`vod_*` 字段。媒体播放地址须使用 HTTPS。
- Android IPA-366 的 51cg v4 配置：`key=51cg`、`type=3`、`api` 路径以 `/51cg-v4.js` 结尾。Flutter 用固定域名上的 Dart 适配器读取分类、文章卡片和 `.dplayer[data-config]` 中的 HTTPS HLS 地址，不执行配置中的远程 JS。

常规配置请求可在 HTTP 和 HTTPS URL 之间重定向。HTTPS 默认执行标准证书验证。导入弹窗的“仅本次允许不受信任证书”默认关闭，只作用于本次输入的 HTTPS 配置 URL，请求结束后不保存。启用例外时拒绝重定向。数据源 API、51cg 页面、媒体播放和下载各自处理请求。自制 fixture 可用于测试。

Android 使用 Media3 ExoPlayer 和原生 SurfaceView。松开进度条后跳转，遥控器左右键每次移动 10 秒。直播、时长未知或媒体不支持跳转时，进度条禁用。Linux 和 iOS 使用 MediaKit，原生在线取流的证书和 HTTPS 重定向策略仍待确定。

## 本地构建

CI 使用 Flutter 3.47.7。从仓库根目录运行依赖解析、静态检查和测试。

```sh
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
```

`flutter test` 中 HTTPS 证书边界测试会调用 PATH 中的 `openssl` 临时生成自签名测试证书；证书和私钥只写入系统临时目录，测试结束时删除，不输出其内容。

### Android

使用 JDK 17、Android SDK 36、Build Tools 36.0.0 和 NDK 28.2.13676358。

```sh
flutter build apk --release --no-pub --split-per-abi --target-platform android-arm64,android-x64
```

`build/app/outputs/flutter-apk/` 中的 `app-arm64-v8a-release.apk` 和 `app-x86_64-release.apk` 使用 Gradle 的 debug 签名，适用于侧载验收。

### Linux x64

在 Ubuntu 上安装 CI 使用的系统依赖，再构建 Linux x64。

```sh
sudo apt-get update
sudo apt-get install -y --no-install-recommends \
  clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libmpv-dev
flutter build linux --release --no-pub
```

没有系统安装权限时，可将兼容当前发行版和架构的 deb 解包到项目目录。以下命令适用于已验证的 Ubuntu 26.04 x86_64 环境。

```sh
mkdir -p .linux-deps/root
cd .linux-deps
apt download libmpv-dev libmpv2 libmujs3 liblua5.2-0 libsndio7.0 libsixel1 libxpresent1
for deb in ./*.deb; do dpkg-deb -x "$deb" root; done
cd ..
mpv_pc="$PWD/.linux-deps/root/usr/lib/x86_64-linux-gnu/pkgconfig/mpv.pc"
sed -i '/^Requires.private:/d' "$mpv_pc"
sed -i "s|^prefix=/usr$|prefix=$PWD/.linux-deps/root/usr|" "$mpv_pc"
PKG_CONFIG_PATH="$PWD/.linux-deps/root/usr/lib/x86_64-linux-gnu/pkgconfig:/usr/lib/x86_64-linux-gnu/pkgconfig:/usr/lib/pkgconfig" \
LD_LIBRARY_PATH="$PWD/.linux-deps/root/usr/lib/x86_64-linux-gnu:/usr/lib/x86_64-linux-gnu" \
LIBRARY_PATH="$PWD/.linux-deps/root/usr/lib/x86_64-linux-gnu:/usr/lib/x86_64-linux-gnu" \
flutter build linux --release --no-pub
```

本地 `mpv.pc` 移除了仅适用于静态依赖枚举的 `Requires.private`；共享库本身仍由 `libmpv.so.2` 的动态依赖表关联。产物位于 `build/linux/x64/release/bundle/`，运行时需保留整个目录，并确保系统能加载 `libmpv.so.2`。在用户目录运行时，将解包目录加入 `LD_LIBRARY_PATH`，或在目标机安装系统的 libmpv 包。其他发行版需下载匹配本机 ABI 的包。

### iOS 模拟器

在 macOS/Xcode 上从仓库根目录运行模拟器编译。

```sh
flutter build ios --simulator --no-codesign --no-pub
```

`build/ios/iphonesimulator/Runner.app` 供与编译架构匹配的 iOS 模拟器使用。在 iPhone 上安装和播放需要另行构建真机版本，并使用有效的签名和描述文件。

## GitHub Actions 构建

**Flutter Android and Linux builds** 与 **Flutter iOS simulator build** 在 PR 指向 `main` 或推送 `main` 时构建。工作流进入默认分支后，也可从 Actions 手动运行。Android 和 Linux job 先按 `pubspec.lock` 安装依赖，再执行上面的静态检查、测试和各自构建命令。iOS job 在 Intel macOS runner 上按锁文件安装依赖并执行无签名模拟器编译。

打开对应的 Actions 运行，在页面底部的 **Artifacts** 下载构建输出。

| Artifact | 下载内容 |
| --- | --- |
| `tvbox-flutter-android-arm64-v8a` | `app-arm64-v8a-release.apk`，debug 签名 |
| `tvbox-flutter-android-x86_64` | `app-x86_64-release.apk`，debug 签名 |
| `tvbox-flutter-linux-x64` | `tvbox-flutter-linux-x64.tar.gz`，包含完整的 `bundle/` |
| `tvbox-flutter-ios-simulator-x86_64` | `tvbox-flutter-ios-simulator-x86_64.tar.gz`，内含仅供 x86_64 iOS 模拟器运行的无签名 `Runner.app` |

## Android 本地 HTTPS 媒体验收 fixture

`tool/create_media_fixture.sh` 用 FFmpeg 生成 20 秒测试图案 MP4 和普通未加密 HLS VOD，并用 OpenSSL 生成只对 AVD 网关 `10.0.2.2` 有效的本地 CA/服务器证书。默认所有 fixture 文件写入 `${XDG_CACHE_HOME:-$HOME/.cache}/tvbox-ipa-367-media-fixture`，目录权限为 `700`，私钥权限由 `umask 077` 限制。测试 CA 仅用于隔离的模拟器。以下步骤把公开的测试根证书加入专用 AVD 的信任库。

用支持 `adb root` 的 Android 16 Google APIs x86_64 镜像启动专用 SwiftShader AVD：

```sh
AVD_NAME=TVBoxFlutterQA
emulator -avd "$AVD_NAME" -no-window -no-audio \
  -gpu swiftshader -no-snapshot
```

从仓库根目录生成媒体，在启动应用前把 CA 加入模拟器中 Android 原生播放器和 Dart HTTP 客户端各自读取的信任目录。此挂载只持续到模拟器重启：

```sh
bash tool/create_media_fixture.sh
FIXTURE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/tvbox-ipa-367-media-fixture"
adb root
adb wait-for-device
cert_name="$(openssl x509 -in "$FIXTURE_DIR/root-ca.crt" -subject_hash_old -noout | head -1).0"
adb push "$FIXTURE_DIR/root-ca.crt" "/data/local/tmp/$cert_name"
adb shell "set -e
  for trust_dir in /apex/com.android.conscrypt/cacerts /system/etc/security/cacerts; do
    ca_dir=/data/local/tmp/tvbox-fixture-ca\$trust_dir
    mkdir -p \$ca_dir
    cp \$trust_dir/* \$ca_dir/
    cp /data/local/tmp/$cert_name \$ca_dir/
    chmod 0755 \$ca_dir
    chmod 0644 \$ca_dir/*
    chown root:root \$ca_dir \$ca_dir/*
    chcon u:object_r:system_file:s0 \$ca_dir \$ca_dir/*
    nsenter -t \$(pidof zygote64) -m -- mount --bind \$ca_dir \$trust_dir
  done"
python3 tool/media_fixture_server.py --root "$FIXTURE_DIR" \
  --cert "$FIXTURE_DIR/server.crt" --key "$FIXTURE_DIR/server.key"
```

App 中从“配置 URL”导入 `https://10.0.2.2:8443/config.json`。Android Emulator 的 `10.0.2.2` 会连接主机 loopback，fixture 服务默认只监听 `127.0.0.1`。发现页提供一个“Fixture”分类和“Generated MP4 and HLS”条目。打开详情可分别选择 MP4 或 HLS 播放，条目下载按钮保存首个 MP4 地址。进入“离线”页确认任务完成，再关闭媒体服务，在系统设置中启用飞行模式，并点本地文件播放。测试结束后重启 AVD 即可卸载测试 CA。

## 下载与离线限制

- 当前支持 HTTPS 单文件和未加密 HLS VOD；HLS master playlist 选择首个变体，支持普通 TS/fMP4 初始化段。
- 含 `BYTERANGE`、加密 key、独立音轨/字幕的 HLS、直播列表、断点续传和后台下载不支持。`BYTERANGE` 会明确标记下载失败，不会生成错误的离线索引。
- 下载是前台单次任务，不报告百分比、不支持暂停/续传。任务状态会持久化；应用退出后仍为 `downloading` 的任务在下次读取时转为“应用关闭时下载中断”，需重新下载。
- 完成文件保存在应用支持目录。Linux 窗口通过同一目录下的 `download-state/jobs.json` 协调任务更新。首次读取会导入原偏好中的任务，保留记录及媒体路径。写入任务表时使用文件锁并原子替换文件，下载期间持有各自的任务锁。进程退出后由系统释放任务锁，后续读取会保存失败记录并清理该任务的 HLS 目录或单文件。清理过程也被中断时，下次读取会继续清理，含旧版数字 ID 的任务。Android 和 iOS 的下载任务继续使用本地偏好存储。

## Linux 离线回归

用两个 release 进程并行写入离线任务，再冷启动检查失败记录、残片清理和已完成 MP4 的播放。脚本另验清理进程再次中断、旧 HLS 任务残片及 MP4 文件已写完但任务状态未落盘的恢复。

从仓库根目录执行，需 Xvfb、Python 3、支持 XCB 截图的 Pillow、FFmpeg 及上述 Linux 构建依赖：

```sh
flutter build linux --release --target tool/linux_download_probe.dart
xvfb-run -a -s '-screen 0 1280x800x24' python3 tool/linux_download_regression.py build/linux/x64/release/bundle/tvbox_flutter
xvfb-run -a -s '-screen 0 1280x800x24' python3 tool/linux_interrupted_cleanup_test.py build/linux/x64/release/bundle/tvbox_flutter -v
```

## 来源与许可

Flutter 工程源自 [xdewx/tvbox 的 Flutter 首版](https://github.com/xdewx/tvbox/pull/7)。原 TVBox Android 仓库来自 [TVBoxOS](https://github.com/q215613905/TVBoxOS)，其来源与沿革见[原仓库上游说明](https://github.com/xdewx/tvbox/blob/48aa2f09211b4ee53a9bb60864390ada096dad44/UPSTREAM.md)。

本工程按 [GNU AGPL v3](LICENSE) 分发。分发衍生构建时应保留许可证和来源声明，并按许可证要求提供对应源码。
