//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2014 - 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

@_spi(MacroExpansion) import SwiftBasicFormat
import SwiftParser
import SwiftSyntax
import XCTest

/// `formattedTrimmedDescription` must produce the same text as formatting the tree and printing it.
final class FormattedTextTests: XCTestCase {
  private class TriviaRemover: SyntaxRewriter {
    override func visit(_ token: TokenSyntax) -> TokenSyntax {
      return token.detached.with(\.leadingTrivia, []).with(\.trailingTrivia, [])
    }
  }

  private func check(_ source: String, line: UInt = #line) {
    let tree = Syntax(Parser.parse(source: source))
    XCTAssertFalse(tree.hasError, line: line)
    for tree in [tree, TriviaRemover().rewrite(tree, detach: true)] {
      for indentation: Trivia? in [nil, .spaces(2), .tab] {
        let expected = tree.formatted(using: BasicFormat(indentationWidth: indentation))
          .trimmedDescription(matching: \.isWhitespace)
        let actual = tree.formattedTrimmedDescription(using: BasicFormat(indentationWidth: indentation))
        XCTAssertEqual(actual, expected, line: line)
      }
    }
  }

  func testDeclarations() {
    check("struct S<T: P> { let a: [String: Int] = [:]\n  // comment\nfunc f(_ x: (Int) -> Void) async throws -> Int { x(1); return a.count } }")
    check("enum E { case a(Int, b: String), c }\n\n\nextension E: P where T == Int {}")
  }

  func testStatements() {
    check("if xs.contains(where: { $0 == 1 }), let y { foo { bar in baz(bar) } } else { a ? b : c }")
    check("switch x { case .a: f()\n case .b where c: g()\n default: break }")
  }

  func testStrings() {
    check("let x = \"a \\(b.map { $0 + 1 }) c\"\nlet y = #\"raw\"#")
    check("func f() {\n  let x = \"\"\"\n    multi \\(line {\n     1 })\n      indented\n\n    \"\"\"\n}")
  }

  func testIfConfigAndEmptyNodes() {
    check("#if DEBUG\n#elseif os(Linux)\nfoo()\n#else\n#endif\nstruct S {\n#if A\nvar a: Int { get }\n#endif\n}")
  }

  func testPartiallyIndented() {
    check("func f() {\n      foo(\n        a,\n          b: 1 /* c */ , c\n    )   \n\tbar()  \n}")
  }

  /// Trees whose trivia only consists of newlines and spaces take a separate path.
  func testRandomWhitespace() {
    struct Generator: RandomNumberGenerator {
      var state: UInt64
      mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return (state ^ (state >> 29)) &* 0xBF58_476D_1CE4_E5B9
      }
    }
    var generator = Generator(state: 1)
    let sources = [
      "struct S<T: P> { let a: [String: Int] = [:]; func f(_ x: (Int) -> Void) async throws -> Int { x(1); return a.count } }",
      "if xs.contains(where: { $0 == 1 }), let y { foo { bar in baz(bar) } } else { a ? b : c }",
      "switch x { case .a: f()\n case .b where c: g(a, b: [1, 2])\n default: break }",
      "let x = \"a \\(b.map { $0 + 1 }) c\"\nlet y = #\"raw\"#",
      "func f() {\n  let x = \"\"\"\n    multi \\(line {\n     1 })\n      indented\n\n    \"\"\"\n}",
      "#if DEBUG\n#elseif os(Linux)\nfoo()\n#else\n#endif\nstruct S {\n#if A\nvar a: Int { get }\n#endif\n}",
      "@available(macOS 11.2, *) public init?<T>(_ a: Self.Type) { self[0] = super.init(a: Any.self) }",
    ]
    var checkedCount = 0
    for source in sources {
      let tokens = Array(Parser.parse(source: source).tokens(viewMode: .sourceAccurate))
      for _ in 0..<150 {
        var text = ""
        for token in tokens {
          let changes = Int.random(in: 0..<4, using: &generator) == 0
          let whitespace = ["", " ", "  ", "\n", "\n   ", "\n\n  "].randomElement(using: &generator)!
          text += changes ? whitespace : token.leadingTrivia.description
          text += token.text
          text += changes && token.trailingTrivia.isEmpty ? "" : token.trailingTrivia.description
        }
        let tree = Parser.parse(source: text)
        checkedCount += tree.hasError ? 0 : 1
        for indentation: Trivia in [.spaces(2), .spaces(4)] {
          let format = { BasicFormat(indentationWidth: indentation, initialIndentation: .spaces(1)) }
          let formatted = tree.formatted(using: format())
          XCTAssertEqual(
            tree.formattedTrimmedDescription(using: format()),
            formatted.trimmedDescription(matching: \.isWhitespace),
            text.debugDescription
          )
          XCTAssertEqual(tree.formattedDescription(using: format()), formatted.description, text.debugDescription)
        }
      }
    }
    XCTAssertGreaterThan(checkedCount, 300)
  }

  func testEmptyTree() {
    let list = CodeBlockItemListSyntax([])
    XCTAssertEqual(list.formattedTrimmedDescription(using: BasicFormat()), "")
  }

  func testAttachedAndErroneousNodes() {
    let tree = Parser.parse(source: "struct S {\n    func f() {g()}\n}\nlet = 1")
    let nodes = [Syntax(tree), Syntax(tree.statements.first!.item)]
    for node in nodes {
      XCTAssertEqual(
        node.formattedTrimmedDescription(using: BasicFormat()),
        node.formatted().trimmedDescription(matching: \.isWhitespace)
      )
    }
  }
}
