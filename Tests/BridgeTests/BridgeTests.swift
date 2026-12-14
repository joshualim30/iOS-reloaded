import XCTest
@testable import Bridge

final class BridgeTests: XCTestCase {
    typealias Object = [String: Any]
    private var connection = Connection()
    private var actions = [String]()

    private func send(_ line: String) -> Data? {
        connection.receive(Data(line.utf8)) { action, _ in
            self.actions.append(action)
            return ["ok": action != "apply", "details": "one\ntwo"]
        }
    }

    private func response(_ line: String, _ key: String = "result") throws -> Object {
        let bytes = try XCTUnwrap(send(line))
        XCTAssertFalse(bytes.contains(0x0A))
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? Object)
        return try XCTUnwrap(decoded[key] as? Object)
    }

    private let initialize = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"demo","version":"1"}}}"#
    private let apply = #"{"jsonrpc":"2.0","id":"a","method":"tools/call","params":{"name":"hot_apply"}}"#

    func testHandshakeDiscoveryAndDispatch() throws {
        XCTAssertEqual(try response(apply, "error")["code"] as? Int, -32002)
        XCTAssertEqual(try response(initialize)["protocolVersion"] as? String, "2025-11-25")
        XCTAssertNil(send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        let listing = try response(#"{"jsonrpc":"2.0","method":"tools/list","id":"list"}"#)
        let tools = try XCTUnwrap(listing["tools"] as? [Object])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, ["hot_apply", "hot_status", "hot_logs", "hot_acquire", "hot_release", "hot_doctor", "hot_discover", "hot_setup", "hot_init", "hot_start", "hot_stop", "hot_probe"])
        for tool in tools {
            let name = try XCTUnwrap(tool["name"] as? String)
            let flags = try XCTUnwrap(tool["annotations"] as? Object)
            XCTAssertEqual(flags["readOnlyHint"] as? Bool, ["hot_status", "hot_logs", "hot_doctor"].contains(name))
        }
        let result = try response(apply)
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertEqual((result["structuredContent"] as? Object)?["details"] as? String, "one\ntwo")
        let status = try response(apply.replacingOccurrences(of: "hot_apply", with: "hot_status"))
        XCTAssertEqual(status["isError"] as? Bool, false)
        _ = try response(apply.replacingOccurrences(of: "hot_apply", with: "hot_logs"))
        XCTAssertEqual(actions, ["apply", "status", "logs"])
    }

    func testSelectionOnly() throws {
        _ = try response(initialize)
        let valid = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"hot_setup","arguments":{"scheme":"A"}}}"#
        XCTAssertEqual(try response(valid)["isError"] as? Bool, false)
        XCTAssertEqual(try response(valid.replacingOccurrences(of:"scheme",with:"build"))["isError"] as? Bool,true)
        XCTAssertEqual(try response(valid.replacingOccurrences(of:"hot_setup",with:"hot_probe"))["isError"] as? Bool,true)
        XCTAssertEqual(try response(apply.replacingOccurrences(of:"hot_apply",with:"hot_init"))["isError"] as? Bool,true)
        XCTAssertEqual(actions, ["setup"])
    }

    func testStatelessDiscovery() throws {
        let request = #"{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{},"io.modelcontextprotocol/clientInfo":{"name":"demo","version":"1"}}}}"#
        let result = try response(request)
        XCTAssertEqual(result["resultType"] as? String, "complete")
        XCTAssertEqual((result["supportedVersions"] as? [String])?.first, "2026-07-28")
        let unsupported = request.replacingOccurrences(of: "2026-07-28", with: "2099-01-01")
        XCTAssertEqual(try response(unsupported, "error")["code"] as? Int, -32022)
        XCTAssertEqual(try response(apply, "error")["code"] as? Int, -32002)
    }

    func testInvalidRequestsNeverDispatch() throws {
        _ = try response(initialize)
        XCTAssertNil(send(#"{"jsonrpc":"2.0","method":"tools/call","params":{"name":"hot_apply"}}"#))
        XCTAssertEqual(try response("{", "error")["code"] as? Int, -32700)
        XCTAssertEqual(try response("[]", "error")["code"] as? Int, -32600)
        XCTAssertEqual(try response(#"{"jsonrpc":"2.0","method":"shell","id":2}"#, "error")["code"] as? Int, -32601)
        let unknown = apply.replacingOccurrences(of: "hot_apply", with: "start")
        XCTAssertEqual(try response(unknown, "error")["code"] as? Int, -32602)
        let malformed = #"{"jsonrpc":"2.0","id":true,"method":"tools/call","params":{"name":"hot_apply"}}"#
        XCTAssertEqual(try response(malformed, "error")["code"] as? Int, -32600)
        let extra = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"hot_apply","arguments":{"path":"/"}}}"#
        XCTAssertEqual(try response(extra)["isError"] as? Bool, true)
        XCTAssertEqual(actions, [])
    }
}
