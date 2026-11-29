//
//  小组件动画恢复 — Tweak.x   (v1.0.3 纯诊断版，不改任何行为)
//  目标：iOS 15.4.1 / Dopamine (rootless)
//
//  为什么是纯诊断版：
//  - v1.0.2 日志证明手势门控全部放行，但 App 没启动，说明断点在下游。
//  - 用户确认「关掉插件背景就不黑」→ 变黑是插件 hook 引起的。
//    原因很可能是：动画期间系统本就拒绝 widget 的 SBIconView 手势以防重复启动，
//    我们强制放行反而触发第二次启动 → 动画冲突 → 背景变黑。
//  - 因此本版移除所有放行 hook，不改任何行为（背景不会黑），只记录点击后的
//    完整调用链：performTap → _handleTap → iconTapped → launchFromIconView →
//    iconModel:launchIcon:。看清哪一步断，再精准修。
//
//  安全性：全部用 method_exchangeImplementations，方法不存在则跳过，绝不崩溃；
//  每个替换方法都调用原始实现，不改变任何系统行为。
//

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSString *const kDomain = @"com.roxy.widgetanimrestore";
static BOOL warEnabled = YES;

// 诊断日志：上限 1000 行；每次加载清空，只留本次会话
static void WARNote(const char *tag) {
    static int count = 0;
    if (count++ >= 1000) return;
    FILE *f = fopen("/var/jb/tmp/war_diag.txt", "a");
    if (f) { fprintf(f, "%s\n", tag); fclose(f); }
}

static void WARReloadPrefs() {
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

// 安全交换：任一方法不存在就跳过，绝不崩溃
static void WARSwizzle(Class cls, SEL origSel, SEL newSel, const char *label) {
    if (!cls) { WARNote("SWIZZLE SKIP (class missing)"); return; }
    Method orig = class_getInstanceMethod(cls, origSel);
    Method newM = class_getInstanceMethod(cls, newSel);
    if (!orig || !newM) { WARNote("SWIZZLE SKIP (method missing)"); return; }
    method_exchangeImplementations(orig, newM);
    WARNote(label);
}

// 诊断替换方法。交换后 self 是真实实例；调用同名 war_ 方法会走到原始实现。
@interface WARDiag : NSObject
- (void)war_performTap;
- (void)war_handleTap;
- (void)war_iconTapped:(id)icon;
- (void)war_launchFromIconView:(id)view withActions:(id)actions;
- (void)war_iconModel:(id)m launchIcon:(id)i fromLocation:(id)l context:(id)c;
// widget 托管内容路径
- (id)war_cancelTouchesStack;
- (id)war_cancelTouchesHost;
- (void)war_updateTouchPolicies;
- (void)war_requestLaunch;
- (void)war_requestsLaunchWithAction:(id)action;
@end

@implementation WARDiag

- (void)war_performTap {
    WARNote("[CHAIN] 1 performTap");
    [self war_performTap];
}

- (void)war_handleTap {
    WARNote("[CHAIN] 2 _handleTap");
    [self war_handleTap];
}

- (void)war_iconTapped:(id)icon {
    WARNote("[CHAIN] 3 iconTapped");
    [self war_iconTapped:icon];
}

- (void)war_launchFromIconView:(id)view withActions:(id)actions {
    WARNote("[CHAIN] 4 launchFromIconView:withActions:");
    [self war_launchFromIconView:view withActions:actions];
}

- (void)war_iconModel:(id)m launchIcon:(id)i fromLocation:(id)l context:(id)c {
    WARNote("[CHAIN] 5 iconModel:launchIcon:fromLocation:context:");
    [self war_iconModel:m launchIcon:i fromLocation:l context:c];
}

// ===== widget 托管内容路径（只记录，不拦截）=====
- (id)war_cancelTouchesStack {
    WARNote("[WIDGET] stack cancelTouchesForCurrentEventInHostedContent");
    return [self war_cancelTouchesStack];
}

- (id)war_cancelTouchesHost {
    WARNote("[WIDGET] host cancelTouchesForCurrentEventInHostedContent");
    return [self war_cancelTouchesHost];
}

- (void)war_updateTouchPolicies {
    WARNote("[WIDGET] host _updateTouchDeliveryPolicies");
    [self war_updateTouchPolicies];
}

- (void)war_requestLaunch {
    WARNote("[WIDGET] host requestLaunch");
    [self war_requestLaunch];
}

- (void)war_requestsLaunchWithAction:(id)action {
    WARNote("[WIDGET] mgr avocadoHostViewController:requestsLaunchWithAction:");
    [self war_requestsLaunchWithAction:action];
}

@end

%ctor {
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    if (![bid isEqualToString:@"com.apple.springboard"]) return;

    // 本次会话清空日志
    FILE *f = fopen("/var/jb/tmp/war_diag.txt", "w");
    if (f) fclose(f);
    WARNote("=== v1.0.3 DIAG loaded (no behavior change) ===");
    WARReloadPrefs();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        (CFNotificationCallback)WARReloadPrefs,
        CFSTR("com.roxy.widgetanimrestore/prefschanged"),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);

    // 安装点击调用链诊断（只记录，不改行为）
    Class iconView = objc_getClass("SBIconView");
    WARSwizzle(iconView, @selector(performTap), @selector(war_performTap), "SWIZZLE OK performTap");
    WARSwizzle(iconView, NSSelectorFromString(@"_handleTap"), @selector(war_handleTap), "SWIZZLE OK _handleTap");

    Class mgr = objc_getClass("SBHIconManager");
    WARSwizzle(mgr, @selector(iconTapped:), @selector(war_iconTapped:), "SWIZZLE OK iconTapped");
    WARSwizzle(mgr, NSSelectorFromString(@"launchFromIconView:withActions:"),
               @selector(war_launchFromIconView:withActions:), "SWIZZLE OK launchFromIconView");
    WARSwizzle(mgr, NSSelectorFromString(@"iconModel:launchIcon:fromLocation:context:"),
               @selector(war_iconModel:launchIcon:fromLocation:context:), "SWIZZLE OK iconModel:launchIcon");

    // widget 托管内容路径诊断（只记录，不改行为）
    Class stack = objc_getClass("SBHWidgetStackViewController");
    WARSwizzle(stack, NSSelectorFromString(@"cancelTouchesForCurrentEventInHostedContent"),
               @selector(war_cancelTouchesStack), "SWIZZLE OK stack cancelTouches");

    Class host = objc_getClass("CHUISAvocadoHostViewController");
    WARSwizzle(host, NSSelectorFromString(@"cancelTouchesForCurrentEventInHostedContent"),
               @selector(war_cancelTouchesHost), "SWIZZLE OK host cancelTouches");
    WARSwizzle(host, NSSelectorFromString(@"_updateTouchDeliveryPolicies"),
               @selector(war_updateTouchPolicies), "SWIZZLE OK host updateTouchPolicies");
    WARSwizzle(host, NSSelectorFromString(@"requestLaunch"),
               @selector(war_requestLaunch), "SWIZZLE OK host requestLaunch");

    WARSwizzle(mgr, NSSelectorFromString(@"avocadoHostViewController:requestsLaunchWithAction:"),
               @selector(war_requestsLaunchWithAction:), "SWIZZLE OK mgr requestsLaunchWithAction");
}
