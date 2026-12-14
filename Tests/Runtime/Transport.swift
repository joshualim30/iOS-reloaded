import CryptoKit
import Foundation

private extension Sequence where Element == UInt8 {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

@MainActor struct Transport {
    private let directory: URL
    private let session: String
    private let key: SymmetricKey

    init() throws {
        let env = ProcessInfo.processInfo.environment
        session = env["IOS_RELOADED_SESSION"]!
        key = SymmetricKey(data: Data(env["IOS_RELOADED_TOKEN"]!.utf8))
        directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("tmp/ios-reloaded-" + session)
        start(nil)
        let data = try Data(contentsOf: directory.appendingPathComponent("ready.json"))
        let ready = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        precondition(ready["session"] as? String == session && ready["pid"] as? Int32 == getpid())
    }

    func submit(_ path: String, corrupt: Bool = false) throws {
        let id = UUID().uuidString
        var bytes = try Data(contentsOf: URL(fileURLWithPath: path))
        let hash = SHA256.hash(data: bytes).hex
        let signed = Data("\(session)\n\(id)\n\(hash)".utf8)
        let mac = HMAC<SHA256>.authenticationCode(for: signed, using: key).hex
        let request = try JSONEncoder().encode(["id": id, "sha256": hash, "mac": mac])
        if corrupt { bytes.append(0) }
        try bytes.write(to: directory.appendingPathComponent("\(id).dylib"), options: .atomic)
        try request.write(to: directory.appendingPathComponent("request.json"), options: .atomic)

        let url = directory.appendingPathComponent("\(id).json")
        let deadline = Date(timeIntervalSinceNow: 5)
        while !FileManager.default.fileExists(atPath: url.path) {
            precondition(Date() < deadline, "Timed out waiting for loader receipt")
            // The loader synchronously applies on the main queue.
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        let data = try Data(contentsOf: url)
        let receipt = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        precondition(receipt["id"] as? String == id && receipt["ok"] as? Bool == !corrupt,
                     "Unexpected receipt: \(receipt)")
        if corrupt {
            precondition(receipt["message"] as? String == "Patch hash mismatch")
            print("Rejected tampered patch")
        }
    }
}
