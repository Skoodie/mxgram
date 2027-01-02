ARCHS = arm64
TARGET = iphone:16.5:14.0

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = Mx

$(TWEAK_NAME)_FILES = $(shell find Sources \( -name '*.swift' -o -name '*.m' -o -name '*.xm' \))
$(TWEAK_NAME)_SWIFTFLAGS = -ISources/tgapiC/include -Osize
MX_GIT_COMMIT := $(shell git rev-parse --short HEAD 2>/dev/null || echo unknown)
# Packaging may supply the actual feed version. A dylib-only build leaves it
# unknown; never derive this from the host app or from repo.json.
MX_TWEAK_VERSION ?= 1.2.0
MX_RELEASE_VERSION ?=
$(TWEAK_NAME)_CFLAGS = -fobjc-arc -ISources/tgapiC/include -ISources/compat -Wno-deprecated-declarations -Os -DMX_BUILD_COMMIT=\"$(MX_GIT_COMMIT)\" -DMX_BUILD_VERSION=\"$(MX_TWEAK_VERSION)\" -DMX_RELEASE_VERSION=\"$(MX_RELEASE_VERSION)\"
$(TWEAK_NAME)_CCFLAGS = -Wno-#warnings
$(TWEAK_NAME)_LDFLAGS = -Wl,-dead_strip
$(TWEAK_NAME)_FRAMEWORKS = CoreServices CoreLocation UserNotifications ImageIO
$(TWEAK_NAME)_LIBRARIES = z
$(TWEAK_NAME)_LOGOS_DEFAULT_GENERATOR = internal
$(TWEAK_NAME)_RESOURCE_FILES = Sources/tgapi/Resources

# Copy Mx.bundle manually during the packaging step
after-stage::
	@echo ">>> Copying Mx.bundle into .deb package..."
	@mkdir -p $(THEOS_STAGING_DIR)/Library/Application\ Support/Mx
	@cp -a Mx.bundle $(THEOS_STAGING_DIR)/Library/Application\ Support/Mx

include $(THEOS_MAKE_PATH)/tweak.mk

# Also copy the .dylib into packages/ for direct sideload use
after-package::
	@mkdir -p packages
	@cp -f $(THEOS_OBJ_DIR)/Mx.dylib packages/Mx.dylib
	@echo ">>> .dylib copied to packages/Mx.dylib"
