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

import Dispatch
import SwiftSyntax
@_spi(Testing) import SwiftSyntaxBuilder
import XCTest

/// A tree parsed from the same string interpolation before is reused, as a
/// tree of its own.
final class InterpolatedSyntaxCacheTests: XCTestCase {
  func testSameSourceGivesEqualTrees() throws {
    let first: ExprSyntax = "foo(1, bar: [2, 3])"
    let second: ExprSyntax = "foo(1, bar: [2, 3])"
    XCTAssertEqual(first.description, "foo(1, bar: [2, 3])")
    XCTAssertEqual(second.description, first.description)
    XCTAssertEqual(second.kind, .functionCallExpr)
    XCTAssertEqual(second.debugDescription, first.debugDescription)
    // The trees and their nodes are distinct.
    XCTAssertNotEqual(second.id, first.id)
    let firstToken = try XCTUnwrap(first.firstToken(viewMode: .all))
    let secondToken = try XCTUnwrap(second.firstToken(viewMode: .all))
    XCTAssertNotEqual(secondToken.id, firstToken.id)
    XCTAssertEqual(secondToken.id.indexInTree, firstToken.id.indexInTree)
  }

  func testTreeWithErrorIsParsedAgain() {
    withStringInterpolationParsingErrorsSuppressed {
      let first: ExprSyntax = "foo(1,"
      let second: ExprSyntax = "foo(1,"
      XCTAssertTrue(first.hasError)
      XCTAssertTrue(second.hasError)
      XCTAssertEqual(second.description, first.description)
    }
  }

  func testTypeIsPartOfTheKey() {
    let expr: ExprSyntax = "[Int]"
    let type: TypeSyntax = "[Int]"
    let decl: DeclSyntax = "let a = [Int]"
    XCTAssertEqual(expr.kind, .arrayExpr)
    XCTAssertEqual(type.kind, .arrayType)
    XCTAssertEqual(decl.kind, .variableDecl)
    XCTAssertEqual(ExprSyntax("[Int]").kind, .arrayExpr)
    XCTAssertEqual(TypeSyntax("[Int]").kind, .arrayType)
  }

  func testInterpolationsAreDistinguished() {
    for _ in 0..<2 {
      for i in 0..<5 {
        let expr: ExprSyntax = "f(\(literal: i), \(raw: "x\(i)"))"
        XCTAssertEqual(expr.description, "f(\(i), x\(i))")
      }
    }
  }

  func testLongSourceIsParsedAgain() {
    let elements = (0..<400).map { "\($0)" }.joined(separator: ", ")
    let first: ExprSyntax = "[\(raw: elements)]"
    let second: ExprSyntax = "[\(raw: elements)]"
    XCTAssertEqual(first.description, second.description)
    XCTAssertNotEqual(first.id, second.id)
  }

  func testConcurrentUse() {
    DispatchQueue.concurrentPerform(iterations: 64) { i in
      let n = i % 8
      let decl: DeclSyntax = "func f\(raw: n)() -> Int { return \(literal: n) }"
      XCTAssertEqual(decl.description, "func f\(n)() -> Int { return \(n) }")
    }
  }
}
