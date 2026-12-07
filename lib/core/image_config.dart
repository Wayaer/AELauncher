// 每个镜像自己的设置：显示名、CPU / 内存配额、麦克风与开发者模式。
//
// 这些项以前是全局的，但多开时每个镜像应当互不影响，所以按镜像目录的规范路径
// 存一份到 <support>/images.json。镜像被删除时对应条目一起移除。
//
// 没写过配置的镜像沿用全局设置里的当前值作为初始值，旧版本用户的选择不会丢。

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'package:aelauncher/core/host/config.dart';
import 'package:aelauncher/core/host/paths.dart';
import 'package:aelauncher/core/settings.dart';
import 'package:aelauncher/core/vm/android_image.dart';

class ImageConfig {
  ImageConfig({
    this.name,
    required this.cpuCount,
    required this.memoryMB,
    required this.microphone,
    required this.developerMode,
    this.spoofDevice = true,
  });

  /// 用户改过的名字；为空时界面继续用镜像自身的 displayName。
  String? name;

  int cpuCount;
  int memoryMB;
  bool microphone;
  bool developerMode;

  /// 启动时把设备信息伪装成小米 17；只对 AOSP / Google APIs 这类可调试镜像生效。
  bool spoofDevice;

  /// 首次打开某个镜像时的初始值：沿用全局设置，保持与旧版本一致。
  factory ImageConfig.defaults() {
    final settings = AELauncherSettings.instance;
    return ImageConfig(
      cpuCount: settings.cpuCount,
      memoryMB: settings.memoryMB,
      microphone: settings.microphone,
      developerMode: settings.developerMode,
    );
  }

  factory ImageConfig.fromJson(Map<String, dynamic> json) {
    final fallback = ImageConfig.defaults();
    final name = (json['name'] as String?)?.trim();
    return ImageConfig(
      name: name == null || name.isEmpty ? null : name,
      cpuCount: (json['cpuCount'] as num?)?.toInt() ?? fallback.cpuCount,
      memoryMB: (json['memoryMB'] as num?)?.toInt() ?? fallback.memoryMB,
      microphone: json['microphone'] as bool? ?? fallback.microphone,
      developerMode: json['developerMode'] as bool? ?? fallback.developerMode,
      spoofDevice: json['spoofDevice'] as bool? ?? true,
    );
  }

  Map<String, dynamic> toJson() => {
        if (name != null) 'name': name,
        'cpuCount': cpuCount,
        'memoryMB': memoryMB,
        'microphone': microphone,
        'developerMode': developerMode,
        'spoofDevice': spoofDevice,
      };
}

class ImageConfigStore extends ChangeNotifier {
  ImageConfigStore._();

  static final ImageConfigStore instance = ImageConfigStore._();

  final Map<String, ImageConfig> _configs = {};
  bool _loaded = false;

  File get _file => File(p.join(AELauncherPaths.support.path, 'images.json'));

  /// 读取 images.json；缺失的字段按默认值补，旧版本没有这个文件时就是空表。
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      if (_file.existsSync()) {
        final json = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
        final images = json['images'];
        if (images is Map<String, dynamic>) {
          for (final entry in images.entries) {
            final value = entry.value;
            if (value is Map<String, dynamic>) {
              _configs[_normalize(entry.key)] = ImageConfig.fromJson(value);
            }
          }
        }
      }
    } catch (_) {}
    notifyListeners();
  }

  /// 取某个镜像的配置；没有就按全局默认值建一份（不落盘，改到才会写）。
  ImageConfig of(AndroidImage image) => _configs.putIfAbsent(_key(image), ImageConfig.defaults);

  /// 列表里显示的名字：用户改过就用改过的，否则退回镜像自带的展示名。
  String labelFor(AndroidImage image) {
    final name = of(image).name?.trim();
    if (name == null || name.isEmpty) return image.displayName;
    return name;
  }

  void update(AndroidImage image, void Function(ImageConfig config) change) {
    change(of(image));
    _save();
    notifyListeners();
  }

  /// 镜像被删除后清掉它的配置，避免同一个目录重新导入时带着旧名字。
  void forget(AndroidImage image) {
    if (_configs.remove(_key(image)) != null) {
      _save();
      notifyListeners();
    }
  }

  String _key(AndroidImage image) => _normalize(image.directory.path);

  /// macOS / Windows 的文件系统不区分大小写，同一个镜像目录可能以不同大小写
  /// 出现在环境变量与默认路径里；统一成小写才能命中和删除同一份配置。
  String _normalize(String path) {
    final canonical = p.canonicalize(path);
    return AppConfig.isMacOS || AppConfig.isWindows ? canonical.toLowerCase() : canonical;
  }

  Future<void> _save() async {
    try {
      await _file.writeAsString(
        jsonEncode({
          'images': {
            for (final entry in _configs.entries) entry.key: entry.value.toJson(),
          },
        }),
        flush: true,
      );
    } catch (_) {}
  }
}
