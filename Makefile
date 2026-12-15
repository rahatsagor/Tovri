APP := build/Release/Tovri.app

.PHONY: build debug dev run test check package icon clean

build:
	@scripts/build.sh

debug:
	@scripts/build.sh --debug

dev:
	@scripts/build.sh --dev

run: build
	@open $(APP)

test:
	@swift test

check:
	@cd scripts && bun run lint && bun run typecheck && bun run test
	@swift test

package: build
	@scripts/package.sh

icon:
	@swift scripts/make-icon.swift Resources/AppIcon.icns

clean:
	@rm -rf .build build dist
