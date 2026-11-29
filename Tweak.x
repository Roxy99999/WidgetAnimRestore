//
//  小组件动画恢复 — Tweak.x   (v1.1.4  时序优化版)
//  iOS 15.4.1 / Dopamine (rootless)
//
//  ── 基于 v1.1.2（已真机成功）的优化 ─────────────────────
//  目标：提升成功率 + 跟手度，且绝不重复启动。
//
//  【技术矛盾】
//   war_diag(5) 实测：正常点击 widget 后，系统约 180ms 才真正启动
//   (TAP 9.362 → AVOCADO+LAUNCH 9.542)。v1.1.2 固定 80ms 补发，
//   正常点击时会抢在系统前补发 → 重复启动。
//
//  【解法：双路径】
//   日志证据 war_diag(2)：
//     动画期：427-428 行 stack/host cancelTouchesForCurrentEventInHostedContent
//     正常点击：552-558 行 _handleTap → iconTapped → launchFromIconView（无 cancel）
//   用"最近是否发生 hosted-content 触摸取消"作为动画期信号：
//     · 动画期点击 → 立即补发（跟手；此时系统本就不会启动，不会重复）
//     · 正常点击   → 等 220ms 让系统自己启动（180ms 就完成，不会误补发）
//
//  【成功率提升】
//   host VC 获取：先从当前点击的 icon 视图层级实时查找，找不到再用缓存兜底
//   （v1.1.2 只用 __weak 缓存，动画期 VC 若被释放则补发 SKIP）。
//
//  【安全】
//   - 不重放一次性 BSAction、不 hook 系统启动方法、不改 hitTest 之外的状态
//   - cancelTouches hook 只记录状态、原样 %orig，不干扰系统触摸取消
//   - 主开关关闭时 100% 走系统原逻辑
//

#import <UIKit/UIKit.h>
#import <objc/message.h>
#include <stdio.h>
#include <stdarg.h>

static NSString *const kDomain = @"com.roxy.widgetanimrestore";
static BOOL warEnabled = YES;
static double warLastLaunch = 0;
static BOOL warPendingTap = NO;
static __weak id warCachedHostVC = nil;
static BOOL warCancelRecent = NO;
static double warCancelTime = 0;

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

static id WARGet(id obj, SEL sel) {
    if (!obj || ![obj respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}

static BOOL WARIsWidgetView(id view) {
    if (!view) return NO;
    return WARGet(view, @selector(customIconImageViewController)) != nil;
}

// 从 VC 层级里实时找 CHUISAvocadoHostViewController
static id WARFindAvocadoVC(id vc, int depth) {
    if (!vc || depth > 4) return nil;
    Class cls = NSClassFromString(@"CHUISAvocadoHostViewController");
    if (cls && [vc isKindOfClass:cls]) return vc;
    NSArray *kids = WARGet(vc, @selector(childViewControllers));
    if ([kids isKindOfClass:[NSArray class]]) {
        for (id kid in kids) {
            id r = WARFindAvocadoVC(kid, depth + 1);
            if (r) return r;
        }
    }
    return nil;
}

// 补发：实时找 host VC + 缓存兜底
static BOOL WARDoRelaunch(id iconView) {
    id vc = nil;
    id customVC = WARGet(iconView, @selector(customIconImageViewController));
    if (customVC) vc = WARFindAvocadoVC(customVC, 0);
    BOOL fromCache = NO;
    if (!vc) { vc = warCachedHostVC; fromCache = YES; }
    if (!vc) { WARLog("RELAUNCH SKIP: no hostVC"); return NO; }
    if (![vc respondsToSelector:@selector(requestLaunch)]) {
        WARLog("RELAUNCH SKIP: no requestLaunch");
        return NO;
    }
    WARLog("RELAUNCH requestLaunch from=%s vc=%s",
           fromCache ? "cache" : "live", class_getName([vc class]));
    warLastLaunch = CFAbsoluteTimeGetCurrent();
    ((void (*)(id, SEL))objc_msgSend)(vc, @selector(requestLaunch));
    return YES;
}

// ── SBIconView：保留 v1.1.2 已验证安全的 hitTest 门控 ──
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

// ── CHUISAvocadoHostViewController：只记录"触摸被取消"信号 ──
%hook CHUISAvocadoHostViewController

- (id)cancelTouchesForCurrentEventInHostedContent {
    if (warEnabled) {
        warCancelRecent = YES;
        warCancelTime = CFAbsoluteTimeGetCurrent();
    }
    return %orig;
}

%end

// ── SBHIconManager：双路径补发 ──
%hook SBHIconManager

- (void)launchFromIconView:(id)view withActions:(id)actions {
    warLastLaunch = CFAbsoluteTimeGetCurrent();
    warPendingTap = NO;
    WARLog("LAUNCH widget=%d", WARIsWidgetView(view));
    %orig;
}

- (void)avocadoHostViewController:(id)vc requestsLaunchWithAction:(id)action {
    if (vc) warCachedHostVC = vc;
    warLastLaunch = CFAbsoluteTimeGetCurrent();
    warPendingTap = NO;
    %orig;
}

- (void)iconTapped:(id)icon {
    BOOL widget = WARIsWidgetView(icon);
    %orig;  // 系统原逻辑先走

    if (!warEnabled || !widget) return;

    double now = CFAbsoluteTimeGetCurrent();
    // 刚启动过（本次点击已由系统处理）→ 不补发
    if (now - warLastLaunch < 0.35) {
        WARLog("TAP widget=1 SKIP recent launch (gap=%.3f)", now - warLastLaunch);
        return;
    }

    // 动画期信号：最近 800ms 内发生过 hosted-content 触摸取消
    BOOL animPhase = warCancelRecent && (now - warCancelTime < 0.8);
    WARLog("TAP widget=1 anim=%d cancelAge=%.3f", animPhase, now - warCancelTime);

    if (animPhase) {
        // 动画期：系统不会启动这次点击 → 立即补发（跟手、不重复）
        WARDoRelaunch(icon);
    } else {
        // 正常点击：给系统 220ms 走完自己的启动链（实测 180ms）
        warPendingTap = YES;
        id iconRef = icon;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 220 * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), ^{
            if (!warEnabled || !warPendingTap) return;
            warPendingTap = NO;
            WARDoRelaunch(iconRef);
        });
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
    WARLog("=== v1.1.4 dual-phase relaunch (anim=immediate / normal=220ms) ===");

    WARReloadPrefs();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        (CFNotificationCallback)WARReloadPrefs,
        CFSTR("com.roxy.widgetanimrestore/prefschanged"),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}
