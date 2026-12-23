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

import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros
import XCTest

final class AbstractSourceLocationTests: XCTestCase {
  /// `AbstractSourceLocation.init(_:)` builds simple literals directly. They
  /// must be the same trees as the ones parsed from interpolated literals.
  func testSameAsInterpolatedLiterals() {
    let files = ["", "M/f.swift", "/path with spaces/f.swift", #"a"b"#, #"a\b"#, "é.swift", "tab\t.swift", "#x"]
    let numbers = [0, 1, 42, 1_000_000, -1]
    for file in files {
      for number in numbers {
        let location = SourceLocation(line: number, column: number + 1, offset: 0, file: file)
        let actual = AbstractSourceLocation(location)
        let expectedFile: ExprSyntax = "\(literal: file)"
        let expectedLine: ExprSyntax = "\(literal: number)"
        let expectedColumn: ExprSyntax = "\(literal: number + 1)"
        XCTAssertEqual(actual.file.debugDescription, expectedFile.debugDescription, "file \(file)")
        XCTAssertEqual(actual.line.debugDescription, expectedLine.debugDescription, "line \(number)")
        XCTAssertEqual(actual.column.debugDescription, expectedColumn.debugDescription, "column \(number + 1)")
      }
    }
  }
}
