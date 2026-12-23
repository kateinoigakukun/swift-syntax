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

public import SwiftSyntax
import SwiftSyntaxBuilder

/// Abstractly represents a source location in the macro.
public struct AbstractSourceLocation: Sendable {
  /// A primary expression that represents the file and is `ExpressibleByStringLiteral`.
  public let file: ExprSyntax

  /// A primary expression that represents the line and is `ExpressibleByIntegerLiteral`.
  public let line: ExprSyntax

  /// A primary expression that represents the column and is `ExpressibleByIntegerLiteral`.
  public let column: ExprSyntax

  public init(file: ExprSyntax, line: ExprSyntax, column: ExprSyntax) {
    self.file = file
    self.line = line
    self.column = column
  }

  public init(_ sourceLocation: SourceLocation) {
    // Build the nodes the parser would produce for the common case directly,
    // instead of formatting each literal and parsing it again.
    if let file = Self.simpleStringLiteral(sourceLocation.file),
      let line = Self.simpleIntegerLiteral(sourceLocation.line),
      let column = Self.simpleIntegerLiteral(sourceLocation.column)
    {
      self = AbstractSourceLocation(file: file, line: line, column: column)
      return
    }
    self = AbstractSourceLocation(
      file: "\(literal: sourceLocation.file)",
      line: "\(literal: sourceLocation.line)",
      column: "\(literal: sourceLocation.column)"
    )
  }

  /// The string literal expression for `value`, if `value` contains only
  /// printable ASCII characters that don't need escaping.
  private static func simpleStringLiteral(_ value: String) -> ExprSyntax? {
    for byte in value.utf8 {
      guard byte >= 0x20 && byte < 0x7F && byte != UInt8(ascii: "\"") && byte != UInt8(ascii: "\\") else {
        return nil
      }
    }
    let segment = StringSegmentSyntax(content: .stringSegment(value))
    return ExprSyntax(
      StringLiteralExprSyntax(
        openingQuote: .stringQuoteToken(),
        // Like the parser, use one segment even if it's empty.
        segments: [.stringSegment(segment)],
        closingQuote: .stringQuoteToken()
      )
    )
  }

  /// The integer literal expression for a non-negative `value`.
  private static func simpleIntegerLiteral(_ value: Int) -> ExprSyntax? {
    guard value >= 0 else {
      return nil
    }
    return ExprSyntax(IntegerLiteralExprSyntax(literal: .integerLiteral(String(value))))
  }
}
