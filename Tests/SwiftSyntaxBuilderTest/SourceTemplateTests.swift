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
@_spi(RawSyntax) import SwiftParser
@_spi(RawSyntax) import SwiftSyntax
@_spi(RawSyntax) @_spi(Testing) import SwiftSyntaxBuilder
import XCTest

#if canImport(Foundation)
import Foundation
#endif

/// Source text that only differs in names from what was parsed before is not parsed
/// again. Every test compares with what the parser gives.
final class SourceTemplateTests: XCTestCase {
  private struct Generator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return (state ^ (state >> 29)) &* 0xBF58_476D_1CE4_E5B9
    }
  }

  private func check<Node: SyntaxParseable & SyntaxExpressibleByStringInterpolation>(
    _ source: String,
    as type: Node.Type,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    var parser = Parser(source)
    let expected = Node.parse(from: &parser)
    // Formatting first, so that it doesn't depend on whether the node was parsed.
    let node = "\(raw: source)" as Node
    XCTAssertEqual(
      node.formattedTrimmedDescription(using: BasicFormat()),
      expected.formatted(using: BasicFormat()).trimmedDescription(matching: \.isWhitespace),
      "\(source.debugDescription)",
      file: file,
      line: line
    )
    let parsed = "\(raw: source)" as Node
    XCTAssertEqual(parsed.hasError, expected.hasError, file: file, line: line)
    XCTAssertEqual(parsed.hasWarning, expected.hasWarning, file: file, line: line)
    XCTAssertEqual(
      parsed.debugDescription(includeTrivia: true),
      expected.debugDescription(includeTrivia: true),
      "\(source.debugDescription)",
      file: file,
      line: line
    )
    XCTAssertEqual(parsed.description, expected.description, file: file, line: line)
    // The positions, which the dump doesn't have.
    XCTAssertEqual(
      parsed.tokens(viewMode: .all).map(\.positionAfterSkippingLeadingTrivia),
      expected.tokens(viewMode: .all).map(\.positionAfterSkippingLeadingTrivia),
      file: file,
      line: line
    )
  }

  private static let replacements = [
    "a", "b2", "longName_withParts", "_x", "__", "_", "T", "Int", "String", "URL", "self", "Self", "func", "let", "any", "some",
    "async", "await", "try", "get", "set", "in", "is", "as", "each", "repeat", "consume", "copy", "borrowing", "sending", "isolated",
    "nonisolated", "error", "warning", "elif", "metadata", "visibility", "available", "unavailable", "_accessorBlock", "swift",
    "iOS", "init", "deinit", "subscript", "actor", "macro", "then", "unsafe", "package", "open", "prefix", "left", "x1", "e5", "xFF",
    "0", "1", "42", "007", "0x1F", "1e5", "1_000", "99999999999999999999", "u", "n", "Type", "Protocol", "yield", "discard", "of",
    "0x0", "0xAB_12", "0x_1", "0xG", "0x", "0x1p3", "0b1", "0o7", "s4Test3foo", "AB", "ZZ",
  ]

  /// Replaces some words of `source`, mostly by similar ones.
  private func replaceWords(in source: String, using generator: inout Generator) -> String {
    var result: [UInt8] = []
    var word: [UInt8] = []
    func isWordCharacter(_ byte: UInt8) -> Bool {
      return (0x61...0x7A).contains(byte | 0x20) || (0x30...0x39).contains(byte) || byte == 0x5F
    }
    func isKeyword(_ word: [UInt8]) -> Bool {
      return word.withUnsafeBufferPointer { Keyword(SyntaxText(baseAddress: $0.baseAddress, count: $0.count)) != nil }
    }
    func finishWord() {
      guard let first = word.first else { return }
      switch Int.random(in: 0..<20, using: &generator) {
      case 0:
        result += Array(Self.replacements.randomElement(using: &generator)!.utf8)
      case 1..<10 where !isKeyword(word):
        if (0x30...0x39).contains(first) {
          result += Array(String(Int.random(in: 0...3000, using: &generator)).utf8)
        } else {
          let names = (0x41...0x5A).contains(first) ? ["T", "Foo", "LongerName"] : ["x", "_y", "someName", "n0"]
          result += Array(names.randomElement(using: &generator)!.utf8)
        }
      default:
        result += word
      }
      word = []
    }
    for byte in source.utf8 {
      if isWordCharacter(byte) {
        word.append(byte)
      } else {
        finishWord()
        result.append(byte)
      }
    }
    finishWord()
    return String(decoding: result, as: UTF8.self)
  }

  func testReplacedWords() {
    let sources = [
      "func foo(a: Int, b c: String = \"x y\") async throws -> [Int: String] { return try await bar(a, b: c.d) }",
      "@Test(.tags(.a), arguments: [1, 2]) func f(x: Int) {}", "var a: Int { get { 1 } set { b = newValue } }",
      "struct A<T: B>: C, D where T == E { let x = 1 // comment here\n /* another one */ var y: Int? }",
      "if x < y, let z = w as? V { a.b.c(d) } else { e = -f }", "a < b > c", "f(a < b, c > (d))", "f(a < B, C > (d))",
      "(x: Int, y: Int)", "func f(_ a: Int, _: Int, isolated b: C)", "isolated (any A)?", "{ (a, b) -> C in a + b }", "{ a, b in a }",
      "1.0", "1.foo", "0x1.foo", "0x1.p3", "x.0.1", "x.0", "x[1, 2]", "1...2", "1..<n", "1 + 2", "-1", "a.1.b", "f(1)", "f(1.5)",
      "\"\\u{AB} c\"", "\"a\\nb \\(c + d) e\"", "#\"a \\#(b) \\#n\"#", "\"\"\"\n  foo bar\n  baz \\(x)\n  \"\"\"", "/a b/", "a / b / c",
      "#/a b/#", "`a b`", "`a`.b", "$0 + $a", "$name", "let $a = $b.c", "func $a() { $a0() }", "a$b", "a.$b", "`$a`", "$a$b", "@$a b", "\\.$a", "\"$a \\($b)\"",
      "0x4", "f(0x4, 0xFF)", "0x4 ..< 0x8", "0x4..<0x8", "a[0x4]", "0x4.a", "-0x4", "x = /a b/", "f(/a(b)[c d]\\w+/)", "a /b/ c", "a/b/c",
      "return /a/", "a = b / c", "f(a, /b/, c)", "\"a/b.swift\"", "#/\n a b\n/#", "a // b\nc", "#\"a \\#u{AB} b\"#", "\"\\u{12}\"", "{ u{ab } }",
      "#!/bin/sh a b\nc d", "try /a/", "x! /a/ b", "#a /b/", "a ? /b/ : c", "#foo(a)", "# foo", "#if a\nb\n#elif c\nd\n#endif", "#if os(iOS) && swift(>=5)\nx\n#endif",
      "#sourceLocation(file: \"a\", line: 1)", "#warning(\"a\")", "@available(iOS 17, macOS 14.0, *) func f() {}",
      "@available(swift, deprecated: 5, renamed: \"a\") var a: Int", "if #available(iOS 17, *) { a }", "#selector(a.b)", "#keyPath(a.b)",
      "\\A.b.c", "\\.a[1]", "@_documentation(visibility: internal) import a", "@_documentation(metadata: a) import b",
      "{ @_accessorBlock a }", "var a: Int { @x get }", "some A & B", "any A", "a.Type", "a as! B", "x ? y : z", "x ? Y : z",
      "<#a b#>", "<#T##a: Int##Int#>", "é a", "aé + b", "let x: A.B<C> = .init(d: e)", "switch a { case b: c\n case .d(let e): f }",
      "for a in b where c { d }", "a\n  b\nc", "a: while true { break a }", "extension A.B: @unchecked C {}", "case a(b: Int), c",
      "precedencegroup A { higherThan: B associativity: left }", "infix operator +-: A", "@A(b) @c var d: E", "init?(a: B) { }",
      "@storage(a, b) x", "macro a(b: C) = #externalMacro(module: \"D\", type: \"E\")", "a(b, 1, \"c\", d: e, F.g)", "repeat each a",
      "nonisolated(unsafe) var a: Int", "each A", "consume a", "copy a", "unsafe a", "then a", "discard self", "yield a", "yield &a",
      "@convention(c) (A) -> B", "@isolated(any) () -> A", "borrowing A", "(A, b: C) -> D", "((a: A, B), c) -> D", "[3 of Int]", "a[b]()",
    ]
    var generator = Generator(state: 7)
    withStringInterpolationParsingErrorsSuppressed {
      for source in sources {
        for iteration in 0..<8 {
          let source = iteration == 0 ? source : replaceWords(in: source, using: &generator)
          check(source, as: ExprSyntax.self)
          check(source, as: DeclSyntax.self)
          check(source, as: TypeSyntax.self)
          check(source, as: CodeBlockItemListSyntax.self)
          check(source, as: AttributeSyntax.self)
          check(source, as: FunctionParameterSyntax.self)
          check(source, as: AccessorDeclSyntax.self)
        }
      }
    }
  }

  #if canImport(Foundation)
  /// Replaces words in declarations of this package.
  func testReplacedWordsInSourceFiles() throws {
    let checksAll = ProcessInfo.processInfo.environment["SWIFTSYNTAX_TEST_ALL_SOURCE_TEMPLATES"] != nil
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let files = (FileManager.default.enumerator(at: root.appendingPathComponent("Sources"), includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
      .filter { $0.pathExtension == "swift" }
      .sorted { $0.path < $1.path }
    try XCTSkipIf(files.isEmpty)
    var generator = Generator(state: 11)
    var items: [String] = []
    for file in files {
      let tree = Parser.parse(source: try String(contentsOf: file, encoding: .utf8))
      for item in tree.statements {
        items.append(item.trimmedDescription)
        if let members = item.item.as(DeclSyntax.self)?.asProtocol((any DeclGroupSyntax).self)?.memberBlock.members {
          items += members.map(\.trimmedDescription)
        }
      }
    }
    items = items.filter { $0.utf8.count <= 4096 }
    let stride = checksAll ? 1 : max(1, items.count / 300)
    withStringInterpolationParsingErrorsSuppressed {
      for index in Swift.stride(from: 0, to: items.count, by: stride) {
        for iteration in 0..<4 {
          check(iteration == 0 ? items[index] : replaceWords(in: items[index], using: &generator), as: DeclSyntax.self)
        }
      }
    }
  }
  #endif

  /// The nodes without replaced words are shared, which shows that it is not parsed.
  func testSharing() throws {
    func call(_ source: String) throws -> FunctionCallExprSyntax {
      return try XCTUnwrap(("\(raw: source)" as ExprSyntax).as(FunctionCallExprSyntax.self))
    }
    let first = try call("sharedFunction(alpha, 1)")
    let second = try call("sharedFunction(betaGamma, 23)")
    XCTAssertEqual(second.arguments.map(\.expression.description), ["betaGamma", "23"])
    XCTAssertEqual(first.calledExpression.raw.id, second.calledExpression.raw.id)
    XCTAssertNotEqual(first.id, second.id)
    // The parser treats these differently.
    let type = try call("sharedFunction(Alpha, 1)")
    XCTAssertNotEqual(first.calledExpression.raw.id, type.calledExpression.raw.id)
  }
}
