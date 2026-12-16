# 远控（remote_control）

手机端远控客户端（Flutter）。用 WebView 打开自建 ws-scrcpy 网页串流，控制本机安卓模拟器 / 设备，并自动完成 Basic Auth。

## 功能

- 设置页：服务器地址、端口、用户名、密码、设备 UDID
- 串流页：WebCodecs / MSE(H264 Converter) / Broadway / TinyH264 播放器可选（默认自动用 MSE，兼容性最好）
- 画面按手机 DPR 写入物理像素 bounds，保持清晰；`fitToScreen=false`
- 右上角菜单：重新加载、设备列表、切换播放器、设置、关于、退出
- 关于页：显示版本号（package_info_plus），「检查更新」请求 GitHub Releases API，发现新版本后下载 APK 并调起系统安装（FileProvider + MethodChannel）

## 构建

```bash
export ANDROID_HOME=$HOME/android-sdk
export JAVA_HOME=$HOME/jdk21
flutter build apk --release --target-platform android-arm64
```

产物：`build/app/outputs/flutter-apk/app-release.apk`

## 发布新版本（App 内更新走 GitHub Releases）

1. 改 `pubspec.yaml` 的 `version`（例如 `1.1.1+3`）
2. 构建 APK
3. 在 GitHub 创建 Release，tag 用 `v1.1.1`，把 APK 作为 asset 上传（文件名以 `.apk` 结尾）
4. App「关于 → 检查更新」会读取 `https://api.github.com/repos/JimWang-sg/remote-control/releases/latest`，比较 tag 与当前版本，下载 asset 并安装

## 仓库

https://github.com/JimWang-sg/remote-control
