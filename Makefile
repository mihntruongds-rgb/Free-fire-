ARCHS = arm64 arm64e
TARGET = iphone:clang:latest:14.0
include $(THEOS)/makefiles/common.mk

TWEAK_NAME = SwiftSoftware
SwiftSoftware_FILES = Tweak.xm AntiCheat7.xm
SwiftSoftware_CFLAGS = -fobjc-arc
SwiftSoftware_FRAMEWORKS = UIKit Foundation Security AdSupport PhotosUI QuartzCore
SwiftSoftware_LIBRARIES = substrate

include $(THEOS)/makefiles/tweak.mk
