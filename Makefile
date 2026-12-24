TARGET := iphone:clang:latest:15.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME = rootless
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = PencilChargingIndicator17
PencilChargingIndicator17_FILES = Tweak.m
PencilChargingIndicator17_CFLAGS = -fobjc-arc -fno-exceptions
PencilChargingIndicator17_FRAMEWORKS = UIKit QuartzCore CoreGraphics

include $(THEOS_MAKE_PATH)/tweak.mk
