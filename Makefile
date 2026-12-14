TWEAK_NAME = SwiftSoftware
SwiftSoftware_FILES = Tweak.xm
SwiftSoftware_CFLAGS = -fobjc-arc
SwiftSoftware_FRAMEWORKS = UIKit Foundation Security AdSupport
SwiftSoftware_LIBRARIES = substrate

include $(THEOS)/makefiles/tweak.mk
