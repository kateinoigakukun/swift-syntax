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

import SwiftParser
import SwiftSyntax
import XCTest

class TrimmedTests: XCTestCase {
  private func assertTrimmed<Node: SyntaxProtocol>(
    _ node: Node,
    _ expected: String,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let trimmed = node.trimmed
    XCTAssertEqual(trimmed.description, expected, file: file, line: line)
    XCTAssertNil(trimmed.parent, "trimmed node should be detached", file: file, line: line)
    XCTAssertEqual(trimmed.firstToken(viewMode: .all)?.leadingTrivia, [], file: file, line: line)
    XCTAssertEqual(trimmed.lastToken(viewMode: .all)?.trailingTrivia, [], file: file, line: line)
  }

  private func parsedExpression(_ source: String) -> ExprSyntax {
    let file = Parser.parse(source: source)
    return file.statements.first!.item.as(ExprSyntax.self)!
  }

  func testParsedTrivia() {
    assertTrimmed(parsedExpression("  a + b  "), "a + b")
    assertTrimmed(parsedExpression("  a + b"), "a + b")
    assertTrimmed(parsedExpression("a + b  "), "a + b")
    assertTrimmed(parsedExpression("a + b"), "a + b")
  }

  func testMaterializedTrivia() {
    let leading = TokenSyntax.identifier("a", leadingTrivia: .spaces(2))
    let trailing = TokenSyntax.identifier("b", trailingTrivia: .newline)
    let expr = SequenceExprSyntax(elements: [
      ExprSyntax(DeclReferenceExprSyntax(baseName: leading)),
      ExprSyntax(BinaryOperatorExprSyntax(operator: .binaryOperator("+", leadingTrivia: .space, trailingTrivia: .space))),
      ExprSyntax(DeclReferenceExprSyntax(baseName: trailing)),
    ])
    assertTrimmed(expr, "a + b")
  }

  func testZeroLengthTriviaIsRemoved() {
    // A piece without text still counts as trivia to remove.
    let token = TokenSyntax.identifier("a", leadingTrivia: .spaces(0), trailingTrivia: .tabs(0))
    assertTrimmed(token, "a")
    XCTAssertEqual(token.trimmed.leadingTrivia.count, 0)
    XCTAssertEqual(token.trimmed.trailingTrivia.count, 0)
  }

  func testMissingTokens() {
    let missing = TokenSyntax.identifier("a", leadingTrivia: .space, presence: .missing)
    XCTAssertEqual(missing.trimmed.leadingTrivia, [])
    XCTAssertEqual(MissingExprSyntax().trimmed.description, MissingExprSyntax().description)
  }

  func testNodeWithoutTokens() {
    let list = CodeBlockItemListSyntax([])
    XCTAssertEqual(list.trimmed.description, "")
  }

  func testTrimmedChildIsDetached() {
    let expr = parsedExpression(" a ")
    XCTAssertNotNil(expr.parent)
    assertTrimmed(expr, "a")
    let alreadyTrimmed = parsedExpression("a")
    assertTrimmed(alreadyTrimmed, "a")
  }
}
