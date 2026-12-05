ARCHS = armv7 armv7s
TARGET = iphone:clang:latest:8.4

include $(THEOS)/makefiles/common.mk

APPLICATION_NAME = BatThu

BatThu_FILES = main.m AppDelegate.m WebViewController.m
BatThu_FRAMEWORKS = UIKit Foundation
BatThu_CFLAGS = -fobjc-arc
BatThu_CODESIGN_FLAGS = -Sentitlements.plist

include $(THEOS_MAKE_PATH)/application.mk

after-stage::
	chmod 755 $(THEOS_STAGING_DIR)/Applications $(THEOS_STAGING_DIR)/Applications/BatThu.app $(THEOS_STAGING_DIR)/Applications/BatThu.app/web $(THEOS_STAGING_DIR)/Applications/BatThu.app/BatThu
	chmod 644 $(THEOS_STAGING_DIR)/Applications/BatThu.app/*.png $(THEOS_STAGING_DIR)/Applications/BatThu.app/Info.plist $(THEOS_STAGING_DIR)/Applications/BatThu.app/web/index.html
