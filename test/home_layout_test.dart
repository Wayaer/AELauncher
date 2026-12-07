// 布局冒烟测试：主界面必须在 iPhone X 尺寸的竖屏窗口里排得下。
//
// 窗口按手机比例可以等比例缩到一半（最小 187.5 × 406），这里用真实的 375 × 812
// 逻辑像素（iPhone X）跑一遍，再覆盖被屏幕压窄和缩到最小两种情况。
//
// 窗口缩放的原生实现见 windows/runner/win32_window.cpp 与 macos/Runner/MainFlutterWindow.swift。

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aelauncher/l10n/l10n.dart';
import 'package:aelauncher/ui/home_page.dart';
import 'package:aelauncher/ui/theme.dart';

Widget _app() {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: AppTheme.build(Brightness.light),
    locale: const Locale('zh'),
    localizationsDelegates: const [AppLocalizationsDelegate(), ...GlobalMaterialLocalizations.delegates],
    supportedLocales: supportedLocales,
    home: const HomePage(),
  );
}

Future<void> _pumpAt(WidgetTester tester, Size logicalSize) async {
  tester.view.physicalSize = logicalSize;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  await tester.pumpWidget(_app());
  await tester.pump();
}

void main() {
  testWidgets('home page fits the iPhone X window', (tester) async {
    await _pumpAt(tester, const Size(375, 812));

    expect(tester.takeException(), isNull);
    // 顶部要有应用名和版本。
    expect(find.text('AELauncher'), findsOneWidget);
    expect(find.text('版本 1.0.0'), findsOneWidget);
    // 没有镜像时显示首次运行引导，且导入按钮仍然在右上角。
    expect(find.text('导入'), findsOneWidget);
  });

  testWidgets('home page still fits when the window is clamped smaller', (tester) async {
    // 小屏幕上 Create() 会按比例把 1× 缩到屏幕可用区域内。
    await _pumpAt(tester, const Size(305, 660));

    expect(tester.takeException(), isNull);
    expect(find.text('AELauncher'), findsOneWidget);
  });

  testWidgets('home page fits the window at half scale', (tester) async {
    // 缩放范围是 1× 到 1/2：375 × 812 的一半是 187.5 × 406，取整后 188 × 406。
    await _pumpAt(tester, const Size(188, 406));

    expect(tester.takeException(), isNull);
    // 引导页的版本菜单在这么窄的窗口里也必须能排下（不能横向溢出）。
    expect(find.text('AELauncher'), findsOneWidget);
    expect(find.text('导入'), findsOneWidget);
  });
}
