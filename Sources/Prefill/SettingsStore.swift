import Foundation
import PrefillBridge

/// Holds the current `Config` in memory. Reads `config.json` once at launch and again only when the
/// file changes on disk, so hot paths (every keystroke, mouse move) never touch the disk.
final class SettingsStore: @unchecked Sendable {
    static let shared = SettingsStore()

    static let didChange = Notification.Name("PrefillSettingsDidChange")

    private let lock = NSLock()
    private var value: Config
    private var mtime: Date?
    private var watcher: DispatchSourceFileSystemObject?
    private let queue = DispatchQueue(label: "prefill.settings", qos: .utility)

    private init() {
        let loaded = Self.read()
        value = loaded.config
        mtime = loaded.mtime
    }

    var current: Config {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func save(_ config: Config) {
        if let data = try? JSONEncoder.pretty.encode(config) { try? data.write(to: Paths.config, options: .atomic) }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Paths.config.path)
        update(config, mtime: Self.modificationDate())
    }

    /// Changes the current config and saves it.
    func modify(_ change: (inout Config) -> Void) {
        var c = current
        change(&c)
        save(c)
    }

    /// Watches the settings folder so hand edits to `config.json` (including atomic replaces) are picked up.
    func startWatching() {
        guard watcher == nil else { return }
        let fd = open(Paths.dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: queue)
        source.setEventHandler { [weak self] in self?.reloadIfChanged() }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    func reloadIfChanged() {
        let m = Self.modificationDate()
        lock.lock()
        let unchanged = m == mtime
        lock.unlock()
        guard !unchanged else { return }
        let loaded = Self.read()
        update(loaded.config, mtime: loaded.mtime)
    }

    private func update(_ config: Config, mtime: Date?) {
        lock.lock()
        let changed = config != value
        value = config
        self.mtime = mtime
        lock.unlock()
        guard changed else { return }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
    }

    private static func modificationDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: Paths.config.path)[.modificationDate]) as? Date
    }

    private static func read() -> (config: Config, mtime: Date?) {
        let m = modificationDate()
        if let data = try? Data(contentsOf: Paths.config),
           let decoded = try? JSONDecoder().decode(Config.self, from: data) {
            return (decoded, m)
        }
        return (Config(), m)
    }
}
