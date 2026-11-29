#!/bin/zsh
# CLT 下 SwiftPM 的增量构建有时不会加载 TestingMacros 插件，
# 这里用独立 scratch path，并显式指定 CLT 自带的 TestingMacros。
set -e
cd "${0:A:h}"
rm -rf .build-test
PLUGIN="/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
PLUGIN_ARGS=()
if [[ -f "$PLUGIN" ]]; then
  PLUGIN_ARGS=(-Xswiftc -load-plugin-library -Xswiftc "$PLUGIN")
fi
swift test --scratch-path .build-test "${PLUGIN_ARGS[@]}" "$@"
