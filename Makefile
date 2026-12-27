CONTENTS := build/Vein.app/Contents
EXE := $(CONTENTS)/MacOS/Vein
RESOURCES := $(CONTENTS)/Resources
SUITES := $(patsubst tests/%.sh,%,$(wildcard tests/*.sh))
SUITE_TARGETS := $(addprefix test/,$(SUITES))
VEIN_VM ?= $(HOME)/.local/bin/vein-vm

# ==================================================================================== #
# HELPERS
# ==================================================================================== #

.DEFAULT_GOAL := help
# Blood commands share build output, and desktop tests share keyboard focus.
.NOTPARALLEL:

# $(call section,<ANSI color>,<title>)
define section
	@printf '\n\033[1;$(1)m%s\033[0m\n' '────────────────────────────────────────────────────'
	@printf '\033[1;$(1)m $(2)\033[0m\n'
	@printf '\033[1;$(1)m%s\033[0m\n' '────────────────────────────────────────────────────'
endef

# Read the ## documentation below, filtering by target prefix.
define print_targets
	@awk -F': ' 'index($$0, "## $(1)") == 1 { printf "  \033[36m%-18s\033[0m %s\n", substr($$1, 4), $$2 }' $(MAKEFILE_LIST)
endef

## help: show this help message
.PHONY: help
help:
	$(call section,33,📖 HELP)
	$(call print_targets,help)
	$(call section,36,🩸 APP)
	$(call print_targets,app/)
	$(call section,32,🧪 TESTS)
	$(call print_targets,test/)
	$(call section,35,📦 PACKAGING)
	$(call print_targets,package/)

.PHONY: app/help package/help
app/help package/help: %/help:
	@echo 'Usage:'
	$(call print_targets,$*/)

# ==================================================================================== #
# APP
# ==================================================================================== #

## app/help: show the app commands
## app/build: build and sign build/Vein.app locally (make build)
.PHONY: app/build build
build: app/build
app/build:
	mkdir -p $(CONTENTS)/MacOS $(RESOURCES)
	$(BUILD_TIMER) MACOSX_DEPLOYMENT_TARGET=15.0 blood build --target macos-arm64 -o $(EXE)
	cp native/Info.plist $(CONTENTS)/
	cp native/Media.js $(RESOURCES)/
	cp assets/icons/vein.icns assets/start.html assets/icons/png/256x256.png $(RESOURCES)/
	cp native/Find.js $(RESOURCES)/
	codesign --force --sign - build/Vein.app

## app/run: build and open Vein on this desktop (make run)
.PHONY: app/run run
run: app/run
app/run: app/build
	$(EXE)

# ==================================================================================== #
# TESTS
# ==================================================================================== #

## test/help: list the test commands and available suites
.PHONY: test/help
test/help:
	@echo 'Usage:'
	$(call print_targets,test/)
	@printf '\nAvailable suites\n'
	@printf '  %s\n' '$(SUITES)' | fmt -w 76

## test/all: build and run Blood and all integration scripts (make test)
## test/blood: run the Blood tests without cached results
## test/<suite>: run one integration suite, e.g. make test/profile
## test/journeys: run the fixture checks and all browsing journeys
.PHONY: test test/all test/blood test/journeys $(SUITE_TARGETS)
test: test/all

# Desktop tests take focus. Dispatch from the host and build only in the guest.
ifeq ($(shell /usr/sbin/sysctl -n kern.hv_vmm_present 2>/dev/null),1)
# Time the compiler only for guest tests. Bash's time preserves the exit status.
test/all test/blood test/journeys $(SUITE_TARGETS): SHELL := /bin/bash
test/journeys $(SUITE_TARGETS): BUILD_TIMER := TIMEFORMAT='Elapsed compile %3Rs'; time
test/all:
	@/bin/bash tests/support/build-all.sh
	@/bin/bash tests/support/run-suites.sh $(EXE) tests/*.sh

test/blood:
	@echo 'BLOOD_NO_VERDICT_CACHE=1 blood test'
	@TIMEFORMAT='Elapsed Blood %3Rs'; time BLOOD_NO_VERDICT_CACHE=1 blood test

$(SUITE_TARGETS): test/%: app/build
	@/bin/bash tests/support/run-suites.sh $(EXE) tests/$*.sh

test/journeys: app/build
	python3 -B tests/journeys/test_sites.py -v
	python3 -B tests/journeys/run.py $(EXE)
else
test/all:
	@"$(VEIN_VM)" make test

test/blood test/journeys $(SUITE_TARGETS):
	@"$(VEIN_VM)" make $@
endif

# ==================================================================================== #
# PACKAGING
# ==================================================================================== #

## package/help: show the packaging commands
## package/local: build a local ZIP and checksum with TAG=v1.2.3
.PHONY: package/local
package/local:
	@scripts/package.sh "$${TAG:?use make package/local TAG=v1.2.3}"

## package/check: verify an installed build with REVISION=… ZIP=… APP=…
.PHONY: package/check
package/check:
	@scripts/candidate.sh "$${REVISION:?set REVISION to the full commit ID}" \
		"$${ZIP:?set ZIP to the archive path}" "$${APP:?set APP to the installed app path}"
