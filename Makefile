VERSION := 0.3.1
# A certificate name, or "-" for an ad hoc signature. With "-", macOS asks for
# the screen recording permission again after each build. local.mk is not in
# git, and can hold "SIGN := <certificate name>".
-include local.mk
SIGN ?= -
DOTNET ?= dotnet
BUILD ?= build

CFLAGS := -O2 -std=gnu17 -fobjc-arc -Isrc -arch arm64 -mmacosx-version-min=14.0 \
          -Wall -Wextra -Werror -Wno-unused-parameter
LDLIBS := $(addprefix -framework ,AppKit CoreGraphics CoreMedia CoreVideo Network \
          ScreenCaptureKit Security ServiceManagement VideoToolbox)
HEADERS := $(wildcard src/*.h) Makefile
# Spotlight skips ".noindex" folders: a second Ghostpane in the app list is
# confusing, and macOS may give it the permissions meant for the installed one.
PRIVATE := $(BUILD)/app.noindex
APP := $(PRIVATE)/Ghostpane.app

all: $(APP)

$(APP): src/app.m src/display.m src/link.m src/stream.m src/window.m mac/Info.plist $(BUILD)/Ghostpane.icns $(HEADERS)
	mkdir -p $@/Contents/MacOS $@/Contents/Resources
	clang $(CFLAGS) $(filter src/%.m,$^) $(LDLIBS) -o $@/Contents/MacOS/Ghostpane
	sed 's/VERSION/$(VERSION)/' mac/Info.plist > $@/Contents/Info.plist
	cp $(BUILD)/Ghostpane.icns $@/Contents/Resources
	codesign --force --options runtime --sign "$(SIGN)" $@

$(BUILD)/icon: mac/icon.m
	mkdir -p $(BUILD)
	clang $(CFLAGS) $< -framework AppKit -o $@

$(BUILD)/Ghostpane.icns: $(BUILD)/icon
	rm -rf $(BUILD)/Ghostpane.iconset && mkdir $(BUILD)/Ghostpane.iconset
	for s in 16 32 128 256 512; do \
	  $(BUILD)/icon $$s $(BUILD)/Ghostpane.iconset/icon_$${s}x$$s.png && \
	  $(BUILD)/icon $$((s * 2)) $(BUILD)/Ghostpane.iconset/icon_$${s}x$$s@2x.png || exit 1; done
	iconutil -c icns $(BUILD)/Ghostpane.iconset -o $@

dmg: $(APP)
	rm -rf $(PRIVATE)/dmg $(BUILD)/Ghostpane-$(VERSION).dmg && mkdir $(PRIVATE)/dmg
	cp -R $(APP) $(PRIVATE)/dmg && ln -s /Applications $(PRIVATE)/dmg/Applications
	hdiutil create -quiet -volname Ghostpane -srcfolder $(PRIVATE)/dmg -format UDZO $(BUILD)/Ghostpane-$(VERSION).dmg

$(BUILD)/link_test: tests/link_test.m src/link.m src/stream.m $(HEADERS)
	mkdir -p $(BUILD)
	clang $(CFLAGS) $(filter %.m,$^) $(LDLIBS) -o $@

$(BUILD)/hevc_check: tests/hevc_check.m
	mkdir -p $(BUILD)
	clang $(CFLAGS) $< $(LDLIBS) -o $@

$(BUILD)/window_test: tests/window_test.m src/window.m $(HEADERS)
	mkdir -p $(BUILD)
	clang $(CFLAGS) $(filter %.m,$^) $(LDLIBS) -o $@

test: $(BUILD)/link_test $(BUILD)/hevc_check $(BUILD)/window_test
	$(BUILD)/window_test $(BUILD)
	$(DOTNET) build windows/Tests/FakePc.csproj -v quiet
	PATH="$$(dirname "$$(command -v $(DOTNET))"):$$PATH" \
	  python3 tests/run.py windows/Tests/bin/Debug/net10.0/FakePc.dll

# Shows a virtual display for a few seconds.
test-app: $(APP) test
	PATH="$$(dirname "$$(command -v $(DOTNET))"):$$PATH" \
	  python3 tests/app.py windows/Tests/bin/Debug/net10.0/FakePc.dll

clean:
	rm -rf $(BUILD) windows/*/bin windows/*/obj

.PHONY: all dmg test test-app clean
