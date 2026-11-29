//
//  小组件动画恢复 — Tweak.x   (v1.0.4 纯诊断版，修复 v1.0.3 诊断代码自身的 bug)
//  目标：iOS 15.4.1 / Dopamine (rootless)
//
//  v1.0.3 的日志只有 10 行 "SWIZZLE SKIP"：
//  根因不是方法不存在，而是 WARSwizzle 在【目标类】上查找定义在
//  【WARDiag 类】的替换方法（war_xxx），必然找不到。
//  本版修正：从 WARDiag 取替换方法 IMP，class_addMethod 装到目标类再交换。
//
//  本版零行为改动：所有替换方法只记录日志，然后调用原始实现。
//  因此背景不会再变黑。
//
//  观测点覆盖：
//    SBIconView        手势门控 / performTap / _handleTap / hitTest 开关
//    SBHIconManager    iconTapped / launch 链 / 转场状态
//    Widget 托管层     触摸取消 / requestLaunch
//

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <stdio.h>

static NSString *const kDomain = @"com.roxy.widgetanimrestore";
static BOOL warEnabled = YES;

// 诊断日志：上限 3000 行；每次加载清空，只留本次会话
static void WARNote(const char *tag) {
    static int count = 0;
    if (count++ >= 3000) return;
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

// 失败原因带上具体方法名，方便定位
static void WARFail(const char *label, const char *why) {
    char buf[200];
    snprintf(buf, sizeof(buf), "SWIZZLE FAIL [%s] %s", label, why);
    WARNote(buf);
}

// 安全交换（修正版）
static void WARSwizzle(Class cls, SEL origSel, SEL newSel, const char *label) {
    if (!cls) { WARFail(label, "class missing"); return; }

    Method orig = class_getInstanceMethod(cls, origSel);
    if (!orig) { WARFail(label, "orig method missing"); return; }

    // 关键修复：替换方法定义在 WARDiag 上，必须从 WARDiag 取
    Method diag = class_getInstanceMethod(objc_getClass("WARDiag"), newSel);
    if (!diag) { WARFail(label, "diag method missing"); return; }

    IMP diagIMP = method_getImplementation(diag);
    const char *types = method_getTypeEncoding(orig);
    class_addMethod(cls, newSel, diagIMP, types);

    Method installed = class_getInstanceMethod(cls, newSel);
    if (!installed) { WARFail(label, "install failed"); return; }

    method_exchangeImplementations(orig, installed);
    WARNote(label);
}

// 交换后 self 是真实实例；调用同名 war_ 方法会走到原始实现。
@interface WARDiag : NSObject
// SBIconView
- (void)war_performTap;
- (void)war_handleTap;
- (BOOL)war_shouldReceiveTouch:(id)g touch:(id)t;
- (BOOL)war_gestureShouldBegin:(id)g;
- (BOOL)war_delegateTapAllowed;
- (BOOL)war_customHitDisabled;
- (void)war_setCustomHitDisabled:(BOOL)v;
- (BOOL)war_allowsPassthrough;
// SBHIconManager
- (void)war_iconTapped:(id)icon;
- (BOOL)war_iconShouldAllowTap:(id)view;
- (id)war_reasonToDisallow:(id)view;
- (void)war_launchFromIconView:(id)view withActions:(id)actions;
- (void)war_iconModel:(id)m launchIcon:(id)i fromLocation:(id)l context:(id)c;
- (BOOL)war_isTransitioning;
- (BOOL)war_isTransitioningHome;
- (void)war_requestsLaunchWithAction:(id)action;
// Widget 托管层
- (id)war_cancelStack;
- (id)war_cancelHost;
- (void)war_updatePolicies;
- (void)war_requestLaunch;
- (BOOL)war_widgetHitDisabled;
- (void)war_updateWidgetHitTesting;
@end

@implementation WARDiag

#pragma mark - SBIconView 点击链

- (void)war_performTap {
    WARNote("[CHAIN] 1 SBIconView performTap");
    [self war_performTap];
}

- (void)war_handleTap {
    WARNote("[CHAIN] 2 SBIconView _handleTap");
    [self war_handleTap];
}

- (BOOL)war_shouldReceiveTouch:(id)g touch:(id)t {
    BOOL r = [self war_shouldReceiveTouch:g touch:t];
    WARNote(r ? "[GATE] shouldReceiveTouch -> YES" : "[GATE] shouldReceiveTouch -> NO");
    return r;
}

- (BOOL)war_gestureShouldBegin:(id)g {
    BOOL r = [self war_gestureShouldBegin:g];
    WARNote(r ? "[GATE] gestureShouldBegin -> YES" : "[GATE] gestureShouldBegin -> NO");
    return r;
}

- (BOOL)war_delegateTapAllowed {
    BOOL r = [self war_delegateTapAllowed];
    WARNote(r ? "[GATE] _delegateTapAllowed -> YES" : "[GATE] _delegateTapAllowed -> NO");
    return r;
}

- (BOOL)war_customHitDisabled {
    BOOL r = [self war_customHitDisabled];
    WARNote(r ? "[STATE] customIconImageViewHitTestingDisabled = YES" : "[STATE] customIconImageViewHitTestingDisabled = NO");
    return r;
}

- (void)war_setCustomHitDisabled:(BOOL)v {
    WARNote(v ? "[STATE] setCustomHitDisabled YES" : "[STATE] setCustomHitDisabled NO");
    [self war_setCustomHitDisabled:v];
}

- (BOOL)war_allowsPassthrough {
    BOOL r = [self war_allowsPassthrough];
    WARNote(r ? "[STATE] allowsPassthroughHitTesting = YES" : "[STATE] allowsPassthroughHitTesting = NO");
    return r;
}

#pragma mark - SBHIconManager 启动链

- (void)war_iconTapped:(id)icon {
    WARNote("[CHAIN] 3 SBHIconManager iconTapped:");
    [self war_iconTapped:icon];
}

- (BOOL)war_iconShouldAllowTap:(id)view {
    BOOL r = [self war_iconShouldAllowTap:view];
    WARNote(r ? "[GATE] iconShouldAllowTap -> YES" : "[GATE] iconShouldAllowTap -> NO");
    return r;
}

- (id)war_reasonToDisallow:(id)view {
    id r = [self war_reasonToDisallow:view];
    WARNote(r ? "[GATE] reasonToDisallow -> NONNIL" : "[GATE] reasonToDisallow -> nil");
    return r;
}

- (void)war_launchFromIconView:(id)view withActions:(id)actions {
    WARNote("[CHAIN] 4 SBHIconManager launchFromIconView");
    [self war_launchFromIconView:view withActions:actions];
}

- (void)war_iconModel:(id)m launchIcon:(id)i fromLocation:(id)l context:(id)c {
    WARNote("[CHAIN] 5 SBHIconManager iconModel:launchIcon");
    [self war_iconModel:m launchIcon:i fromLocation:l context:c];
}

- (BOOL)war_isTransitioning {
    BOOL r = [self war_isTransitioning];
    static BOOL last = NO;
    if (r != last) {
        WARNote(r ? "[STATE] >>> isTransitioning = YES" : "[STATE] >>> isTransitioning = NO");
        last = r;
    }
    return r;
}

- (BOOL)war_isTransitioningHome {
    BOOL r = [self war_isTransitioningHome];
    static BOOL last = NO;
    if (r != last) {
        WARNote(r ? "[STATE] >>> isTransitioningHomeScreenState = YES" : "[STATE] >>> isTransitioningHomeScreenState = NO");
        last = r;
    }
    return r;
}

- (void)war_requestsLaunchWithAction:(id)action {
    WARNote("[CHAIN] 6 mgr avocadoHostViewController:requestsLaunchWithAction:");
    [self war_requestsLaunchWithAction:action];
}

#pragma mark - Widget 托管内容触摸层

- (id)war_cancelStack {
    WARNote("[WIDGET] stack cancelTouchesForCurrentEventInHostedContent");
    return [self war_cancelStack];
}

- (id)war_cancelHost {
    WARNote("[WIDGET] host cancelTouchesForCurrentEventInHostedContent");
    return [self war_cancelHost];
}

- (void)war_updatePolicies {
    WARNote("[WIDGET] host _updateTouchDeliveryPolicies");
    [self war_updatePolicies];
}

- (void)war_requestLaunch {
    WARNote("[CHAIN] 7 host requestLaunch");
    [self war_requestLaunch];
}

- (BOOL)war_widgetHitDisabled {
    BOOL r = [self war_widgetHitDisabled];
    WARNote(r ? "[WIDGET] isWidgetHitTestingDisabled = YES" : "[WIDGET] isWidgetHitTestingDisabled = NO");
    return r;
}

- (void)war_updateWidgetHitTesting {
    WARNote("[WIDGET] stack _updateWidgetViewHitTesting");
    [self war_updateWidgetHitTesting];
}

@end

%ctor {
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    if (![bid isEqualToString:@"com.apple.springboard"]) return;

    // 本次会话清空日志
    FILE *f = fopen("/var/jb/tmp/war_diag.txt", "w");
    if (f) fclose(f);
    WARNote("=== v1.0.4 DIAG (fixed swizzle, no behavior change) ===");
    WARReloadPrefs();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        (CFNotificationCallback)WARReloadPrefs,
        CFSTR("com.roxy.widgetanimrestore/prefschanged"),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);

    // SBIconView：点击手势 + tap 总开关 + hitTest 状态
    Class iconView = objc_getClass("SBIconView");
    WARSwizzle(iconView, @selector(performTap), @selector(war_performTap), "OK 1 performTap");
    WARSwizzle(iconView, NSSelectorFromString(@"_handleTap"), @selector(war_handleTap), "OK 2 _handleTap");
    WARSwizzle(iconView, @selector(gestureRecognizer:shouldReceiveTouch:),
               @selector(war_shouldReceiveTouch:touch:), "OK 3 shouldReceiveTouch");
    WARSwizzle(iconView, @selector(gestureRecognizerShouldBegin:),
               @selector(war_gestureShouldBegin:), "OK 4 gestureShouldBegin");
    WARSwizzle(iconView, NSSelectorFromString(@"_delegateTapAllowed"),
               @selector(war_delegateTapAllowed), "OK 5 _delegateTapAllowed");
    WARSwizzle(iconView, NSSelectorFromString(@"isCustomIconImageViewHitTestingDisabled"),
               @selector(war_customHitDisabled), "OK 6 isCustomHitDisabled");
    WARSwizzle(iconView, NSSelectorFromString(@"setCustomIconImageViewHitTestingDisabled:"),
               @selector(war_setCustomHitDisabled:), "OK 7 setCustomHitDisabled");
    WARSwizzle(iconView, NSSelectorFromString(@"allowsPassthroughHitTesting"),
               @selector(war_allowsPassthrough), "OK 8 allowsPassthrough");

    // SBHIconManager：iconTapped -> launch 链 + 转场状态
    Class mgr = objc_getClass("SBHIconManager");
    WARSwizzle(mgr, @selector(iconTapped:), @selector(war_iconTapped:), "OK 9 iconTapped");
    WARSwizzle(mgr, NSSelectorFromString(@"iconShouldAllowTap:"),
               @selector(war_iconShouldAllowTap:), "OK 10 iconShouldAllowTap");
    WARSwizzle(mgr, NSSelectorFromString(@"reasonToDisallowTapOnIconView:"),
               @selector(war_reasonToDisallow:), "OK 11 reasonToDisallow");
    WARSwizzle(mgr, NSSelectorFromString(@"launchFromIconView:withActions:"),
               @selector(war_launchFromIconView:withActions:), "OK 12 launchFromIconView");
    WARSwizzle(mgr, NSSelectorFromString(@"iconModel:launchIcon:fromLocation:context:"),
               @selector(war_iconModel:launchIcon:fromLocation:context:), "OK 13 iconModel:launchIcon");
    WARSwizzle(mgr, NSSelectorFromString(@"isTransitioning"),
               @selector(war_isTransitioning), "OK 14 isTransitioning");
    WARSwizzle(mgr, NSSelectorFromString(@"isTransitioningHomeScreenState"),
               @selector(war_isTransitioningHome), "OK 15 isTransitioningHome");
    WARSwizzle(mgr, NSSelectorFromString(@"avocadoHostViewController:requestsLaunchWithAction:"),
               @selector(war_requestsLaunchWithAction:), "OK 16 requestsLaunchWithAction");

    // Widget 托管内容层：触摸取消 / 深链启动
    Class stack = objc_getClass("SBHWidgetStackViewController");
    WARSwizzle(stack, NSSelectorFromString(@"cancelTouchesForCurrentEventInHostedContent"),
               @selector(war_cancelStack), "OK 17 stack cancelTouches");
    WARSwizzle(stack, NSSelectorFromString(@"isWidgetHitTestingDisabled"),
               @selector(war_widgetHitDisabled), "OK 18 isWidgetHitDisabled");
    WARSwizzle(stack, NSSelectorFromString(@"_updateWidgetViewHitTesting"),
               @selector(war_updateWidgetHitTesting), "OK 19 updateWidgetHitTesting");

    Class host = objc_getClass("CHUISAvocadoHostViewController");
    WARSwizzle(host, NSSelectorFromString(@"cancelTouchesForCurrentEventInHostedContent"),
               @selector(war_cancelHost), "OK 20 host cancelTouches");
    WARSwizzle(host, NSSelectorFromString(@"_updateTouchDeliveryPolicies"),
               @selector(war_updatePolicies), "OK 21 host updatePolicies");
    WARSwizzle(host, NSSelectorFromString(@"requestLaunch"),
               @selector(war_requestLaunch), "OK 22 host requestLaunch");
}
