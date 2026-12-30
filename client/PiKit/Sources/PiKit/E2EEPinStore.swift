import Foundation
#if canImport(Security)
import Security
#endif

/// 已 pin 的服务端 E2EE 公钥存储（字符串为标准 base64 的 32 字节 raw 公钥；
/// 也可存放设备侧约定的 base64/raw 公钥字符串）。
public protocol E2EEPinStore: Sendable {
    func loadPin() throws -> String?
    func savePin(_ pin: String) throws
    func deletePin() throws
}

#if canImport(Security)
/// Keychain 持久化 pin：复用 `KeychainTokenStore` 的条目模型与 iOS 可访问性设置
/// （`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`）。
public struct KeychainPinStore: E2EEPinStore, Sendable {
    public let service: String
    public let account: String
    private let inner: KeychainTokenStore

    public init(service: String = "pi-eink", account: String = "e2ee-pinned-key") {
        self.service = service
        self.account = account
        self.inner = KeychainTokenStore(service: service, account: account)
    }

    public func loadPin() throws -> String? {
        try inner.loadToken()
    }

    public func savePin(_ pin: String) throws {
        try inner.saveToken(pin)
    }

    public func deletePin() throws {
        try inner.deleteToken()
    }
}
#endif

/// 线程安全的内存 pin store（测试/预览）。
public final class MemoryPinStore: E2EEPinStore, @unchecked Sendable {
    private let lock = NSLock()
    private var pin: String?

    public init(pin: String? = nil) {
        self.pin = pin
    }

    public func loadPin() throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return pin
    }

    public func savePin(_ pin: String) throws {
        lock.lock()
        defer { lock.unlock() }
        self.pin = pin
    }

    public func deletePin() throws {
        lock.lock()
        defer { lock.unlock() }
        pin = nil
    }
}
