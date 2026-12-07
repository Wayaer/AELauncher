// 全局设置页：语言、宿主通知、登录启动与关于。
//
// 每个镜像自己的资源/应用/隐私/文件/存储/高级都在镜像配置页
// （image_config_page.dart）里，这里不再出现。由主界面右上角的齿轮按钮推入。

import 'package:material_ui/material_ui.dart';

import 'package:aelauncher/l10n/l10n.dart';
import 'package:aelauncher/ui/pages.dart';
import 'package:aelauncher/ui/widgets.dart';

class SettingsWindow extends StatelessWidget {
  const SettingsWindow({super.key});

  @override
  Widget build(BuildContext context) {
    return PushedPage(title: tr('settings_page'), child: const SystemPage());
  }
}
