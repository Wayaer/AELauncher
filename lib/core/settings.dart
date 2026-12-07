// 设置项（系统、资源、应用、隐私、文件、存储、高级）。
//
// 统一存成 support 目录下的 settings.json，让 macOS 与 Windows 共享同一套代码。
// 登录项注册不在这里，而是交给原生宿主（HostBridge.setAutostart）。
//
// 持久化路径：<support>/settings.json，support 由 AELauncherPaths 决定
// （macOS 为 ~/Library/Application Support/AELauncher/）。

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'package:aelauncher/core/host/paths.dart';

class AELauncherSettings extends ChangeNotifier {
  AELauncherSettings._();

  static final AELauncherSettings instance = AELauncherSettings._();

  File get _file => File('${AELauncherPaths.support.path}/settings.json');

  int memoryMB = defaultMemoryMB;
  int cpuCount = defaultCPUCount;
  bool developerMode = true;
  bool microphone = false;
  bool notifications = true;
  bool startAtLogin = false;

  /// 'system'、'en' 或 'zh'；默认中文。
  String language = 'zh';

  // 只加载一次：重复调用直接返回，避免用磁盘内容覆盖用户刚改的值。
  bool _loaded = false;

  /// 读取 settings.json；字段缺失时保留字段默认值，所以旧版本配置文件也能用。
  /// 已删除的字段（resources、idleMinutes、controllers、autoCleanup、
  /// performanceMode）留在旧文件里不会报错，读的时候直接忽略。
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      if (_file.existsSync()) {
        final json = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
        memoryMB = (json['memoryMB'] as num?)?.toInt() ?? memoryMB;
        cpuCount = (json['cpuCount'] as num?)?.toInt() ?? cpuCount;
        developerMode = json['developerMode'] as bool? ?? developerMode;
        microphone = json['microphone'] as bool? ?? microphone;
        notifications = json['notifications'] as bool? ?? notifications;
        startAtLogin = json['startAtLogin'] as bool? ?? startAtLogin;
        language = json['language'] as String? ?? language;
      }
    } catch (_) {}
    notifyListeners();
  }

  Future<void> _save() async {
    try {
      await _file.writeAsString(jsonEncode({
        'memoryMB': memoryMB,
        'cpuCount': cpuCount,
        'developerMode': developerMode,
        'microphone': microphone,
        'notifications': notifications,
        'startAtLogin': startAtLogin,
        'language': language,
      }), flush: true);
    } catch (_) {}
  }

  /// 改完立即落盘并通知界面，避免每个 setter 都自己调 _save + notifyListeners。
  void update(void Function() change) {
    change();
    _save();
    notifyListeners();
  }

  static int get defaultCPUCount => min(Platform.numberOfProcessors, 6);

  static int get defaultMemoryMB {
    // Dart 的 Platform 不暴露物理内存大小，这里给一个保守默认值。
    return 4096;
  }

  List<int> get memoryChoices => const [2048, 3072, 4096, 6144, 8192, 12288];
  List<int> get cpuChoices => List<int>.generate(max(Platform.numberOfProcessors, 1), (index) => index + 1);
}
