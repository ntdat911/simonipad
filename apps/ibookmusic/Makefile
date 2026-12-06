export THEOS = /home/vscode/theos
ARCHS = armv7 armv7s
TARGET = iphone:clang:latest:8.4
INSTALL_TARGET_PROCESSES = iBooks

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = iBookMusic
iBookMusic_FILES = Tweak.x
iBookMusic_FRAMEWORKS = UIKit Foundation AVFoundation CoreGraphics CoreMedia
iBookMusic_CFLAGS = -fobjc-arc

include $(THEOS_MAKE_PATH)/tweak.mk
