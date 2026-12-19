# Workstations managed by nix-darwin and NixOS
UNAME := $(shell uname -s)
HOSTNAME := $(shell hostname -s)
# Shared home-manager modules in ../modules are checked along with this flake.
SHELL_SOURCES := $(shell git ls-files '*.sh' '*.bash') \
	$(addprefix ../modules/,$(shell git -C ../modules ls-files '*.sh' '*.bash' ':!home/agents/skills/**'))
CHECK_SHELL := nix develop .\#checks -c

# darwin-rebuild auto-resolves darwinConfigurations.$(scutil --get LocalHostName)
# when no flake attr is specified, so we pass `.` and let it pick.
ifeq ($(UNAME),Darwin)
	HOSTNAME := $(shell scutil --get LocalHostName)
	DARWIN_REBUILD := $(shell command -v darwin-rebuild 2>/dev/null || true)
	ifeq ($(DARWIN_REBUILD),)
		BUILD_CMD := nix run .\#darwin-rebuild --
	else
		BUILD_CMD := sudo darwin-rebuild
	endif
	DISPLAY_TARGET := darwinConfigurations.$(HOSTNAME)
else ifeq ($(UNAME)/$(HOSTNAME),Linux/framework)
	DISPLAY_TARGET := nixosConfigurations.framework
else
	DISPLAY_TARGET := no local workstation
endif

# Default target - show help
.PHONY: help
help:
	@echo "Nix Configuration Management"
	@echo ""
	@echo "Detected: $(UNAME)"
	@echo "Target: $(DISPLAY_TARGET)"
	@echo ""
	@echo "Common targets:"
	@echo "  make switch       - Build and activate configuration for current host"
	@echo "  make build        - Build configuration without activating"
	@echo "  make check        - Check formatting, lint, and flake outputs"
	@echo "  make update       - Update flake inputs"
	@echo "  make update-fast  - Update fast-moving app inputs"
	@echo "  make upgrade      - Update inputs and switch"
	@echo "  make brew-upgrade - Update Homebrew packages on macOS"
	@echo "  make clean        - Run garbage collection"
	@echo "  make fmt          - Format supported repository files"
	@echo ""
	@echo "Other targets:"
	@echo "  make format-check - Check formatting without activating"
	@echo "  make lint         - Run ShellCheck, deadnix, and statix"
	@echo "  make diff         - Show what would change"
	@echo "  make history      - Show system generations"
	@echo "  make rollback     - Rollback to previous generation"

# Keep checks and formatting available on Linux CI.
.PHONY: switch build diff upgrade history rollback
ifeq ($(UNAME),Darwin)
switch:
	$(BUILD_CMD) switch --flake .

build:
	nix build .\#$(DISPLAY_TARGET).system

diff:
	$(BUILD_CMD) build --flake .
	nix store diff-closures /run/current-system ./result

upgrade: update switch

history:
	sudo nix-env --list-generations --profile /nix/var/nix/profiles/system

rollback:
	$(BUILD_CMD) rollback
else ifeq ($(UNAME)/$(HOSTNAME),Linux/framework)
switch:
	sudo nixos-rebuild switch --flake .#framework

build:
	nix build .#nixosConfigurations.framework.config.system.build.toplevel

diff: build
	nix store diff-closures /run/current-system ./result

upgrade: update switch

history:
	sudo nixos-rebuild list-generations

rollback:
	sudo nixos-rebuild switch --rollback
else
switch build diff upgrade history rollback:
	$(error $@ requires macOS or the framework laptop)
endif

# Check formatting in treefmt's CI mode
.PHONY: format-check
format-check:
	$(CHECK_SHELL) treefmt --config-file home/treefmt.toml --tree-root . --ci
	$(CHECK_SHELL) treefmt --config-file home/treefmt.toml --tree-root ../modules --ci

# Lint shell and Nix sources
.PHONY: lint
lint:
	$(CHECK_SHELL) shellcheck $(SHELL_SOURCES)
	$(CHECK_SHELL) deadnix --fail . ../modules
	$(CHECK_SHELL) statix check .
	$(CHECK_SHELL) statix check ../modules

# Check formatting, lint, and flake outputs
.PHONY: check
check: format-check lint
	nix flake check

# Update flake inputs
.PHONY: update
update:
	nix flake update

# Update fast-moving desktop inputs without moving the default stable package set
.PHONY: update-fast
update-fast:
	nix flake update \
		nixpkgs-unstable \
		nur \
		nix-index-database \
		claude-code-nix \
		opencode-nix \
		nix-homebrew \
		homebrew-core \
		homebrew-cask

# Explicit Homebrew upgrade; switch does not upgrade brews/casks.
.PHONY: brew-upgrade
brew-upgrade:
ifeq ($(UNAME),Darwin)
	brew update
	brew upgrade
	brew upgrade --cask
else
	@echo "brew-upgrade is only available on macOS"
endif

# Garbage collection
.PHONY: clean
clean:
	nix-collect-garbage -d

# Aggressive cleanup (30 day old generations)
.PHONY: deep-clean
deep-clean:
	nix-collect-garbage --delete-older-than 30d
	@echo "Optimizing nix store..."
	nix store optimise

# Format all supported repository files
.PHONY: fmt
fmt:
	$(CHECK_SHELL) treefmt --config-file home/treefmt.toml --tree-root .
	$(CHECK_SHELL) treefmt --config-file home/treefmt.toml --tree-root ../modules

# Verify flake inputs are up to date
.PHONY: check-updates
check-updates:
	nix flake metadata
	@echo ""
	@echo "Run 'make update' to update all inputs"

# Show flake info
.PHONY: info
info:
	nix flake show

# Test build without switching (useful for CI/testing)
.PHONY: test
test: check build
