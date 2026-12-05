ARCHS = armv7 armv7s
TARGET = iphone:clang:latest:8.4

include $(THEOS)/makefiles/common.mk

APPLICATION_NAME = SimonRadio

SimonRadio_FILES = main.m AppDelegate.m RadioViewController.m
SimonRadio_FRAMEWORKS = UIKit Foundation AVFoundation MediaPlayer
SimonRadio_CFLAGS = -fobjc-arc
SimonRadio_CODESIGN_FLAGS = -Sentitlements.plist

include $(THEOS_MAKE_PATH)/application.mk

after-stage::
	chmod 755 $(THEOS_STAGING_DIR)/Applications $(THEOS_STAGING_DIR)/Applications/SimonRadio.app $(THEOS_STAGING_DIR)/Applications/SimonRadio.app/SimonRadio
	chmod 644 $(THEOS_STAGING_DIR)/Applications/SimonRadio.app/*.png $(THEOS_STAGING_DIR)/Applications/SimonRadio.app/Info.plist
