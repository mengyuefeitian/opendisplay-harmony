#!/bin/sh
# 本地开发专用：探测本机可用的 macOS SDK 与 target。
# 被 build.sh / run-tests.sh source，不参与上游提交（见 .git/info/exclude）。
#
# 为什么必须探测（2026-12-10 实测）：
#   ● 本机 swiftc 来自 swiftly 装的 swift.org 工具链（6.3.3），默认 target 是 macosx28.0，
#     而系统里的 SDK 最高 27.0。
#   ● MacOSX27.0.sdk / MacOSX.sdk 这份是坏的：`import SwiftUI` 解析不出 App/Scene，
#     只会刷 `unknown argument: '-target-arch-variant'`。26.5 / 26 是干净的。
#   ● 坑：这个工具链在报几十个 error 时**退出码依然是 0**，所以不能用 $? 判断，
#     必须看输出里有没有 "error:"。
#
# 覆盖：OD_SDK=/path/to/MacOSXxx.sdk  OD_TARGET=arm64-apple-macosx14.0  OD_CLT_SDKS=...

OD_CLT_SDKS="${OD_CLT_SDKS:-/Library/Developer/CommandLineTools/SDKs}"

od_resolve_target() {
    if [ -n "${OD_TARGET:-}" ]; then
        printf '%s' "$OD_TARGET"
        return 0
    fi
    case "$(uname -m)" in
        arm64) printf '%s' "arm64-apple-macosx14.0" ;;
        *)     printf '%s' "x86_64-apple-macosx14.0" ;;
    esac
}

od_probe_sdk() {
    _sdk="$1"
    _target="$(od_resolve_target)"
    _dir="$(mktemp -d)"
    printf 'import SwiftUI\n' > "$_dir/probe.swift"
    _out="$(swiftc -typecheck -swift-version 5 -sdk "$_sdk" -target "$_target" \
        "$_dir/probe.swift" 2>&1)"
    _rc=$?
    rm -rf "$_dir"
    # 退出码在这里不可信（见文件头），双条件：rc 为 0 且输出里没有 error:
    [ "$_rc" -eq 0 ] || return 1
    case "$_out" in
        *error:*) return 1 ;;
    esac
    return 0
}

od_resolve_sdk() {
    if [ -n "${OD_SDK:-}" ]; then
        printf '%s' "$OD_SDK"
        return 0
    fi
    _list="$(ls -1d "$OD_CLT_SDKS"/MacOSX*.sdk 2>/dev/null | sort -rV)"
    [ -n "$_list" ] || return 1
    # 逐行读，不要靠 for 的分词：zsh 不对未加引号的变量分词
    _found="$(printf '%s\n' "$_list" | while IFS= read -r _sdk; do
        [ -n "$_sdk" ] || continue
        if od_probe_sdk "$_sdk"; then
            printf '%s' "$_sdk"
            break
        fi
    done)"
    [ -n "$_found" ] || return 1
    printf '%s' "$_found"
}
