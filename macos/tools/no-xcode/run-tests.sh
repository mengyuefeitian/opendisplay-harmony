#!/bin/zsh
# 本地开发专用：不装 Xcode 跑 MacTests（真 XCTest 需要 Xcode，CLT 里没有）。
#
#   macos/tools/no-xcode/run-tests.sh              # 全部
#   macos/tools/no-xcode/run-tests.sh Hdc          # 只跑名字含 Hdc 的
#
# 原理：
#   1. 用 XCTestShim.swift 编出一个「同名模块 XCTest」，顶替 SDK 里不存在的 XCTest.framework
#   2. gen-tests.py 静态扫出 MacTests 里的 test* 方法（真 XCTest 靠反射，我们只能静态生成）
#   3. 把 App 源码 + 测试 + 清单一起编成一个可执行文件跑
#
# 断言语义与 XCTest 一致（同名为准），但这不是真 XCTest：
# 并行、性能测量、UI 测试、预期通知这些都没有。上游 CI 用真 XCTest，这里是本地快筛。
set -euo pipefail

HERE="${0:A:h}"
MACOS_DIR="${HERE:h:h}"
OUT="$MACOS_DIR/build/tests"
source "$HERE/env.sh"

SDK="$(od_resolve_sdk)" || { echo "没有可用的 macOS SDK" >&2; exit 2; }
TARGET="$(od_resolve_target)"
mkdir -p "$OUT"
FILTER='target-arch-variant|SendableClosureCaptures|^ *[0-9]+ \||^ *\||^ *: *$|\[#Sendable|^$'

echo "==> 1/4 编译 XCTest / Sparkle stub 模块"
rm -f "$OUT/XCTest.swiftmodule" "$OUT/XCTest.swiftdoc"
swiftc -emit-module -module-name XCTest -swift-version 5 \
  -sdk "$SDK" -target "$TARGET" \
  -emit-module-path "$OUT/XCTest.swiftmodule" \
  "$HERE/XCTestShim.swift" 2>&1 | grep -Ev "$FILTER" || true
[ -f "$OUT/XCTest.swiftmodule" ] || { echo "XCTest stub 编译失败" >&2; exit 1; }
# stub 的代码也要有库，否则运行期 flat namespace 找不到 XCTestExpectation 这些符号
rm -f "$OUT/libXCTest.a"
swiftc -emit-library -static -module-name XCTest -swift-version 5 \
  -sdk "$SDK" -target "$TARGET" \
  -o "$OUT/libXCTest.a" "$HERE/XCTestShim.swift" 2>&1 | grep -Ev "$FILTER" || true
[ -f "$OUT/libXCTest.a" ] || { echo "XCTest stub 库编译失败" >&2; exit 1; }

# App 源码里 import Sparkle，测试编译同样需要一个同名存根
swiftc -emit-module -module-name Sparkle -swift-version 5 \
  -sdk "$SDK" -target "$TARGET" \
  -emit-module-path "$OUT/Sparkle.swiftmodule" \
  "$HERE/SparkleStub.swift" 2>&1 | grep -Ev "$FILTER" || true
swiftc -emit-library -static -module-name Sparkle -swift-version 5 \
  -sdk "$SDK" -target "$TARGET" \
  -o "$OUT/libSparkle.a" "$HERE/SparkleStub.swift" 2>&1 | grep -Ev "$FILTER" || true
[ -f "$OUT/libSparkle.a" ] || { echo "Sparkle stub 编译失败" >&2; exit 1; }

echo "==> 2/4 生成测试清单"
python3 "$HERE/gen-tests.py" "$MACOS_DIR/MacTests" "$OUT/GeneratedTests.swift"

echo "==> 3/4 准备源码（去掉 @main，换成测试运行器）"
rm -rf "$OUT/src" && mkdir -p "$OUT/src"
# 上游的测试 target 是把被测源码直接编进来（hostless bundle），所以这里照做：
#   Mac/ 全部（去掉带 @main 的入口，换成本地运行器）
#   MacReceiver/FullscreenPreference.swift、PortalVisit.swift（接收端访问状态机，
#   纯逻辑，只依赖 PortalWire）与 iOS/ 两个 UIKit-free 文件（测试也要用）
# 用 sed 抹掉 @main 而不是改源文件，保持工作区干净、可随时 git diff 对照上游。
copy_src() {
  target="$OUT/src/$1"
  sed 's/^@main$//' "$2" > "$target"
}
for f in "$MACOS_DIR"/Mac/*.swift; do
  copy_src "$(basename "$f")" "$f"
done
for f in "$MACOS_DIR"/MacReceiver/FullscreenPreference.swift "$MACOS_DIR"/MacReceiver/PortalVisit.swift "$MACOS_DIR"/iOS/ReceiverPanelGeometry.swift "$MACOS_DIR"/iOS/PanelRateHold.swift; do
  [ -f "$f" ] && copy_src "$(basename "$f" .swift)_$(basename "$(dirname "$f")").swift" "$f"
done
echo "    共 $(ls -1 "$OUT/src" | wc -l | tr -d ' ') 个源文件"

echo "==> 4/4 编译并运行"
swiftc -o "$OUT/od-tests" -swift-version 5 -parse-as-library \
  -D DEBUG -enable-testing \
  -sdk "$SDK" -target "$TARGET" -I "$OUT" -L "$OUT" -lSparkle -lXCTest \
  -import-objc-header "$MACOS_DIR/Mac/OpenSidecarMac-Bridging-Header.h" \
  -Xlinker -undefined -Xlinker dynamic_lookup \
  "$OUT"/src/*.swift "$OUT"/GeneratedTests.swift "$MACOS_DIR"/Shared/*.swift \
  "$MACOS_DIR"/MacTests/*.swift "$HERE/TestRunner.swift" 2>&1 | grep -Ev "$FILTER" || true
[ -x "$OUT/od-tests" ] || { echo "测试编译失败" >&2; exit 1; }

"$OUT/od-tests" "$@" 2>&1 | tail -60
exit "${pipestatus[1]}"
