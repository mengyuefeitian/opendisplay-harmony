// 本地开发专用：命令行工具链（Command Line Tools）里没有 XCTest.framework，
// 这里提供一个「同名模块」的最小实现，让 MacTests 能被 swiftc 直接编译并运行。
//
// 关键点：模块名必须叫 XCTest，测试文件里的 `import XCTest` 才会解析到这里，
// 而不是去找 SDK 里并不存在的 XCTest.framework。
//
// 这个文件只存在于本地（见 macos/.git/info/exclude），不会进上游分支。
// 上游 CI / 维护者仍然用真 XCTest 跑同一批测试，断言语义一致。

import Foundation

// MARK: - 控制流

public struct XCTSkip: Error {
    public let message: String
    public let file: StaticString
    public let line: UInt
    public init(_ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        self.message = message
        self.file = file
        self.line = line
    }
}

public struct XCTUnwrapFailure: Error {
    public let message: String
    public init(_ message: String) { self.message = message }
}

// MARK: - 失败收集

public final class ODTestFailures: @unchecked Sendable {
    public static let shared = ODTestFailures()
    private let lock = NSLock()
    private var items: [(String, StaticString, UInt)] = []

    public func record(_ message: String, _ file: StaticString, _ line: UInt) {
        lock.lock()
        items.append((message, file, line))
        lock.unlock()
    }

    public func drain() -> [(String, StaticString, UInt)] {
        lock.lock()
        defer { lock.unlock() }
        let out = items
        items.removeAll()
        return out
    }

    public func count() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return items.count
    }
}

private func odDescribe<T>(_ value: T) -> String {
    if let s = value as? String { return "\"\(s)\"" }
    return String(describing: value)
}

// MARK: - XCTestCase

open class XCTestCase {
    public init() {}

    open var name: String { String(describing: type(of: self)) }

    // 类级钩子：真 XCTest 每个类跑一次 setUp()/tearDown()
    open class func setUp() {}
    open class func tearDown() {}

    open func setUp() {}
    open func tearDown() {}
    open func setUpWithError() throws {}
    open func tearDownWithError() throws {}

    /// 运行器用的钩子：先类级 setUp()，再 setUp() + setUpWithError()，与真 XCTest 顺序一致。
    public func od_setUp() throws {
        type(of: self).setUp()
        setUp()
        try setUpWithError()
    }

    public func od_tearDown() throws {
        try tearDownWithError()
        tearDown()
    }
}

// MARK: - 期望（异步回调计数）

public final class XCTestExpectation {
    public let description: String
    public var expectedFulfillmentCount = 1
    public var assertForOverFulfill = true
    private let lock = NSLock()
    private var fulfillCount = 0

    public init(description: String) { self.description = description }

    public func fulfill() {
        lock.lock()
        fulfillCount += 1
        lock.unlock()
    }

    public var isFulfilled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return fulfillCount >= expectedFulfillmentCount
    }

    var fulfillCountSnapshot: Int {
        lock.lock()
        defer { lock.unlock() }
        return fulfillCount
    }
}

extension XCTestCase {
    open func expectation(description: String) -> XCTestExpectation {
        XCTestExpectation(description: description)
    }

    /// 阻塞等期望完成。真 XCTest 用 runloop 驱动，这里同样转 runloop 让出 CPU。
    open func wait(for expectations: [XCTestExpectation], timeout: TimeInterval, enforceOrder: Bool = false) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if expectations.allSatisfy({ $0.isFulfilled }) { return }
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
        }
        let pending = expectations.filter { !$0.isFulfilled }.map { $0.description }
        if !pending.isEmpty {
            ODTestFailures.shared.record("等待超时 \(timeout)s，未完成：\(pending.joined(separator: "、"))", #filePath, 0)
        }
    }
}

// MARK: - XCTFail

public func XCTFail(_ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    ODTestFailures.shared.record(message.isEmpty ? "XCTFail" : message, file, line)
}

// MARK: - 布尔

public func XCTAssertTrue(_ expression: @autoclosure () throws -> Bool,
                          _ message: @autoclosure () -> String = "",
                          file: StaticString = #filePath, line: UInt = #line) {
    let value: Bool
    do { value = try expression() } catch {
        ODTestFailures.shared.record("XCTAssertTrue 抛出了 \(error) \(message())", file, line)
        return
    }
    if !value {
        ODTestFailures.shared.record(message().isEmpty ? "XCTAssertTrue 期望 true，实际 false" : message(), file, line)
    }
}

public func XCTAssertFalse(_ expression: @autoclosure () throws -> Bool,
                           _ message: @autoclosure () -> String = "",
                           file: StaticString = #filePath, line: UInt = #line) {
    let value: Bool
    do { value = try expression() } catch {
        ODTestFailures.shared.record("XCTAssertFalse 抛出了 \(error) \(message())", file, line)
        return
    }
    if value {
        ODTestFailures.shared.record(message().isEmpty ? "XCTAssertFalse 期望 false，实际 true" : message(), file, line)
    }
}

// MARK: - 相等

public func XCTAssertEqual<T: Equatable>(_ expression1: @autoclosure () throws -> T,
                                        _ expression2: @autoclosure () throws -> T,
                                        _ message: @autoclosure () -> String = "",
                                        file: StaticString = #filePath, line: UInt = #line) {
    let lhs: T, rhs: T
    do { lhs = try expression1(); rhs = try expression2() } catch {
        ODTestFailures.shared.record("XCTAssertEqual 抛出了 \(error) \(message())", file, line)
        return
    }
    if lhs != rhs {
        let suffix = message().isEmpty ? "" : " — \(message())"
        ODTestFailures.shared.record("期望 \(odDescribe(rhs))，实际 \(odDescribe(lhs))\(suffix)", file, line)
    }
}

public func XCTAssertEqual<T: FloatingPoint>(_ expression1: @autoclosure () throws -> T,
                                             _ expression2: @autoclosure () throws -> T,
                                             accuracy: T,
                                             _ message: @autoclosure () -> String = "",
                                             file: StaticString = #filePath, line: UInt = #line) {
    let lhs: T, rhs: T
    do { lhs = try expression1(); rhs = try expression2() } catch {
        ODTestFailures.shared.record("XCTAssertEqual(accuracy:) 抛出了 \(error) \(message())", file, line)
        return
    }
    let delta = lhs > rhs ? lhs - rhs : rhs - lhs
    if !(delta <= accuracy) {
        let suffix = message().isEmpty ? "" : " — \(message())"
        ODTestFailures.shared.record("期望 \(rhs) ±\(accuracy)，实际 \(lhs)（差 \(delta)）\(suffix)", file, line)
    }
}

public func XCTAssertNotEqual<T: Equatable>(_ expression1: @autoclosure () throws -> T,
                                            _ expression2: @autoclosure () throws -> T,
                                            _ message: @autoclosure () -> String = "",
                                            file: StaticString = #filePath, line: UInt = #line) {
    let lhs: T, rhs: T
    do { lhs = try expression1(); rhs = try expression2() } catch {
        ODTestFailures.shared.record("XCTAssertNotEqual 抛出了 \(error) \(message())", file, line)
        return
    }
    if lhs == rhs {
        let suffix = message().isEmpty ? "" : " — \(message())"
        ODTestFailures.shared.record("期望不相等，实际两边都是 \(odDescribe(lhs))\(suffix)", file, line)
    }
}

// MARK: - 空值

public func XCTAssertNil(_ expression: @autoclosure () throws -> Any?,
                         _ message: @autoclosure () -> String = "",
                         file: StaticString = #filePath, line: UInt = #line) {
    let value: Any?
    do { value = try expression() } catch {
        ODTestFailures.shared.record("XCTAssertNil 抛出了 \(error) \(message())", file, line)
        return
    }
    if let value {
        let suffix = message().isEmpty ? "" : " — \(message())"
        ODTestFailures.shared.record("期望 nil，实际 \(odDescribe(value))\(suffix)", file, line)
    }
}

public func XCTAssertNotNil(_ expression: @autoclosure () throws -> Any?,
                            _ message: @autoclosure () -> String = "",
                            file: StaticString = #filePath, line: UInt = #line) {
    let value: Any?
    do { value = try expression() } catch {
        ODTestFailures.shared.record("XCTAssertNotNil 抛出了 \(error) \(message())", file, line)
        return
    }
    if value == nil {
        ODTestFailures.shared.record(message().isEmpty ? "期望非 nil，实际 nil" : message(), file, line)
    }
}

public func XCTUnwrap<T>(_ expression: @autoclosure () throws -> T?,
                         _ message: @autoclosure () -> String = "",
                         file: StaticString = #filePath, line: UInt = #line) throws -> T {
    if let value = try expression() { return value }
    let text = message().isEmpty ? "XCTUnwrap 取到 nil" : message()
    ODTestFailures.shared.record(text, file, line)
    throw XCTUnwrapFailure(text)
}

// MARK: - 抛出

public func XCTAssertThrowsError<T>(_ expression: @autoclosure () throws -> T,
                                    _ message: @autoclosure () -> String = "",
                                    file: StaticString = #filePath, line: UInt = #line,
                                    _ errorHandler: (_ error: Error) -> Void = { _ in }) {
    do {
        _ = try expression()
        let suffix = message().isEmpty ? "" : " — \(message())"
        ODTestFailures.shared.record("期望抛出错误，实际正常返回\(suffix)", file, line)
    } catch {
        errorHandler(error)
    }
}

public func XCTAssertNoThrow<T>(_ expression: @autoclosure () throws -> T,
                                _ message: @autoclosure () -> String = "",
                                file: StaticString = #filePath, line: UInt = #line) {
    do {
        _ = try expression()
    } catch {
        let suffix = message().isEmpty ? "" : " — \(message())"
        ODTestFailures.shared.record("期望不抛错，实际抛出 \(error)\(suffix)", file, line)
    }
}

// MARK: - 比较

public func XCTAssertLessThan<T: Comparable>(_ expression1: @autoclosure () throws -> T,
                                             _ expression2: @autoclosure () throws -> T,
                                             _ message: @autoclosure () -> String = "",
                                             file: StaticString = #filePath, line: UInt = #line) {
    let lhs: T, rhs: T
    do { lhs = try expression1(); rhs = try expression2() } catch {
        ODTestFailures.shared.record("XCTAssertLessThan 抛出了 \(error) \(message())", file, line)
        return
    }
    if !(lhs < rhs) {
        ODTestFailures.shared.record("期望 \(odDescribe(lhs)) < \(odDescribe(rhs)) \(message())", file, line)
    }
}

public func XCTAssertLessThanOrEqual<T: Comparable>(_ expression1: @autoclosure () throws -> T,
                                                    _ expression2: @autoclosure () throws -> T,
                                                    _ message: @autoclosure () -> String = "",
                                                    file: StaticString = #filePath, line: UInt = #line) {
    let lhs: T, rhs: T
    do { lhs = try expression1(); rhs = try expression2() } catch {
        ODTestFailures.shared.record("XCTAssertLessThanOrEqual 抛出了 \(error) \(message())", file, line)
        return
    }
    if !(lhs <= rhs) {
        ODTestFailures.shared.record("期望 \(odDescribe(lhs)) <= \(odDescribe(rhs)) \(message())", file, line)
    }
}

public func XCTAssertGreaterThan<T: Comparable>(_ expression1: @autoclosure () throws -> T,
                                                _ expression2: @autoclosure () throws -> T,
                                                _ message: @autoclosure () -> String = "",
                                                file: StaticString = #filePath, line: UInt = #line) {
    let lhs: T, rhs: T
    do { lhs = try expression1(); rhs = try expression2() } catch {
        ODTestFailures.shared.record("XCTAssertGreaterThan 抛出了 \(error) \(message())", file, line)
        return
    }
    if !(lhs > rhs) {
        ODTestFailures.shared.record("期望 \(odDescribe(lhs)) > \(odDescribe(rhs)) \(message())", file, line)
    }
}

public func XCTAssertGreaterThanOrEqual<T: Comparable>(_ expression1: @autoclosure () throws -> T,
                                                       _ expression2: @autoclosure () throws -> T,
                                                       _ message: @autoclosure () -> String = "",
                                                       file: StaticString = #filePath, line: UInt = #line) {
    let lhs: T, rhs: T
    do { lhs = try expression1(); rhs = try expression2() } catch {
        ODTestFailures.shared.record("XCTAssertGreaterThanOrEqual 抛出了 \(error) \(message())", file, line)
        return
    }
    if !(lhs >= rhs) {
        ODTestFailures.shared.record("期望 \(odDescribe(lhs)) >= \(odDescribe(rhs)) \(message())", file, line)
    }
}

// MARK: - 跳过

public func XCTSkipIf(_ expression: @autoclosure () throws -> Bool,
                      _ message: @autoclosure () -> String = "",
                      file: StaticString = #filePath, line: UInt = #line) throws {
    if try expression() { throw XCTSkip(message()) }
}

public func XCTSkipUnless(_ expression: @autoclosure () throws -> Bool,
                          _ message: @autoclosure () -> String = "",
                          file: StaticString = #filePath, line: UInt = #line) throws {
    if try !expression() { throw XCTSkip(message()) }
}
