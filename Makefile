APP := build/Macteinance.app
INSTALL_DIR ?= /Applications

.PHONY: build test app run install clean

build:
	swift build

test:
	swift test

app:
	Scripts/bundle.sh

run: app
	open $(APP)

install: app
	rm -rf "$(INSTALL_DIR)/Macteinance.app"
	cp -R $(APP) "$(INSTALL_DIR)/Macteinance.app"

clean:
	rm -rf .build build
