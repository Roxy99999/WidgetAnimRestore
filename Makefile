# ============================================================
# 小组件动画恢复 — rootless (Dopamine) 编译配置
# ============================================================

# 使用编译机上最新的 iOS SDK，最低部署版本 15.0（覆盖 15.4.1）
TARGET := iphone:clang:latest:15.0
# iPhone 12 mini 是 A14（arm64e），SpringBoard 是 arm64e 二进制。
# 纯 arm64 dylib 会被 dyld 静默拒载，必须编出 arm64 + arm64e 的 fat dylib。
ARCHS = arm64 arm64e

# Dopamine 是无根越狱，必须启用 rootless scheme
THEOS_PACKAGE_SCHEME = rootless

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = WidgetAnimRestore
WidgetAnimRestore_FILES = Tweak.x
WidgetAnimRestore_CFLAGS = -fobjc-arc
# rootless 下 dylib 依赖 @rpath/CydiaSubstrate.framework/CydiaSubstrate，
# 必须显式写入 rpath，否则 dyld 找不到 substrate，tweak 不会被加载。
WidgetAnimRestore_LDFLAGS += -Wl,-rpath,/var/jb/usr/lib -Wl,-rpath,/var/jb/Library/Frameworks

include $(THEOS_MAKE_PATH)/tweak.mk

# 设置面板子工程
SUBPROJECTS += prefs
include $(THEOS_MAKE_PATH)/aggregate.mk

# 安装后自动 respring
after-install::
	install.exec "killall -9 SpringBoard"
