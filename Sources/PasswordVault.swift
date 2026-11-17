import Cocoa
import Security

/// 衣架上的「常用密码」卡片（纯逻辑）。界面在 ClotheslineWindow.swift。
///
/// - 密码只放钥匙串（`SecretStore`）；名称和顺序放衣架文件夹的 `passwords.json`，
///   不进 rules.json，所以导出配置、手势记录、日志里都不会有密码（日志连名称也不写）。
/// - 复制时带 `org.nspasteboard.ConcealedType` / `TransientType`，剪贴板历史工具会跳过；
///   `clearAfter` 秒后剪贴板还是这条密码（changeCount 没变）就清掉，期间复制过别的就不动。
final class PasswordVault {

    struct Entry: Codable, Equatable {
        let id: String
        var name: String
    }

    static let capacity = 5
    static let clearAfter: TimeInterval = 30
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    private(set) var entries: [Entry] = []
    private let indexURL: URL
    private let secrets: SecretStore
    private let pasteboard: PasswordPasteboard
    /// 延时执行（测试换成手动触发）
    var after: (TimeInterval, @escaping () -> Void) -> Void = { s, block in
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: block)
    }

    init(dir: URL, secrets: SecretStore = KeychainSecretStore(), pasteboard: PasswordPasteboard = SystemPasswordPasteboard()) {
        indexURL = dir.appendingPathComponent("passwords.json")
        self.secrets = secrets
        self.pasteboard = pasteboard
        if let data = try? Data(contentsOf: indexURL),
           let list = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = list
        }
    }

    var isFull: Bool { entries.count >= PasswordVault.capacity }

    /// 新增一条；名称为空、密码为空或已满时返回 nil
    @discardableResult
    func add(name: String, password: String) -> Entry? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !password.isEmpty, !isFull else { return nil }
        let e = Entry(id: UUID().uuidString, name: name)
        guard secrets.set(password, for: e.id) else {
            Log.write("clothesline: password save failed")
            return nil
        }
        entries.append(e)
        save()
        return e
    }

    /// 改名；password 为 nil 或空 = 密码不变
    @discardableResult
    func update(_ id: String, name: String, password: String?) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = entries.firstIndex(where: { $0.id == id }) else { return false }
        if let password, !password.isEmpty, !secrets.set(password, for: id) { return false }
        entries[i].name = name
        save()
        return true
    }

    func remove(_ id: String) {
        secrets.delete(id)
        entries.removeAll { $0.id == id }
        save()
    }

    func password(_ id: String) -> String? { secrets.get(id) }

    /// 复制密码，`clearAfter` 秒后自动清除
    @discardableResult
    func copy(_ id: String) -> Bool {
        guard let pw = secrets.get(id) else { return false }
        let count = pasteboard.writeConcealed(pw)
        Log.write("clothesline: password copied")
        after(PasswordVault.clearAfter) { [pasteboard] in
            guard pasteboard.changeCount == count else { return }      // 期间复制过别的：不动
            pasteboard.clear()
            Log.write("clothesline: password cleared from clipboard")
        }
        return true
    }

    private func save() {
        try? FileManager.default.createDirectory(at: indexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do { try enc.encode(entries).write(to: indexURL, options: .atomic) } catch {
            Log.write("clothesline: password index save failed")
        }
    }
}

// MARK: - Seams

protocol SecretStore: AnyObject {
    @discardableResult func set(_ secret: String, for id: String) -> Bool
    func get(_ id: String) -> String?
    func delete(_ id: String)
}

/// 登录钥匙串里的「通用密码」，服务名 local.gesturekit.password，账户 = 卡片 id。
/// 只在本机解锁时可读，不同步到 iCloud。
final class KeychainSecretStore: SecretStore {
    static let service = "local.gesturekit.password"

    private func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: KeychainSecretStore.service,
         kSecAttrAccount as String: id]
    }

    func set(_ secret: String, for id: String) -> Bool {
        let data = Data(secret.utf8)
        let status = SecItemUpdate(query(id) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else {
            Log.write("keychain: update failed \(status)")
            return false
        }
        var add = query(id)
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "GestureKit"
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let s = SecItemAdd(add as CFDictionary, nil)
        if s != errSecSuccess { Log.write("keychain: add failed \(s)") }
        return s == errSecSuccess
    }

    func get(_ id: String) -> String? {
        var q = query(id)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func delete(_ id: String) { SecItemDelete(query(id) as CFDictionary) }
}

protocol PasswordPasteboard: AnyObject {
    var changeCount: Int { get }
    /// 写入并返回写入后的 changeCount
    func writeConcealed(_ text: String) -> Int
    func clear()
}

final class SystemPasswordPasteboard: PasswordPasteboard {
    private var pb: NSPasteboard { .general }
    var changeCount: Int { pb.changeCount }

    func writeConcealed(_ text: String) -> Int {
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setString("", forType: PasswordVault.concealedType)
        item.setString("", forType: PasswordVault.transientType)
        pb.writeObjects([item])
        return pb.changeCount
    }

    func clear() { pb.clearContents() }
}
