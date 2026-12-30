SHELL := /bin/bash
.DEFAULT_GOAL := help
# GUI checks share focus, and builds/installations share the same app bundle.
.NOTPARALLEL:
.PHONY: help build build-self-test verify verify-self-test test check check-desktop test-ai test-acp test-navigation test-downloads test-history test-settings test-web test-ui test-window test-keychain install reinstall run preview clean

APP := build/Perch.app
TEST_APP := build/self-test/Perch.app
BIN := $(TEST_APP)/Contents/MacOS/Perch

help:
	@printf '%s\n' \
	  'make build         编译、打包并签名 build/Perch.app' \
	  'make build-self-test 编译包含全部自检及隔离预览的开发包' \
	  'make install       编译、自检并更新 /Applications/Perch.app，随后启动' \
	  'make reinstall     同 install，重新编译、安装并启动' \
	  'make run           启动已安装的 /Applications/Perch.app' \
	  'make test          编译、签名校验及隔离数据自检' \
	  'make check         发布回归：数据、升级、WebKit、AI 和 ACP 协议' \
	  'make check-desktop 交互回归：原生 UI、模拟输入和窗口（需要桌面会话）' \
	  'make test-web      WebKit 合成页面回归' \
	  'make test-ai       AI 合成接口、页面提取与流式聊天回归' \
	  'make test-acp      ACP 子进程、会话、权限和浏览器工具集成回归' \
	  'make test-navigation 网页加载中、连续前进后退与 History API 回归' \
	  'make test-downloads WebKit 下载、进度与内部记录页合成回归' \
	  'make test-history   历史时间线、搜索、批量删除及记录开关回归' \
	  'make test-settings  HTML 设置、分类地址和持久化回归' \
	  'make test-ui       原生 UI 回归' \
	  'make test-window   窗口与动画回归' \
	  'make test-keychain 合成钥匙串回归（单独运行）' \
	  'make preview       打开隔离 UI 预览，可追加 ARGS="--preview-settings"' \
	  'make clean         仅删除本工程 build/ 产物'

build:
	@bash build.sh

build-self-test:
	@bash build.sh --self-test

verify: build
	@plutil -lint "$(APP)/Contents/Info.plist"
	@codesign --verify --deep --strict "$(APP)"

verify-self-test: build-self-test
	@plutil -lint "$(TEST_APP)/Contents/Info.plist"
	@codesign --verify --deep --strict "$(TEST_APP)"

test: verify verify-self-test
	@"$(BIN)" --self-test
	@"$(BIN)" --update-self-test
	@"$(BIN)" --home-page-state-self-test

check: test
	@python3 tests/acp-self-check.py "$(BIN)"
	@python3 tests/ai-self-check.py "$(BIN)" --browser-only
	@python3 tests/ai-self-check.py "$(BIN)" --research-only
	@python3 tests/ai-self-check.py "$(BIN)" --background-only
	@python3 tests/ai-self-check.py "$(BIN)"
	@python3 tests/ai-self-check.py "$(BIN)" --navigation
	@"$(BIN)" --web-self-test
	@"$(BIN)" --web-tabs-self-test

check-desktop: verify-self-test
	@python3 tests/acp-self-check.py "$(BIN)" --desktop
	@python3 tests/ai-self-check.py "$(BIN)" --desktop
	@"$(BIN)" --history-page-self-test
	@"$(BIN)" --settings-page-self-test
	@"$(BIN)" --ai-history-self-test
	@"$(BIN)" --ai-typography-self-test
	@python3 tests/ai-self-check.py "$(BIN)" --navigation-ui
	@python3 tests/ai-self-check.py "$(BIN)" --files-only
	@python3 tests/download-self-check.py "$(BIN)"
	@"$(BIN)" --scroll-self-test
	@"$(BIN)" --ui-self-test --compact
	@"$(BIN)" --update-ui-self-test
	@"$(BIN)" --window-self-test

test-web: verify-self-test
	@"$(BIN)" --web-self-test
	@"$(BIN)" --web-tabs-self-test
	@"$(BIN)" --scroll-self-test

test-ai: verify-self-test
	@python3 tests/ai-self-check.py "$(BIN)" --browser-only
	@python3 tests/ai-self-check.py "$(BIN)" --research-only
	@python3 tests/ai-self-check.py "$(BIN)" --background-only
	@python3 tests/ai-self-check.py "$(BIN)"

test-acp: verify-self-test
	@python3 tests/acp-self-check.py "$(BIN)"

test-navigation: verify-self-test
	@python3 tests/ai-self-check.py "$(BIN)" --navigation

test-downloads: verify-self-test
	@python3 tests/download-self-check.py "$(BIN)"

test-history: verify-self-test
	@"$(BIN)" --history-page-self-test

test-settings: verify-self-test
	@"$(BIN)" --settings-page-self-test

test-ui: verify-self-test
	@"$(BIN)" --ui-self-test --compact
	@"$(BIN)" --update-ui-self-test

test-window: verify-self-test
	@"$(BIN)" --window-self-test

test-keychain: verify-self-test
	@"$(BIN)" --keychain-self-test

install: test
	@bash scripts/install.sh

reinstall: install

run:
	@open "/Applications/Perch.app"

preview: verify-self-test
	@"$(BIN)" --ui-preview $(ARGS)

clean:
	@rm -rf build
