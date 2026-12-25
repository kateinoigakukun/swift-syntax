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

  /// Source text in which the parser gives words a meaning that depends on where
  /// they are, or in which a word is next to something that changes what it is.
  func testReplacedWordsWithSpecialMeaning() {
    let sources = [
      "@available(macOS 10, iOS 13, *) func f() {}", "@available(*, deprecated: 5.1, message: \"a b\") let a = 1",
      "@ available(iOS 17, *) func f() {}", "@available(swift 5) func f() {}", "@available(iOS, introduced: 13) func f() {}",
      "#if canImport(A, _version: 5)\na\n#endif", "#if compiler(>=5) && swift(<6)\na\n#elseif os(iOS)\nb\n#else\nc\n#endif",
      "# warning(\"a\")", "# error(\"a\")", "#line 5", "#if a\n#warning(\"b\")\n#endif", "#if a\n#erro\n#elif b\n#endif",
      "@_specialize(exported: true, kind: full, where T == Int) func f<T>(a: T) {}", "@differentiable(reverse, wrt: a) func f(a: B) {}",
      "@objc(a:b:) func f(a: A, b: B) {}", "@_implements(P, f(a:)) func g(a: A) {}", "@_dynamicReplacement(for: f(a:)) func g(a: A) {}",
      "@_spi(A) import B", "@backDeployed(before: iOS 17, macOS 14) func f() {}",
      "@_originallyDefinedIn(module: \"A\", iOS 17) struct B {}", "@_semantics(\"a.b\") func f() {}", "@_effects(readonly) func f() {}",
      "@_effects(notEscaping a.**) func f(a: A) {}", "@exclusivity(checked) var a: A", "@abi(func a(b: C)) func d(b: C) {}",
      "@_private(sourceFile: \"a\") import B", "@_expose(Cxx, \"a\") func f() {}", "@_expose(wasm, \"a\") func f() {}",
      "@_cdecl(\"a\") func f() {}", "@inline(__always) func f() {}", "@inline(never) func f() {}", "@_optimize(speed) func f() {}",
      "@_unavailableFromAsync(message: \"a\") func f() {}", "@lifetime(borrow a) func f(a: A) -> B {}",
      "@_lifetime(copy a, b: c) func f(a: A, c: C) -> B {}", "@storageRestrictions(initializes: a, accesses: b) init(c: C) {}",
      "@_typeEraser(A) protocol P {}", "@_projectedValueProperty($a) var a: A", "@_nonSendable(_assumed) struct A {}",
      "@_rawLayout(like: T) struct A<T>: ~Copyable {}", "@_rawLayout(size: 4, alignment: 4) struct A: ~Copyable {}",
      "@attached(member, names: named(a), prefixed(_), arbitrary) macro A() = #externalMacro(module: \"B\", type: \"C\")",
      "@freestanding(expression) macro a<T>(_ b: T) -> T = #externalMacro(module: \"B\", type: \"C\")", "@_section(\"a\") let b = 1",
      "@convention(c, cType: \"a (*)(b)\") (A) -> B", "@convention(block) () -> A", "@_alignment(16) struct A {}",
      "@Sendable @MainActor (a: A) async throws(B) -> C", "@a(b: 1, 2, c) @d.e<F>(g) var h: I",
      "func f<each T>(a: repeat each T) -> (repeat each T) { (repeat each a) }", "let a: A<3, B> = [1, 2, 3]", "let a: [3 of [2 of A]]",
      "let a = b as? [C: D] ?? [:]", "a = b ? c : d", "a = B ? C : D", "a = b ? .c(1) : .d(e: 2)", "f(a: 1, 2, b)", "f(1 ..< 2, 3 ... 4)",
      "$0.a + $1", "$0a", "a.0.b", "a.0x1", "1.a", "1 .a", "a[0] = 1", "[1: 2, 3: 4]", "(1, 2).0", "x = 1\ny = 2", "x = 1; y = 2",
      "\"a \\(b) c \\(1) d 2\"", "\"\\(a, b: 1)\"", "\"1 2 3\"", "\"\\0 1 \\t2\"", "\"\\u{1} \\u{a} \\u{1F600} \\u{A1}\"",
      "#\"a 1 \\b \\#(c) \\#u{1}\"#", "\"\"\"\n  a 1\n  \\(b) 2\n  \"\"\"", "\"\"\"\n  a \\\n  b\n  \"\"\"", "/a 1 (?<b>c){2,3}/", "#/a 1 \\d{2} b/#",
      "a /* b 1 */ c // d 2\ne", "/// a b 1\nfunc f() {}", "/** a 1 */ func f() {}", "<#a 1 b#>", "<#T##a 1##b#>",
      "func f(a b: C, _ d: E..., f: inout G, h: @escaping (I) -> J = { $0 }) rethrows -> some K {}",
      "func f(a: A, b: B) {}", "func f(A, B) {}", "func f(a A: B) {}", "func f(a: A, B)", "{ (a: A, b) in a }", "{ [weak a, unowned(safe) b = c] in a }",
      "if case .a(let b) = c, let d, var e = f {}", "if let a = b as? C<D> {}", "guard let a else { return }", "let (a, b) = c", "let a: (B, C) = d",
      "switch a { case let b as C: d\ncase is E: f\ncase 1, 2: g\ndefault: h }", "do { try a() } catch let b as C where b.d { e } catch { f }",
      "var a: Int { get async throws { 1 } }", "var a: Int { _read { yield b } _modify { yield &b } }", "var a: Int { willSet(b) { } didSet { } }",
      "var a: Int { init(initialValue) initializes(b) accesses(c) { } get { b } }", "subscript(a: A) -> B { get { c } set(d) { e = d } }",
      "protocol A: B where C == D { associatedtype E: F = G\nvar a: E { get set }\nfunc f() -> Self }",
      "enum A: Int { case a = 1, b = 2\nindirect case c(A) }", "actor A { nonisolated func f() {} }", "distributed actor A {}",
      "import struct A.B", "import a.b", "@testable import A", "typealias A<B> = C<B, D>", "func f() where A: B, C == D {}",
      "extension A where B: C, D == E {}", "let a = b.c!.d?.e ?? f", "a.b(c: d)[e]?.f { g in h } i: { j }", "try! a.b(c)", "await a.b",
      "a is B", "a as B", "A.self", "a.self", "A.Type", "A.Protocol", "a.init(b)", "A.init(b:)", "a.b.c<D>.e", "A<B>.c", "A<B>()", "a<b>()",
      "a < b, c > (d)", "(a < b, c > d)", "a<B, C>(d)", "a < B > c", "[A]()", "[A: B]()", "A?.none", "a ?? B.c", "inout A", "consuming A", "sending A",
      "~Copyable", "A & ~Copyable", "some A<B>", "any A.Type", "(any A)?", "A.B.C", "a::b", "A::b.c", "() -> ()", "(A) async -> B",
      "#externalMacro(module: \"a\", type: \"B\")", "#a(b, c: 1) { d }", "#if DEBUG\nlet a = 1\n#endif", "#fileID + #function", "#colorLiteral(red: 1, green: 0.5, blue: 0, alpha: 1)",
      "let a = 0x1F, b = 0b1, c = 0o7, d = 1_000, e = 1e5, f = 0x1p3", "f(0xFF, 0x0)", "f( 1 )", "f(\n  1,\n  2\n)", "[\n  1,\n  0x2\n]",
      "return a", "return 1", "throw A.b", "defer { a() }", "for a in 1 ... 3 { }", "for case let a? in b { }", "while a < 1 { }", "repeat { } while a",
      "a: do { continue a }", "break a", "fallthrough", "discard self", "then 1", "if a { 1 } else { 2 }", "let a = if b { 1 } else { 2 }",
      "unsafe a", "unsafe(a)", "copy(a)", "consume(a)", "each(a)", "any(a)", "some(a)", "async(a)", "await(a)", "yield(a)", "discard(a)", "macro(a)", "actor(a)",
      "let async = 1", "let actor = a", "let macro: A", "func async() {}", "a.async", "a.default", "a.for", "A.func", ".init", ".a(b)", "a ? .b : .c",
    ]
    var generator = Generator(state: 13)
    withStringInterpolationParsingErrorsSuppressed {
      for source in sources {
        for iteration in 0..<12 {
          let source = iteration == 0 ? source : replaceWords(in: source, using: &generator)
          check(source, as: DeclSyntax.self)
          check(source, as: ExprSyntax.self)
          check(source, as: TypeSyntax.self)
          check(source, as: CodeBlockItemListSyntax.self)
          check(source, as: AttributeSyntax.self)
          check(source, as: MemberBlockItemListSyntax.self)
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
