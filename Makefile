# ReglowPad: an old iPad as an extra display for the Mac, over USB or Wi-Fi. Needs only the Xcode Command Line Tools.
#   make install       Mac app: build, copy to /Applications and open it
#   make deb           iPad app + backlight tweak as a Cydia package, and the Cydia source in build/ipad/repo
#   make ipad-install  install that package on a jailbroken iPad over SSH, then restart SpringBoard
#   make test          the Wi-Fi channel, the bit rate control, and the Mac app against a simulated iPad
#   make release       Mac app zip and iPad package in build/release

-include local.mk  # optional, untracked: SIGN, SIGN_KEYCHAIN, IPAD_SSH

# A stable identity, even self-signed, keeps the Screen Recording permission across rebuilds; ad hoc ("-") loses it.
SIGN    ?= -
SIGN_KEYCHAIN ?=
CODESIGN := codesign -f -s "$(SIGN)" $(if $(SIGN_KEYCHAIN),--keychain "$(SIGN_KEYCHAIN)")
APP     := build/ReglowPad.app
SWIFT   := mac/main.swift mac/wifi.swift mac/ratecontrol.swift
SHARED  := shared/channel.c shared/channel.h
VERSION := $(shell plutil -extract CFBundleShortVersionString raw mac/Info.plist)

.PHONY: app install clean ipad deb ipad-install release test

build/reglowpad-%: $(SWIFT) $(SHARED) mac/bridge.h mac/CGVirtualDisplay.h
	mkdir -p build
	clang -O2 -Wall -target $*-apple-macos14.0 -c shared/channel.c -o build/channel-$*.o
	swiftc -swift-version 5 -O -module-name ReglowPad -target $*-apple-macos14.0 -import-objc-header mac/bridge.h \
		$(SWIFT) build/channel-$*.o -o $@

app: build/AppIcon.icns build/reglowpad-arm64 build/reglowpad-x86_64
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	lipo -create build/reglowpad-arm64 build/reglowpad-x86_64 -output "$(APP)/Contents/MacOS/ReglowPad"
	cp mac/Info.plist "$(APP)/Contents/"
	cp build/AppIcon.icns build/icons/MenuBarIcon.png build/icons/MenuBarIcon@2x.png "$(APP)/Contents/Resources/"
	$(CODESIGN) "$(APP)"

build/AppIcon.icns: mac/icon.swift
	rm -rf build/icons && mkdir -p build/icons
	swift mac/icon.swift build/icons
	iconutil -c icns build/icons/AppIcon.iconset -o $@

install: app
	-pkill -x ReglowPad
	rm -rf /Applications/ReglowPad.app
	cp -R "$(APP)" /Applications/
	open /Applications/ReglowPad.app

test: build/reglowpad-$(shell uname -m)
	clang -O2 -Wall -fsanitize=address,undefined shared/channel.c tests/channel_test.c -o build/channel_test
	build/channel_test
	swiftc -swift-version 5 mac/ratecontrol.swift tests/main.swift -o build/ratecontrol_test
	build/ratecontrol_test
	clang -O2 -Wall shared/channel.c tests/fake_ipad.c -framework CoreFoundation -o build/fake_ipad
	tests/wifi.sh build/reglowpad-$(shell uname -m) build/fake_ipad

clean:
	rm -rf build

# --- iPad (ipad/): jailbroken iPad, iOS 9, armv7, with the iOS 9.3 SDK from theos/sdks.

SDK9     := build/sdks/iPhoneOS9.3.sdk
SDK9_SHA := 39df195271aadab894e740ae957005b9af8090593399dffc9aa6204008de3cc1
IPAD_APP := build/ipad/ReglowPad.app
TWEAK    := build/ipad/ReglowPadBacklight.dylib
# -marm: today's linker drops the Thumb bit from pointers to functions, so Thumb code (the default) crashes when iOS
# calls it, and the tweak takes SpringBoard down with it.
IOS      := -target armv7-apple-ios9.0 -isysroot $(SDK9) -O2 -Wall -marm
# The iPad's OpenSSH 6.7 only offers ssh-rsa host keys. IPAD_SSH in local.mk: this with the iPad's own address.
IPAD_SSH ?= ssh -p 2222 -o HostKeyAlgorithms=+ssh-rsa root@127.0.0.1

# Two repairs to the SDK: today's linker takes stubs that also list Intel for simulator ones, and theos left out
# liblaunch.tbd, which libSystem re-exports, and the memory functions, which we put there (libSystem has them all).
$(SDK9):
	mkdir -p build/sdks
	curl -fL https://github.com/theos/sdks/releases/download/master-146e41f/iPhoneOS9.3.sdk.tar.xz -o build/sdks/sdk.tar.xz
	echo "$(SDK9_SHA)  build/sdks/sdk.tar.xz" | shasum -a 256 -c
	mkdir -p build/sdks/new && tar -xJf build/sdks/sdk.tar.xz -C build/sdks/new
	find build/sdks/new -name '*.tbd' -type f -print0 | xargs -0 perl -pi -e \
		's/\[ *(?:i386|x86_64)(?:, *(?:i386|x86_64))* *\]/[ armv7s ]/; s/, *(?:i386|x86_64)\b//g if /archs:/'
	printf -- '---\narchs: [ armv7, armv7s, arm64 ]\nplatform: ios\ninstall-name: /usr/lib/system/liblaunch.dylib\ncurrent-version: 765.1.8\ncompatibility-version: 1\nexports:\n  - archs: [ armv7, armv7s, arm64 ]\n    symbols: [ _memcpy, _memmove, _memset, _memcmp, _bzero ]\n...\n' \
		> build/sdks/new/iPhoneOS9.3.sdk/usr/lib/system/liblaunch.tbd
	mv build/sdks/new/iPhoneOS9.3.sdk $@

ipad: $(IPAD_APP)/ReglowPad

$(IPAD_APP)/ReglowPad: ipad/main.m ipad/Info.plist $(SHARED) build/AppIcon.icns | $(SDK9)
	mkdir -p $(IPAD_APP)
	clang $(IOS) -fobjc-arc -framework Foundation -framework UIKit -framework AVFoundation -framework CoreMedia \
		-framework CoreGraphics -framework CFNetwork ipad/main.m shared/channel.c -o $@
	cp ipad/Info.plist build/icons/AppIcon76x76*.png build/icons/AppIcon83.5x83.5*.png $(IPAD_APP)/
	codesign -f -s - $(IPAD_APP)

# ReglowPad Backlight, loaded into SpringBoard: only SpringBoard may switch the backlight off.
$(TWEAK): ipad/backlight.m | $(SDK9)
	mkdir -p build/ipad
	clang $(IOS) -dynamiclib -framework Foundation -F$(SDK9)/System/Library/PrivateFrameworks \
		-framework BackBoardServices ipad/backlight.m -o $@
	codesign -f -s - $@

deb: ipad $(TWEAK)
	python3 -I ipad/package.py $(IPAD_APP) $(TWEAK) build/icons/AppIcon76x76@2x.png build/ipad/repo

ipad-install: deb
	cat build/ipad/repo/debs/reglowpad_*.deb | $(IPAD_SSH) \
		'cat > /tmp/reglowpad.deb && dpkg -i /tmp/reglowpad.deb && rm /tmp/reglowpad.deb && killall -9 SpringBoard'

release: app deb
	rm -rf build/release && mkdir -p build/release
	ditto -c -k --keepParent "$(APP)" build/release/reglowpad-mac.zip
	cp build/ipad/repo/debs/*.deb build/release/
