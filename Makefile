SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c

TMP_ROOT := $(or $(TMPDIR),/tmp)
DEMO_DIR := docs/demo
DEMO_TAPE := $(DEMO_DIR)/demo.tape
DEMO_GIF := $(DEMO_DIR)/demo.gif
DEMO_REPO := $(TMP_ROOT:%/=%)/gitmetal-demo
GITMETAL_BIN := .build/release/gitmetal
DEMO_PATH := $(CURDIR)/.build/release:$(PATH)

.PHONY: demo demo-gif demo-repo demo-clean check-demo-tools

demo: demo-gif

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

$(GITMETAL_BIN):
	swift build -c release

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

demo-gif: check-demo-tools $(GITMETAL_BIN) demo-repo $(DEMO_TAPE)
	@mkdir -p "$(DEMO_DIR)"
	@rm -f "$(DEMO_GIF)"
	@cd "$(DEMO_DIR)" && \
		PATH="$(DEMO_PATH)" \
		DEMO_REPO="$(DEMO_REPO)" \
		vhs "$(notdir $(DEMO_TAPE))"
	@echo "Wrote $(DEMO_GIF)"

demo-clean:
	@rm -f "$(DEMO_GIF)"
	@rm -rf "$(DEMO_REPO)"
	@echo "Removed $(DEMO_GIF) and $(DEMO_REPO)"
