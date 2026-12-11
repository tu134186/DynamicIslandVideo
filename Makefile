ARCHS = arm64 arm64e
TARGET = iphone:clang:latest:15.0
THEOS_PACKAGE_SCHEME = rootless
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

SUBPROJECTS += DIVPrefs

TWEAK_NAME = DIV
DIV_FILES = Tweak.xm
DIV_CFLAGS = -fobjc-arc
DIV_FRAMEWORKS = UIKit Foundation QuartzCore AVFoundation CoreMedia

include $(THEOS_MAKE_PATH)/tweak.mk
include $(THEOS_MAKE_PATH)/aggregate.mk
