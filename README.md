# AELauncher for Mac and Windows

一个 Flutter 桌面应用：用 Google 官方的 Android Emulator 在虚拟机里跑 Android，
通过 ADB 管理里面的应用，让 Android 应用像普通桌面应用一样与 macOS / Windows 并排使用。
macOS 与 Windows 共用同一份 Dart 代码。

整个应用只有一个小窗口，做成 iPhone X 的尺寸（375 × 812 逻辑像素），并且**按这个比例
整体缩放**：最大 1×（375 × 812），最小一半（187.5 × 406），拖任意一条边都会锁住宽高比。
首页列镜像，点进镜像配置页调资源与高级选项，再往里是应用、隐私、文件、储存四个子页。
应用常驻菜单栏（macOS）或系统托盘（Windows），关闭窗口不退出。

本仓库就是完整工程——Dart 代码、各平台原生宿主、Android bridge 应用、打包脚本
与图标全在里面，不依赖仓库之外的任何东西。

## 环境要求

- Flutter 3.50（Dart 3.14），需要 macOS 或 Windows 桌面支持
- Apple 芯片上的 macOS 15 及以上；或启用了 Windows Hypervisor Platform 的
  Windows 10/11 x86_64
- 一份 Android 系统镜像：优先用本机 Android SDK 里的 `system-images/android-*/<tag>/<abi>`
  （应用直接引用，不复制、不占额外空间），也可以导入 `aelauncher-android-*.zip`
  或已解压的镜像目录
- 打包用：Android SDK 里的 `emulator`（由 `macos/scripts/fetch-emulator.sh`
  从本机 SDK 复制到 `build/payload/emulator`）

## 运行

```bash
flutter pub get
flutter run -d macos          # 或：flutter run -d windows
```

首次启动的引导页可以「使用 SDK 镜像」（直接列出本机 SDK 里的镜像）、选择镜像 zip /
目录，或点「下载 Android」（走 GitHub Releases；仓库里没有对应资源时会提示改用镜像 zip）。

## 界面

窗口是 iPhone X 的尺寸（375 × 812 逻辑像素），并且**只能等比例缩放**：最大就是这个
1× 尺寸，最小一半（约 188 × 406），拖动任意一条边都不会拉成别的比例。基准尺寸写在
`windows/runner/main.cpp` 与 `macos/Runner/MainFlutterWindow.swift`，**改基准仍要重新构建，
热重载/热重启不生效**；缩放本身是实时的，缩到一半时所有页面也保证不溢出。层级只有三层：

1. **首页**（`lib/ui/home_page.dart`）：镜像卡片列表。卡片第一行是名称、状态和
   启动/关闭按钮；第二行镜像路径独占整宽、最多两行；右下角是紧凑的「配置」按钮和删除
   （只有导入的镜像能删，SDK 引用镜像没有删除）。右上角进全局设置，另一个按钮导入镜像。
   一个镜像都没有时整页换成首次引导（`lib/ui/setup_view.dart`）。
2. **镜像配置页**（`lib/ui/image_config_page.dart`）：镜像名称、状态、镜像路径；
   然后是内联的「资源上限」（处理器核心 / 内存）；再往下是应用 / 隐私 / 文件 / 储存
   四个二级页入口；最后是内联的「高级」（开发者模式、ADB 地址、日志、重置）。
3. **二级页与全局设置**：全局设置（`lib/ui/settings_window.dart`）只有始终就绪、语言、通知与
   关于（图标、名称、版本、设备信息）；应用 / 隐私 / 文件 / 储存这些二级页本身只返回内容，
   路由处统一套 `PushedPage`（`lib/ui/widgets.dart`）——它提供 `Scaffold`
   （即 `Material` 祖先，`InkWell` 才不会断言失败）和左上角的返回箭头。

窗口内没有侧边栏、没有搜索框，所有操作都靠"推入 / 返回"完成。

## 构建

```bash
# macOS：一条命令产出可直接运行的 app（内置 emulator、编译 NoDockIcon、签名）
flutter build macos --release

# Windows
flutter build windows --release
```

macOS 的 Runner 目标带一个 `Bundle Runtime` 构建阶段，`flutter build macos`
（含 `flutter run -d macos` 的 Debug 构建）结束时会自动调用
`macos/scripts/bundle-runtime.sh`：把 `build/payload/emulator` 复制进应用的
`Contents/Resources/emulator-runtime`，把 `macos/Runner/NoDockIcon.m` 编译成
`Contents/Resources/NoDockIcon.dylib`，复制 `assets/bridge.apk`，再对随包分发的
emulator 重新做 ad-hoc 签名（去掉 hardened runtime，让窗口辅助 dylib 能被注入），
最后交给 Xcode 用 `AELauncher.entitlements` 签整个 app。无需再手动执行脚本；该脚本
也支持独立运行（`./macos/scripts/bundle-runtime.sh [path/to/aelauncher.app]`）。

emulator 运行时本身由 `macos/scripts/fetch-emulator.sh` 一次性复制到
`build/payload/emulator`。这个目录缺失时，Release 构建会直接报错提示先跑它，
Debug 构建则允许回退到本机 Android SDK 里的 emulator 方便开发。

### 图形加速

emulator 用 `-gpu host` 启动：guest 的 OpenGL / Vulkan 调用经 gfxstream 转发到
宿主 GPU，而不是在 guest 里用 SwiftShader 软件渲染。系统镜像自带 gfxstream 的
GPU 驱动，这也是流畅度的来源。

## 目录结构

```text
lib/
  core/          状态机与编排（controller、settings、status）
    adb/         ADB 连接、密钥与文件同步
    device/      通过 ADB 操作 Android：初始化、装包、通知、权限、清理
    vm/          emulator 画像、AVD 生成、镜像、下载与解压
    app/         Android 应用模型与目录
    host/        本机路径与配置
  host/          dart:ffi 客户端（两个平台共用同一套 C ABI）
  ui/            手机形状的窗口：首页、镜像配置页、二级页、引导页、组件与主题
  l10n/          文案 key 与各语言词表
  main.dart      MaterialApp：主题、语言、本地化委托
bridge/          Android bridge 应用（内容提供者 + 通知转发）
  build.sh       用 SDK 命令行工具生成 assets/bridge.apk
scripts/
  package-image.sh  把系统镜像目录打成可发布到 Releases 的 zip
macos/
  Runner/        Swift 宿主：HostBridge 负责方法分发并导出 C ABI，
                 VirtualMachine 管 emulator 进程，Tray／Notifications／Autostart／
                 FileActions 提供系统集成，MainFlutterWindow 管窗口与 Dock 行为，
                 AppDelegate 处理 URL 与文件打开
  scripts/
    bundle-runtime.sh   把 emulator、NoDockIcon、bridge.apk 装进 .app 并签名
                        （由 Xcode 的 Bundle Runtime 构建阶段自动调用）
    fetch-emulator.sh   从本机 Android SDK 复制 emulator 到 build/payload/emulator
windows/runner/  Flutter C++ 脚手架，仅保留窗口行为钩子（无业务代码）
windows/host/    Rust 宿主（Win32）：进程、托盘、气泡通知、注册表、对话框
assets/          bridge.apk、app_icon.png（应用内使用）与 app_icon.icns
docs/            架构与开发指南、Windows 实现说明
test/            l10n、首页布局、设置页与镜像列表的冒烟测试，以及真启动 Android 的 boot 测试
```

## 多语言

所有用户可见文案都走 `lib/l10n/l10n.dart`，代码里只出现符号化的 key：

```dart
tr('start_android')                  // 查当前语言词表
trf('installed_apps', [count])       // 同上，带 %@ 参数
```

key 到文案的映射放在 `lib/l10n/strings_en.dart` 与 `lib/l10n/strings_zh.dart`。
默认语言是简体中文，可在「设置 → 语言」里切到 English 或跟随系统。
新增一门语言只需三步：加一份 `strings_xx.dart`、在 `l10n.dart` 的
`catalogues` 里注册、把 `Locale('xx')` 加进 `supportedLocales`。
菜单与通知文案由 Dart 侧本地化后再交给原生宿主，因此托盘文字与界面语言一致。

## Android bridge 应用

`assets/bridge.apk` 是预编译产物。需要重新构建时（要求 `ANDROID_HOME` 里有
platform、build-tools 以及 JDK 17+）：

```bash
./bridge/build.sh
```

## 镜像发布

系统镜像不进 git（单个文件超过 GitHub 的 100MB 上限）。先打好 zip：

```bash
./scripts/package-image.sh <system-images/.../arm64-v8a> 15
```

再把产物 `aelauncher-android-15-<date>.zip` 上传到 GitHub Releases；应用启动时按
`AppConfig.imageAssetPrefix` 在该仓库的 Releases 里找最新镜像。

发布仓库（`Wayaer/AELauncher`）目前没有可下载的镜像资源，引导页的「下载 Android」
会提示改用镜像 zip；日常开发和验证直接用本机 SDK 的 `system-images` 即可。

## 文档

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)：项目能力、双端实现原理、宿主契约、关键流程、如何扩展与验证。
- [docs/FLUTTER_WINDOWS.md](docs/FLUTTER_WINDOWS.md)：Windows 端的落地细节与待办。

## 许可证

GNU General Public License v3 或更高版本，见 [LICENSE](LICENSE)。
