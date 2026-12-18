PROJECT := simplePCB.xcodeproj
SCHEME := simplePCB
DERIVED_DATA := build/DerivedData
APP := $(DERIVED_DATA)/Build/Products/Debug/Solderbird.app
# Local builds are signed with your Apple Development certificate when you
# have one, so the app keeps the same identity across rebuilds and the
# keychain doesn't ask again for the saved API key. Otherwise ad hoc.
DEV_IDENTITY ?= $(shell security find-identity -p codesigning -v 2>/dev/null | grep -m1 '"Apple Development' | awk '{print $$2}')
ifneq ($(DEV_IDENTITY),)
XCODEBUILD_FLAGS += CODE_SIGN_IDENTITY=$(DEV_IDENTITY) CODE_SIGN_STYLE=Manual
endif

.PHONY: bootstrap project test build selftest phonecheck routebench run library release clean

## Install the tools needed to build (XcodeGen).
bootstrap:
	@command -v xcodegen >/dev/null || brew install xcodegen

## Generate the Xcode project from project.yml.
project:
	xcodegen generate

## Run the core test suite.
test:
	swift test --package-path Packages/PCBKit

## Build the app (Debug).
build: project
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Debug -derivedDataPath $(DERIVED_DATA) $(XCODEBUILD_FLAGS) build

## Build, then run the app's offscreen UI self-test (images in build/selftest).
selftest: build
	Tools/selftest/selftest.sh $(APP) build/selftest

## Open each of the iPhone app's screens in the simulator and fail when one
## doesn't fit the screen (screenshots in build/phonecheck). PHONE is the
## simulator's identifier, from `xcrun simctl list devices`: the first iPhone
## unless you say otherwise, and an iPad works too.
PHONE ?= $(shell xcrun simctl list devices available | grep -m1 iPhone | grep -oE '[0-9A-F-]{36}')
phonecheck: project
	rm -rf build/phonecheck && mkdir -p build/phonecheck
	TEST_RUNNER_SHOTS_DIR=$(CURDIR)/build/phonecheck xcodebuild -project $(PROJECT) -scheme SolderbirdTouchUITests -configuration Debug \
		-destination 'platform=iOS Simulator,id=$(PHONE)' -derivedDataPath build/DerivedData-iOS \
		-resultBundlePath build/phonecheck/result.xcresult CODE_SIGNING_ALLOWED=NO test

## Route the benchmark boards from scratch; fails if any is left unrouted
## or has design rule problems.
routebench:
	swift run -c release --package-path Tools/routebench routebench

## Build and launch the app.
run: build
	open $(APP)

## Rebuild the bundled parts library from Tools/libpipeline/catalog.json
## (needs OpenCascade: brew install opencascade).
library:
	make -C Tools/stepconvert
	swift run --package-path Tools/libpipeline libpipeline

## Build a Release DMG (signed and notarized when DEVELOPER_ID and
## NOTARY_PROFILE are set; see RELEASING.md).
release:
	Tools/release/make-release.sh

clean:
	rm -rf build Packages/PCBKit/.build $(PROJECT)
