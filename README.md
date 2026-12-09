# Immich Next Android

这是一个基于 Immich Android 客户端 v3.4.2 的非官方定制版本，供自托管 Immich 用户使用。项目保留 Immich 上游的 AGPL-3.0 许可和版权声明。

## 当前版本

源码对应 Android r37。应用 ID 为 `app.alextran.immich.albumfolders`，版本为 `3.4.2+3040335`。`Releases` 中保存了 35 个 APK。早期 APK 的对应历史源码修订没有留存，历史发布条目用于下载和归档。

r36 修复 GPU 服务停止后手机误报电脑离线、启动开关被禁用的问题。控制接口分别返回电脑可达和 GPU 运行状态，桌面启停操作同步恢复或暂停机器学习队列。

r37 修复管理请求的只读请求头错误。小米 13 已实测手机开关停止和再次启动 GPU，手机状态、GPU 容器和服务器队列同步变化。

所有 APK 均为本机生成的测试构建，使用本机 Android 调试证书签名。文件名中的 `arm64` 表示构建目标，部分安装包同时带有其他 ABI 的资源。

## 功能

- Immich 相册与手机目录之间按用户启用的规则同步照片和视频，并支持上传、下载及镜像模式。
- 在手机端查看并操作 Immich 管理员任务队列、媒体库、用户和服务器设置。
- 配置手机访问局域网中的机器学习控制服务，并查看本机 GPU 机器学习的状态。
- Android 端相册目录下载、局域网服务器发现和同步进度通知。
- `server/album-gallery-sync` 保存相册同步所需的服务器扩展代码。

服务器扩展源码位于 `server/album-gallery-sync` 和 `server/local-machine-learning`。手机从服务器机器学习 URL 获取主机地址，通过 HTTP 3004 端口访问配套控制 API。后者目录包含可配置的 WSL、Windows 静默控制和服务器队列检测脚本。

## 构建 Android APK

需要 Flutter 3.47.2、Dart 3.13、JDK 21、Android SDK 36、Build Tools 36.0.0 和 Rust 1.99.1。Android 构建使用 `aarch64-linux-android` Rust target，Windows 上执行 Flutter 测试使用 `x86_64-pc-windows-msvc`。NDK 版本由 Flutter 指定。

源码已包含 OpenAPI 客户端、Dart 数据模型、翻译、平台通道和原生绑定等生成代码。在 `mobile` 目录执行以下命令。

```powershell
flutter pub get --enforce-lockfile
$env:IMMICH_ALBUM_FOLDERS_BUILD = 'true'
flutter build apk --release --target-platform android-arm64 --build-number 3040335
```

生成文件位于 `mobile/build/app/outputs/flutter-apk/app-release.apk`。此定制构建使用本机 Android 默认调试签名，覆盖安装时需要保持签名证书一致。

五项 Dart 管理请求及配置合并测试、五项 Python 控制服务回归测试通过，相关 Dart 静态检查通过。r37 已构建并安装到小米 13，手机和静默桌面任务的停止、重新启动流程均已验证。

本地缺少 r28 和 r29 安装包，归档包含 r1–r27 和 r30–r37。

## 上游与许可

本项目基于 Immich v3.4.2 上游提交 `b6b4b80df113656bfa4872cab31c7319e89438a9`，并保留上游 `LICENSE` 和相关源码声明。Immich 上游项目位于 https://github.com/immich-app/immich 。
