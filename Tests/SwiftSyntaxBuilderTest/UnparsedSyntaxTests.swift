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
@_spi(MacroExpansion) import SwiftBasicFormat
@_spi(RawSyntax) import SwiftParser
@_spi(RawSyntax) import SwiftSyntax
@_spi(Testing) import SwiftSyntaxBuilder
import XCTest

/// Nodes made from string interpolations are only parsed when their structure is
/// needed. Whether that happened must not be observable.
final class UnparsedSyntaxTests: XCTestCase {
  /// The node as it is without parsing on demand.
  private func parse<Node: SyntaxParseable>(_ source: String, as type: Node.Type) -> Node {
    var parser = Parser(source)
    return Node.parse(from: &parser)
  }

  private func check<Node: SyntaxParseable & SyntaxExpressibleByStringInterpolation>(
    _ source: String,
    as type: Node.Type,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let expected = parse(source, as: type)
    let makeNode = { "\(raw: source)" as Node }
    func dump(_ node: some SyntaxProtocol) -> String { node.debugDescription(includeTrivia: true) }

    // Every property has to be right when it is the first one that is accessed.
    XCTAssertEqual(makeNode().description, expected.description, "\(source.debugDescription)", file: file, line: line)
    XCTAssertEqual(makeNode().syntaxTextBytes, expected.syntaxTextBytes, file: file, line: line)
    XCTAssertEqual(String(describing: makeNode()), expected.description, file: file, line: line)
    XCTAssertEqual(makeNode().kind, expected.kind, file: file, line: line)
    XCTAssertEqual(makeNode().totalLength, expected.totalLength, file: file, line: line)
    XCTAssertEqual(makeNode().hasError, expected.hasError, file: file, line: line)
    XCTAssertEqual(makeNode().children(viewMode: .all).count, expected.children(viewMode: .all).count, file: file, line: line)
    XCTAssertEqual(dump(makeNode()), dump(expected), "\(source.debugDescription)", file: file, line: line)
    XCTAssertEqual(dump(makeNode().trimmed), dump(expected.trimmed), "\(source.debugDescription)", file: file, line: line)

    // The text of a node that is interpolated, with and without indentation.
    XCTAssertEqual(("\(makeNode())" as Node).description, parse(expected.description, as: type).description, file: file, line: line)
    for indentation: Trivia in [.spaces(2), .tab] {
      var interpolation = SyntaxStringInterpolation(literalCapacity: 0, interpolationCount: 0)
      interpolation.appendLiteral("{\n\(indentation)")
      interpolation.appendInterpolation(makeNode())
      interpolation.appendLiteral("x}")
      let result = SourceFileSyntax(stringInterpolation: interpolation)
      XCTAssertEqual(
        result.description,
        "{\n\(indentation)\(expected.indented(by: indentation).description)x}",
        "\(source.debugDescription)",
        file: file,
        line: line
      )
    }
  }

  /// A parsed node whose text has nothing that indenting adds to is appended
  /// as it is. Interpolating has to give what indenting gives for any node.
  func testInterpolatedParsedNodeIsIndented() {
    func name(leading: Trivia = [], trailing: Trivia = []) -> ExprSyntax {
      let token = TokenSyntax.identifier("a", leadingTrivia: leading, trailingTrivia: trailing)
      return ExprSyntax(DeclReferenceExprSyntax(baseName: token))
    }
    func string(_ content: String) -> ExprSyntax {
      return ExprSyntax(
        StringLiteralExprSyntax(
          openingQuote: .multilineStringQuoteToken(trailingTrivia: .newline),
          segments: [.stringSegment(StringSegmentSyntax(content: .stringSegment(content)))],
          closingQuote: .multilineStringQuoteToken()
        )
      )
    }
    var nodes: [ExprSyntax] = [
      name(),
      name(leading: .newline),
      name(trailing: .newline),
      name(leading: [.newlines(0)]),
      name(trailing: [.newlines(0), .spaces(1)]),
      name(leading: [.carriageReturns(0)]),
      name(leading: [.carriageReturnLineFeeds(0), .spaces(2)]),
      name(leading: [.carriageReturns(1)]),
      name(leading: [.carriageReturnLineFeeds(1)]),
      name(leading: [.verticalTabs(1)]),
      name(leading: [.formfeeds(1)]),
      name(leading: [.spaces(0)]),
      name(leading: [.lineComment("// a")]),
      name(leading: [.blockComment("/* a\n b */")]),
      name(leading: [.blockComment("/* a\u{2028} b */")]),
      name(trailing: [.docBlockComment("/** a\r\n b */")]),
      string("a"),
      string("a\n"),
      string("a\r"),
      string("a\u{0B}"),
      string("a\u{0C}"),
      string("a\u{85}"),
      string("a\u{2028}"),
      string("a\u{2029}"),
      string("\u{E9}"),
      string("\u{2030}"),
    ]
    let sources = [
      "a + b", "f(\n  a,\n  b\n)", "\"\"\"\n  a\n  b\n  \"\"\"", "a /* b\n c */ + d", "{\n  a\n}()", "a // b\n + c",
      "\"a\\(b)c\"", "[\r\n1,\r2]", "\"\u{E9}\"", "a\n",
    ]
    for source in sources {
      nodes.append(parse(source, as: ExprSyntax.self))
    }
    for node in nodes {
      for indentation: Trivia in [.spaces(2), .tab] {
        var interpolation = SyntaxStringInterpolation(literalCapacity: 0, interpolationCount: 0)
        interpolation.appendLiteral("{\n\(indentation)")
        interpolation.appendInterpolation(node)
        interpolation.appendLiteral("x}")
        let result = SourceFileSyntax(stringInterpolation: interpolation)
        XCTAssertEqual(
          result.description,
          "{\n\(indentation)\(node.indented(by: indentation).description)x}",
          "\(node.debugDescription(includeTrivia: true))"
        )
      }
      // Without indentation before it, the node is not indented.
      var interpolation = SyntaxStringInterpolation(literalCapacity: 0, interpolationCount: 0)
      interpolation.appendLiteral("{")
      interpolation.appendInterpolation(node)
      interpolation.appendLiteral("x}")
      XCTAssertEqual(SourceFileSyntax(stringInterpolation: interpolation).description, "{\(node.description)x}")
    }
  }

  private func checkAll(_ source: String, file: StaticString = #filePath, line: UInt = #line) {
    check(source, as: ExprSyntax.self, file: file, line: line)
    check(source, as: DeclSyntax.self, file: file, line: line)
    check(source, as: TypeSyntax.self, file: file, line: line)
    check(source, as: CodeBlockItemListSyntax.self, file: file, line: line)
    check(source, as: AttributeSyntax.self, file: file, line: line)
  }

  func testSources() {
    withStringInterpolationParsingErrorsSuppressed {
      for source in [
        "", " ", "\n", "// comment", "/* comment */", "x", "x ", " x", "x\n", "\n\nx", "x // y", "x /* y */", "/* x */ y",
        "x /* y", "x /* /* */ y", "\"/*\" x", "\"/*\" a */* y", "\"*/\" /* x", "f(\"http://a\")", "x // y\nz",
        "func f() {\n  a\n\n  b\n}", "func f() {\n  a\n  \n  b\n}", "\"\"\"\na\n\nb\n\"\"\"", "#/\na\n/#", "a\r\nb", "a\rb",
        "a\u{0B}b", "a\u{0C}\nb", "\"a\u{2028}\" + b", "\"a\u{85}\"", "\"\u{201C}\u{201D}\"", "\u{201C}a\u{201D}",
        "<<<<<<< a\nx\n=======\ny\n>>>>>>> b", "<<<<<<< a\nx\n=======\ny\n>>>>>>> b\nz", ">>>> a\nx\n<<<<\ny", "guard x else",
        "f(1,", "@", "@a(", "#if a\nx\n#endif", "#!/bin/sh", "#!/bin/sh\nx", "\u{FEFF}x", "x\u{FEFF}", "x\u{0}", "\u{0}x\u{0}y",
        "\\", "x\\", "'a", "`a", "`a b`", "\"a", "\"a\nb", "\"\\(a\n)\"", "}", ") x", "a\u{A0}b", "a\u{A0}", "*/ x", "x */", "日本\n語",
        "try await f(a: 1, b: 2)", "[Int: String]", "(any A & B)?", "a < b > c", "let x = 1 // a\nlet y = 2", "isolated (any A)?",
      ] {
        checkAll(source)
      }
    }
  }

  /// Random concatenations of fragments that matter to the lexer.
  func testRandomSources() {
    struct Generator: RandomNumberGenerator {
      var state: UInt64
      mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return (state ^ (state >> 29)) &* 0xBF58_476D_1CE4_E5B9
      }
    }
    let fragments = [
      "\n", "\n", "\n\n", " ", "  ", "\t", "\r", "\r\n", "/", "*", "//", "/*", "*/", "\"", "\"\"\"", "#", "\\", "(", ")", "\\(", "{", "}",
      "[", "]", "<", ">", "<<<<<<< ", ">>>>>>> ", ">>>> ", "<<<<\n", "a", "func", "let", "if", "else", "guard", "@", "#if", "#endif",
      "1", ".", "=", ",", ":", "?", "!", "'", "`", "\u{0}", "\u{2028}", "é", "\u{201C}", "\u{FEFF}", "\u{A0}", "var x: Int", "f()",
    ]
    var generator = Generator(state: 42)
    withStringInterpolationParsingErrorsSuppressed {
      for _ in 0..<3000 {
        let count = Int.random(in: 1...12, using: &generator)
        checkAll((0..<count).map { _ in fragments.randomElement(using: &generator)! }.joined())
      }
    }
  }

  /// The formatted text of a source text is remembered.
  func testFormatting() {
    withStringInterpolationParsingErrorsSuppressed {
      for source in ["func f(){a(1)\n// b\n}", "var a:Int{get{1}}", "init(){}", "let a = ", "a"] {
        for _ in 0..<2 {
          for width: Trivia in [.spaces(2), .spaces(4), .tab] {
            for initial: Trivia in [[], .spaces(3)] {
              let format = { BasicFormat(indentationWidth: width, initialIndentation: initial) }
              func check<Node: SyntaxParseable & SyntaxExpressibleByStringInterpolation>(_ type: Node.Type) {
                let expected = parse(source, as: type).formatted(using: format())
                let node = "\(raw: source)" as Node
                XCTAssertEqual(
                  node.formattedTrimmedDescription(using: format()),
                  expected.trimmedDescription(matching: \.isWhitespace)
                )
                XCTAssertEqual(node.formattedDescription(using: format()), expected.description)
              }
              check(DeclSyntax.self)
              check(ExprSyntax.self)
              check(CodeBlockItemListSyntax.self)
              check(AccessorDeclSyntax.self)
            }
          }
        }
      }
    }
  }

  func testIdentity() throws {
    let node: ExprSyntax = "foo(1)"
    let copy = node
    XCTAssertEqual(node, copy)
    XCTAssertEqual(node.id, copy.id)
    let call = try XCTUnwrap(copy.as(FunctionCallExprSyntax.self))
    XCTAssertEqual(call.calledExpression.root.id, node.id)
    XCTAssertEqual(call.calledExpression.parent, Syntax(node))
    XCTAssertNotEqual(("foo(1)" as ExprSyntax).id, node.id)
  }

  func testChildOutlivesRoot() throws {
    func argument() -> LabeledExprSyntax? {
      ("foo(a: 1)" as ExprSyntax).as(FunctionCallExprSyntax.self)?.arguments.first
    }
    let label = try XCTUnwrap(argument())
    XCTAssertEqual(label.description, "a: 1")
    XCTAssertEqual(label.root.description, "foo(a: 1)")
  }

  func testEmptyCollection() {
    XCTAssertEqual(("" as CodeBlockItemListSyntax).count, 0)
    XCTAssertEqual(("" as CodeBlockItemListSyntax).children(viewMode: .all).count, 0)
    XCTAssertNil(("" as CodeBlockItemListSyntax).firstToken(viewMode: .all))
  }

  func testModification() {
    var node: ExprSyntax = "foo(1)"
    node.leadingTrivia = .newline
    XCTAssertEqual(node.description, "\nfoo(1)")
    let block = CodeBlockItemSyntax(item: .expr("foo(\(literal: 1))"))
    XCTAssertEqual(block.description, "foo(1)")
  }

  func testInvalidUTF8() {
    let source = [UInt8(ascii: "a"), 0xFF, UInt8(ascii: "b")]
    let invalid = source.withUnsafeBufferPointer { buffer in
      var parser = Parser(buffer)
      return ExprSyntax.parse(from: &parser)
    }
    let node: ExprSyntax = "f(\(invalid))"
    XCTAssertEqual(node.syntaxTextBytes, Array("f(a".utf8) + [0xFF] + Array("b)".utf8))
    let text = node.description
    XCTAssertEqual(node.kind, .functionCallExpr)
    XCTAssertEqual(node.description, text)
  }

  func testConcurrentUse() {
    for _ in 0..<100 {
      let node: DeclSyntax = "func f(a: Int) -> Int { return a }"
      DispatchQueue.concurrentPerform(iterations: 8) { i in
        if i % 2 == 0 {
          XCTAssertEqual(node.children(viewMode: .sourceAccurate).count, 6)
        } else {
          XCTAssertEqual(node.as(FunctionDeclSyntax.self)?.name.text, "f")
        }
        XCTAssertEqual(node.description, "func f(a: Int) -> Int { return a }")
      }
    }
  }
}
