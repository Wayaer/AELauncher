import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:aelauncher/core/vm/android_image.dart';

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('aelauncher-image-');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  void writeImage({bool emptyDataDisk = false, bool userdataImage = false}) {
    File(p.join(dir.path, 'source.properties')).writeAsStringSync(
      'AndroidVersion.ApiLevel=34\n'
      'SystemImage.Abi=arm64-v8a\n'
      'SystemImage.TagId=default\n',
    );
    for (final file in [
      'system.img',
      'vendor.img',
      'ramdisk.img',
      'kernel-ranchu',
      'encryptionkey.img',
      'advancedFeatures.ini',
    ]) {
      File(p.join(dir.path, file)).writeAsStringSync('');
    }
    if (emptyDataDisk) {
      Directory(p.join(dir.path, 'data')).createSync(recursive: true);
      File(p.join(dir.path, 'data', 'empty_data_disk')).writeAsStringSync('');
    }
    if (userdataImage) {
      File(p.join(dir.path, 'userdata.img')).writeAsStringSync('');
    }
  }

  test('老镜像用 userdata.img 作为数据分区初始化文件也能通过校验', () {
    writeImage(userdataImage: true);
    expect(AndroidImage.inspect(dir).ok, isTrue);
  });

  test('新镜像用 data/empty_data_disk 也能通过校验', () {
    writeImage(emptyDataDisk: true);
    expect(AndroidImage.inspect(dir).ok, isTrue);
  });

  test('两种数据分区初始化文件都没有时提示缺少启动文件', () {
    writeImage();
    expect(
      AndroidImage.inspect(dir).errorKey,
      'this_image_is_missing_files_needed_to_boot_download_it_again',
    );
  });
}
