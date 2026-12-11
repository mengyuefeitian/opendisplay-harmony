#!/bin/zsh
# Compile the REAL production state machine to CJS and run its tests.
# No device, no DevEco project build, no network. Run from anywhere.
#
#   tests/run.sh
#
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC_DIR="$ROOT/harmony/entry/src/main/ets/protocol"
TSC="/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/ets/build-tools/ets-loader/node_modules/typescript/lib/tsc.js"
OUT="/tmp/od_gesture_test"

for f in TouchGestures FrameTelemetry; do
  if [ ! -f "$SRC_DIR/$f.ets" ]; then
    echo "missing $SRC_DIR/$f.ets" >&2
    exit 2
  fi
done
if [ ! -f "$TSC" ]; then
  echo "missing DevEco bundled tsc: $TSC" >&2
  exit 2
fi

mkdir -p "$OUT"
cp "$SRC_DIR/TouchGestures.ets" "$OUT/TouchGestures.ts"
cp "$SRC_DIR/FrameTelemetry.ets" "$OUT/FrameTelemetry.ts"
# 法务文本的 markdown 解析器同样是纯逻辑，离线编译后与真实文档一起测。
cp "$ROOT/harmony/entry/src/main/ets/common/Markdown.ets" "$OUT/Markdown.ts"

# --strict is deliberate: type errors in production logic fail the test run
# instead of surfacing later as an ArkTS build error on a real device.
node "$TSC" --target es2020 --module commonjs --strict --noEmitOnError \
  --outDir "$OUT" "$OUT/TouchGestures.ts" "$OUT/FrameTelemetry.ts" "$OUT/Markdown.ts" || exit 1

OD_TS_BUILD="$OUT" node "$ROOT/tests/touch-gestures.test.cjs" || exit 1
OD_TS_BUILD="$OUT" node "$ROOT/tests/frame-telemetry.test.cjs" || exit 1
OD_TS_BUILD="$OUT" OD_ROOT="$ROOT" node "$ROOT/tests/markdown.test.cjs"
