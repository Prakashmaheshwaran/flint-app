# Flint for iPhone
# Native iPhone app, generated with XcodeGen.

IOS_DIR     := ios-app
# Keep Xcode outputs with the checkout so archiving a worktree reclaims them.
IOS_DERIVED_DATA ?= ios-app/DerivedData
IOS_SIM ?= iPhone 17
# One resolver for recipes, parse-time shell calls, setup, and sourced terminals.
# The wrapper accepts GNU Make 3.81's ordinary -c interface, without .SHELLFLAGS.
SHELL := ./scripts/flint-shell.sh
# Keep historical Make aliases (including archived verification harnesses).
ifeq ($(origin XCODE_DEV),undefined)
XCODE_DEV := $(shell printf '%s' "$$DEVELOPER_DIR")
unexport XCODE_DEV
endif
export DEVELOPER_DIR
ifeq ($(origin XCODE_DEV),command line)
export DEVELOPER_DIR := $(value XCODE_DEV)
endif

# Freeze literal input before export: Make must not expand dollar expressions in
# path data, and recipes must never interpolate input as shell program text.
override IOS_DIR := $(value IOS_DIR)
override IOS_DERIVED_DATA := $(value IOS_DERIVED_DATA)
override IOS_UI_RESULTS := $(value IOS_UI_RESULTS)
override FLINT_UI_DISPOSABLE := $(value FLINT_UI_DISPOSABLE)
override IOS_SIM := $(value IOS_SIM)
override DRY_RUN := $(value DRY_RUN)
override CONFIRM := $(value CONFIRM)
override ORPHAN_PLAN := $(value ORPHAN_PLAN)
override ORPHAN_DIGEST := $(value ORPHAN_DIGEST)
override TAG := $(value TAG)
override XCODE_DEV := $(value XCODE_DEV)
override DEVELOPER_DIR := $(value DEVELOPER_DIR)
export IOS_DIR IOS_DERIVED_DATA IOS_SIM DRY_RUN CONFIRM TAG
export IOS_UI_RESULTS FLINT_UI_DISPOSABLE
export ORPHAN_PLAN ORPHAN_DIGEST
ifeq ($(origin MAKE),default)
export FLINT_MAKE := $(value MAKE_COMMAND)
else
export FLINT_MAKE := $(value MAKE)
endif

.DEFAULT_GOAL := help

help: ## List available targets
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' Makefile | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}'

env: ## Show resolved tool paths, their sources, and missing tools
	@bash scripts/flint-env-report.sh

doctor: env ## Check the toolchain (same diagnostic as make env)

ios-gen: ## Generate ios-app/Flint.xcodeproj from project.yml (XcodeGen)
	cd "$$IOS_DIR" && xcodegen generate

ios: ios-gen ## Generate the Xcode project and open it
	open "$$IOS_DIR/Flint.xcodeproj"

ios-build: ios-gen ## Compile the iOS app (app + 4 extensions) for the simulator, no signing
	xcodebuild -project "$$IOS_DIR/Flint.xcodeproj" -scheme Flint \
		-derivedDataPath "$$IOS_DERIVED_DATA" \
		-sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
		CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build

# Mirrors the `Unit tests` step in .github/workflows/ios.yml, including the simulator pick.
# An empty DEVICE would reach xcodebuild as `name=` and fail with an opaque destination
# error, so name the real problem instead.
ios-test: ios-gen ## Run the iOS unit tests on the first available iPhone simulator
	@set -e; \
	DEVICE=$$(xcrun simctl list devices available | \
		grep -oE 'iPhone [^(]+' | head -1 | sed 's/ *$$//'); \
	if [ -z "$$DEVICE" ]; then \
		echo "No iPhone simulator available (Xcode > Settings > Platforms)." >&2; \
		exit 1; \
	fi; \
	echo "Using simulator: $$DEVICE"; \
	xcodebuild test -project "$$IOS_DIR/Flint.xcodeproj" -scheme Flint \
		-derivedDataPath "$$IOS_DERIVED_DATA" \
		-destination "platform=iOS Simulator,name=$$DEVICE" CODE_SIGNING_ALLOWED=NO

ios-ui: ## Run DEBUG UI fixtures (Large/AX5) on an empty dedicated IOS_SIM; no Screen Time proof
	@bash scripts/ios-ui.sh

ios-legal: ## Regenerate the bundled iOS privacy policy and licenses
	python3 -B "$$IOS_DIR/legal/generate_legal.py"

ios-legal-check: ## Fail if bundled iOS legal documents drift from their sources
	python3 -B "$$IOS_DIR/legal/generate_legal.py" --check
	python3 -B -m unittest discover -s "$$IOS_DIR/legal" -p 'test_*.py'

ios-legal-bundle: ios-build ## Verify legal documents, fonts and embedded code in the built Debug app
	python3 -B "$$IOS_DIR/legal/generate_legal.py" \
		--verify-bundle "$$IOS_DERIVED_DATA/Build/Products/Debug-iphonesimulator/Flint.app"

# Like CI, verify the plain build before ios-test: a test build of the same DerivedData
# embeds the first-party FlintCore package product as a framework.
verify-ios: ios-legal-check ios-legal-bundle ios-test ## Run the iOS CI gate locally
	@echo "iOS gate passed."

verify: verify-ios ## Run the iPhone checks
	@echo "All gates passed."

gates: ## Run AGENTS.md gates for changed paths vs origin/main (DRY_RUN=1 plans only)
	@bash scripts/agent/gates.sh

ios-run: ios-gen ## Build, attach, install and launch on IOS_SIM (default: iPhone 17)
	@bash scripts/agent/ios-run.sh

logs-ios: ## Stream Flint process logs from IOS_SIM (does not boot the simulator)
	@bash scripts/agent/logs-ios.sh

pr-status: ## Read current-branch PR, checks and recent CI runs (requires gh)
	@bash scripts/agent/pr-status.sh

ancestry: ## Fetch main and report ahead/behind and origin/main ancestry (no remote writes)
	@bash scripts/agent/ancestry.sh

selftest: ## Run the device-free script selftests (no device or Xcode needed)
	@python3 -B scripts/selftest.py

# Run this BEFORE you cut the tag, while version mistakes are still a working-tree edit.
release-check: ## Check the tree is consistent with a release tag: make release-check TAG=v0.2.0
	@[ -n "$$TAG" ] || { echo "usage: make release-check TAG=v0.2.0" >&2; exit 2; }
	@bash scripts/check-release-version.sh "$$TAG"

clean: ## Remove worktree build outputs/caches; preserve local.properties and shared caches
	@python3 scripts/clean-worktree.py artifacts --derived-data "$$IOS_DERIVED_DATA"

clean-devices: ## Release only provably owned worktree devices/helpers (DRY_RUN=1 previews)
	@args=(); [ "$$DRY_RUN" != 1 ] || args+=(--dry-run); bash scripts/clean-devices.sh "$${args[@]}"

clean-orphans: ## Preview orphans; deletion needs CONFIRM=1 ORPHAN_PLAN=file ORPHAN_DIGEST=sha256
	@args=(--orphans); [ -z "$$ORPHAN_PLAN" ] || args+=(--plan "$$ORPHAN_PLAN"); \
	[ "$$CONFIRM" != 1 ] || args+=(--confirm --plan-digest "$$ORPHAN_DIGEST"); \
	bash scripts/clean-devices.sh "$${args[@]}"

.PHONY: help env doctor ios-gen ios ios-build ios-test ios-ui ios-legal ios-legal-check ios-legal-bundle \
	verify verify-ios selftest release-check clean clean-devices clean-orphans \
	gates ios-run logs-ios pr-status ancestry
