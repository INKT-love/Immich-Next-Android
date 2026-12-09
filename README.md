# Immich Next Android

这是一个基于 Immich Android 客户端 v3.4.2 的非官方定制版本，供自托管 Immich 用户使用。项目保留 Immich 上游的 AGPL-3.0 许可和版权声明。

## 当前版本

源码对应 Android r35。应用 ID 为 `app.alextran.immich.albumfolders`，版本为 `3.4.2+3040333`。`Releases` 中保存了本机已有的 33 个历史 APK。早期 APK 的对应历史源码修订没有留存，因此历史发布条目只用于下载和归档，当前分支保存 r35 源码。

所有 APK 均为本机生成的测试构建，不是 Google Play 发布包。文件名中的 `arm64` 表示构建目标；部分安装包同时带有其他 ABI 的资源。

## 功能

- Immich 相册与手机目录之间按用户启用的规则同步照片和视频，并支持上传、下载及镜像模式。
- 在手机端查看并操作 Immich 管理员任务队列、媒体库、用户和服务器设置。
- 配置手机访问局域网中的机器学习控制服务，并查看本机 GPU 机器学习的状态。
- Android 端相册目录下载、局域网服务器发现和同步进度通知。
- `server/album-gallery-sync` 保存相册同步所需的服务器扩展代码。

局域网机器学习控制服务需要单独部署，并在管理员页面配置其地址。这个仓库不包含用户电脑的 WSL、SSH、启动任务、密钥或网络地址配置。

## 构建 Android APK

需要 Flutter 3.47.2、Dart 3.13、JDK 21、Android SDK，以及 Rust 1.99.1 和 Android Rust target `aarch64-linux-android`。在 `mobile` 目录执行：

```powershell
flutter pub get
$env:IMMICH_ALBUM_FOLDERS_BUILD = 'true'
flutter build apk --release --target-platform android-arm64 --build-number 3040333
```

生成文件位于 `mobile/build/app/outputs/flutter-apk/app-release.apk`。没有提供个人发布签名密钥时，Gradle 使用 Android 默认调试签名。

## 上游与许可

本项目基于 Immich v3.4.2 上游提交 `b6b4b80df113656bfa4872cab31c7319e89438a9`，并保留上游 `LICENSE` 和相关源码声明。Immich 上游项目位于 https://github.com/immich-app/immich 。
