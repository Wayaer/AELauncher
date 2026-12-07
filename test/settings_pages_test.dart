// 设置页与镜像配置页的冒烟测试。
//
// 覆盖：窄窗下菜单能找到 Material、配置页的内联资源/高级与带返回按钮的子页、
// 全局设置页内联“关于”内容、带镜像列表的主界面能正常排版。

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:aelauncher/core/controller.dart';
import 'package:aelauncher/core/host/paths.dart';
import 'package:aelauncher/core/vm/android_image.dart';
import 'package:aelauncher/l10n/l10n.dart';
import 'package:aelauncher/ui/home_page.dart';
import 'package:aelauncher/ui/image_config_page.dart';
import 'package:aelauncher/ui/pages.dart';
import 'package:aelauncher/ui/theme.dart';
import 'package:aelauncher/ui/widgets.dart';

Widget _app(Widget home) {
  return MaterialApp(
    theme: AppTheme.build(Brightness.light),
    locale: const Locale('zh'),
    localizationsDelegates: const [AppLocalizationsDelegate(), ...GlobalMaterialLocalizations.delegates],
    supportedLocales: supportedLocales,
    home: home,
  );
}

/// 测试用镜像：在 rom/ 下造一套最小的系统镜像文件。测试不能依赖本机 Android SDK
/// 里是否装了系统镜像（CI 上通常没有，用户也可能把它删掉）。
AndroidImage _fixtureImage() {
  final directory = Directory(p.join(
    AELauncherPaths.rom.path,
    'test-image-${DateTime.now().microsecondsSinceEpoch}',
  ))..createSync(recursive: true);
  for (final name in ['system.img', 'vendor.img', 'ramdisk.img', 'kernel-ranchu']) {
    File(p.join(directory.path, name)).writeAsStringSync('');
  }
  addTearDown(() {
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  });
  return AndroidImage(name: p.basename(directory.path), directory: directory, installed: DateTime.now());
}

Future<void> _size(WidgetTester tester) async {
  tester.view.physicalSize = const Size(375, 812);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  testWidgets('menu under plain scaffold', (tester) async {
    await _size(tester);
    await tester.pumpWidget(_app(Scaffold(
      body: SettingsSectionCard(children: [
        SettingRow(
          title: 'x',
          trailing: SettingMenuButton<int>(
            valueLabel: '2',
            items: const [PopupMenuItem(height: 32, value: 2, child: Text('2'))],
            onSelected: (_) {},
          ),
        ),
      ]),
    )));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('resources section', (tester) async {
    await _size(tester);
    final image = _fixtureImage();
    await tester.pumpWidget(_app(PushedPage(title: 't', child: ResourcesSection(image: image))));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('config page rows show their tile icons', (tester) async {
    await _size(tester);
    final image = _fixtureImage();
    await tester.pumpWidget(_app(ImageConfigPage(image: image)));
    await tester.pump();

    expect(tester.takeException(), isNull);
    // 资源已内联成卡片，「应用/隐私/文件/储存」四个二级页各有一枚行首图标块。
    expect(find.text('资源上限'), findsOneWidget);
    expect(find.byType(SettingsTile), findsNWidgets(4));
    expect(find.byIcon(Icons.grid_view_rounded), findsOneWidget);
    expect(find.byIcon(Icons.lock_rounded), findsOneWidget);
    expect(find.byIcon(Icons.folder_rounded), findsOneWidget);
    expect(find.byIcon(Icons.storage_rounded), findsOneWidget);
    // rename 按钮走词表，不再显示成原始 key。
    expect(find.text('改名'), findsOneWidget);
    // 配置页里能看到镜像路径。
    expect(find.text('镜像路径'), findsOneWidget);
    expect(find.text(image.directory.path), findsOneWidget);
  });

  testWidgets('resources and advanced live on the config page', (tester) async {
    // 两段内容都在配置页里，窗口调高一点，让 ListView 把整页都建出来。
    await _size(tester);
    tester.view.physicalSize = const Size(375, 2000);
    final image = _fixtureImage();
    await tester.pumpWidget(_app(ImageConfigPage(image: image)));
    await tester.pump();

    expect(tester.takeException(), isNull);
    // 资源：核心与内存直接是配置页里的行。
    expect(find.text('Android 的处理器核心'), findsOneWidget);
    expect(find.text('Android 的内存'), findsOneWidget);
    // 高级：开发者模式、日志按钮、重置都在同一页。
    expect(find.text('开发者模式'), findsOneWidget);
    expect(find.text('重置 Android…'), findsOneWidget);
    // 不再有「资源」「高级」两个导航行。
    expect(find.text('资源'), findsNothing);
    expect(find.text('高级'), findsNothing);
  });

  testWidgets('sub page pushed from config page has a back button', (tester) async {
    await _size(tester);
    final image = _fixtureImage();
    await tester.pumpWidget(_app(ImageConfigPage(image: image)));
    await tester.pump();

    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // 子页是带 Scaffold 的 PushedPage：左上角有返回箭头，标题是导航行的标题。
    expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);

    await tester.tap(find.byIcon(Icons.arrow_back_rounded));
    await tester.pumpAndSettle();
    expect(find.text('应用'), findsOneWidget);
  });

  testWidgets('settings page shows the about content inline', (tester) async {
    // 关于内容在设置页最底部，窗口调高一点，让 ListView 把整页都建出来。
    await _size(tester);
    tester.view.physicalSize = const Size(375, 2000);
    await tester.pumpWidget(_app(PushedPage(title: '设置', child: const SystemPage())));
    await tester.pump();

    expect(tester.takeException(), isNull);
    // 关于页不再单独推入：图标、名称、版本、设备信息都在设置页里。
    expect(find.text('AELauncher'), findsOneWidget);
    expect(find.text('设备名称'), findsOneWidget);
    expect(find.text('电脑端应用'), findsOneWidget);
    // 关于不再是可点击的二级页入口。
    expect(find.text('关于'), findsOneWidget);
    expect(find.byIcon(Icons.chevron_right), findsNothing);
  });

  testWidgets('pages fit the window at half scale', (tester) async {
    // 窗口最小可以缩到 1× 的一半：375 × 812 → 188 × 406。
    await _size(tester);
    tester.view.physicalSize = const Size(188, 406);
    final image = _fixtureImage();
    for (final page in <Widget>[
      ImageConfigPage(image: image),
      PushedPage(title: '设置', child: const SystemPage()),
      PushedPage(title: '应用', child: AppsPage(image: image)),
    ]) {
      await tester.pumpWidget(_app(page));
      await tester.pump();
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('home page with image list', (tester) async {
    await _size(tester);
    final controller = AELauncherController.instance;
    final image = _fixtureImage();
    controller.image = image;
    await tester.pumpWidget(_app(const HomePage()));
    await tester.pump();
    expect(tester.takeException(), isNull);

    // 配置入口改成齿轮图标，紧挨在启动按钮左侧；列表里的镜像路径最多两行。
    final settings = find.widgetWithIcon(IconButton, Icons.settings_rounded);
    expect(settings, findsWidgets);
    final start = find.widgetWithText(FilledButton, '启动');
    expect(tester.getTopLeft(settings.first).dx, lessThan(tester.getTopLeft(start.first).dx));
    final path = tester.widget<Text>(find.text(image.directory.path));
    expect(path.maxLines, 2);
  });

  testWidgets('deleting an image removes its card from the list', (tester) async {
    await _size(tester);
    final controller = AELauncherController.instance;
    final image = _fixtureImage();
    controller.image = image;
    await tester.pumpWidget(_app(const HomePage()));
    await tester.pump();
    expect(find.text(image.directory.path), findsOneWidget);

    // removeImage 会做真实的文件删除；testWidgets 默认在假时钟里跑，
    // 必须用 runAsync 才能让文件 IO 真正完成。
    await tester.runAsync(() => controller.removeImage(image));
    await tester.pump();

    // 删除后列表必须立刻重建，不能继续显示已经删掉的镜像。
    expect(find.text(image.directory.path), findsNothing);
  });
}
