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
