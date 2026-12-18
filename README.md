# 远控（remote_control）

手机端远控客户端（Flutter，中文版项目）。用 WebView 打开自建 ws-scrcpy 网页串流，控制局域网里的安卓真机 / 模拟器。

## 功能

- **可控设备列表**（首页）：设备保存在本地 `devices.json`，可添加 / 编辑 / 删除；每 30 秒刷新在线状态（同一网关的多台设备共用一次查询），App 退到后台暂停轮询
- **添加设备**：设备名称、网关地址、端口、账号、密码、UDID（可从网关的 `goog-device-list` 里选）、播放器、画质参数；支持扫码填入
- **串流页**：WebCodecs / MSE(H264 Converter) / Broadway / TinyH264 播放器可选（默认 webcodecs，12 秒无画面自动切 mse）
- **串流页右上角菜单**：控制按键 / 重新加载 / 关闭画面
- **首页右上角「更多」**：关于 / 检查更新、退出
- **关于页**：显示版本号（package_info_plus），「检查更新」请求 GitHub Releases API，发现新版本后下载 APK 并调起系统安装（FileProvider + MethodChannel）
- **手势**：屏幕底部上滑 = 主页，长滑 = 最近任务；系统返回 = 被控端返回键

## 构建

```bash
export ANDROID_HOME=$HOME/android-sdk
export JAVA_HOME=$HOME/jdk21
flutter build apk --release --target-platform android-arm64,android-x64
```

产物：`build/app/outputs/flutter-apk/app-release.apk`（通用包，arm64 真机 + x86_64 模拟器都能装）

## 发布新版本（App 内更新走 GitHub Releases）

1. 改 `pubspec.yaml` 的 `version`（例如 `1.1.1+3`）
2. 构建 APK
3. 在 GitHub 创建 Release，tag 用 `v1.1.1`，把 APK 作为 asset 上传（文件名以 `.apk` 结尾）
4. App「关于 → 检查更新」会读取 `https://api.github.com/repos/JimWang-sg/remote-control/releases/latest`，比较 tag 与当前版本，下载 asset 并安装

## 仓库

https://github.com/JimWang-sg/remote-control
