//
//  小组件动画恢复 — Tweak.x   (v1.0.1)
//  目标：iOS 15.4.1 / Dopamine (rootless)
//  效果：从 App 上滑返回主屏幕的转场期间，桌面小组件也能立刻再次点击，
//        表现和普通 App 图标一样可以随时开关。
//
//  v1.0.1 修复：
//  - v1.0.0 用 SBWidgetIcon 类名判断是不是 widget，15.4.1 上该类名可能不同，
//    导致所有 widget 专属 hook 被跳过 → 完全无效。
//    改为用运行时特征：SBIconView 的 customIconImageViewController 只有 widget 才有。
//  - 补上最关键的 tap 手势门控 gestureRecognizer:shouldReceiveTouch: /
//    gestureRecognizerShouldBegin: 和 SBIconView 的 userInteractionEnabled。
//

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSString *const kDomain = @"com.roxy.widgetanimrestore";
static BOOL warEnabled = YES;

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

// 可靠的 widget 判断：SBIconView 的 customIconImageViewController 只有 widget 才有。
// 不依赖 SBWidgetIcon 这类在 15.4.1 可能改名的私有类名。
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

// icon 模型层判断，仅作为 tap 决策层的兜底（多个可能类名都试一遍）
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

    WARReloadPrefs();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        (CFNotificationCallback)WARReloadPrefs,
        CFSTR("com.roxy.widgetanimrestore/prefschanged"),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}

// ---------- 1. widget 堆叠视图：hitTest / 交互始终开启 ----------
%hook SBHWidgetStackViewController

- (BOOL)isWidgetHitTestingDisabled {
    if (warEnabled) return NO;
    return %orig;
}

- (BOOL)isUserInteractionEnabled {
    if (warEnabled) return YES;
    return %orig;
}

- (void)setUserInteractionEnabled:(BOOL)enabled {
    %orig(warEnabled ? YES : enabled);
}

%end

// ---------- 2. Today View / 其他 surface 的 widget 包装视图 ----------
%hook SBHMultiplexingWrapperViewController

- (BOOL)isUserInteractionEnabled {
    if (warEnabled) return YES;
    return %orig;
}

- (void)setUserInteractionEnabled:(BOOL)enabled {
    %orig(warEnabled ? YES : enabled);
}

%end

// ---------- 3. SBIconView：widget 的交互与 tap 手势全程放行 ----------
%hook SBIconView

// 系统转场时会关掉整个 iconView 的交互，这里对 widget 强制开
- (BOOL)isUserInteractionEnabled {
    if (WARFreeView(self)) return YES;
    return %orig;
}

- (void)setUserInteractionEnabled:(BOOL)enabled {
    %orig(WARFreeView(self) ? YES : enabled);
}

// 自定义图标视图（widget 内容）的 hitTest 门控
- (BOOL)isCustomIconImageViewHitTestingDisabled {
    if (WARFreeView(self)) return NO;
    return %orig;
}

- (void)setCustomIconImageViewHitTestingDisabled:(BOOL)disabled {
    %orig(WARFreeView(self) ? NO : disabled);
}

- (BOOL)allowsPassthroughHitTesting {
    if (WARFreeView(self)) return YES;
    return %orig;
}

// 关键：tap 手势的 delegate 门控。转场期间点击被拒最可能发生在这里。
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if (WARFreeView(self)) return YES;
    return %orig;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    if (WARFreeView(self)) return YES;
    return %orig;
}

%end

// ---------- 4. tap 决策层：只对 widget 放宽 ----------
%hook SBHIconManager

- (BOOL)iconShouldAllowTap:(id)icon {
    if (warEnabled && WARIsWidgetIcon(icon)) return YES;
    return %orig;
}

- (id)reasonToDisallowTapOnIconView:(id)view {
    if (WARFreeView(view)) return nil;
    return %orig;
}

%end
