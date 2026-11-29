//
//  小组件动画恢复 — Tweak.x   (v1.1.5  重建 AVOCADO 链版 / 延迟 60ms)
//  iOS 15.4.1 / Dopamine (rootless)
//
//  ── 版本演进与证据 ──────────────────────────────────────
//  v1.1.1 反馈："开关开着但完全没效果"。
//    根因：方案1（launchActionsForIconView → launchFromIconView）是普通图标
//    同款启动链；war_diag(5) 证明 widget 启动从不走这条链，走的是 AVOCADO 链：
//      CHUISAvocadoHostViewController -requestLaunch
//        → SBHIconManager -avocadoHostViewController:requestsLaunchWithAction:
//        → launchFromIconView:withActions:
//    所以方案1对 widget 是空转。
//
//  v1.1.0 "快要成了"靠的是方案2：重放缓存的 CHUISAvocadoRequestLaunchAction。
//    那是**一次性 BSAction**，重放失效 action 触发内部断言 → 安全模式。
//
//  v1.1.2 方案：
//    补发改走 AVOCADO 链，但调用 host VC 的**无参 requestLaunch**
//    （头文件确认存在，IMP=0x536c）——系统自己生成新 action，
//    不碰一次性 action → 既走对链，又避开 v1.1.0 的崩溃。
//    host VC 用 __weak 缓存，失效即 nil，不产生野指针。
//    用"延迟 60ms 检查"判断系统是否已经启动，避免旧版 0.25s 去重窗口
//    把"点开→上滑→马上再点"的快速连点误判成已启动而吞掉。
//
//  主开关关闭时完全走系统原逻辑。
//

#import <UIKit/UIKit.h>
#import <objc/message.h>
#include <stdio.h>
#include <stdarg.h>

static NSString *const kDomain = @"com.roxy.widgetanimrestore";
static BOOL warEnabled = YES;
static double warLastLaunch = 0;
static BOOL warPendingTap = NO;
static double warTapTime = 0;
static __weak id warCachedHostVC = nil;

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

static BOOL WARIsWidgetView(id view) {
    if (!view) return NO;
    SEL sel = @selector(customIconImageViewController);
    if (![view respondsToSelector:sel]) return NO;
    return ((id (*)(id, SEL))objc_msgSend)(view, sel) != nil;
}

// ── SBIconView：保留已验证安全的 hitTest 门控（让 widget 能收到 tap）───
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

%end

// ── SBHIconManager：走 AVOCADO 链补发（无参 requestLaunch）────
%hook SBHIconManager

- (void)launchFromIconView:(id)view withActions:(id)actions {
    warLastLaunch = CFAbsoluteTimeGetCurrent();
    warPendingTap = NO;
    WARLog("LAUNCH widget=%d", WARIsWidgetView(view));
    %orig;
}

- (void)avocadoHostViewController:(id)vc requestsLaunchWithAction:(id)action {
    // 弱引用缓存 host VC：补发时用同一个 VC 的无参 requestLaunch。
    // 不缓存 action（一次性 BSAction，重放会崩）。
    if (vc) warCachedHostVC = vc;
    warLastLaunch = CFAbsoluteTimeGetCurrent();
    warPendingTap = NO;
    WARLog("AVOCADO requestLaunch vc=%s", vc ? class_getName([vc class]) : "nil");
    %orig;
}

- (void)iconTapped:(id)icon {
    BOOL widget = WARIsWidgetView(icon);
    WARLog("TAP iconTapped widget=%d", widget);

    // 先执行系统原逻辑：普通图标在这里就启动；widget 不启动。
    %orig;

    if (!warEnabled || !widget) return;

    // 标记本次点击待确认；给系统 60ms 走完自己的启动链。
    warPendingTap = YES;
    warTapTime = CFAbsoluteTimeGetCurrent();

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        if (!warEnabled || !warPendingTap) return;
        warPendingTap = NO;

        // 60ms 内没有任何真实启动 → 系统这次点击被动画吃掉了，补发。
        id vc = warCachedHostVC;
        if (!vc) {
            WARLog("RELAUNCH SKIP: hostVC=nil");
            return;
        }
        if (![vc respondsToSelector:@selector(requestLaunch)]) {
            WARLog("RELAUNCH SKIP: vc has no requestLaunch");
            return;
        }
        WARLog("RELAUNCH via requestLaunch vc=%s", class_getName([vc class]));
        warLastLaunch = CFAbsoluteTimeGetCurrent();
        // 无参入口：系统自己生成新的 action，不重放失效 BSAction。
        ((void (*)(id, SEL))objc_msgSend)(vc, @selector(requestLaunch));
    });
}

%end

%ctor {
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    if (![bid isEqualToString:@"com.apple.springboard"]) return;

    warT0 = CFAbsoluteTimeGetCurrent();
    FILE *f = fopen("/var/jb/tmp/war_diag.txt", "w");
    if (f) fclose(f);
    warLines = 0;
    WARLog("=== v1.1.5 AVOCADO relaunch via no-arg requestLaunch (delay 60ms) ===");

    WARReloadPrefs();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        (CFNotificationCallback)WARReloadPrefs,
        CFSTR("com.roxy.widgetanimrestore/prefschanged"),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}
