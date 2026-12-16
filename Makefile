.DEFAULT_GOAL := debug_local_platform

VERSION ?= "0.0.0"
PREFIX ?= "./zig-out"

debug_local_platform:
	zig build -Dcpu=baseline --prefix $(PREFIX)

release:
	@echo "Building OpenTitus $(VERSION)"
	zig build --release=small -Dtarget=x86_64-linux-gnu.2.27 -Dcpu=baseline -Dversion=$(VERSION) --prefix $(PREFIX)
	zig build --release=small -Dtarget=x86_64-windows -Dcpu=baseline -Dversion=$(VERSION) --prefix $(PREFIX)

# Needs a Mac with Xcode or its command line tools. Builds a universal binary for Apple Silicon and Intel Macs.
SDKROOT ?= $(shell xcrun --show-sdk-path 2>/dev/null)

release_macos:
	@echo "Building OpenTitus $(VERSION) for macOS"
	zig build --release=small -Dtarget=aarch64-macos.11.0 -Dversion=$(VERSION) --sysroot $(SDKROOT) --prefix $(PREFIX)
	zig build --release=small -Dtarget=x86_64-macos.11.0 -Dcpu=baseline -Dversion=$(VERSION) --sysroot $(SDKROOT) --prefix ./zig-out-x86_64
	lipo -create $(PREFIX)/opentitus ./zig-out-x86_64/opentitus -output $(PREFIX)/opentitus.universal
	mv $(PREFIX)/opentitus.universal $(PREFIX)/opentitus
	rm -rf ./zig-out-x86_64

test:
	@echo "Running tests..."
	zig build test --summary all

# Clean target
clean:
	@echo "Removing artifacts..."
	rm -f $(PREFIX)/opentitus
	rm -f $(PREFIX)/opentitus.exe
	rm -f $(PREFIX)/TITUS/README.txt
	rm -f $(PREFIX)/MOKTAR/README.txt

# Phony targets
.PHONY: debug_local_platform clean test release release_macos
