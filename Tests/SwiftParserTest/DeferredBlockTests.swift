//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

@_spi(RawSyntax) import SwiftParser
@_spi(RawSyntax) @testable import SwiftSyntax
import Dispatch
import Foundation
import XCTest

/// Tests for `Parser.deferTrailingBlock`. In addition to these, `assertParse`
/// compares a deferred parse of every source it's called with.
final class DeferredBlockTests: ParserTestCase {
  private func parse(_ source: String, deferred: Bool = true) -> DeclSyntax {
    Parser.withParser(source: source, defersTrailingBlock: deferred) { DeclSyntax.parse(from: &$0) }
  }

  /// Whether `decl` has a body that hasn't been parsed.
  private func isDeferred(_ decl: some DeclSyntaxProtocol) -> Bool {
    guard let body = decl.raw.layoutView!.children.compactMap({ $0 }).last, !body.isToken else {
      return false
    }
    return body.asPossiblyDeferredLayout.storage == .deferred && body.alreadyParsedDeferredLayout == nil
  }

  private func assertDeferred(_ source: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssert(isDeferred(parse(source)), "not deferred", file: file, line: line)
    assertDeferredParse(source, file: file, line: line)
  }

  private func assertNotDeferred(_ source: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertFalse(isDeferred(parse(source)), "deferred", file: file, line: line)
    assertDeferredParse(source, file: file, line: line)
  }

  private let filler = "// This comment makes the block long enough to be deferred. It is ignored."

  func testKinds() {
    for header in [
      "struct S", "@Suite(\"a {\") final class C<T>: D where T: P", "enum E: Int", "actor A", "extension E: P",
      "protocol P", "func f(_ x: () -> Void = { }) async throws -> Int", "init()", "deinit",
      "@Test(arguments: [{ 1 }, { 2 }]) /* { */ func f()",
    ] {
      assertDeferred("\(header) {\n  \(filler)\n  func g() { h() }\n}")
    }
    assertNotDeferred("var x: Int {\n  \(filler)\n  return 1\n}")
    assertNotDeferred("struct S { let x = 1 }")
  }

  func testLiteralsAndComments() {
    assertDeferred(
      ###"""
      func f() {
        // } {
        /* } /* { */ } */
        a("}", "\"}", "\\", "\(b("}") { c in "\(c) }" })", #"\"}"#, #"\#("}")"}"#, ##"}"#}"##)
        `}`()
        _ = 1 / 2
        _ = """
          } \("}") \""" }
          "" }
          """
        _ = #"""
          } \("}") """ \#(d { "}" })
          """#
      }
      """###
    )
  }

  func testNotTheEndOfTheSource() {
    assertNotDeferred("struct S {\n  \(filler)\n}\nstruct T {}")
    assertNotDeferred("struct S {\n  \(filler)\n} // }")
    assertNotDeferred("struct S {\n  \(filler)\n}\n")
    assertNotDeferred("struct S {\n  \(filler)\n}}")
    assertNotDeferred("struct S {\n  \(filler)\n  func f() {\n}")
  }

  func testGivesUpOnDifficultTokens() {
    assertNotDeferred("func f() {\n  \(filler)\n  _ = /}/\n}")
    assertNotDeferred("func f() {\n  \(filler)\n  _ = #/}/#\n}")
    assertNotDeferred("func f() {\n  \(filler)\n  <#}#>\n}")
    assertNotDeferred("func f() {\n  \(filler)\n  a(\"}\n}")
    assertNotDeferred("func f() {\n  \(filler)\n  a('}')\n}")
  }

  func testGivesUpOnWhatTheLexerMaySeeDifferently() {
    // The lexer takes all of these for something that ends with a comment that
    // extends to the end of the source, so the last `}` is trivia.
    assertNotDeferred("func f() {\n  \(filler)\n>>>> a \"\"\"\n<<<<\n  /* \"\"\"\n}")
    assertNotDeferred("func f() {\n  \(filler)\n  \u{201C} \" /* \"\n}")
    assertNotDeferred("func f() {\n  \(filler)\n  \u{201C}\u{201D} \" // \" }")
    assertNotDeferred("func f() {\n  \(filler)\n  a(\"\\(\"\"\"\n  \"\"\")\")\n}")
    assertNotDeferred("func f() {\n  \(filler)\n  a(\"\\(b /*\n*/)\")\n}")
    assertNotDeferred("func f() {\n  \(filler)\n  caf\u{E9}()\n}")
    assertDeferred("func f() {\n  \(filler)\n  a(\"caf\u{E9}\") // \u{E9}\n  `caf\u{E9}`()\n}")
    assertDeferred("func f() {\n  \(filler)\n  a >> b > c\n}")
  }

  /// Compares both ways to parse for source text made of the pieces that the scan
  /// for the end of a block has to tell apart, in an order that makes no sense.
  func testRandomSources() {
    let pieces = [
      "\"", "\"", "\"\"\"", "\"\"\"\n", "#", "#\"", "\"#", "\\", "\\(", "\\#(", "(", ")", "{", "}", "{ }", "\n", "\n", " ",
      "/*", "*/", "//", "/", "/ ", "*", "`", "'", "<<<<<<< a\n", ">>>>>>> b\n", "=======\n", ">>>> a\n", "<<<<\n",
      "====\n", "<#", "#>", "a", "x = 1", "$0", "\u{201C}", "\u{201D}", "\u{E9}", "\r", "\t", "\\\n", "\"\"", "\"a\"",
      "[", "]", "<", ">", ">>", "func g()", "if x", "#if A\n", "#endif\n", "\u{0}", "\u{B}", "@", ".", ",", ";", "?", "!",
    ]
    var state: UInt64 = 0x2545_F491_4F6C_DD1D
    func random(_ bound: Int) -> Int {
      // SplitMix64
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return Int((z ^ (z >> 31)) % UInt64(bound))
    }
    let count = ProcessInfo.processInfo.environment["SWIFTPARSER_DEFERRED_BLOCK_RANDOM_SOURCES"].flatMap { Int($0) }
    var deferredCount = 0
    for _ in 0..<(count ?? 20_000) {
      var body = ""
      for _ in 0..<(1 + random(14)) {
        body += pieces[random(pieces.count)]
      }
      let header = ["func f()", "struct S", "init()", "extension E: P"][random(4)]
      let source = "\(header) {\n  \(filler)\n  \(body)\(random(4) == 0 ? "" : "\n")}"
      let deferred = parse(source)
      guard isDeferred(deferred) else {
        continue
      }
      deferredCount += 1
      let eager = parse(source, deferred: false)
      // What must hold for a block whose parsing is deferred. Check it before
      // parsing the block, which stops the process if it doesn't hold.
      guard eager.description == source, eager.trailingTriviaLength == .zero else {
        XCTFail("deferred a block that doesn't end with the source: \(source.debugDescription)")
        return
      }
      XCTAssertEqual(deferred.description, source)
      let eagerTree = eager.debugDescription(includeTrivia: true)
      let deferredTree = deferred.debugDescription(includeTrivia: true)
      if eager.raw.layoutView!.children.last! == nil {
        guard deferredTree == eagerTree else {
          XCTFail("deferring the parse changed its result: \(source.debugDescription)")
          return
        }
      } else {
        // The tokens after the block are at the end of the block instead.
        XCTAssertEqual(
          deferred.tokens(viewMode: .sourceAccurate).map { "\($0.tokenKind)" },
          eager.tokens(viewMode: .sourceAccurate).map { "\($0.tokenKind)" },
          source.debugDescription
        )
      }
    }
    XCTAssertGreaterThan(deferredCount, (count ?? 20_000) / 200)
  }

  func testErrors() {
    let decl = parse("struct S {\n  \(filler)\n  func f( { }\n}")
    XCTAssert(isDeferred(decl))
    XCTAssert(decl.hasError)
    XCTAssertFalse(isDeferred(decl))
    XCTAssertFalse(parse("struct S {\n  \(filler)\n  func f() { }\n}").hasError)
    XCTAssert(parse("struct S {\n  \(filler)\n  func f() { 1 + 1 }\n}").hasSequenceExpr)
  }

  func testEarlierEndOfBlock() {
    // Error recovery takes the `}` after `x` for the end of the function, but its
    // text must not get lost if that is only found out later.
    for source in [
      "func f() {\n  \(filler)\n  if x foo()\n  }\n  { }\n}",
      "func f() {\n  \(filler)\n  a[ { ( } ) } ]\n}",
      "struct S {\n  \(filler)\n  ) } struct T { ( }\n}",
    ] {
      let deferred = parse(source)
      XCTAssertEqual(deferred.description, source)
      XCTAssertEqual(deferred.tokens(viewMode: .sourceAccurate).map(\.description).joined(), source)
    }
  }

  func testOnlyParsedWhenNeeded() throws {
    let source = "/// Doc\n@Test func f(x: Int) {\n  \(filler)\n  g()\n}"
    var decl = try XCTUnwrap(parse(source).as(FunctionDeclSyntax.self))
    XCTAssertEqual(decl.name.text, "f")
    XCTAssertEqual(decl.signature.parameterClause.parameters.count, 1)
    XCTAssertEqual(decl.description, source)
    XCTAssertEqual(decl.totalLength.utf8Length, source.utf8.count)
    XCTAssertEqual(decl.trimmedLength.utf8Length, source.utf8.count - "/// Doc\n".utf8.count)
    XCTAssertEqual(decl.trailingTrivia, [])
    XCTAssertNotNil(decl.body)
    let withoutAttributes = decl.with(\.attributes, [])
    XCTAssertEqual(withoutAttributes.with(\.body, nil).trimmedDescription, "func f(x: Int)")
    XCTAssert(isDeferred(decl))
    XCTAssert(isDeferred(withoutAttributes))

    XCTAssertEqual(decl.body?.statements.count, 1)
    XCTAssertFalse(isDeferred(decl))
    XCTAssertFalse(isDeferred(withoutAttributes))

    // The parsed body outlives the declaration it was a part of.
    let body = try XCTUnwrap(decl.body)
    decl = try XCTUnwrap(parse("func g()").as(FunctionDeclSyntax.self))
    decl.body = body.detached
    XCTAssertEqual(decl.body?.statements.first?.trimmedDescription, "g()")
  }

  func testNodeIdentifiers() throws {
    let source = "struct S {\n  \(filler)\n  func f() { g() }\n}"
    let eager = parse(source, deferred: false)
    let deferred = parse(source)
    let indices = { (decl: DeclSyntax) in
      decl.tokens(viewMode: .sourceAccurate).map(\.id.indexInTree.indexInTree)
    }
    XCTAssertEqual(indices(deferred), indices(eager))
    let last = try XCTUnwrap(deferred.lastToken(viewMode: .sourceAccurate))
    XCTAssertEqual(deferred.node(at: last.id), Syntax(last))
    XCTAssertEqual(deferred.raw.totalNodes, eager.raw.totalNodes)
  }

  func testNestingLevel() {
    let nested = String(repeating: "(", count: 300) + String(repeating: ")", count: 300)
    assertDeferred("func f() {\n  \(filler)\n  \(nested)\n}")
  }

  func testConcurrentAccess() {
    let source = "struct S {\n  \(filler)\n" + String(repeating: "  func f() { g() }\n", count: 50) + "}"
    let expected = parse(source, deferred: false).debugDescription
    for _ in 0..<20 {
      let decl = parse(source)
      DispatchQueue.concurrentPerform(iterations: 8) { _ in
        XCTAssertEqual(decl.debugDescription, expected)
      }
    }
  }
}
