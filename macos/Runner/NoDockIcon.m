// AELauncher - QEMU 的 Cocoa 显示窗口外观定制。
//
// QEMU 的 Cocoa 界面会把进程变成"常规 App"，盖掉 helper bundle 的 LSUIElement
// 设置，于是在 Dock 里多出一个 QEMU 图标。这个库通过 DYLD_INSERT_LIBRARIES
// 注入 QEMU，做四件事：
//
//   * 把 activation policy 钉死成 accessory：没有 Dock 图标、没有独立菜单栏、
//     也不出现在 ⌘-Tab 列表里（用户看到的应当只有一个应用，而不是 app + QEMU）；
//   * 把 QEMU 的窗口标题换成 "AELauncher"，去掉前缀 "QEMU" 和
//     "(Press ^⌥G to release Mouse)" 这句提示；
//   * 把 QEMU 硬编码英文的 "Are you sure you want to quit QEMU?" 确认框本地化，
//     并换成 app 自己的图标；
//   * 截获窗口里的 ⌘+滚轮 / ⌘+拖动，换算成客机坐标后交给 app 注入双指捏合
//     （QEMU 窗口不经过 Flutter，这是唯一能拿到这些事件的地方）。
//
// 它刻意不去调整窗口尺寸：QEMU 会把每一次窗口缩放当作新的显示尺寸转发给客户机，
// 缩小窗口会让 Android 离开配置好的分辨率（甚至可能让 virtio-gpu 失去活动的
// scanout）。而 QEMU 自己已经按显示器的 backing scale 做过换算。
//
// 采用 GPLv3 或更新版本授权。

#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>

// 保存被替换掉的原始 IMP，替换后的函数处理完再转调它们，
// 这样 QEMU 自身的逻辑不受影响，只是我们多塞了一点定制。
static IMP originalSetActivationPolicy = NULL;
static IMP originalSetTitle = NULL;
static IMP originalRunModal = NULL;

// 文案统一从环境变量读取：宿主进程（AppDelegate / VirtualMachine.swift）在启动
// QEMU 时注入 DS_*，改名字或做多语言时不必重新编译这个 dylib。
// 变量缺失或为空时退回调用方给的默认值。
static NSString *envString(const char *name, NSString *fallback) {
    const char *value = getenv(name);
    return value != NULL && value[0] != '\0' ? @(value) : fallback;
}

/// app 通过 DS_WINDOW_TITLE 传入自己的名字，改名时窗口标题一起跟着变。
static NSString *windowTitle(void) {
    return envString("DS_WINDOW_TITLE", @"AELauncher");
}

// 无论 QEMU 请求什么 policy，都强制成 accessory。
// 注意原始 IMP 仍然要被调用：跳过它会让 NSApplication 内部状态与实际 policy 不一致。
static BOOL forceAccessory(id self, SEL _cmd, NSApplicationActivationPolicy policy) {
    return ((BOOL (*)(id, SEL, NSApplicationActivationPolicy))originalSetActivationPolicy)
        (self, _cmd, NSApplicationActivationPolicyAccessory);
}

static void forceTitle(id self, SEL _cmd, NSString *title) {
    ((void (*)(id, SEL, NSString *))originalSetTitle)(self, _cmd, windowTitle());
}

/// QEMU 的退出确认框是用硬编码英文字符串拼出来的，没法从外部改；
/// 这里在 runModal 之前把文案换成环境变量里传入的本地化版本，并换上 app 图标。
/// 用 messageText 里的 "quit QEMU" 做识别，是为了只改这一个对话框，
/// 不影响 QEMU 可能弹出的其他警告。
static NSInteger localizedRunModal(NSAlert *alert, SEL _cmd) {
    if ([alert.messageText containsString:@"quit QEMU"]) {
        NSString *message = envString("DS_QUIT_MESSAGE", nil);
        if (message.length > 0) alert.messageText = message;

        NSArray<NSButton *> *buttons = alert.buttons;
        if (buttons.count >= 2) {
            buttons[0].title = envString("DS_CANCEL_TITLE", @"Cancel");
            buttons[1].title = envString("DS_QUIT_TITLE", @"Quit");
        }

        NSString *bundle = envString("DS_APP_BUNDLE", nil);
        if (bundle.length > 0) {
            NSImage *icon = [[NSWorkspace sharedWorkspace] iconForFile:bundle];
            if (icon != nil) alert.icon = icon;
        }
    }
    return ((NSInteger (*)(id, SEL))originalRunModal)(alert, _cmd);
}

static void styleWindow(NSWindow *window) {    // 用关联对象打一个"已处理"标记：窗口可能在 key/main/启动完成几个通知里
    // 被重复命中，只处理第一次即可，避免反复覆盖 QEMU 后续自己设置的属性。
    static char styledKey;
    if (objc_getAssociatedObject(window, &styledKey) != nil) return;
    objc_setAssociatedObject(window, &styledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    window.title = windowTitle();
    // 黑色底：客户机的画面四周通常留黑边，底色一致才不会出现突兀的浅色边框。
    window.backgroundColor = NSColor.blackColor;
}

static void styleAllWindows(void) {
    for (NSWindow *window in NSApp.windows) styleWindow(window);
}

/// 宿主点 Dock 图标或菜单栏里的“显示安卓”时，通过 Darwin 通知让 QEMU 自己把
/// 窗口抬到最前。跨进程用 NSRunningApplication.activate 激活一个 accessory
/// 进程并不可靠：系统经常直接忽略后台进程的激活请求，窗口留在原层级。
/// 窗口在自己的进程里 orderFrontRegardless 则一定会生效。
static void raiseWindows(void) {
    // 最小化的窗口在这个进程里没有 Dock 图标，用户无法自己还原，先恢复出来。
    for (NSWindow *window in NSApp.windows) {
        if (window.isMiniaturized) [window deminiaturize:nil];
        if (window.isVisible) [window orderFrontRegardless];
    }
    [NSApp activateIgnoringOtherApps:YES];
    // QEMU 可能还有工具条/控制面板等窗口；把面积最大的那个（模拟器画面）最后
    // 抬出来，保证它落在最前面并拿到键盘焦点。
    NSWindow *display = nil;
    CGFloat area = 0;
    for (NSWindow *window in NSApp.windows) {
        if (!window.isVisible || window.level > 0) continue;
        CGFloat current = window.frame.size.width * window.frame.size.height;
        if (current > area) {
            area = current;
            display = window;
        }
    }
    [display makeKeyAndOrderFront:nil];
}

static void raiseNotificationCallback(CFNotificationCenterRef center, void *observer,
                                      CFNotificationName name, const void *object,
                                      CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{ raiseWindows(); });
}

/// 模拟器自己的面板（扩展控制、工具条等，都是 level > 0 的浮动面板）顶部已经
/// 自绘了一条标题，再保留系统标题栏就会看到两个标题；这里把系统标题栏去掉。
static void hidePanelTitleBar(NSWindow *window) {
    if (window.level <= 0) return;
    if ((window.styleMask & NSWindowStyleMaskTitled) == 0) return;
    window.styleMask &= ~NSWindowStyleMaskTitled;
}

// constructor：dylib 被 dyld 加载时立刻执行，此时 QEMU 自己的 main 还没开始跑，
// 所以能赶在它设置 activation policy 之前完成方法替换（swizzling）。
// 只替换这三处就够：setActivationPolicy: 决定 Dock 图标的有无，
// setTitle: 决定窗口标题，runModal 决定退出确认框的文案与图标。
__attribute__((constructor))
static void install(void) {
    Class app = objc_getClass("NSApplication");
    Method policy = app ? class_getInstanceMethod(app, @selector(setActivationPolicy:)) : NULL;
    if (policy != NULL) {
        originalSetActivationPolicy = method_getImplementation(policy);
        method_setImplementation(policy, (IMP)forceAccessory);
    }

    Method title = class_getInstanceMethod([NSWindow class], @selector(setTitle:));
    if (title != NULL) {
        originalSetTitle = method_getImplementation(title);
        method_setImplementation(title, (IMP)forceTitle);
    }

    Method runModal = class_getInstanceMethod([NSAlert class], @selector(runModal));
    if (runModal != NULL) {
        originalRunModal = method_getImplementation(runModal);
        method_setImplementation(runModal, (IMP)localizedRunModal);
    }

    // 宿主用这个通知把模拟器窗口叫到最前（点 Dock 图标重新打开应用时）。
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), NULL, raiseNotificationCallback,
        CFSTR("com.aelauncher.emulator.raise"), NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);

    // 窗口变成 key/main 时才真正出现在屏幕上；只监听这三个通知，
    // 足以覆盖 QEMU 首次显示窗口、切换全屏、以及应用启动完成这几种时刻。
    NSArray<NSNotificationName> *names = @[
        NSWindowDidBecomeKeyNotification,
        NSWindowDidBecomeMainNotification,
        NSApplicationDidFinishLaunchingNotification,
    ];
    for (NSNotificationName name in names) {
        [[NSNotificationCenter defaultCenter] addObserverForName:name object:nil queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
            if ([note.object isKindOfClass:[NSWindow class]]) {
                styleWindow(note.object);
                // QEMU 的窗口类可能自己实现 setTitle:、绕过上面的 swizzle，所以每次
                // 窗口成为 key/main 都再写一次：标题栏始终只显示 app 名字。
                ((NSWindow *)note.object).title = windowTitle();
                hidePanelTitleBar(note.object);
            } else {
                styleAllWindows();
            }
        }];
    }

    // QEMU 在启动过程中自己会设置 policy，可能晚于 constructor 抢回 regular。
    // 这里等它有了 run loop 之后（延时 2 秒）再强制改一次，并把已存在的窗口都上色。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        styleAllWindows();
        // 窗口类可能自己改过标题，这里再统一写一次。
        for (NSWindow *window in NSApp.windows) {
            window.title = windowTitle();
            hidePanelTitleBar(window);
        }
    });

}
