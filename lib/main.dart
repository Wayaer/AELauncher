// 应用入口：只负责拉起 UI 与初始化 controller，业务逻辑都在 core/ 里。

import 'package:material_ui/material_ui.dart';

import 'package:aelauncher/core/controller.dart';
import 'package:aelauncher/core/settings.dart';
import 'package:aelauncher/l10n/l10n.dart';
import 'package:aelauncher/ui/home_page.dart';
import 'package:aelauncher/ui/theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const AELauncherApp());
}

class AELauncherApp extends StatefulWidget {
  const AELauncherApp({super.key});

  @override
  State<AELauncherApp> createState() => _AELauncherAppState();
}

class _AELauncherAppState extends State<AELauncherApp> {
  @override
  void initState() {
    super.initState();
    // 初始化放在第一帧之前触发：加载设置、发布状态、同步托盘。
    AELauncherController.instance.initialize();
  }

  @override
  Widget build(BuildContext context) {
    final settings = AELauncherSettings.instance;
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) => MaterialApp(
        onGenerateTitle: (_) => 'AELauncher',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.build(Brightness.light),
        darkTheme: AppTheme.build(Brightness.dark),
        themeMode: ThemeMode.system,
        // 设置里选的语言优先，否则跟随系统。
        locale: settings.language == 'system' ? null : Locale(settings.language),
        localeResolutionCallback: (locale, supported) {
          // 跟随系统语言，匹配不上就退回英文。返回值必须是声明过的 locale，
          // 否则系统给的 zh_Hans_CN 会原样传给 delegate（而我们只声明了 zh）。
          if (locale == null) return const Locale('en');
          for (final candidate in supported) {
            if (candidate.languageCode == locale.languageCode) return candidate;
          }
          return const Locale('en');
        },
        localizationsDelegates: const [AppLocalizationsDelegate(), ...GlobalMaterialLocalizations.delegates],
        supportedLocales: supportedLocales,
        home: const HomePage(),
      ),
    );
  }
}
