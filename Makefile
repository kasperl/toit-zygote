# Copyright (C) 2023 Kasper Lund.
# Use of this source code is governed by a Zero-Clause BSD license that can
# be found in the LICENSE file.

CHIP            ?= esp32
TOIT            ?= toit
SDK_VERSION     ?= $(shell $(TOIT) version)
# The default 1a0000 OTA slot (~1.62 MiB) is ~6 KiB too small to hold
# both the app and setup containers on recent Toit SDKs; use the
# 1c0000 (~1.75 MiB) variant published by toitlang/envelopes.
ENVELOPE_NAME   ?= firmware-$(CHIP)-ota-1c0000
ENVELOPE_URL    ?= https://github.com/toitlang/envelopes/releases/download/$(SDK_VERSION)/$(ENVELOPE_NAME).envelope.gz
ENVELOPE_SHA256 ?=
BASE_ENVELOPE    = build/firmware-base-$(SDK_VERSION)-$(ENVELOPE_NAME).envelope
ASSETS          ?=

LIB_SOURCES      = $(wildcard src/*.toit)
EXAMPLE_SOURCES  = $(wildcard examples/*.toit)
TEST_SOURCES     = $(wildcard tests/*.toit)
E2E_SOURCES      = $(wildcard tests/e2e/*.toit)

.PHONY: all
all: analyze test

.PHONY: firmware
firmware: build/firmware.envelope

.PHONY: e2e-firmware
e2e-firmware: build/e2e-firmware.envelope

.PHONY: snapshots
snapshots: build/app.snapshot build/setup.snapshot build/e2e-app.snapshot build/e2e-setup.snapshot

.PHONY: clean
clean:
	rm -rf build

#############################################################################
# Tests & analysis
#############################################################################

.PHONY: install-pkgs
install-pkgs: rebuild-cmake
	$(TOIT) pkg install
	cd examples && $(TOIT) pkg install
	cd tests/e2e && $(TOIT) pkg install
	cmake --build build --target install-pkgs

.PHONY: analyze
analyze: install-pkgs
	$(TOIT) analyze --Werror $(LIB_SOURCES)
	cd examples && $(TOIT) analyze --Werror $(patsubst examples/%,%,$(EXAMPLE_SOURCES))
	cd tests && $(TOIT) analyze --Werror $(patsubst tests/%,%,$(TEST_SOURCES))
	cd tests/e2e && $(TOIT) analyze --Werror $(patsubst tests/e2e/%,%,$(E2E_SOURCES))

.PHONY: test
test: install-pkgs
	cmake --build build --target check

.PHONY: rebuild-cmake
rebuild-cmake:
	mkdir -p build
	cmake -B build -DCMAKE_BUILD_TYPE=Debug

#############################################################################
# Firmware demo & E2E
#############################################################################

$(BASE_ENVELOPE):
	mkdir -p $(dir $@)
	curl -fsSL $(ENVELOPE_URL) -o $@.gz.tmp
	if [ -n "$(ENVELOPE_SHA256)" ]; then \
	  echo "$(ENVELOPE_SHA256)  $@.gz.tmp" | sha256sum -c -; \
	else \
	  echo "WARNING: ENVELOPE_SHA256 not set; skipping checksum verification"; \
	fi
	gunzip -c $@.gz.tmp > $@.tmp
	rm -f $@.gz.tmp
	mv $@.tmp $@

build/portal.assets: assets/index.html assets/style.css
	mkdir -p $(dir $@)
	rm -f $@
	$(TOIT) tool assets -e $@ create
	$(TOIT) tool assets -e $@ add index.html assets/index.html
	$(TOIT) tool assets -e $@ add style.css assets/style.css

build/firmware.envelope: build/app.snapshot build/setup.snapshot $(BASE_ENVELOPE)
	mkdir -p $(dir $@)
	cp $(BASE_ENVELOPE) $@
	$(TOIT) tool firmware -e $@ container install app build/app.snapshot
	$(TOIT) tool firmware -e $@ container install setup build/setup.snapshot $(if $(ASSETS),--assets $(ASSETS))

build/e2e-firmware.envelope: build/e2e-app.snapshot build/e2e-setup.snapshot $(BASE_ENVELOPE)
	mkdir -p $(dir $@)
	cp $(BASE_ENVELOPE) $@
	$(TOIT) tool firmware -e $@ container install app build/e2e-app.snapshot
	$(TOIT) tool firmware -e $@ container install setup build/e2e-setup.snapshot

build/app.snapshot: $(EXAMPLE_SOURCES) $(LIB_SOURCES) package.lock
	mkdir -p $(dir $@)
	cd examples && $(TOIT) compile -O2 --snapshot -o ../$@ app.toit

build/setup.snapshot: $(EXAMPLE_SOURCES) $(LIB_SOURCES) package.lock
	mkdir -p $(dir $@)
	cd examples && $(TOIT) compile -O2 --snapshot -o ../$@ setup.toit

build/e2e-app.snapshot: $(E2E_SOURCES) $(LIB_SOURCES) package.lock
	mkdir -p $(dir $@)
	cd tests/e2e && $(TOIT) compile -O2 --snapshot -o ../../$@ e2e-app.toit

build/e2e-setup.snapshot: $(E2E_SOURCES) $(LIB_SOURCES) package.lock
	mkdir -p $(dir $@)
	cd tests/e2e && $(TOIT) compile -O2 --snapshot -o ../../$@ e2e-setup.toit
