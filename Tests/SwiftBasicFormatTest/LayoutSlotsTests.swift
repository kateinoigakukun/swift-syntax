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

@testable import SwiftBasicFormat
import SwiftSyntax
import XCTest

final class LayoutSlotsTests: XCTestCase {
  private let nodes: [(kind: SyntaxKind, type: SyntaxProtocol.Type)] = [
    (.accessorBlock, AccessorBlockSyntax.self),
    (.arrayExpr, ArrayExprSyntax.self),
    (.catchItem, CatchItemSyntax.self),
    (.closureExpr, ClosureExprSyntax.self),
    (.closureParameterClause, ClosureParameterClauseSyntax.self),
    (.codeBlock, CodeBlockSyntax.self),
    (.conditionElement, ConditionElementSyntax.self),
    (.declNameArgument, DeclNameArgumentSyntax.self),
    (.dictionaryElement, DictionaryElementSyntax.self),
    (.dictionaryExpr, DictionaryExprSyntax.self),
    (.enumCaseParameterClause, EnumCaseParameterClauseSyntax.self),
    (.expressionPattern, ExpressionPatternSyntax.self),
    (.expressionSegment, ExpressionSegmentSyntax.self),
    (.forStmt, ForStmtSyntax.self),
    (.functionCallExpr, FunctionCallExprSyntax.self),
    (.functionParameterClause, FunctionParameterClauseSyntax.self),
    (.functionType, FunctionTypeSyntax.self),
    (.ifConfigClause, IfConfigClauseSyntax.self),
    (.memberBlock, MemberBlockSyntax.self),
    (.regexLiteralExpr, RegexLiteralExprSyntax.self),
    (.simpleStringLiteralExpr, SimpleStringLiteralExprSyntax.self),
    (.stringLiteralExpr, StringLiteralExprSyntax.self),
    (.switchCase, SwitchCaseSyntax.self),
    (.switchExpr, SwitchExprSyntax.self),
    (.ternaryExpr, TernaryExprSyntax.self),
    (.tupleExpr, TupleExprSyntax.self),
    (.tuplePattern, TuplePatternSyntax.self),
    (.tupleType, TupleTypeSyntax.self),
    (.unresolvedTernaryExpr, UnresolvedTernaryExprSyntax.self),
  ]

  /// Checks that `query` is `true` for exactly the children described by `expected`.
  private func check(
    _ query: (_ parent: SyntaxKind, _ index: Int) -> Bool,
    _ expected: [AnyKeyPath],
    line: UInt = #line
  ) {
    var actual: [AnyKeyPath] = []
    for node in nodes {
      guard case .layout(let keyPaths) = node.type.structure else {
        XCTFail("\(node.kind) is not a layout node", line: line)
        continue
      }
      actual += keyPaths.enumerated().filter({ query(node.kind, $0.offset) }).map({ $0.element as AnyKeyPath })
    }
    XCTAssertEqual(Set(actual), Set(expected), line: line)
  }

  func testRequiresIndent() {
    check(
      LayoutSlots.requiresIndent(parent:index:),
      [
        \AccessorBlockSyntax.accessors,
        \ArrayExprSyntax.elements,
        \ClosureExprSyntax.statements,
        \ClosureParameterClauseSyntax.parameters,
        \CodeBlockSyntax.statements,
        \DictionaryElementSyntax.value,
        \DictionaryExprSyntax.content,
        \EnumCaseParameterClauseSyntax.parameters,
        \FunctionCallExprSyntax.arguments,
        \FunctionTypeSyntax.parameters,
        \MemberBlockSyntax.members,
        \FunctionParameterClauseSyntax.parameters,
        \SwitchCaseSyntax.statements,
        \TupleExprSyntax.elements,
        \TupleTypeSyntax.elements,
      ]
    )
  }

  func testIsClosureLeftBrace() {
    check(
      LayoutSlots.isClosureLeftBrace(parent:index:),
      [
        \ClosureExprSyntax.leftBrace,
      ]
    )
  }

  func testIsStmtCondition() {
    check(
      LayoutSlots.isStmtCondition(parent:index:),
      [
        \CatchItemSyntax.pattern,
        \ConditionElementSyntax.condition,
        \ExpressionPatternSyntax.expression,
        \ForStmtSyntax.sequence,
        \ForStmtSyntax.whereClause,
        \SwitchExprSyntax.subject,
      ]
    )
  }

  func testStartsOnNewline() {
    check(
      LayoutSlots.startsOnNewline(parent:index:),
      [
        \IfConfigClauseSyntax.elements,
      ]
    )
  }

  func testIsTernaryColon() {
    check(
      LayoutSlots.isTernaryColon(parent:index:),
      [
        \TernaryExprSyntax.colon,
        \UnresolvedTernaryExprSyntax.colon,
      ]
    )
  }

  func testAllowsWhitespaceBeforeLeftParen() {
    check(
      LayoutSlots.allowsWhitespaceBeforeLeftParen(parent:index:),
      [
        \ClosureParameterClauseSyntax.leftParen,
        \FunctionTypeSyntax.leftParen,
        \TupleExprSyntax.leftParen,
        \TuplePatternSyntax.leftParen,
        \TupleTypeSyntax.leftParen,
      ]
    )
  }

  func testForbidsWhitespaceAfter() {
    check(
      LayoutSlots.forbidsWhitespaceAfter(parent:index:),
      [
        \ExpressionSegmentSyntax.backslash,
        \ExpressionSegmentSyntax.rightParen,
        \DeclNameArgumentSyntax.colon,
        \SimpleStringLiteralExprSyntax.openingQuote,
        \StringLiteralExprSyntax.openingQuote,
        \RegexLiteralExprSyntax.openingSlash,
      ]
    )
  }
}
