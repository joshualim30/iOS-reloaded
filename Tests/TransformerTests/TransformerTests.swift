import XCTest
import SwiftParser
import SwiftSyntax
import Transformer

final class TransformerTests: XCTestCase {
    private func patch(_ original: String, _ edited: String) throws -> String {
        let output = try Transformer.patch(before: original, after: edited, module: "Example", filename: "Card.swift")
        XCTAssertFalse(Parser.parse(source: output).hasError, output)
        return output
    }

    func testSwiftUIBody() throws {
        let original = """
        import SwiftUI
        struct Card: View {
            @State private var count = 0
            var body: some View {
                Text("👋")
                Text(String(count))
            }
        }
        """
        let edit = original.replacingOccurrences(of: "👋", with: "こんにちは")
        let result = try patch(original, edit)
        XCTAssertTrue(result.contains(#"@_private(sourceFile: "Card.swift") import Example"#))
        XCTAssertTrue(result.contains("extension Example.Card"))
        XCTAssertTrue(result.contains("@_dynamicReplacement(for: body)"))
        XCTAssertTrue(result.contains("@SwiftUI.ViewBuilder"))
        XCTAssertTrue(result.contains("こんにちは"))
        XCTAssertFalse(result.contains("@State"))
        XCTAssertNotEqual(result, try patch(original, edit))
    }

    func testFunctionsAndGetters() throws {
        let original = """
        final class Card {
            private var number: Int { get { 1 } }
            func refresh() { print(1) }
            private static func add(_ value: Int, to total: Int) -> Int { value + total + 1 }
            func untouched() {}
        }
        extension Card { var display: String { "1" } }
        """
        let result = try patch(original, original.replacingOccurrences(of: "1", with: "2"))
        for target in ["number", "refresh()", "add(_:to:)", "display"] {
            XCTAssertTrue(result.contains("@_dynamicReplacement(for: \(target))"))
        }
        XCTAssertTrue(result.contains("static func"))
        XCTAssertFalse(result.contains("untouched"))
    }

    func testStructuralAndUnsupportedEdits() throws {
        let cases = [
            "struct A { var value = 1 }",
            "struct A { init() { print(1) } }",
            "struct A { var value: Int { 1 }; var stored = 1 }",
            "struct A { func f(value: Int = 1) { print(value) } }",
            "struct A { var value: Int { get { 1 } set {} } }",
            "struct A { var value = 0 { didSet { print(1) } } }",
            "struct A<T> { func f() { print(1) } }",
            "struct A { func f() { struct Local1 {} } }",
            "struct A { func f(_ x: Int) { print(1) }; func f(_ x: String) {} }",
            "struct A { func f1() {} }",
            "struct A { func f() {} }\nstruct New1 {}",
            "struct A { func f() {} }\nextension A: P1 {}"
        ]
        for source in cases {
            XCTAssertThrowsError(try patch(source, source.replacingOccurrences(of: "1", with: "2")), source) {
                guard case TransformerError.unsupported = $0 else { return XCTFail("Unexpected error: \($0)") }
            }
        }
    }

    func testSyntaxFailureIsDistinct() {
        XCTAssertThrowsError(try patch("struct A {}", "struct A {")) {
            guard case TransformerError.invalidSyntax = $0 else { return XCTFail("Unexpected error: \($0)") }
        }
    }

    func testUntrustedConfigurationRejected() {
        for (module, file) in [("Bad\nimport B", "A.swift"), ("A", "../A.swift"), ("A", "A\nB.swift")] {
            XCTAssertThrowsError(try Transformer.patch(before: "struct A { var x: Int { 1 } }",
                                                       after: "struct A { var x: Int { 2 } }",
                                                       module: module, filename: file))
        }
    }
}

extension TransformerTests {
    func testAutomaticObservation() throws {
        let source = """
        import SwiftUI
        // 👋
        struct Card: View {
            @State private var count = 0
            var body: some View { Text("Hello") }
        }
        """
        let observed = Transformer.observe(source)
        XCTAssertEqual(observed.views, 1)
        XCTAssertFalse(observed.entry)
        XCTAssertEqual(observed.text.split(separator: "\n").count, source.split(separator: "\n").count)
        let edited = Transformer.observe(source.replacingOccurrences(of: "Hello", with: "Goodbye"))
        XCTAssertTrue(try patch(observed.text, edited.text).contains("__IOSReloadTick.shared.value"))
    }

    func testAutomaticEntryAndExclusions() {
        let source = """
        @main struct Demo: SwiftUI.App { var body: some Scene { WindowGroup {} } }
        struct Plain { var body: some View { Text("Hello") } }
        struct Generic<T>: View { var body: some View { Text("Hello") } }
        """
        let observed = Transformer.observe(source)
        XCTAssertTrue(observed.entry)
        XCTAssertEqual(observed.views, 0)
        XCTAssertEqual(observed.text, source)
    }
}
