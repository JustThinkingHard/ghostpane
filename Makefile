CFLAGS := -O2 -g -Wall -Wextra -Werror -Wno-unused-parameter
OBJCFLAGS := -std=gnu17 -fobjc-arc
LDLIBS := $(addprefix -framework ,AppKit CoreGraphics CoreMedia CoreVideo ScreenCaptureKit VideoToolbox)
SRCS := src/main.m src/stream.m src/net.c

build/ghostpane: $(SRCS) $(wildcard src/*.h) Makefile
	@mkdir -p build
	clang $(CFLAGS) $(OBJCFLAGS) $(SRCS) $(LDLIBS) -o $@

.PHONY: clean
clean:
	rm -rf build
