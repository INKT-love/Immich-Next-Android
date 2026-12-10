# Immich Next Android

这是一个基于 Immich Android 客户端 v3.4.2 的非官方定制版本，供自托管 Immich 用户使用。项目保留 Immich 上游的 AGPL-3.0 许可和版权声明。

## 当前版本

源码对应 Android r41。应用 ID 为 `app.alextran.immich.albumfolders`，版本为 `3.4.2+3040339`，安装后显示名称为 `Immich Next`。`Releases` 中保存了 37 个 APK。早期 APK 的对应历史源码修订没有留存，历史发布条目用于下载和归档。

Release 标签的修订号使用至少两位数字，例如 `v3.4.2-r01` 和 `v3.4.2-r41`，使发布列表按修订号排列。最新正式发布设为 Latest。

r36 修复 GPU 服务停止后手机误报电脑离线、启动开关被禁用的问题。控制接口分别返回电脑可达和 GPU 运行状态，桌面启停操作同步恢复或暂停机器学习队列。

r37 修复管理请求的只读请求头错误。小米 13 已实测手机开关停止和再次启动 GPU，手机状态、GPU 容器和服务器队列同步变化。

r38 通过当前连接的 Immich 服务器转发电脑 GPU 启停指令。内外网连接共用管理员会话和同一个开关，服务器校验管理员身份后联系电脑控制 API。电脑关机时显示离线，用户通过米家开机后可再次手动启用机器学习。

r41 优化相册同步期间的首页滑动卡顿。手机照片分组和相册目录匹配移到 worker isolate，前台原图下载并发降到 2，同步进度更新合并到每 250 毫秒一次，首页缩略图预加载范围缩到一屏。

所有 APK 均为本机生成的测试构建，使用本机 Android 调试证书签名。文件名中的 `arm64` 表示构建目标，部分安装包同时带有其他 ABI 的资源。

## 功能

- Immich 相册与手机目录之间按用户启用的规则同步照片和视频，并支持上传、下载及镜像模式。
- 在手机端查看并操作 Immich 管理员任务队列、媒体库、用户和服务器设置。
- 通过 Immich 服务器查看电脑 GPU 机器学习状态，并手动启动或停止处理。
- Android 端相册目录下载、局域网服务器发现和同步进度通知。
- `server/album-gallery-sync` 保存相册同步所需的服务器扩展代码。

服务器扩展源码位于 `server/album-gallery-sync` 和 `server/local-machine-learning`。手机向当前 Immich 地址的 `/api/local-machine-learning/control` 发送请求，由服务器转发到电脑的 HTTP 3004 控制端口。后者目录包含服务器转发入口、WSL、Windows 静默控制和服务器队列检测脚本。

## 构建 Android APK

需要 Flutter 3.47.2、Dart 3.13、JDK 21、Android SDK 36、Build Tools 36.0.0 和 Rust 1.99.1。Android 构建使用 `aarch64-linux-android` Rust target，Windows 上执行 Flutter 测试使用 `x86_64-pc-windows-msvc`。NDK 版本由 Flutter 指定。

源码已包含 OpenAPI 客户端、Dart 数据模型、翻译、平台通道和原生绑定等生成代码。在 `mobile` 目录执行以下命令。

```powershell
flutter pub get --enforce-lockfile
$env:IMMICH_ALBUM_FOLDERS_BUILD = 'true'
flutter build apk --release --target-platform android-arm64 --build-number 3040339
```

生成文件位于 `mobile/build/app/outputs/flutter-apk/app-release.apk`。此定制构建使用本机 Android 默认调试签名，覆盖安装时需要保持签名证书一致。

本版 8 项图库同步和下载测试通过，Dart 静态检查通过。r41 已安装到小米 13，相册下载期间的首页滑动体验待实机验收。

本仓库共归档 37 个已发布 APK。r28 和 r29 的安装包缺失。

## 上游与许可

本项目基于 Immich v3.4.2 上游提交 `b6b4b80df113656bfa4872cab31c7319e89438a9`，并保留上游 `LICENSE` 和相关源码声明。Immich 上游项目位于 https://github.com/immich-app/immich 。
