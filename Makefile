# Giftunnel — build, test, install (GNU Make 3.81 of the Command Line Tools).
#
# Options and tool paths: config.mk, written by ./configure (run it first).
# `make help` lists the targets.

SHELL := /bin/bash

ifeq ($(wildcard config.mk),)
ifeq ($(filter help clean,$(MAKECMDGOALS)),)
$(error config.mk is missing: run ./configure first (./configure --help for the options))
endif
endif
-include config.mk
ifneq ($(wildcard config.mk),)
ifeq ($(and $(BUILD_SIGN_IDENTITY),$(PLUTIL),$(GIT)),)
$(error config.mk is out of date: run ./configure again)
endif
endif

.DEFAULT_GOAL := release

# ------------------------------------------------------------------------------- Sources

PACKAGE         := Package.swift
KIT_SOURCES     := $(shell find Sources/GiftunnelAskpassKit -name '*.swift')
CORE_SOURCES    := $(shell find Sources/GiftunnelCore -name '*.swift')
APP_SOURCES     := $(shell find Sources/Giftunnel -name '*.swift')
ASKPASS_SOURCES := $(shell find Sources/giftunnel-askpass -name '*.swift')
INFO_PLIST      := Resources/Info.plist
ICON_NAMES      := StatusIdle.svg StatusConnecting.svg StatusRunning.svg StatusAlert.svg
ICON_GLYPH      := Resources/Icons/StatusRunning.svg
# Swift program drawing the app icon from the glyph (an icon cannot be drawn in make).
ICON_TOOL       := scripts/make-app-icon.swift

ASKPASS_DEPS    := $(PACKAGE) $(KIT_SOURCES) $(ASKPASS_SOURCES) config.mk

# ------------------------------------------------------------------------------- Version

# Written into the bundle's Info.plist (the source keeps the fallback, 0.2):
# GiftunnelVersion: on a tag vX.Y of a clean tree "X.Y", else the last tag, the branch,
# the commit's date and time (local) and short hash, " dirty" with uncommitted changes
# (e.g. "1.0 main 2026-12-14 17:45 673b288"; no tag or detached HEAD: left out). macOS wants numbers in
# CFBundleShortVersionString (the last tag) and CFBundleVersion (commit YYYYMMDD.HHMM).
GIT_HASH      := $(shell $(GIT) rev-parse --short HEAD 2>/dev/null)
GIT_TAG       := $(shell $(GIT) describe --tags --exact-match --match 'v[0-9]*' HEAD 2>/dev/null)
GIT_LAST_TAG  := $(shell $(GIT) describe --tags --abbrev=0 --match 'v[0-9]*' HEAD 2>/dev/null)
GIT_BRANCH    := $(shell $(GIT) symbolic-ref --short -q HEAD 2>/dev/null)
GIT_DIRTY     := $(if $(shell $(GIT) status --porcelain 2>/dev/null),yes)
GIT_DATE      := $(shell $(GIT) log -1 --format=%cd --date=format-local:'%Y-%m-%d %H:%M' 2>/dev/null)
BUILD_NUMBER  := $(shell $(GIT) log -1 --format=%cd --date=format-local:%Y%m%d.%H%M 2>/dev/null)
SHORT_VERSION := $(GIT_LAST_TAG:v%=%)
ON_CLEAN_TAG  := $(and $(GIT_TAG),$(if $(GIT_DIRTY),,yes))
APP_VERSION   := $(if $(GIT_HASH),$(if $(ON_CLEAN_TAG),$(GIT_TAG:v%=%),$(strip $(SHORT_VERSION) $(GIT_BRANCH) $(GIT_DATE) $(GIT_HASH))$(if $(GIT_DIRTY), dirty)))
# Rewritten only when it changes: the bundles' Info.plist depend on it.
VERSION_STAMP := build/.version
VERSION_LINE  := $(SHORT_VERSION)|$(BUILD_NUMBER)|$(APP_VERSION)
ifneq ($(VERSION_LINE),$(shell cat $(VERSION_STAMP) 2>/dev/null))
$(shell mkdir -p build && printf '%s\n' '$(VERSION_LINE)' > $(VERSION_STAMP))
endif
APP_DEPS        := $(PACKAGE) $(KIT_SOURCES) $(CORE_SOURCES) $(APP_SOURCES) config.mk

# ----------------------------------------------------------------------------- Products

RELEASE_APP := build/Giftunnel.app
DEBUG_APP   := build/debug/Giftunnel.app
# SwiftPM output folders (links kept up to date by SwiftPM).
RELEASE_BIN := .build/release
DEBUG_BIN   := .build/debug
KEYCHAIN    := $(HOME)/Library/Keychains/login.keychain-db
# A certificate name printed alone and unescaped (one CN=… line under subject= / issuer=).
CERT_NAMEOPT := sep_multiline,sname,utf8,-esc_msb
# Defines the shell function cert_hashes NAME: the SHA-1 of the certificates of the login
# keychain named exactly NAME (security -c also matches longer names), each one kept as
# $$work/cert-<SHA-1>.pem. Needs $$work (a temporary folder).
CERT_HASHES = cert_hashes() { \
	local found name sha1 n=0; \
	while IFS= read -r line; do \
		case $$line in *BEGIN\ CERTIFICATE*) n=$$((n + 1));; esac; \
		if [ $$n -gt 0 ]; then printf '%s\n' "$$line" >> "$$work/found-$$n.pem"; fi; \
	done < <($(SECURITY) find-certificate -a -c "$$1" -p "$$GT_KEYCHAIN" 2>/dev/null || true); \
	for found in "$$work"/found-*.pem; do \
		[ -e "$$found" ] || continue; \
		name=$$($(OPENSSL) x509 -in "$$found" -noout -subject -nameopt $(CERT_NAMEOPT) | tail -n +2 | sed 's/^ *//'); \
		[ "$$name" = "CN=$$1" ] || continue; \
		sha1=$$($(OPENSSL) x509 -in "$$found" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g'); \
		cp "$$found" "$$work/cert-$$sha1.pem"; echo "$$sha1"; \
	done; \
}

# The options that are names or paths reach the recipes through the environment, never
# pasted into a command: any name macOS accepts works (quotes, $, #…). config.mk holds
# them escaped for make (./configure); `:=` copies them as they are.
export GT_SIGN_IDENTITY       := $(SIGN_IDENTITY)
export GT_BUILD_SIGN_IDENTITY := $(BUILD_SIGN_IDENTITY)
export GT_PREFIX              := $(PREFIX)
export GT_LINK_DIR            := $(LINK_DIR)
export GT_KEYCHAIN            := $(KEYCHAIN)

# ---------------------------------------------------------------------- Compile options

SWIFT_FLAGS   := $(SWIFT_PLUGIN_FLAGS)
RELEASE_FLAGS := -c release
DEBUG_FLAGS   := -c debug
# Giftunnel only (no gain for the askpass helper).
SIZE_FLAGS    := $(if $(filter yes,$(OSIZE)),-Xswiftc -Osize)
STRIP_FLAGS   := -rSTx
# make -s: the tools are quiet too (errors and warnings that need an action stay).
SILENT        := $(findstring s,$(firstword -$(MAKEFLAGS)))
QUIET_FLAGS   := $(if $(SILENT),--quiet)
# Informational messages of the recipes, and the output of the command line they run.
SAY           := $(if $(SILENT),:,echo)
QUIET_OUT     := $(if $(SILENT),>/dev/null)
# codesign --force says "replacing existing signature" on each build.
QUIET_SIGN    := $(if $(SILENT),2> >(grep -v ': replacing existing signature' >&2))
# yes when the apps of build/ are signed ad hoc (a name with a " - " word is not ad hoc).
AD_HOC_BUILD  := $(if $(filter-out -,$(BUILD_SIGN_IDENTITY)),,yes)

# --------------------------------------------------------------------------------- Rules

.PHONY: all release debug test cert remove-cert install uninstall clean help

# make -j: one step at a time all the same. Two swift build of the same package at once
# (release and debug) break each other's .build, and SwiftPM compiles in parallel itself.
.NOTPARALLEL:

all: release

release: build/.release.signed ## Release app in build/Giftunnel.app (default)

debug: build/.debug.signed ## Debug app (symbols, for lldb) in build/debug/Giftunnel.app

# Files of an app bundle: $(call bundle_files,<app folder>).
bundle_files = $(1)/Contents/MacOS/Giftunnel $(1)/Contents/MacOS/giftunnel-askpass \
	$(1)/Contents/Info.plist $(1)/Contents/Resources/AppIcon.icns \
	$(addprefix $(1)/Contents/Resources/Icons/,$(ICON_NAMES))

# Rules of one build: $(1) name (release|debug), $(2) app folder, $(3) SwiftPM output
# folder, $(4) SwiftPM flags, $(5) extra flags of Giftunnel, $(6) strip the binaries.
define app_rules
# The helper first: building Giftunnel with other flags afterwards leaves it as it is.
$(3)/giftunnel-askpass: $(ASKPASS_DEPS)
	$(SWIFT) build $(4) $(SWIFT_FLAGS) $(QUIET_FLAGS) --product giftunnel-askpass
	@touch $$@

$(3)/Giftunnel: $(APP_DEPS) | $(3)/giftunnel-askpass
	$(SWIFT) build $(4) $(SWIFT_FLAGS) $(QUIET_FLAGS) $(5) --product Giftunnel
	@touch $$@

$(2)/Contents/MacOS/%: $(3)/%
	@mkdir -p $$(@D)
	cp $$< $$@
	$(if $(filter yes,$(6)),$(STRIP) $(STRIP_FLAGS) $$@)

$(2)/Contents/Info.plist: $(INFO_PLIST) $(VERSION_STAMP)
	@mkdir -p $$(@D)
	cp $$< $$@
	$(if $(APP_VERSION),$(PLUTIL) -replace GiftunnelVersion -string '$(APP_VERSION)' $$@)
	$(if $(SHORT_VERSION),$(PLUTIL) -replace CFBundleShortVersionString -string '$(SHORT_VERSION)' $$@)
	$(if $(BUILD_NUMBER),$(PLUTIL) -replace CFBundleVersion -string '$(BUILD_NUMBER)' $$@)

$(2)/Contents/Resources/Icons/%.svg: Resources/Icons/%.svg
	@mkdir -p $$(@D)
	cp $$< $$@

$(2)/Contents/Resources/AppIcon.icns: $(ICON_GLYPH) $(ICON_TOOL)
	@mkdir -p $$(@D)
	rm -rf build/$(1).iconset
	$(SWIFT) $(ICON_TOOL) $(ICON_GLYPH) build/$(1).iconset
	$(ICONUTIL) -c icns build/$(1).iconset -o $$@
	rm -rf build/$(1).iconset

# Signature: the helper first, then the bundle.
build/.$(1).signed: $(call bundle_files,$(2)) config.mk
	$(CODESIGN) --force --sign "$$$$GT_BUILD_SIGN_IDENTITY" $(2)/Contents/MacOS/giftunnel-askpass $(QUIET_SIGN)
	$(CODESIGN) --force --sign "$$$$GT_BUILD_SIGN_IDENTITY" $(2) $(QUIET_SIGN)
	@touch $$@
	@$(SAY) "Built $(2) ($(if $(AD_HOC_BUILD),ad hoc signature,signed by \"$$$$GT_BUILD_SIGN_IDENTITY\"))"
endef

$(eval $(call app_rules,release,$(RELEASE_APP),$(RELEASE_BIN),$(RELEASE_FLAGS),$(SIZE_FLAGS),$(STRIP_SYMBOLS)))
$(eval $(call app_rules,debug,$(DEBUG_APP),$(DEBUG_BIN),$(DEBUG_FLAGS),,no))

test: ## Unit tests; FILTER=<name> runs only the matching ones
	$(SWIFT) test $(SWIFT_FLAGS) $(QUIET_FLAGS) $(if $(FILTER),--filter '$(FILTER)')

cert: ## Code signing certificate SIGN_IDENTITY in the login keychain, if missing
ifeq ($(SIGN_IDENTITY),-)
	@$(SAY) "Ad hoc signature (SIGN_IDENTITY = -): no certificate needed."
else
	@set -euo pipefail; \
	work=$$(mktemp -d); trap 'rm -rf "$$work"' EXIT; \
	$(CERT_HASHES); \
	if [ -n "$$(cert_hashes "$$GT_SIGN_IDENTITY")" ]; then \
		$(SAY) "Certificate \"$$GT_SIGN_IDENTITY\": already in the login keychain."; exit 0; \
	fi; \
	cn=$$(printf '%s' "$$GT_SIGN_IDENTITY" | sed "s/[\\\\\"'\$$#]/\\\\&/g"); \
	printf '%s\n' '[req]' 'distinguished_name = dn' 'x509_extensions = ext' 'prompt = no' \
		'string_mask = utf8only' '[dn]' "CN = $$cn" '[ext]' 'basicConstraints = critical, CA:false' \
		'keyUsage = critical, digitalSignature' 'extendedKeyUsage = critical, codeSigning' \
		> "$$work/cert.cnf"; \
	$(OPENSSL) req -utf8 -x509 -newkey rsa:2048 -nodes -days 3650 -config "$$work/cert.cnf" \
		-keyout "$$work/key.pem" -out "$$work/cert.pem" 2>/dev/null; \
	$(OPENSSL) pkcs12 -export -inkey "$$work/key.pem" -in "$$work/cert.pem" \
		-name "$$GT_SIGN_IDENTITY" -passout pass:giftunnel -out "$$work/cert.p12"; \
	$(SECURITY) import "$$work/cert.p12" -k "$$GT_KEYCHAIN" -P giftunnel -T $(CODESIGN) >/dev/null; \
	$(SAY) "Created \"$$GT_SIGN_IDENTITY\" in the login keychain (10 years; the key never leaves this Mac)."
endif

remove-cert: ## Remove the certificate SIGN_IDENTITY made by make cert, after showing it (always asks)
	@set -euo pipefail; \
	if [ "$$GT_SIGN_IDENTITY" = - ]; then \
		echo "SIGN_IDENTITY is ad hoc (-): name the certificate, e.g. make remove-cert SIGN_IDENTITY='Giftunnel local'."; exit 1; \
	fi; \
	work=$$(mktemp -d); trap 'rm -rf "$$work"' EXIT; \
	$(CERT_HASHES); \
	hashes=$$(cert_hashes "$$GT_SIGN_IDENTITY"); \
	if [ -z "$$hashes" ]; then echo "No certificate \"$$GT_SIGN_IDENTITY\" in the login keychain."; exit 0; fi; \
	if [ "$$(printf '%s\n' "$$hashes" | wc -l)" -gt 1 ]; then \
		echo "Several certificates are named \"$$GT_SIGN_IDENTITY\" (SHA-1 below): none removed, remove the one you want in Keychain Access." >&2; \
		printf '  %s\n' $$hashes >&2; exit 1; \
	fi; \
	hash=$$hashes; pem="$$work/cert-$$hash.pem"; \
	issuer=$$($(OPENSSL) x509 -in "$$pem" -noout -issuer -nameopt $(CERT_NAMEOPT) | tail -n +2 | sed 's/^ *//'); \
	usage=$$($(OPENSSL) x509 -in "$$pem" -noout -text | grep -A1 'Extended Key Usage' | tail -n 1 | sed 's/^ *//'); \
	if [ "$$issuer" != "CN=$$GT_SIGN_IDENTITY" ] || [ "$$usage" != "Code Signing" ]; then \
		echo "\"$$GT_SIGN_IDENTITY\" ($$hash) was not made by make cert (not self-signed for code signing only): left alone." >&2; exit 1; \
	fi; \
	if ! $(SECURITY) find-identity -p codesigning "$$GT_KEYCHAIN" | grep -q "$$hash"; then \
		echo "\"$$GT_SIGN_IDENTITY\" ($$hash) has no private key in the login keychain: left alone (Keychain Access removes it)." >&2; exit 1; \
	fi; \
	day() { LC_ALL=C date -j -u -f '%b %e %T %Y GMT' "$$1" '+%Y-%m-%d %H:%M UTC'; }; \
	created=$$(day "$$($(OPENSSL) x509 -in "$$pem" -noout -startdate | sed 's/^[^=]*=//')"); \
	expires=$$(day "$$($(OPENSSL) x509 -in "$$pem" -noout -enddate | sed 's/^[^=]*=//')"); \
	echo "Certificate to remove, with its private key:"; \
	echo "  Name:     $$GT_SIGN_IDENTITY"; \
	echo "  SHA-1:    $$hash"; \
	echo "  Keychain: $$GT_KEYCHAIN (login keychain of $$(id -un))"; \
	echo "  Created:  $$created (self-signed, code signing only: made by make cert)"; \
	echo "  Expires:  $$expires"; \
	echo "  Last used (apps signed with it; other places are not searched):"; \
	used=no; \
	for app in "$$GT_PREFIX/Giftunnel.app" "$(RELEASE_APP)" "$(DEBUG_APP)"; do \
		[ -d "$$app" ] || continue; \
		leaf="$$work/app-$$used-$$RANDOM"; \
		$(CODESIGN) -d --extract-certificates="$$leaf-" "$$app" 2>/dev/null || continue; \
		[ -f "$$leaf-0" ] || continue; \
		sha1=$$($(OPENSSL) x509 -inform der -in "$$leaf-0" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g'); \
		[ "$$sha1" = "$$hash" ] || continue; \
		signed=$$($(CODESIGN) -dvv "$$app" 2>&1 | sed -n 's/^Signed Time=//p'); \
		echo "    $$app: signed $${signed:-(time unknown)}"; used=yes; \
	done; \
	[ $$used = yes ] || echo "    no app signed with it in $$GT_PREFIX or build/"; \
	echo "Apps signed with it keep running. The next make install creates a new certificate:"; \
	echo "macOS then asks again for its permissions (location, local network, login item),"; \
	echo "and the keychain for its password at the first signature."; \
	read -r -p "Remove this certificate and its private key? [y/N] " answer || answer=; \
	[ "$$answer" = y ] || [ "$$answer" = Y ] || { echo "Not removed."; exit 1; }; \
	$(SECURITY) delete-identity -Z "$$hash" "$$GT_KEYCHAIN" >/dev/null; \
	echo "Removed \"$$GT_SIGN_IDENTITY\" ($$hash) from the login keychain."

# Build signed ad hoc (BUILD_SIGN_IDENTITY): the installed copy gets SIGN_IDENTITY, the
# helper first, then the bundle.
ifneq ($(BUILD_SIGN_IDENTITY),$(SIGN_IDENTITY))
INSTALL_SIGN = $(CODESIGN) --force --sign "$$GT_SIGN_IDENTITY" "$$target/Contents/MacOS/giftunnel-askpass" $(QUIET_SIGN); \
	$(CODESIGN) --force --sign "$$GT_SIGN_IDENTITY" "$$target" $(QUIET_SIGN);
endif

# The new build's command line (a link named giftunnel: its role) reads the active
# tunnels of the running app, quits it, and starts them again in the installed copy.
install: cert release ## Install in PREFIX, start it, restart the active tunnels, link the command
	@set -euo pipefail; \
	target="$$GT_PREFIX/Giftunnel.app"; link="$$GT_LINK_DIR/giftunnel"; \
	cli_dir=$$(mktemp -d); trap 'rm -rf "$$cli_dir"' EXIT; \
	cli() { ln -sfn "$$1/Contents/MacOS/Giftunnel" "$$cli_dir/giftunnel"; }; \
	active=(); \
	if $(PGREP) -xq Giftunnel; then \
		cli "$$PWD/$(RELEASE_APP)"; \
		while IFS= read -r name; do [ -n "$$name" ] && active+=("$$name"); done < <( \
			"$$cli_dir/giftunnel" status --json 2>/dev/null | $(PERL) -MJSON::PP -0777 -ne \
			'for (@{ decode_json($$_) }) { print "$$_->{name}\n" if $$_->{inConfig} && $$_->{state} =~ /^(starting|running|reconnecting)$$/ }'); \
		if [ $${#active[@]} -gt 0 ]; then $(SAY) "Active tunnels, started again after the install: $${active[*]}"; fi; \
		if [ '$(CONFIRM)' = yes ]; then \
			question='its tunnels stop'; \
			if [ $${#active[@]} -gt 0 ]; then question="$$question, the active ones start again after the install"; fi; \
			read -r -p "Quit the running Giftunnel ($$question)? [y/N] " answer; \
			[ "$$answer" = y ] || [ "$$answer" = Y ] || { echo "Not installed."; exit 1; }; \
		fi; \
		"$$cli_dir/giftunnel" quit $(QUIET_OUT) || true; \
		for _ in $$(seq 100); do $(PGREP) -xq Giftunnel || break; sleep 0.2; done; \
		if $(PGREP) -xq Giftunnel; then \
			echo "Giftunnel is still running: quit it from its menu, then run make install again." >&2; exit 1; \
		fi; \
	fi; \
	mkdir -p "$$GT_PREFIX"; \
	rm -rf "$$target"; \
	$(DITTO) '$(RELEASE_APP)' "$$target"; \
	$(INSTALL_SIGN) \
	$(OPEN) "$$target"; \
	$(SAY) "Installed $$target"; \
	$(LSREGISTER) -u "$$PWD/$(RELEASE_APP)" 2>/dev/null || true; \
	$(LSREGISTER) -f "$$target"; \
	if [ $${#active[@]} -gt 0 ]; then \
		cli "$$target"; \
		for _ in $$(seq 50); do "$$cli_dir/giftunnel" status >/dev/null 2>&1 && break; sleep 0.2; done; \
		for name in "$${active[@]}"; do \
			"$$cli_dir/giftunnel" start "$$name" $(QUIET_OUT) || echo "  $$name did not start (see the menu or giftunnel log)" >&2; \
		done; \
	fi; \
	if [ -e "$$link" ] && [ ! -L "$$link" ]; then \
		echo "$$link is not a symbolic link: left alone, no giftunnel command installed." >&2; \
	else \
		mkdir -p "$$GT_LINK_DIR"; \
		ln -sfn "$$target/Contents/MacOS/Giftunnel" "$$link"; \
		$(SAY) "Command: $$link"; \
		case ":$$PATH:" in *":$$GT_LINK_DIR:"*) ;; *) $(SAY) "  $$GT_LINK_DIR is not in your PATH: add it in a zsh startup file.";; esac; \
		$(SAY) '  zsh completion: eval "$$(giftunnel completion zsh)" in a zsh startup file, after compinit (open shells: exec zsh)'; \
		$(SAY) '  bash completion: eval "$$(giftunnel completion bash)" in ~/.bash_profile'; \
	fi

# Only the running app can remove its login item (SMAppService): `giftunnel __uninstall`
# turns launch at login off, then quits; an older app only quits.
uninstall: ## Quit and remove the installed app, the command, the state and the caches (keeps config, logs, certificate)
	@set -euo pipefail; \
	target="$$GT_PREFIX/Giftunnel.app"; link="$$GT_LINK_DIR/giftunnel"; \
	state="$$HOME/Library/Application Support/Giftunnel"; cache="$$HOME/Library/Caches/Giftunnel"; \
	if [ ! -d "$$target" ] && [ ! -L "$$link" ] && [ ! -d "$$state" ] && [ ! -d "$$cache" ]; then \
		$(SAY) "Giftunnel is not installed in $$GT_PREFIX."; exit 0; \
	fi; \
	if [ '$(CONFIRM)' = yes ]; then \
		read -r -p "Remove $$target, its state and caches (a running Giftunnel quits, its tunnels stop)? [y/N] " answer; \
		[ "$$answer" = y ] || [ "$$answer" = Y ] || { echo "Not removed."; exit 1; }; \
	fi; \
	if $(PGREP) -xq Giftunnel; then \
		cli_dir=$$(mktemp -d); trap 'rm -rf "$$cli_dir"' EXIT; \
		ln -s "$$target/Contents/MacOS/Giftunnel" "$$cli_dir/giftunnel"; \
		if ! "$$cli_dir/giftunnel" __uninstall $(QUIET_OUT) 2>/dev/null; then \
			"$$cli_dir/giftunnel" quit $(QUIET_OUT) || true; \
			echo "If launch at login was on, remove Giftunnel in System Settings › General › Login Items."; \
		fi; \
		for _ in $$(seq 100); do $(PGREP) -xq Giftunnel || break; sleep 0.2; done; \
		if $(PGREP) -xq Giftunnel; then \
			echo "Giftunnel is still running: quit it from its menu, then run make uninstall again." >&2; exit 1; \
		fi; \
	else \
		echo "Giftunnel is not running: if launch at login was on, remove it in System Settings › General › Login Items."; \
	fi; \
	if [ -d "$$target" ]; then \
		$(LSREGISTER) -u "$$target" 2>/dev/null || true; \
		rm -rf "$$target"; $(SAY) "Removed $$target"; \
	fi; \
	if [ -L "$$link" ]; then rm "$$link"; $(SAY) "Removed $$link"; \
	elif [ -e "$$link" ]; then echo "$$link is not a symbolic link: left alone."; fi; \
	for dir in "$$state" "$$cache"; do \
		if [ -d "$$dir" ] && [ ! -L "$$dir" ]; then rm -rf "$$dir"; $(SAY) "Removed $$dir"; fi; \
	done; \
	$(SAY) "Kept: ~/.config/giftunnel (config), the logs, the certificate (make remove-cert removes it)."

clean: ## Remove build/ and .build/ (config.mk stays)
	rm -rf build .build

help: ## This list
	@echo "make [target]   (options and tools: config.mk, written by ./configure)"
	@grep -hE '^[a-z-]+:.*## ' $(firstword $(MAKEFILE_LIST)) | sed -E 's/^([a-z-]+):.*## /  \1\t/' | expand -t 14
