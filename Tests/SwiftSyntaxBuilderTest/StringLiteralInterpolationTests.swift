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

import SwiftBasicFormat
import SwiftSyntax
import SwiftSyntaxBuilder
import XCTest

final class StringLiteralInterpolationTests: XCTestCase {
  /// The text that interpolating `string` with `literal:` gave before strings
  /// were written directly: the formatted text of the built literal.
  private func builtText(_ string: String) -> String {
    return ExprSyntax(literal: string).formatted(using: BasicFormat()).description
  }

  private func assertSameAsBuilt(_ string: String, file: StaticString = #filePath, line: UInt = #line) {
    let interpolated: ExprSyntax = "\(literal: string)"
    XCTAssertEqual(interpolated.description, builtText(string), "for \(string.debugDescription)", file: file, line: line)
  }

  func testInterestingStrings() {
    let strings = [
      "", "abc", "a\"b", "a\\b", "#", "\"#", "\\#", "\"##\"", "a\nb", "\r\n", "\r", "\t", "\u{2028}", "\u{2029}",
      "\u{85}", "\0", "\u{7}", "\u{7F}", "é", "😀", "\\(x)", "\"\\#(x)", "\"\"\"", "#\"", "##", "a\"#b\\##c",
      "e\u{301}", "\n\n", " leading and trailing ",
    ]
    for string in strings {
      assertSameAsBuilt(string)
    }
  }

  func testRandomStrings() {
    let alphabet: [String] = ["a", " ", "\"", "\\", "#", "\n", "\r", "\t", "é", "\u{2028}", "\u{1}", "(", ")", "😀", "\u{301}"]
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    func next() -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int(truncatingIfNeeded: state >> 33)
    }
    for _ in 0..<3000 {
      let length = next() % 8
      let string = (0..<length).map { _ in alphabet[next() % alphabet.count] }.joined()
      assertSameAsBuilt(string)
    }
  }

  func testInExpression() {
    let name = "x\"y"
    let expr: ExprSyntax = "f(\(literal: name), \(literal: 1))"
    XCTAssertEqual(expr.description, ##"f(#"x"y"#, 1)"##)
  }

  func testIndentedTemplateStillIndents() {
    let decl: DeclSyntax = """
      let x = [
        \(literal: "a\nb")
      ]
      """
    XCTAssertEqual(
      decl.description,
      """
      let x = [
        "a\\nb"
      ]
      """
    )
  }

  func testCustomFormatIsUsed() {
    final class QuoteSpacingFormat: BasicFormat {
      override func visit(_ token: TokenSyntax) -> TokenSyntax {
        let token = super.visit(token)
        guard token.tokenKind == .stringQuote else { return token }
        return token.with(\.trailingTrivia, .space)
      }
    }
    let expr: ExprSyntax = "\(literal: "a", format: QuoteSpacingFormat())"
    XCTAssertEqual(expr.description, ExprSyntax(literal: "a").formatted(using: QuoteSpacingFormat()).description)
  }

  func testInitialIndentationFormatIsUsed() {
    let format = BasicFormat(initialIndentation: .spaces(2))
    let expr: ExprSyntax = "\(literal: "a", format: format)"
    XCTAssertEqual(expr.description, ExprSyntax(literal: "a").formatted(using: format).description)
  }
}
