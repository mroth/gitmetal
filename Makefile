SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c

TMP_ROOT := $(or $(TMPDIR),/tmp)
DEMO_DIR := docs/demo
DEMO_TAPES := $(wildcard $(DEMO_DIR)/*.tape)
DEMO_GIFS := $(DEMO_TAPES:.tape=.gif)
DEMO_REPO := $(TMP_ROOT:%/=%)/gitmetal-demo
GITMETAL_BIN := .build/release/gitmetal
DEMO_PATH := $(CURDIR)/.build/release:$(PATH)

.PHONY: build demo demo-gif demo-repo demo-clean check-demo-tools

build:
	swift build -c release

demo: $(DEMO_GIFS)

check-demo-tools:
	@for tool in vhs ffmpeg ttyd git swift; do \
		if ! command -v "$$tool" >/dev/null 2>&1; then \
			echo "error: '$$tool' is required to generate the demo" >&2; \
			if [ "$$tool" = "vhs" ]; then \
				echo "hint: install it with 'brew install vhs'" >&2; \
			fi; \
			exit 1; \
		fi; \
	done

demo-repo:
	@rm -rf "$(DEMO_REPO)"
	@mkdir -p "$(DEMO_REPO)"
	@cd "$(DEMO_REPO)" && \
		git init -q && \
		git config --local user.name "gitmetal Demo" && \
		git config --local user.email "demo@example.com" && \
		git config --local commit.gpgsign false && \
		printf "gitmetal demo repo\n" > README.txt && \
		git add README.txt && \
		git commit -q -m "seed demo repo"
	@echo "Prepared demo repository at $(DEMO_REPO)"

$(DEMO_DIR)/%.gif: $(DEMO_DIR)/%.tape check-demo-tools build demo-repo
	@rm -f "$@"
	@cd "$(DEMO_DIR)" && \
		PATH="$(DEMO_PATH)" \
		DEMO_REPO="$(DEMO_REPO)" \
		vhs "$*.tape"
	@echo "Wrote $@"

demo-clean:
	@rm -f $(DEMO_GIFS)
	@rm -rf "$(DEMO_REPO)"
	@echo "Removed demo GIFs and $(DEMO_REPO)"
