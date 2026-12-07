# Windows 端实现说明

macOS 与 Windows 共用同一份 Dart 代码和同一套 `HostBridge` C ABI 契约，差异只体现在
原生实现与打包方式上。Windows 不再走"另建 x86_64 QEMU 镜像"的老路，而是和 macOS
一样使用 Google 官方 Android Emulator（arm64 镜像在 Windows on ARM 上原生跑，
x86_64 机器则使用 x86_64 镜像），图形同样走 `-gpu host`。

## 1. 分层

| 层 | 位置 | 职责 |
|---|---|---|
| Dart 业务层 | `lib/` | 状态机、每个镜像一个会话（AVD / 端口 / 日志目录）、ADB、emulator 命令行、镜像下载/解压、UI、本地化 |
| FFI 客户端 | `lib/host/ffi_host.dart` | 通过 `dart:ffi` 调用 `aelauncher_host.dll`，与 macOS 使用同一组符号 |
| Rust 宿主 | `windows/host/` | 进程、托盘、气泡通知、注册表（自启动）、文件对话框、窗口行为 |
| C++ 脚手架 | `windows/runner/` | Flutter 模板级窗口钩子，不含业务逻辑 |

原生侧不拼 emulator 参数、不写用户可见文案、不保存业务状态；这些都留在 Dart。

## 2. 窗口与交互

界面只有一个小窗口，形状与 iPhone X 一致，**只能等比例缩放**：1× 是 375 × 812 逻辑像素
（也是上限），最小一半（约 188 × 406）。范围与比例都在原生层锁死：

* 基准尺寸在 `windows/runner/main.cpp` 里 `Win32Window::Size size(375, 812)`；`Create()`
  会把它换算成物理像素，屏幕装不下时先按比例压进可用区域，压过之后的大小就是 1×。
* `windows/runner/win32_window.cpp` 的 `kWindowStyle` 带 `WS_THICKFRAME`（可以拖边框），
  不带 `WS_MAXIMIZEBOX`（最大就是 1×，再放大没有意义）。
* `WM_GETMINMAXINFO` 把最小/最大跟踪尺寸定在"客户区 1/2"与"客户区 1×"对应的外框尺寸上，
  拖边框、双击标题栏、Win+↑ 都跳不出这个范围。
* `WM_SIZING` 按基准宽高比修正拖拽中的矩形：拖上下边时高度是主动量，拖左右边和四角时
  用宽度推高度，最后夹在 [1/2, 1×]。
* `WM_DPICHANGED` 换显示器后按新 DPI 重算 1× 的物理尺寸，并保持用户当前的缩放比例。

这些都是原生代码，**改基准尺寸必须重新构建并重启 `flutter run -d windows`**；缩放本身
是实时的，不需要热重载。

交互上只有三层、靠"推入 / 返回"导航（详见 `docs/ARCHITECTURE.md` 的 1.1 节）：

```text
首页（镜像卡片） → 镜像配置页（名称/路径/资源/高级 + 二级页入口）
                 → 全局设置（语言 / 通知 / 关于）
```

缩到一半时（约 188 × 406）界面也必须排得下：卡片按钮、镜像路径、应用列表的行内操作都按
紧凑尺寸写过，`test/home_layout_test.dart` 与 `test/settings_pages_test.dart` 各有一个
半尺寸用例盯着。

关闭按钮不等于退出：`windows/runner/flutter_window.cpp` 把 `WM_CLOSE` 转成 `SW_HIDE`，
窗口与托盘一起留着，Android 继续跑；真正的退出走托盘"退出"（`app.quit` → `WM_APP+100`）。

## 3. 运行前提

1. **WHPX**：Windows 功能里启用"Windows 虚拟机监控程序平台"。emulator 通过
   `-accel whpx`（或 emulator 自动探测）使用它。
2. **Android emulator**：安装 Android SDK 的 `emulator` 组件。发布包需要把它放到 exe 同级的
   `Helpers/emulator/`（CMake 不负责复制，见第 6 节）；开发期也允许直接用本机 SDK 里的那份。
3. **系统镜像**：x86_64 架构。可以直接引用本机 SDK 里已装好的
   `system-images/android-*/<tag>/x86_64`（`AndroidImage.fromSdk()` 会扫
   `%LOCALAPPDATA%\Android\Sdk`，不复制、不占额外空间），也可以导入
   `aelauncher-android-*.zip`（解压后是包含 `system.img`、`vendor.img`、`kernel-ranchu`、
   `ramdisk.img` 的目录）。

## 4. 进程与 AVD

* Dart 侧 `VmProfile.prepareAvd()` 生成 AVD 配置，`launchArguments()` 生成命令行；
  原生通过 `CreateProcessW` 启动，命令行与 AVD 路径都由 Dart 传入。
* 环境变量（`ANDROID_AVD_HOME`、`ANDROID_EMULATOR_HOME`、`ANDROID_SDK_ROOT`）
  由 Dart 的 `VmProfile.launchEnvironment()` 提供，Windows 额外设置
  `ANDROID_EMULATOR_USE_SYSTEM_LIBS=1`。
* 日志写到 `<support>/vm/<slug>/aelauncher.log`。每个镜像一个会话目录（AVD 名
  `aelauncher-<slug>`、`vm/<slug>/` 存 userdata/cache/qemu.pid/日志），多开的镜像互不干扰。

## 5. 已知缺口

| 缺口 | 建议落点 |
|---|---|
| Job Object（应用被强杀时带走 emulator） | `windows/host/src/vm.rs`：`AssignProcessToJobObject` + `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE` |
| 可点击 Toast（替换托盘气泡通知） | `windows/host/src/tray.rs` 或新增 `toast.rs`，需要 AUMID + WinRT |
| `aelauncher://` 协议与文件关联 | 安装器写注册表 + runner 启动参数解析，事件名复用 `links.uriOpened` / `files.opened` |
| 托盘四套图标 | `windows/host/src/tray.rs` 按 `iconStyle` 选 `HICON` |
| emulator 窗口标题/无 Dock 图标 | Windows 没有 dylib 注入等价物；emulator 在 Windows 上自行管理窗口，需接受原生行为 |

## 6. 打包

```bash
flutter run -d windows            # 开发调试（Debug）
flutter build windows --release
```

产物为 `build/windows/x64/runner/Release/aelauncher.exe`。发布前确认：

1. `aelauncher_host.dll` 与 exe 同目录（CMake 的 cargo 自定义目标负责生成与拷贝）；
2. `Helpers/emulator/` 已随包分发。注意 Windows 的 `windows/CMakeLists.txt` **不会**自动复制
   emulator（macOS 由 `bundle-runtime.sh` 完成），需要手工把 SDK 里的 emulator 目录放到
   exe 同级的 `Helpers/emulator/`；不复制也能跑，此时 `VmProfile.emulatorHome()` 会回退到
   `ANDROID_HOME` / `ANDROID_SDK_ROOT` 指向的本机 SDK；
3. `bridge.apk` 在 `data/flutter_assets/assets/` 下（Flutter 会自动打包资产）。
