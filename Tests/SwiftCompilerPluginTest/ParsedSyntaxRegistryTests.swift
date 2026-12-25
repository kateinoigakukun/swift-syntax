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

@_spi(PluginMessage) @testable import SwiftCompilerPluginMessageHandling
@_spi(ExperimentalLanguageFeatures) import SwiftParser
import SwiftSyntax
import SwiftSyntaxMacros
import XCTest

final class ParsedSyntaxRegistryTests: XCTestCase {
  private func key(_ source: String, kind: PluginMessage.Syntax.Kind = .expression) -> ParsedSyntaxRegistry.Key {
    ParsedSyntaxRegistry.Key(
      source: source,
      kind: kind,
      swiftVersion: Parser.defaultSwiftVersion,
      languageFeatures: Parser.LanguageFeatures()
    )
  }

  /// Keys are equal exactly when their sources have the same bytes, whatever
  /// their length.
  func testKeysCompareSourceBytes() {
    let sources = [
      "", "a", "b", "ab", "abcdefg", "abcdefgh", "abcdefghi", "abcdefgh1", "abcdefgi",
      String(repeating: "x", count: 100), String(repeating: "x", count: 99) + "y",
      "é", "e\u{301}", "😀", "let x = 1",
    ]
    for lhs in sources {
      for rhs in sources {
        let lhsKey = key(lhs)
        let rhsKey = key(String(decoding: Array(rhs.utf8), as: UTF8.self))
        XCTAssertEqual(lhsKey == rhsKey, Array(lhs.utf8) == Array(rhs.utf8), "\(lhs) vs \(rhs)")
        if lhsKey == rhsKey {
          XCTAssertEqual(lhsKey.hashValue, rhsKey.hashValue)
        }
      }
    }
    XCTAssertNotEqual(key("a", kind: .expression), key("a", kind: .declaration))
  }

  /// The cache returns the tree parsed for the same source, and parses another
  /// source anew, also once older entries have been evicted.
  func testCachesBySource() {
    let registry = ParsedSyntaxRegistry(cacheCapacity: 2)
    func get(_ source: String) -> Syntax {
      registry.get(source: source, kind: .expression, swiftVersion: nil, languageFeatures: nil)
    }
    let a = get("a + 1")
    XCTAssertEqual(get("a + 1").id, a.id)
    XCTAssertEqual(get("b + 2").description, "b + 2")
    XCTAssertEqual(get("c + 3").description, "c + 3")
    XCTAssertEqual(get("b + 2").description, "b + 2")
    let again = get("a + 1")
    XCTAssertEqual(again.description, "a + 1")
    XCTAssertNotEqual(again.id, a.id)
  }

  /// Folding operators anew for the same source gives an equal tree, but sources
  /// at different locations of one request keep nodes of their own.
  func testFoldsOperatorsOnce() {
    let registry = ParsedSyntaxRegistry(cacheCapacity: 2)
    func add(_ source: String, line: Int, to sourceManager: SourceManager) -> Syntax {
      sourceManager.add(
        PluginMessage.Syntax(
          kind: .expression,
          source: source,
          location: .init(fileID: "M/a.swift", fileName: "a.swift", offset: 0, line: line, column: 1)
        ),
        swiftVersion: nil,
        languageFeatures: nil,
        foldOperators: true
      )
    }
    func line(of node: Syntax, in sourceManager: SourceManager) -> Int? {
      sourceManager.location(of: node, at: .afterLeadingTrivia, filePathMode: .fileID)?.line
    }

    let first = SourceManager(syntaxRegistry: registry)
    let a = add("a + b * c", line: 1, to: first)
    XCTAssert(a.is(InfixOperatorExprSyntax.self))
    XCTAssertFalse(a.hasSequenceExpr)
    let sameSource = add("a + b * c", line: 7, to: first)
    XCTAssertEqual(sameSource.description, a.description)
    XCTAssertNotEqual(sameSource.id, a.id)
    XCTAssertEqual(line(of: a, in: first), 1)
    XCTAssertEqual(line(of: sameSource, in: first), 7)

    let second = SourceManager(syntaxRegistry: registry)
    let again = add("a + b * c", line: 3, to: second)
    XCTAssertEqual(again.id, a.id)
    XCTAssertEqual(line(of: again, in: second), 3)
  }
}
