#if !os(iOS) || !targetEnvironment(simulator)
#error("This loader is only for the iOS Simulator.")
#endif
import CryptoKit
import Darwin
import Foundation

private struct Ready: Encodable {
    let session: String
    let pid: Int32
}

private struct Request: Decodable {
    let id, sha256, mac: String
}

private struct Receipt: Encodable {
    let id: String
    let ok: Bool
    let message: String
}

private func digestBytes(_ hex: String) -> Data? {
    guard hex.utf8.count == 64, hex.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
        return nil
    }
    var bytes = Data()
    var rest = hex[...]
    while !rest.isEmpty {
        guard let byte = UInt8(rest.prefix(2), radix: 16) else { return nil }
        bytes.append(byte)
        rest = rest.dropFirst(2)
    }
    return bytes
}

// Requests are published by atomic rename. Process them serially off the main thread.
// Keep loaded images resident: dynamic replacements can still reference earlier images.
private final class Inbox {
    private let directory: URL
    private let session: String
    private let key: SymmetricKey
    private var consumed = Set<String>()
    private let watcher: DispatchSourceFileSystemObject

    init?(session: String, token: String) {
        guard UUID(uuidString: session) != nil, digestBytes(token) != nil else { return nil }
        self.session = session
        self.key = SymmetricKey(data: Data(token.utf8))
        directory = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("tmp/ios-reloaded-" + session, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { return nil }
        let fd = open(directory.path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        watcher = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename],
            queue: DispatchQueue(label: "ios-reloaded.inbox"))
        watcher.setCancelHandler { close(fd) }
        watcher.setEventHandler { [weak self] in self?.consume() }
        watcher.resume()
        do {
            try JSONEncoder().encode(Ready(session: session, pid: getpid()))
                .write(to: directory.appendingPathComponent("ready.json"), options: .atomic)
        } catch {
            watcher.cancel()
            return nil
        }
    }

    private func consume() {
        let disabled = directory.appendingPathComponent("disabled")
        if !watcher.data.isDisjoint(with: [.delete, .rename]) || FileManager.default.fileExists(atPath: disabled.path) {
            watcher.cancel()
            return
        }
        let url = directory.appendingPathComponent("request.json")
        guard let data = try? read(url, limit: 4096),
              let request = try? JSONDecoder().decode(Request.self, from: data),
              UUID(uuidString: request.id) != nil, !consumed.contains(request.id) else { return }
        let signed = Data("\(session)\n\(request.id)\n\(request.sha256)".utf8)
        guard let mac = digestBytes(request.mac), let expected = digestBytes(request.sha256),
              HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: signed, using: key) else { return }
        consumed.insert(request.id)

        func reply(_ ok: Bool, _ message: String) {
            let receipt = Receipt(id: request.id, ok: ok, message: message)
            try? JSONEncoder().encode(receipt).write(
                to: directory.appendingPathComponent(request.id + ".json"), options: .atomic)
        }
        do {
            let bytes = try read(directory.appendingPathComponent(request.id + ".dylib"), limit: 128 << 20)
            guard Data(SHA256.hash(data: bytes)) == expected else {
                reply(false, "Patch hash mismatch")
                return
            }
            // Never dlopen the sender's path: stage precisely the bytes we authenticated.
            let staged = directory.appendingPathComponent(UUID().uuidString + ".dylib")
            try bytes.write(to: staged, options: .withoutOverwriting)
            let failure: String? = DispatchQueue.main.sync {
                guard !FileManager.default.fileExists(atPath: disabled.path) else {
                    return "Reloading disabled"
                }
                guard dlopen(staged.path, RTLD_NOW | RTLD_LOCAL) != nil else {
                    return dlerror().map { String(cString: $0) } ?? "dlopen failed"
                }
                NotificationCenter.default.post(name: Notification.Name("ios-reloaded.didApply"), object: nil)
                return nil
            }
            reply(failure == nil, failure ?? "Loaded patch and posted reload notification")
        } catch {
            reply(false, "Patch file unavailable or invalid: \(error.localizedDescription)")
        }
    }

    private func read(_ url: URL, limit: Int) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0, info.st_size <= limit,
              let bytes = try file.read(upToCount: Int(info.st_size)), bytes.count == info.st_size else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return bytes
    }
}

@MainActor private var activeInbox: Inbox?

@_cdecl("ios_reloaded_start")
@MainActor public func start(_ context: UnsafeMutableRawPointer?) {
    let env = ProcessInfo.processInfo.environment
    guard let session = env["IOS_RELOADED_SESSION"], let token = env["IOS_RELOADED_TOKEN"] else { return }
    activeInbox = Inbox(session: session, token: token)
}
