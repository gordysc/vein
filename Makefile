CONTENTS := build/Vein.app/Contents
EXE := $(CONTENTS)/MacOS/Vein
RESOURCES := $(CONTENTS)/Resources

.PHONY: build run test
build:
	mkdir -p $(CONTENTS)/MacOS $(RESOURCES)
	MACOSX_DEPLOYMENT_TARGET=15.0 blood build --target macos-arm64 -o $(EXE)
	cp native/Info.plist $(CONTENTS)/
	cp assets/icons/vein.icns $(RESOURCES)/
	rm -f $(RESOURCES)/start.html $(RESOURCES)/256x256.png
	for asset in $(wildcard assets/start.html assets/icons/png/256x256.png); do \
		cp "$$asset" $(RESOURCES)/ || exit 1; \
	done
	codesign --force --sign - build/Vein.app

run: build
	$(EXE)

test: build
	BLOOD_NO_VERDICT_CACHE=1 blood test
	@set -e; for script in tests/*.sh; do \
		echo "Running $$script"; \
		/bin/bash "$$script" $(EXE); \
	done
