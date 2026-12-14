import Foundation
import SwiftParser
import SwiftSyntax

public enum TransformerError: LocalizedError {
    case invalidSyntax
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .invalidSyntax: "The edited Swift file contains syntax errors."
        case .unsupported(let reason): reason
        }
    }
}

/// Only direct, non-generic members of top-level types are candidates. Everything
/// outside a candidate's braces must match, including conditional compilation.
public enum Transformer {
    public static func patch(before: String, after: String, module: String, filename: String) throws -> String {
        guard identifier(module), filename.hasSuffix(".swift"), !filename.contains("/"),
              !filename.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw TransformerError.unsupported("Expected a module identifier and Swift basename.")
        }
        let old = Parser.parse(source: before)
        let new = Parser.parse(source: after)
        guard !new.hasError else { throw TransformerError.invalidSyntax }
        guard !old.hasError else { throw TransformerError.unsupported("Invalid baseline.") }
        let left = candidates(old)
        let right = candidates(new)
        let structural = TransformerError.unsupported("Edit outside a supported method or read-only getter.")
        guard left.count == right.count else { throw structural }
        let a = Array(before.utf8), b = Array(after.utf8)
        var i = 0, j = 0
        var changes: [Candidate] = []
        for (original, edited) in zip(left, right) {
            guard a[i..<original.range.lowerBound].elementsEqual(b[j..<edited.range.lowerBound]),
                  original.owner == edited.owner, original.target == edited.target else { throw structural }
            if !a[original.range].elementsEqual(b[edited.range]) {
                guard right.filter({ $0.owner == edited.owner && $0.target == edited.target }).count == 1 else {
                    throw TransformerError.unsupported("Ambiguous overload: \(edited.target)")
                }
                changes.append(edited)
            }
            i = original.range.upperBound
            j = edited.range.upperBound
        }
        guard a[i...].elementsEqual(b[j...]) else { throw structural }
        guard !changes.isEmpty else { throw TransformerError.unsupported("No body changes.") }
        // Local types also introduce new identities. Moving them to another dylib
        // could leave stale type metadata in live views, even inside a method.
        for (tree, members) in [(old, left), (new, right)] {
            let editedRanges = members.filter { member in
                changes.contains { $0.owner == member.owner && $0.target == member.target }
            }.map(\.range)
            for token in tree.tokens(viewMode: .sourceAccurate) {
                guard case .keyword(let keyword) = token.tokenKind,
                      [.struct, .class, .enum, .actor, .protocol].contains(keyword) else { continue }
                if editedRanges.contains(where: { $0.contains(token.positionAfterSkippingLeadingTrivia.utf8Offset) }) {
                    throw TransformerError.unsupported("Edited body declares a local type.")
                }
            }
        }

        var lines = new.statements.compactMap { $0.item.as(ImportDeclSyntax.self)?.trimmedDescription }
        lines.append("@_private(sourceFile: \(String(reflecting: filename))) import \(module)")
        for change in changes {
            let owner = change.owner == module ? module : "\(module).\(change.owner)"
            lines.append("""
            extension \(owner) {
            @_dynamicReplacement(for: \(change.target))
            \(change.declaration)
            }
            """)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private struct Candidate {
        let owner: String
        let target: String
        let range: Range<Int>
        let declaration: String
    }

    private static func identifier(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z_][A-Za-z0-9_]*\z"#, options: .regularExpression) != nil
    }

    private static func candidates(_ file: SourceFileSyntax) -> [Candidate] {
        var result: [Candidate] = []
        for item in file.statements {
            if let type = item.item.as(StructDeclSyntax.self), type.genericParameterClause == nil {
                append(type.name.text, type.memberBlock, to: &result)
            } else if let type = item.item.as(ClassDeclSyntax.self), type.genericParameterClause == nil {
                append(type.name.text, type.memberBlock, to: &result)
            } else if let type = item.item.as(EnumDeclSyntax.self), type.genericParameterClause == nil {
                append(type.name.text, type.memberBlock, to: &result)
            } else if let ext = item.item.as(ExtensionDeclSyntax.self), ext.genericWhereClause == nil {
                append(ext.extendedType.trimmedDescription, ext.memberBlock, to: &result)
            }
        }
        return result
    }

    private static func append(_ owner: String, _ block: MemberBlockSyntax, to result: inout [Candidate]) {
        guard identifier(owner) else { return }
        for member in block.members {
            let unique = "__reload_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
            if var fn = member.decl.as(FunctionDeclSyntax.self), let body = fn.body,
               fn.genericParameterClause == nil, fn.genericWhereClause == nil,
               identifier(fn.name.text), supported(fn.attributes, fn.modifiers) {
                let params = fn.signature.parameterClause.parameters
                guard params.allSatisfy({ $0.defaultValue == nil && identifier($0.firstName.text) }) else { continue }
                let labels = params.map { $0.firstName.text + ":" }.joined()
                let target = "\(fn.name.text)(\(labels))"
                fn.name = .identifier(unique, leadingTrivia: fn.name.leadingTrivia, trailingTrivia: fn.name.trailingTrivia)
                fn.modifiers = replacementModifiers(fn.modifiers)
                result.append(Candidate(owner: owner, target: target, range: contents(body.leftBrace, body.rightBrace),
                                        declaration: fn.trimmedDescription))
            } else if let variable = member.decl.as(VariableDeclSyntax.self), variable.bindings.count == 1,
                      supported(variable.attributes, variable.modifiers),
                      let binding = variable.bindings.first, binding.initializer == nil,
                      let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text, identifier(name),
                      let type = binding.typeAnnotation?.type, let block = binding.accessorBlock {
                let range: Range<Int>
                switch block.accessors {
                case .getter: range = contents(block.leftBrace, block.rightBrace)
                case .accessors(let list):
                    guard list.count == 1, let getter = list.first, getter.accessorSpecifier.text == "get",
                          let body = getter.body else { continue }
                    range = contents(body.leftBrace, body.rightBrace)
                @unknown default: continue
                }
                var attrs = variable.attributes.description
                if name == "body", ["some View", "some SwiftUI.View"].contains(type.trimmedDescription),
                   !attrs.contains("ViewBuilder") {
                    attrs += "@SwiftUI.ViewBuilder\n"
                }
                let mods = replacementModifiers(variable.modifiers).description
                let decl = "\(attrs)\(mods)var \(unique): \(type.trimmedDescription) \(block.trimmedDescription)"
                result.append(Candidate(owner: owner, target: name, range: range, declaration: decl))
            }
        }
    }

    private static func supported(_ attrs: AttributeListSyntax, _ mods: DeclModifierListSyntax) -> Bool {
        attrs.allSatisfy { element in
            guard let attr = element.as(AttributeSyntax.self) else { return false }
            return ["MainActor", "ViewBuilder", "SwiftUI.ViewBuilder", "discardableResult"].contains(attr.attributeName.trimmedDescription)
        } && mods.allSatisfy {
            ["private", "fileprivate", "public", "internal", "open", "static", "mutating", "nonisolated", "dynamic"].contains($0.name.text)
        }
    }

    private static func replacementModifiers(_ mods: DeclModifierListSyntax) -> DeclModifierListSyntax {
        DeclModifierListSyntax(mods.compactMap {
            ["static", "mutating", "nonisolated"].contains($0.name.text) ? $0 : nil
        })
    }

    private static func contents(_ left: TokenSyntax, _ right: TokenSyntax) -> Range<Int> {
        left.endPositionBeforeTrailingTrivia.utf8Offset..<right.positionAfterSkippingLeadingTrivia.utf8Offset
    }
}
