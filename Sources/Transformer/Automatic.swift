import SwiftParser
import SwiftSyntax

extension Transformer {
    // Insert a read, never a stored property. Keep line numbers and view identity
    // stable. Run this both before the first build and on replacement bodies.
    public static func observe(_ source: String) -> (text: String, views: Int, entry: Bool) {
        guard source.contains("View") || source.contains("@main") else { return (source, 0, false) }
        let tree = Parser.parse(source: source)
        var offsets = [Int]()
        var entry = false
        for statement in tree.statements {
            guard let type = statement.item.as(StructDeclSyntax.self),
                let bases = type.inheritanceClause?.inheritedTypes.map({
                    $0.type.trimmedDescription
                })
            else { continue }
            if bases.contains("App") || bases.contains("SwiftUI.App") {
                if type.attributes.contains(where: { $0.trimmedDescription == "@main" }) {
                    entry = true
                }
            }
            guard type.genericParameterClause == nil,
                bases.contains("View") || bases.contains("SwiftUI.View")
            else { continue }
            for member in type.memberBlock.members {
                guard let decl = member.decl.as(VariableDeclSyntax.self),
                    let binding = decl.bindings.first, binding.pattern.trimmedDescription == "body",
                    let result = binding.typeAnnotation?.type.trimmedDescription,
                    ["some View", "some SwiftUI.View"].contains(result),
                    let block = binding.accessorBlock, case .getter = block.accessors
                else { continue }
                offsets.append(block.leftBrace.endPositionBeforeTrailingTrivia.utf8Offset)
            }
        }
        guard !offsets.isEmpty else { return (source, 0, entry) }
        var bytes = Array(source.utf8)
        for offset in offsets.reversed() {
            bytes.insert(contentsOf: " let _ = __IOSReloadTick.shared.value; ".utf8, at: offset)
        }
        return (String(decoding: bytes, as: UTF8.self), offsets.count, entry)
    }
}
