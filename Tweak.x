//
//  小组件动画恢复 — Tweak.x   (v1.0.2)
//  目标：iOS 15.4.1 / Dopamine (rootless)
//
//  v1.0.2 修复：
//  - v1.0.1 改写了 SBIconView / SBHWidgetStackViewController 的
//    userInteractionEnabled 以及 hitTest 相关属性。SpringBoard 在 widget
//    启动动画里依赖这些状态构建背景视图，强制改写让动画走了错误分支，
//    结果背景瞬间纯黑。本版把这些全部移除，不再碰任何 view 状态。
//  - 补上 _delegateTapAllowed —— 这是 SBIconView 判断本次 tap 是否被允许的
//    总开关，之前版本漏掉了这个最直接的点。
//  - 只保留纯 tap 决策门控（返回 YES/NO，不改 view 状态），不会破坏动画。
//  - 加轻量诊断：把命中的 hook 写进 /var/jb/tmp/war_diag.txt，便于定位。
//

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSString *const kDomain = @"com.roxy.widgetanimrestore";
static BOOL warEnabled = YES;

// 轻量诊断：最多写 120 行，避免刷屏；不影响功能
static void WARNote(const char *tag) {
    static int count = 0;
    if (count++ >= 120) return;
    FILE *f = fopen("/var/jb/tmp/war_diag.txt", "a");
    if (f) {
        fprintf(f, "%s\n", tag);
        fclose(f);
    }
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

// 用运行时特征判断是不是 widget：SBIconView 的 customIconImageViewController
// 只有 widget 才有，不依赖可能在 15.4.1 改名的私有类名。
static BOOL WARIsWidgetView(id view) {
    if (!view) return NO;
    SEL sel = NSSelectorFromString(@"customIconImageViewController");
    if (![view respondsToSelector:sel]) return NO;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    id vc = [view performSelector:sel];
#pragma clang diagnostic pop
    return vc != nil;
}

// icon 模型层判断（SBHIconManager 回调传进来的是 icon 模型，不是 view）
static BOOL WARIsWidgetIcon(id icon) {
    if (!icon) return NO;
    static dispatch_once_t once;
    static NSArray *names;
    dispatch_once(&once, ^{
        names = @[@"SBWidgetIcon", @"SBHWidgetIcon", @"SBWidgetStackIcon", @"SBTodayWidgetIcon"];
    });
    for (NSString *name in names) {
        Class c = objc_getClass(name.UTF8String);
        if (c && [icon isKindOfClass:c]) return YES;
    }
    // 兜底：很多 widget icon 都有 isWidget 方法
    if ([icon respondsToSelector:NSSelectorFromString(@"isWidget")]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        id v = [icon performSelector:NSSelectorFromString(@"isWidget")];
#pragma clang diagnostic pop
        if ([v isKindOfClass:[NSNumber class]] && [v boolValue]) return YES;
    }
    return NO;
}

static BOOL WARFreeView(id view) {
    if (!warEnabled) return NO;
    if (WARIsWidgetView(view)) return YES;
    id icon = nil;
    @try { icon = [view valueForKey:@"icon"]; } @catch (__unused NSException *e) {}
    return WARIsWidgetIcon(icon);
}

%ctor {
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    if (![bid isEqualToString:@"com.apple.springboard"]) return;

    WARNote("===CTOR loaded===");
    WARReloadPrefs();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        (CFNotificationCallback)WARReloadPrefs,
        CFSTR("com.roxy.widgetanimrestore/prefschanged"),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}

// 只保留纯 tap 门控：这些方法只返回 YES/NO，不改写任何 view 状态或属性，
// 因此不会影响 SpringBoard 的启动动画渲染（背景变黑的根因就在这里）。
%hook SBIconView

// tap 总开关：SBIconView 通过它判断本次点击是否被 delegate 允许。
- (BOOL)_delegateTapAllowed {
    if (WARFreeView(self)) {
        WARNote("_delegateTapAllowed -> YES (widget)");
        return YES;
    }
    return %orig;
}

// tap 手势的两个 delegate 门控
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if (WARFreeView(self)) {
        WARNote("shouldReceiveTouch -> YES (widget)");
        return YES;
    }
    return %orig;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    if (WARFreeView(self)) {
        WARNote("gestureShouldBegin -> YES (widget)");
        return YES;
    }
    return %orig;
}

%end

%hook SBHIconManager

- (BOOL)iconShouldAllowTap:(id)icon {
    if (warEnabled && WARIsWidgetIcon(icon)) {
        WARNote("iconShouldAllowTap -> YES (widget)");
        return YES;
    }
    return %orig;
}

- (id)reasonToDisallowTapOnIconView:(id)view {
    if (WARFreeView(view)) {
        WARNote("reasonToDisallow -> nil (widget)");
        return nil;
    }
    return %orig;
}

%end
