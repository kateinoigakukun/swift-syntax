//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2014 - 2023 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import SwiftSyntax
import SwiftSyntaxBuilder
import SyntaxSupport
import Utils

/// This file generates the syntax nodes for SwiftSyntax. To keep the generated
/// files at a manageable file size, it is to be invoked multiple times with the
/// variable `emitKind` set to a base kind listed in
/// It then only emits those syntax nodes whose base kind are that specified kind.
func syntaxNode(nodesStartingWith: [Character]) -> SourceFileSyntax {
  SourceFileSyntax(leadingTrivia: copyrightHeader) {
    for node in SYNTAX_NODES.compactMap(\.layoutNode)
    where nodesStartingWith.contains(node.kind.syntaxType.description.droppingLeadingUnderscores.first!) {
      // We are actually handling this node now
      try! StructDeclSyntax(
        """
        // MARK: - \(node.kind.syntaxType)

        \(SwiftSyntax.Trivia(joining: [node.documentation, node.experimentalDocNote, node.grammar, node.containedIn]))\
        \(node.node.apiAttributes())\
        public struct \(node.kind.syntaxType): \(node.baseType.syntaxBaseName)Protocol, SyntaxHashable, \(node.base.leafProtocolType)
        """
      ) {
        for childNodeChoices in node.node.childrenNodeChoices() {
          childNodeChoices.enumDecl
        }

        // ==============
        // Initialization
        // ==============

        DeclSyntax("public let _syntaxNode: Syntax")

        DeclSyntax(
          """
          static func isKindOf(_ kind: SyntaxKind) -> Bool {
            return kind == .\(node.enumCaseCallName)
          }
          """
        )

        DeclSyntax(
          """
          public init?(_ node: __shared some SyntaxProtocol) {
            guard Self.isKindOf(node.raw.kind) else { return nil }
            self._syntaxNode = node._syntaxNode
          }
          """
        )

        DeclSyntax(
          """
          @_transparent
          init(unsafeCasting node: Syntax) {
            self._syntaxNode = node
          }
          """
        )

        let initSignature = InitSignature(node)

        try! InitializerDeclSyntax(
          """
          \(initSignature.generateInitializerDocComment())\
          \(initSignature.generateInitializerDeclHeader())
          """
        ) {
          // Generic parameters are kept alive as `Syntax`, so that the tuple's
          // type is known statically rather than formed at run time.
          let lifetimeElements = node.children.map { child -> String in
            let name = child.baseCallName.description
            guard child.kind.isNodeChoicesEmpty && child.hasBaseType else {
              return name
            }
            return child.isOptional ? "\(name).map { Syntax($0) }" : "Syntax(\(name))"
          }

          let initializeChildren = node.children.enumerated().map { (index, child) -> String in
            let raw = MemberAccessExprSyntax(
              base: child.buildableType.optionalChained(
                expr: ExprSyntax("\(child.baseCallName)")
              ),
              period: .periodToken(),
              name: "raw"
            )
            return "layout.initializeElement(at: \(index), to: \(raw))"
          }

          ExprSyntax(
            """
            // Extend the lifetime of all parameters so their arenas don't get destroyed
            // before they can be added as children of the new arena.
            self = withExtendedLifetime((RawSyntaxArena.forBuilding(), (
              \(raw: lifetimeElements.joined(separator: ",\n"))
            ))) { (arena, _) in
              let raw = RawSyntax.makeLayout(
                kind: SyntaxKind.\(node.memberCallName),
                count: \(raw: node.children.count),
                arena: arena,
                leadingTrivia: leadingTrivia,
                trailingTrivia: trailingTrivia
              ) { layout in
                \(raw: initializeChildren.joined(separator: "\n"))
              }
              return Syntax.forRoot(raw, rawNodeArena: arena).cast(Self.self)
            }
            """
          )
        }

        for (index, child) in node.children.enumerated() {
          // ===================
          // Children properties
          // ===================

          let childType: TypeSyntax =
            child.kind.isNodeChoicesEmpty ? child.syntaxNodeKind.syntaxType : child.syntaxChoicesType
          let type = child.isOptional ? TypeSyntax("\(childType)?") : TypeSyntax("\(childType)")

          try! VariableDeclSyntax(
            """
            \(child.documentation)\
            \(child.apiAttributes)public var \(child.varDeclName): \(type)
            """
          ) {
            AccessorDeclSyntax(accessorSpecifier: .keyword(.get)) {
              let optionalityMarker: TokenSyntax =
                child.isOptional ? .infixQuestionMarkToken() : .exclamationMarkToken()
              StmtSyntax("return Syntax(self).child(at: \(raw: index))\(optionalityMarker).cast(\(childType).self)")
            }

            AccessorDeclSyntax(
              """
              set(value) {
                self = Syntax(self).replacingChild(at: \(raw: index), with: Syntax(value), rawAllocationArena: RawSyntaxArena.forBuilding()).cast(\(node.kind.syntaxType).self)
              }
              """
            )
          }

          // ===============
          // Adding children
          // ===============
          // We don't currently support adding elements to a specific unexpected collection.
          // If needed, this could be added in the future, but for now withUnexpected should be sufficient.
          if let childNode = SYNTAX_NODE_MAP[child.syntaxNodeKind]?.collectionNode,
            !child.isUnexpectedNodes,
            case .collection(_, collectionElementName: let childElt?, _, _, generateDeprecatedAddFunction: true) =
              child.kind
          {
            let childEltType = childNode.collectionElementType.syntaxBaseName
            // Where the collection sits among the node's real children, which is
            // where `realChild(at:)` reads it whatever the node's storage.
            let realIndex =
              node.interleavesUnexpectedChildren
              ? node.children[..<index].filter { !$0.isUnexpectedNodes }.count : index

            DeclSyntax(
              """
              /// Adds the provided `element` to the node's `\(child.identifier)`
              /// collection.
              ///
              /// - param element: The new `\(raw: childElt)` to add to the node's
              ///                  `\(child.identifier)` collection.
              /// - returns: A copy of the receiver with the provided `\(raw: childElt)`
              ///            appended to its `\(child.identifier)` collection.
              @available(*, deprecated, message: "Use node.\(child.identifier).append(newElement) instead")
              public func add\(raw: childElt)(_ element: \(childEltType)) -> \(node.kind.syntaxType) {
                var collection: RawSyntax
                let arena = RawSyntaxArena.forBuilding()
                if let col = raw.layoutView!.realChild(at: \(raw: realIndex)) {
                  collection = col.layoutView!.appending(element.raw, arena: arena)
                } else {
                  collection = RawSyntax.makeLayout(kind: SyntaxKind.\(childNode.memberCallName),
                                                    from: [element.raw], arena: arena)
                }
                return Syntax(self)
                  .replacingChild(at: \(raw: index), with: collection, rawNodeArena: arena, rawAllocationArena: arena)
                  .cast(\(node.kind.syntaxType).self)
              }
              """
            )
          }
        }

        let layout = ArrayExprSyntax {
          for child in node.children {
            ArrayElementSyntax(
              expression: ExprSyntax(#"\Self.\#(child.memberCallName)"#)
            )
          }
        }
        "public static let structure: SyntaxNodeStructure = .layout(\(layout))"
      }
    }
  }
}

extension ChildNodeChoices {
  var enumDecl: EnumDeclSyntax {
    try! EnumDeclSyntax("public enum \(self.name): SyntaxChildChoices, SyntaxHashable") {
      for choice in self.choices {
        choice.enumCaseDecl()
      }

      self.syntaxGetter(propertyName: "_syntaxNode", propertyType: "Syntax")

      self.isKindOfFuncDecl(parameterName: "kind", parameterType: "SyntaxKind", accessLevel: nil)

      for choice in self.choices {
        choice.baseTypeInitDecl(hasArgumentName: false) ?? choice.concreteTypeInitDecl
      }

      self.syntaxInitDecl(inputType: "__shared some SyntaxProtocol")

      try! VariableDeclSyntax("public static var structure: SyntaxNodeStructure") {
        let choices = ArrayExprSyntax {
          for choice in self.choices {
            ArrayElementSyntax(
              expression: ExprSyntax(".node(\(choice.syntaxType).self)")
            )
          }
        }

        StmtSyntax("return .choices(\(choices))")
      }

      for choice in self.choices {
        choice.castingMethods
      }
    }
  }
}
