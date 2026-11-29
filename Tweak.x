//
//  小组件动画恢复 — Tweak.x   (v1.1.3  完全自写启动链版)
//  iOS 15.4.1 / Dopamine (rootless)
//
//  ── 为什么要重写 ────────────────────────────────────────
//  v1.0.x ~ v1.1.2 全部在复用系统给"普通图标"准备的那套启动链
//  (iconTapped / launchActionsForIconView / launchFromIconView /
//   requestLaunch / 重放 AVOCADO action)，这些方法互相牵制：
//    - 普通图标链对 widget 返回 nil（空转）
//    - 重放一次性 BSAction 触发断言 → 安全模式
//    - 无参 requestLaunch 被动画期触摸取消挡住
//  结论：不该再拼凑这套链，应该自己写一条独立的 widget 启动路径。
//
//  ── v1.1.3 方案（完全自写）───────────────────────────────
//  1) hook SBIconView 的 performTap（widget 点击入口）
//  2) 从 SBIconView.icon → SBWidgetIcon → activeWidget → containerBundleIdentifier
//     拿到 widget 所属 App 的 bundle ID
//  3) 用 LSApplicationWorkspace openApplication:withOptions:completion:
//     自己直接启动 App —— 完全不碰 SBHIconManager 那套图标启动链
//  4) 拿不到 bundle ID 才回退 %orig（保证不破坏正常点击）
//  主开关关闭时 100% 走系统原逻辑。
//

#import <UIKit/UIKit.h>
#import <objc/message.h>
#include <stdio.h>
#include <stdarg.h>

static NSString *const kDomain = @"com.roxy.widgetanimrestore";
static BOOL warEnabled = YES;

static void WARReloadPrefs(void) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDomain);
    CFPropertyListRef raw = CFPreferencesCopyAppValue(
        CFSTR("enabled"), (__bridge CFStringRef)kDomain);
    if (raw && CFGetTypeID(raw) == CFBooleanGetTypeID()) {
        warEnabled = CFBooleanGetValue((CFBooleanRef)raw);
    } else {
        warEnabled = YES;
    }
    if (raw) CFRelease(raw);
}

static int warLines = 0;
static double warT0 = 0;
static void WARLog(const char *fmt, ...) {
    if (warLines++ >= 600) return;
    FILE *f = fopen("/var/jb/tmp/war_diag.txt", "a");
    if (!f) return;
    double t = CFAbsoluteTimeGetCurrent() - warT0;
    fprintf(f, "[%8.3f] ", t);
    va_list ap;
    va_start(ap, fmt);
    vfprintf(f, fmt, ap);
    va_end(ap);
    fputc('\n', f);
    fclose(f);
}

// 从任意对象安全取属性（不存在返回 nil）
static id WARGet(id obj, SEL sel) {
    if (!obj || ![obj respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}

// 从 SBIconView 拿 widget 所属 App 的 bundle ID：
//   SBIconView.icon (SBWidgetIcon) -> activeWidget (SBHWidget) -> containerBundleIdentifier
static NSString *WARBundleIDForWidgetIcon(id iconView) {
    id icon = WARGet(iconView, @selector(icon));
    if (!icon) return nil;

    // 只处理 widget icon，普通 App 图标不碰
    if ([icon respondsToSelector:@selector(isWidgetIcon)] &&
        !((BOOL (*)(id, SEL))objc_msgSend)(icon, @selector(isWidgetIcon))) return nil;

    id widget = WARGet(icon, @selector(activeWidget));
    if (!widget) {
        // 堆叠 widget：从 widgets 数组取第一个
        id widgets = WARGet(icon, @selector(widgets));
        if ([widgets isKindOfClass:[NSArray class]] && [widgets count] > 0) {
            widget = [widgets objectAtIndex:0];
        }
    }
    if (!widget) return nil;

    NSString *bid = WARGet(widget, @selector(containerBundleIdentifier));
    if (![bid isKindOfClass:[NSString class]] || [bid length] == 0) return nil;
    return bid;
}

// 自己启动 App（不碰任何系统图标启动链）
static BOOL WARLaunchApp(NSString *bundleID) {
    Class wsClass = NSClassFromString(@"LSApplicationWorkspace");
    if (!wsClass) { WARLog("LAUNCH FAIL: no LSApplicationWorkspace"); return NO; }
    id ws = WARGet(wsClass, @selector(defaultWorkspace));
    if (!ws) { WARLog("LAUNCH FAIL: no defaultWorkspace"); return NO; }

    SEL sel = @selector(openApplication:withOptions:completion:);
    if (![ws respondsToSelector:sel]) {
        WARLog("LAUNCH FAIL: no openApplication:withOptions:completion:");
        return NO;
    }
    NSDictionary *opts = @{ @"LSLaunchAsyncKey": @YES };
    BOOL ok = ((BOOL (*)(id, SEL, id, id, id))objc_msgSend)(
        ws, sel, bundleID, opts, nil);
    WARLog("LAUNCH bundle=%s ok=%d", [bundleID UTF8String], ok);
    return ok;
}

// ── 保留 hitTest 门控：让 widget 内的 tap 能到达 SBIconView ──
%hook SBIconView

- (void)setCustomIconImageViewHitTestingDisabled:(BOOL)disabled {
    if (warEnabled) {
        %orig(NO);
    } else {
        %orig(disabled);
    }
}

- (BOOL)isCustomIconImageViewHitTestingDisabled {
    if (warEnabled) return NO;
    return %orig;
}

// 完全自写的 widget 点击启动
- (void)performTap {
    if (!warEnabled) { %orig; return; }

    NSString *bid = WARBundleIDForWidgetIcon(self);
    if (!bid) {
        // 不是 widget / 拿不到 bundle ID —— 走系统原逻辑
        %orig;
        return;
    }

    WARLog("TAP widget bid=%s", [bid UTF8String]);
    // 自己启动 App，完全不调用 iconTapped / launchFromIconView / requestLaunch
    if (!WARLaunchApp(bid)) {
        WARLog("FALLBACK to orig");
        %orig;
    }
}

%end

%ctor {
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    if (![bid isEqualToString:@"com.apple.springboard"]) return;

    warT0 = CFAbsoluteTimeGetCurrent();
    FILE *f = fopen("/var/jb/tmp/war_diag.txt", "w");
    if (f) fclose(f);
    warLines = 0;
    WARLog("=== v1.1.3 self-written launch chain (LSApplicationWorkspace) ===");

    WARReloadPrefs();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        (CFNotificationCallback)WARReloadPrefs,
        CFSTR("com.roxy.widgetanimrestore/prefschanged"),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}
