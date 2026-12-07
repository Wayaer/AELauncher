import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:aelauncher/core/device/device_spoof.dart';
import 'package:aelauncher/core/vm/android_image.dart';
import 'package:aelauncher/core/vm/vm_profile.dart';

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('aelauncher-spoof-');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  AndroidImage imageWithBuildType(String? type) {
    if (type != null) {
      File(p.join(dir.path, 'build.prop')).writeAsStringSync('ro.build.type=$type\n');
    }
    return AndroidImage(name: 'image', directory: dir, installed: DateTime.now());
  }

  test('只有 userdebug / eng 镜像可以伪装', () {
    expect(DeviceSpoof.supportsImage(imageWithBuildType('userdebug')), isTrue);
    expect(DeviceSpoof.supportsImage(imageWithBuildType('eng')), isTrue);
    expect(DeviceSpoof.supportsImage(imageWithBuildType('user')), isFalse);
    expect(DeviceSpoof.supportsImage(imageWithBuildType(null)), isFalse);
  });

  test('改写脚本覆盖所有分区与机型字段', () {
    final command = DeviceSpoof.buildPropCommand(release: '14', buildId: 'UE1A.230829.036.A1');
    for (final file in DeviceSpoof.buildPropFiles) {
      expect(command, contains(file));
    }
    expect(command, contains('Xiaomi 17'));
    expect(command, contains(r'\1Xiaomi'));
    expect(command, contains(r'\1xiaomi17'));
    expect(command, contains('Xiaomi/xiaomi17/xiaomi17:14/UE1A.230829.036.A1'));
    // 属性文件既可能在分区根目录，也可能在 etc/ 下。
    expect(command, contains('/product/etc/build.prop'));
    expect(command, contains('/system_ext/etc/build.prop'));
    // 能暴露模拟器的构建字段也要一起换掉。
    expect(command, contains(r'\1user'));
    expect(command, contains(r'\1release-keys'));
    expect(command, contains(r'\1Qualcomm'));
    expect(command, contains(r'\1SM8850'));
    expect(command, contains('system_dlkm'));
    // 前缀可选的属性名：ro.product.model 与 ro.product.system.model 都要命中。
    expect(command, contains(r'ro\.product\.'));
    expect(command, contains('build\\.fingerprint'));
    // 正则里的 | 不能和 s|...|...| 的分隔符冲突，统一用 #。
    expect(command, contains('s#'));
    expect(command, isNot(contains('s|')));
  });

  test('伪装开启时启动参数带 -writable-system', () {
    final args = VmProfile.launchArguments(
      avdName: 'test',
      dataDir: dir,
      consolePort: 5554,
      writableSystem: true,
    );
    expect(args, contains('-writable-system'));

    final normal = VmProfile.launchArguments(
      avdName: 'test',
      dataDir: dir,
      consolePort: 5554,
    );
    expect(normal, isNot(contains('-writable-system')));
  });
}
