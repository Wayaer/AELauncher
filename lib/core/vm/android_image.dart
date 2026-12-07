// Android 系统镜像（Google 官方 emulator 格式）。
//
// 一个镜像就是一个目录，里面至少要有：
//
//   system.img      系统分区
//   vendor.img      虚拟硬件 HAL（含 gfxstream 的 GPU 驱动）
//   kernel-ranchu   内核（老镜像可能叫 kernel-qemu 或 kernel）
//   ramdisk.img     引导 ramdisk
//
// emulator 通过 AVD 的 config.ini 把 image.sysdir.1 指到这个目录，不再需要
// qcow2 覆盖层或 UEFI 变量文件；“恢复出厂”只要删掉运行时数据目录。
//
//   rom/current.json        当前安装的是哪个镜像
//   rom/<name>/...          镜像目录本体（只读使用）
//   vm/...                  emulator 的 userdata / cache（可写，可随时清空）

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:aelauncher/l10n/l10n.dart';
import 'package:aelauncher/core/host/config.dart';
import 'package:aelauncher/core/host/paths.dart';
import 'package:aelauncher/core/vm/zip_extractor.dart';

/// 镜像校验结果。只有 Android SDK 官方系统镜像（带 source.properties、ABI 与
/// 本机一致、启动文件齐全）才会被接纳，避免把一个随便的目录当成镜像装进去。
class ImageInspection {
  const ImageInspection._({
    this.apiLevel,
    this.tagId,
    this.abi,
    this.errorKey,
  });

  final int? apiLevel;
  final String? tagId;
  final String? abi;

  /// 校验失败时的 l10n key；为 null 表示可用。
  final String? errorKey;

  bool get ok => errorKey == null;

  static ImageInspection valid({
    required int apiLevel,
    required String tagId,
    required String abi,
  }) =>
      ImageInspection._(apiLevel: apiLevel, tagId: tagId, abi: abi);

  static ImageInspection invalid(String key) => ImageInspection._(errorKey: key);
}

class AndroidImage {
  AndroidImage({required this.name, required this.directory, required this.installed});

  final String name;
  final Directory directory;
  final DateTime installed;

  /// 交给 AVD 的 image.sysdir.1。
  Directory get systemDir => directory;

  /// 目录名形如 `aelauncher-android-15-20260101`，解析成更友好的展示名；
  /// 不符合约定就原样返回目录名。
  String get displayName {
    final parts = name.split('-');
    if (parts.length >= 3 && parts[0] == 'aelauncher') {
      final date = parts.last;
      if (date.length == 8) {
        return 'Android ${parts[2]} (${date.substring(0, 4)}-${date.substring(4, 6)}-${date.substring(6, 8)})';
      }
      return 'Android ${parts[2]}';
    }
    // SDK 镜像目录名形如 android-37.0-google_apis_playstore-x86_64。
    if (parts.length >= 2 && parts[0] == 'android') {
      final version = parts[1].split('.').first;
      return 'Android $version (${parts.sublist(2).join('-')})';
    }
    return name;
  }

  /// 校验一个目录是否是 Android SDK 支持、且能在本机 emulator 上启动的系统镜像。
  ///
  /// 「SDK 内部支持的镜像」这里具体化为三条：
  ///   1. 必须带 Android SDK 的 `source.properties`，并写明 API level / ABI / tag；
  ///   2. ABI 必须与本机架构一致（x86_64 / arm64-v8a），这是 emulator 的硬要求；
  ///   3. 系统分区与启动关键文件齐全（见 [_bootCriticalFiles]）。
  /// 返回 [ImageInspection]，失败时 [ImageInspection.errorKey] 是可直接交给 tr 的文案 key。
  static ImageInspection inspect(Directory directory) {
    if (!directory.existsSync()) return ImageInspection.invalid('image_folder_is_missing');
    if (!File(p.join(directory.path, 'source.properties')).existsSync()) {
      return ImageInspection.invalid('not_an_android_sdk_system_image');
    }
    if (!_isCompleteImage(directory)) {
      return ImageInspection.invalid('this_file_doesn_t_contain_a_aelauncher_virtual');
    }
    final missing = _bootCriticalFiles.firstWhere(
      (file) => !File(p.join(directory.path, file)).existsSync(),
      orElse: () => '',
    );
    if (missing.isNotEmpty || !_hasDataPartitionSource(directory)) {
      return ImageInspection.invalid('this_image_is_missing_files_needed_to_boot_download_it_again');
    }

    var apiLevel = 0;
    var abi = '';
    var tagId = 'default';
    try {
      for (final line in File(p.join(directory.path, 'source.properties')).readAsLinesSync()) {
        final text = line.trim();
        final separator = text.indexOf('=');
        if (separator <= 0) continue;
        final key = text.substring(0, separator).trim();
        final value = text.substring(separator + 1).trim();
        switch (key) {
          case 'AndroidVersion.ApiLevel':
            apiLevel = int.tryParse(value.split('.').first) ?? 0;
          case 'SystemImage.Abi':
            abi = value;
          case 'SystemImage.TagId':
            tagId = value;
          case 'Pkg.Path':
            // 老包的 source.properties 只写 Pkg.Path=system-images;android-35;google_apis;x86_64
            final parts = value.split(';');
            if (parts.length >= 4) {
              apiLevel = int.tryParse(parts[1].replaceAll('android-', '').split('.').first) ?? apiLevel;
              tagId = parts[2];
              abi = parts[3];
            }
        }
      }
    } catch (_) {
      return ImageInspection.invalid('image_metadata_could_not_be_read');
    }

    if (apiLevel <= 0) return ImageInspection.invalid('image_metadata_missing_api_level');
    if (abi.isEmpty) return ImageInspection.invalid('image_metadata_missing_abi');
    final expectedAbi = AppConfig.hostImageArch == 'arm64' ? 'arm64-v8a' : 'x86_64';
    if (abi != expectedAbi) {
      return ImageInspection.invalid('image_abi_doesn_t_match_this_computer');
    }
    return ImageInspection.valid(apiLevel: apiLevel, tagId: tagId, abi: abi);
  }

  /// 遍历本机 Android SDK 里已经装好的系统镜像。
  ///
  /// SDK 的目录结构是 `<sdk>/system-images/<android-XX>/<tag>/<abi>/`，
  /// 最里面那层就是 emulator 需要的 `image.sysdir.1`。这里直接引用原目录，
  /// 不复制几 GB 的文件，也不要求用户先下载应用自己的镜像包。
  ///
  /// 只返回与当前主机架构一致、且文件齐全的镜像；按 API level 从高到低排，
  /// 让新装的版本优先。tag 带 playstore / google_apis 的排在纯 AOSP 前面。
  /// 可能存放 Android SDK 的根目录：[fromSdk] 从这里扫描镜像，删除 SDK 镜像时
  /// 也用它确认目标确实位于某个 SDK 的 system-images 下，避免误删其他目录。
  static List<String> _sdkRoots() {
    final env = Platform.environment;
    return <String>{
      if (env['ANDROID_HOME'] != null && env['ANDROID_HOME']!.isNotEmpty) env['ANDROID_HOME']!,
      if (env['ANDROID_SDK_ROOT'] != null && env['ANDROID_SDK_ROOT']!.isNotEmpty) env['ANDROID_SDK_ROOT']!,
      if (AppConfig.isWindows && env['LOCALAPPDATA'] != null)
        p.join(env['LOCALAPPDATA']!, 'Android', 'Sdk'),
      if (AppConfig.isMacOS && env['HOME'] != null)
        p.join(env['HOME']!, 'Library', 'Android', 'Sdk'),
    }.toList();
  }

  static List<AndroidImage> fromSdk() {
    final roots = _sdkRoots();

    final found = <AndroidImage>[];
    for (final root in roots) {
      final images = Directory(p.join(root, 'system-images'));
      if (!images.existsSync()) continue;
      List<FileSystemEntity> platforms;
      try {
        platforms = images.listSync();
      } catch (_) {
        continue;
      }
      for (final platform in platforms.whereType<Directory>()) {
        final platformName = p.basename(platform.path);
        if (!platformName.startsWith('android-')) continue;
        List<FileSystemEntity> tags;
        try {
          tags = platform.listSync();
        } catch (_) {
          continue;
        }
        for (final tag in tags.whereType<Directory>()) {
          List<FileSystemEntity> abis;
          try {
            abis = tag.listSync();
          } catch (_) {
            continue;
          }
          for (final abi in abis.whereType<Directory>()) {
            final abiName = p.basename(abi.path);
            // 只接与本机架构一致的镜像：x86_64 主机跑 x86_64，arm64 主机跑 arm64-v8a。
            if (abiName != AppConfig.hostImageArch &&
                !(AppConfig.hostImageArch == 'arm64' && abiName == 'arm64-v8a')) {
              continue;
            }
            // 和导入走同一套 SDK 镜像校验，保证列举出来的都能真正启动。
            if (!inspect(abi).ok) continue;
            found.add(AndroidImage(
              name: '$platformName-${p.basename(tag.path)}-$abiName',
              directory: abi,
              installed: abi.statSync().modified,
            ));
          }
        }
      }
    }

    found.sort((a, b) {
      final versionCompare = _sdkVersion(b.name).compareTo(_sdkVersion(a.name));
      if (versionCompare != 0) return versionCompare;
      final tagA = a.name.contains('google') ? 1 : 0;
      final tagB = b.name.contains('google') ? 1 : 0;
      return tagB.compareTo(tagA);
    });
    return found;
  }

  /// 从 `android-37.0-...` 里取出可用于排序的版本号。
  static double _sdkVersion(String name) =>
      double.tryParse(name.split('-').skip(1).first.split('.').first) ?? 0;

  static File get _manifest => File(p.join(AELauncherPaths.rom.path, 'current.json'));

  /// 首次启动必需、但旧打包脚本会漏掉的文件：metadata 分区密钥和动态分区特性开关。
  static const List<String> _bootCriticalFiles = [
    'encryptionkey.img',
    'advancedFeatures.ini',
  ];

  /// 数据分区的初始化来源：新镜像给 `data/empty_data_disk` 表示从空分区开始，
  /// 老镜像（如 android-34）给的是预置的 `userdata.img`。两种都完整，缺一才是有问题。
  static bool _hasDataPartitionSource(Directory dir) {
    return File(p.join(dir.path, 'data', 'empty_data_disk')).existsSync() ||
        File(p.join(dir.path, 'userdata.img')).existsSync();
  }

  /// 已经导入到应用数据目录（rom/）里的镜像。SDK 里的镜像不在这里，它们由 [fromSdk] 列出。
  static List<AndroidImage> installedImages() {
    final result = <AndroidImage>[];
    try {
      for (final entity in AELauncherPaths.rom.listSync()) {
        if (entity is! Directory) continue;
        final name = p.basename(entity.path);
        if (name == 'current.json' || name.startsWith('.staging-')) continue;
        if (!_isCompleteImage(entity)) continue;
        result.add(AndroidImage(
          name: name,
          directory: entity,
          installed: entity.statSync().modified,
        ));
      }
    } catch (_) {}
    result.sort((a, b) => b.installed.compareTo(a.installed));
    return result;
  }

  /// 删除一个镜像目录：应用导入的镜像（rom/ 下）或 Android SDK 里的系统镜像。
  /// 只删镜像自己的那层目录，并且先确认路径确实位于这两类受管目录内。
  static Future<void> delete(AndroidImage image) async {
    final path = image.directory.path;
    final managed = p.isWithin(AELauncherPaths.rom.path, path) ||
        _sdkRoots().any((root) => p.isWithin(p.join(root, 'system-images'), path));
    if (!managed) return;
    try {
      await image.directory.delete(recursive: true);
    } catch (_) {}
  }

  static AndroidImage? current() {
    try {
      if (!_manifest.existsSync()) return null;
      final json = jsonDecode(_manifest.readAsStringSync()) as Map<String, dynamic>;
      final image = AndroidImage.fromJson(json);
      if (!image.directory.existsSync()) return null;
      return image;
    } catch (_) {
      return null;
    }
  }

  factory AndroidImage.fromJson(Map<String, dynamic> json) {
    final rawInstalled = json['installed'];
    DateTime installed;
    if (rawInstalled is num) {
      // JSONEncoder 会把 Date 写成“自 2001-01-01 起的秒数”（978307200 是它与 Unix 纪元的差）。
      installed = DateTime.fromMillisecondsSinceEpoch(((rawInstalled + 978307200) * 1000).round(), isUtc: true);
    } else {
      installed = DateTime.tryParse(rawInstalled as String? ?? '') ?? DateTime.now();
    }
    return AndroidImage(
      name: json['name'] as String? ?? '',
      directory: Directory(json['directory'] as String? ?? ''),
      installed: installed,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'directory': directory.path,
        'installed': installed.millisecondsSinceEpoch / 1000 - 978307200,
      };

  void makeCurrent() {
    _manifest.writeAsStringSync(jsonEncode(toJson()), flush: true);
  }

  /// 抹掉 Android 存下来的一切（应用、数据、设置），只保留镜像本体。
  ///
  /// userdata 不在 vm/ 里：emulator 把 userdata-qemu.img、cache.img 这些运行时
  /// 镜像放在 AVD 目录下，重装镜像后必须一起清掉。留下的旧 userdata 如果没被
  /// 正常格式化，开机就会卡在挂载 /data，表现是一直"启动中"直到超时。
  /// AVD 的 ini / config.ini 每次启动都会重写，删掉也能重新生成。
  static void resetRuntime() {
    _clearDirectory(AELauncherPaths.vm);
    _clearDirectory(AELauncherPaths.avd);
  }

  static void _clearDirectory(Directory directory) {
    try {
      for (final entity in directory.listSync()) {
        try {
          entity.deleteSync(recursive: true);
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// 彻底删除已安装的镜像，让应用回到“还没有镜像”的初始状态。
  static Future<void> deleteInstalled() async {
    resetRuntime();
    try {
      for (final entity in AELauncherPaths.rom.listSync()) {
        try {
          await entity.delete(recursive: true);
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// 从 zip 安装：先解压到 `rom/.staging-<时间戳>`，找到含 system.img 的目录后
  /// 整体搬到 `rom/<name>/`，中途失败不会留下半套镜像。
  static Future<AndroidImage> install(File source, {void Function(double)? progress}) async {
    if (!source.existsSync()) throw const FileSystemException('The image file is missing.');
    var name = p.basename(source.path);
    if (name.toLowerCase().endsWith('.zip')) name = name.substring(0, name.length - 4);

    final staging = await _staging();
    try {
      await ZipExtractor.extract(source, staging, progress: progress);
      return await _installStaged(staging, name);
    } finally {
      await _removeStaging(staging);
    }
  }

  static Future<AndroidImage> installDirectory(Directory source, {void Function(double)? progress}) async {
    if (!source.existsSync()) throw const FileSystemException('The image folder is missing.');
    final staging = await _staging();
    try {
      await _copyDirectory(source, staging, progress: progress);
      return await _installStaged(staging, p.basename(source.path));
    } finally {
      await _removeStaging(staging);
    }
  }

  static Future<Directory> _staging() async {
    final staging = Directory(p.join(AELauncherPaths.rom.path, '.staging-${DateTime.now().microsecondsSinceEpoch}'));
    await staging.create(recursive: true);
    return staging;
  }

  static Future<void> _removeStaging(Directory staging) async {
    try {
      await staging.delete(recursive: true);
    } catch (_) {}
  }

  static Future<void> _copyDirectory(Directory source, Directory destination,
      {void Function(double)? progress}) async {
    final entities = source.listSync(recursive: true);
    var done = 0;
    for (final entity in entities) {
      final relative = p.relative(entity.path, from: source.path);
      final target = p.join(destination.path, relative);
      if (entity is Directory) {
        await Directory(target).create(recursive: true);
      } else if (entity is File) {
        await File(target).parent.create(recursive: true);
        await entity.copy(target);
      }
      done++;
      progress?.call(entities.isEmpty ? 1 : done / entities.length);
    }
  }

  static Future<AndroidImage> _installStaged(Directory staging, String name) async {
    final root = _locateImageRoot(staging);
    if (root == null) {
      throw tr('this_file_doesn_t_contain_a_aelauncher_virtual');
    }
    // 只接受 Android SDK 格式、文件齐全、ABI 与本机一致的镜像；在落盘前拦住，
    // 别让用户把一个无效的 zip 装进去后对着"启动中"等三分钟。
    final inspection = inspect(root);
    if (!inspection.ok) throw tr(inspection.errorKey!);

    final target = Directory(p.join(AELauncherPaths.rom.path, name));
    if (target.existsSync()) await target.delete(recursive: true);
    await target.create(recursive: true);

    if (p.equals(root.path, staging.path)) {
      // 压缩包里直接就是镜像文件，把 staging 里的条目逐个搬到目标目录。
      for (final entity in staging.listSync()) {
        await entity.rename(p.join(target.path, p.basename(entity.path)));
      }
    } else {
      // 用 rename 移动，避免把几 GB 的镜像再复制一遍。
      await root.rename(target.path);
    }

    // 只保留刚装好的这一套镜像，其余（旧版本、残留 staging）一并清掉，省磁盘。
    for (final entity in AELauncherPaths.rom.listSync()) {
      final entry = p.basename(entity.path);
      if (entry == name || entry == 'current.json' || entry.startsWith('.staging-')) continue;
      try {
        await entity.delete(recursive: true);
      } catch (_) {}
    }

    resetRuntime();
    final image = AndroidImage(name: name, directory: target, installed: DateTime.now());
    image.makeCurrent();
    return image;
  }

  /// 在解压结果里找“最浅的、看起来完整”的镜像目录。
  static Directory? _locateImageRoot(Directory root) {
    if (_isCompleteImage(root)) return root;
    final queue = <Directory>[root];
    while (queue.isNotEmpty) {
      final current = queue.removeAt(0);
      List<FileSystemEntity> entries;
      try {
        entries = current.listSync();
      } catch (_) {
        continue;
      }
      for (final entry in entries) {
        if (entry is Directory) {
          if (_isCompleteImage(entry)) return entry;
          queue.add(entry);
        }
      }
    }
    return null;
  }

  static bool _isCompleteImage(Directory dir) {
    bool has(String fileName) => File(p.join(dir.path, fileName)).existsSync();
    final kernel = has('kernel-ranchu') || has('kernel-qemu') || has('kernel');
    return has('system.img') && has('vendor.img') && has('ramdisk.img') && kernel;
  }
}
