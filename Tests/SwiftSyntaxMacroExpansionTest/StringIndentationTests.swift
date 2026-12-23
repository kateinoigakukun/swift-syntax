//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2014 - 2023 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//


import SwiftSyntax
@testable import SwiftSyntaxMacroExpansion
import XCTest

final class StringIndentationTests: XCTestCase {
  /// The implementation of `String.indented(by:)` on characters.
  private func referenceIndented(_ string: String, by indentation: Trivia) -> String {
    if string.isEmpty || indentation.isEmpty {
      return string
    }
    var indented = ""
    var remaining = string[...]
    while let nextNewline = remaining.firstIndex(where: { $0.isNewline }) {
      if nextNewline != remaining.startIndex {
        indentation.write(to: &indented)
      }
      indented += remaining[...nextNewline]
      remaining = remaining[remaining.index(after: nextNewline)...]
    }
    if !remaining.isEmpty {
      indentation.write(to: &indented)
      indented += remaining
    }
    return indented
  }

  func testSameAsCharacterBasedImplementation() {
    let newlines = ["\n", "\r", "\r\n", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}", "\n\r", "\r\r\n"]
    let texts = [
      "", "a", "let x = 1", "é", "e\u{301}", "👩‍👩‍👧", "\u{2027}", "\u{202A}", "\u{84}", "\u{86}", "\u{301}", "ⅰ",
    ]
    var inputs: [String] = []
    for a in texts {
      for newline in newlines {
        for b in texts {
          inputs.append(a + newline + b)
          inputs.append(newline + a + newline + newline + b + newline)
        }
      }
    }
    inputs += ["\n", "\n\n", "a\nb\nc", "  a\n\n  b\n", "x\r\ny\rz\u{2028}w"]
    for indentation: Trivia in [.spaces(2), .tabs(1), [.spaces(1), .tabs(2)], []] {
      for input in inputs {
        XCTAssertEqual(
          input.indented(by: indentation),
          referenceIndented(input, by: indentation),
          "\(input.unicodeScalars.map { String($0.value, radix: 16) })"
        )
      }
    }
  }
}
