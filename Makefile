VERSION := 0.2.0
# A certificate name, or "-" for an ad hoc signature. With "-", macOS asks for
# the screen recording permission again after each build.
SIGN ?= -
DOTNET ?= dotnet

CFLAGS := -O2 -g -std=gnu17 -fobjc-arc -Isrc -arch arm64 -mmacosx-version-min=14.0 \
          -Wall -Wextra -Werror -Wno-unused-parameter
LDLIBS := $(addprefix -framework ,AppKit CoreGraphics CoreMedia CoreVideo Network \
          ScreenCaptureKit Security ServiceManagement VideoToolbox)
HEADERS := $(wildcard src/*.h) Makefile
APP := build/Ghostpane.app

all: $(APP)

$(APP): src/app.m src/display.m src/link.m src/stream.m mac/Info.plist build/Ghostpane.icns $(HEADERS)
	mkdir -p $@/Contents/MacOS $@/Contents/Resources
	clang $(CFLAGS) $(filter src/%.m,$^) $(LDLIBS) -o $@/Contents/MacOS/Ghostpane
	sed 's/VERSION/$(VERSION)/' mac/Info.plist > $@/Contents/Info.plist
	cp build/Ghostpane.icns $@/Contents/Resources
	codesign --force --options runtime --sign "$(SIGN)" $@

build/icon: mac/icon.m
	mkdir -p build
	clang $(CFLAGS) $< -framework AppKit -o $@

build/Ghostpane.icns: build/icon
	rm -rf build/Ghostpane.iconset && mkdir build/Ghostpane.iconset
	for s in 16 32 128 256 512; do \
	  ./build/icon $$s build/Ghostpane.iconset/icon_$${s}x$$s.png && \
	  ./build/icon $$((s * 2)) build/Ghostpane.iconset/icon_$${s}x$$s@2x.png || exit 1; done
	iconutil -c icns build/Ghostpane.iconset -o $@

dmg: $(APP)
	rm -rf build/dmg build/Ghostpane-$(VERSION).dmg && mkdir build/dmg
	cp -R $(APP) build/dmg && ln -s /Applications build/dmg/Applications
	hdiutil create -quiet -volname Ghostpane -srcfolder build/dmg -format UDZO build/Ghostpane-$(VERSION).dmg

build/link_test: tests/link_test.m src/link.m src/stream.m $(HEADERS)
	mkdir -p build
	clang $(CFLAGS) $(filter %.m,$^) $(LDLIBS) -o $@

build/hevc_check: tests/hevc_check.m
	mkdir -p build
	clang $(CFLAGS) $< $(LDLIBS) -o $@

test: build/link_test build/hevc_check
	$(DOTNET) build windows/Tests/FakePc.csproj -v quiet
	PATH="$$(dirname "$$(command -v $(DOTNET))"):$$PATH" \
	  python3 tests/run.py windows/Tests/bin/Debug/net10.0/FakePc.dll

# Shows a virtual display for a few seconds.
test-app: $(APP) test
	PATH="$$(dirname "$$(command -v $(DOTNET))"):$$PATH" \
	  python3 tests/app.py windows/Tests/bin/Debug/net10.0/FakePc.dll

clean:
	rm -rf build windows/*/bin windows/*/obj

.PHONY: all dmg test test-app clean
