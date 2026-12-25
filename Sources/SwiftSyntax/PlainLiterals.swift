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

// Literals that are made very often, like the file, line and column of a
// source location, built as one tree in one arena. Built from their tokens with
// the initializers of the nodes, every token, the segment, the list of segments
// and the literal each get an arena of their own that the next one refers to.

extension RawSyntax {
  fileprivate static func plainToken(_ kind: TokenKind, arena: RawSyntaxArena) -> RawSyntax {
    return .makeMaterializedToken(
      kind: kind,
      leadingTrivia: [],
      trailingTrivia: [],
      presence: .present,
      tokenDiagnostic: nil,
      arena: arena
    )
  }
}

extension StringLiteralExprSyntax {
  /// The same tree as
  ///
  /// ```swift
  /// StringLiteralExprSyntax(
  ///   openingQuote: .stringQuoteToken(),
  ///   segments: [.stringSegment(StringSegmentSyntax(content: .stringSegment(content)))],
  ///   closingQuote: .stringQuoteToken()
  /// )
  /// ```
  ///
  /// `content` is the text between the quotes as it is written in source.
  @_spi(RawSyntax)
  public init(singleSegmentContent content: String) {
    let arena = RawSyntaxArena.forBuilding()
    let segment = RawSyntax.makeLayout(kind: .stringSegment, uninitializedCount: 3, arena: arena) { layout in
      layout.initializeElement(at: 0, to: nil)
      layout.initializeElement(at: 1, to: .plainToken(.stringSegment(content), arena: arena))
      layout.initializeElement(at: 2, to: nil)
    }
    let segments = RawSyntax.makeLayout(kind: .stringLiteralSegmentList, uninitializedCount: 1, arena: arena) {
      layout in
      layout.initializeElement(at: 0, to: segment)
    }
    let raw = RawSyntax.makeLayout(kind: .stringLiteralExpr, uninitializedCount: 11, arena: arena) { layout in
      layout.initialize(repeating: nil)
      layout[3] = .plainToken(.stringQuote, arena: arena)
      layout[5] = segments
      layout[7] = .plainToken(.stringQuote, arena: arena)
    }
    self = Syntax.forRoot(raw, rawNodeArena: arena).cast(Self.self)
  }
}

extension IntegerLiteralExprSyntax {
  /// The same tree as `IntegerLiteralExprSyntax(literal: .integerLiteral(text))`.
  @_spi(RawSyntax)
  public init(literalText text: String) {
    let arena = RawSyntaxArena.forBuilding()
    let raw = RawSyntax.makeLayout(kind: .integerLiteralExpr, uninitializedCount: 3, arena: arena) { layout in
      layout.initializeElement(at: 0, to: nil)
      layout.initializeElement(at: 1, to: .plainToken(.integerLiteral(text), arena: arena))
      layout.initializeElement(at: 2, to: nil)
    }
    self = Syntax.forRoot(raw, rawNodeArena: arena).cast(Self.self)
  }
}
