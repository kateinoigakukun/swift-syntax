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

@testable import SwiftCompilerPluginMessageHandling
import SwiftParser
import SwiftSyntax
import XCTest

/// The line table of a known source must agree with `SourceLocationConverter`.
final class SourceManagerLocationTests: XCTestCase {
  func testAgreesWithSourceLocationConverter() {
    let sources = [
      "",
      "a",
      "\n",
      "func foo() {\n  bar()\n}\n",
      "let x = 1\r\nlet y = 2\rlet z = 3\n\n",
      "/* a\n b\r\n c */ let s = \"\"\"\n  line\n  \"\"\"\n// end",
      "#sourceLocation(file: \"other.swift\", line: 100)\nlet a = 1\n#sourceLocation()\nlet b = 2",
      "struct S {\n\tvar é = \"ü\"\n}\r",
    ]
    for source in sources {
      let tree = Syntax(Parser.parse(source: source))
      let known = SourceManager.KnownSourceSyntax(
        node: tree,
        location: .init(offset: 0, line: 1, column: 1, fileID: "M/test.swift", fileName: "/test.swift"),
        source: source
      )
      let converter = SourceLocationConverter(fileName: "/test.swift", tree: tree)
      for offset in 0...source.utf8.count {
        let expected = converter.location(for: AbsolutePosition(utf8Offset: offset))
        let actual = known.lineAndColumn(of: offset)
        XCTAssertEqual(actual.line, expected.line, "line at \(offset) in \(source.debugDescription)")
        XCTAssertEqual(actual.column, expected.column, "column at \(offset) in \(source.debugDescription)")
      }
    }
  }
}
