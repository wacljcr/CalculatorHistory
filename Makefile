TARGET := iphone:clang:14.5:14.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME = roothide
INSTALL_TARGET_PROCESSES = Calculator

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = CalculatorHistory
CalculatorHistory_FILES = code/Tweak.m
CalculatorHistory_CFLAGS = -fobjc-arc -fobjc-exceptions -Wno-deprecated-declarations
CalculatorHistory_FRAMEWORKS = UIKit Foundation

include $(THEOS_MAKE_PATH)/tweak.mk
