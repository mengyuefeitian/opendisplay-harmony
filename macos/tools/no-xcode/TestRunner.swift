// 本地开发专用：XCTest 的最小运行器（命令行工具链没有 XCTest，见 XCTestShim.swift）。
// 依赖 tools/no-xcode/gen-tests.py 生成的 ODGeneratedTests.all 清单。

import Foundation
import XCTest

@main
struct ODTestRunner {
    static func main() {
        let filter = CommandLine.arguments.dropFirst().first
        let entries = ODGeneratedTests.all.filter { entry in
            guard let filter, !filter.isEmpty else { return true }
            return "\(entry.suite)/\(entry.name)".localizedCaseInsensitiveContains(filter)
        }

        guard !entries.isEmpty else {
            print("没有匹配的测试（过滤器：\(filter ?? "-")）")
            exit(1)
        }

        var passed = 0
        var failed: [(String, [(String, StaticString, UInt)])] = []
        var skipped: [String] = []

        let started = Date()
        for entry in entries {
            _ = ODTestFailures.shared.drain()
            let label = "\(entry.suite)/\(entry.name)"
            do {
                try entry.body()
            } catch let skip as XCTSkip {
                skipped.append("\(label) — \(skip.message)")
                _ = ODTestFailures.shared.drain()
                continue
            } catch is XCTUnwrapFailure {
                // 失败已由 XCTUnwrap 记录
            } catch {
                ODTestFailures.shared.record("抛出未捕获错误：\(error)", #filePath, 0)
            }

            let failures = ODTestFailures.shared.drain()
            if failures.isEmpty {
                passed += 1
            } else {
                failed.append((label, failures))
            }
        }
        let elapsed = Date().timeIntervalSince(started)

        if !failed.isEmpty {
            print("\n失败：")
            for (label, items) in failed {
                print("  ✗ \(label)")
                for (message, file, line) in items {
                    let where_ = line == 0 ? "" : " (\(file):\(line))"
                    print("      \(message)\(where_)")
                }
            }
        }
        if !skipped.isEmpty {
            print("\n跳过：")
            for line in skipped { print("  – \(line)") }
        }

        let total = entries.count
        let summary = String(format: "通过 %d / 失败 %d / 跳过 %d —— 共 %d 个，%.2fs",
                             passed, failed.count, skipped.count, total, elapsed)
        print("\n\(failed.isEmpty ? "✅" : "❌") \(summary)")
        exit(failed.isEmpty ? 0 : 1)
    }
}
