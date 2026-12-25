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

#if compiler(>=6)
@_spi(RawSyntax) public import SwiftSyntax
#else
@_spi(RawSyntax) import SwiftSyntax
#endif

extension SyntaxProtocol {
  /// Equivalent to
  /// `self.formatted(using: format).trimmedDescription(matching: \.isWhitespace)`.
  ///
  /// When possible, this writes the formatted source text directly instead of
  /// building a formatted syntax tree that is only used to print it.
  @_spi(MacroExpansion)
  public func formattedTrimmedDescription(using format: BasicFormat) -> String {
    // What was made from the same source text, or one that only has other names in
    // it, doesn't need this node to be parsed.
    let words =
      type(of: format) == BasicFormat.self && format.viewMode == .sourceAccurate
      ? Syntax(self).unparsedSourceText.flatMap { SourceWords($0) } : nil
    let initialIndentation = format.indentationStack[0].indentation
    if let words,
      let text = SourceTemplateCache.shared.formattedText(
        for: words,
        of: Syntax(self),
        indentationWidth: format.indentationWidth,
        initialIndentation: initialIndentation
      )
    {
      #if SWIFTSYNTAX_VERIFY_SOURCE_TEMPLATES
      let formatted =
        self.hasError
        ? self.formatted(using: format).trimmedDescription(matching: \.isWhitespace)
        : writeFormattedText(using: format, trimmed: true)
      SourceTemplateCache.verify(reusedFormattedText: text, isEqualTo: formatted, source: words)
      #endif
      return text
    }
    // Subclasses can customize every decision of the formatter.
    // Trees with errors contain tokens that are not formatted or not present.
    // Formatting a subtree takes the tokens around it into account.
    guard type(of: format) == BasicFormat.self, format.viewMode == .sourceAccurate, !self.hasParent, !self.hasError
    else {
      return self.formatted(using: format).trimmedDescription(matching: \.isWhitespace)
    }
    let text = writeFormattedText(using: format, trimmed: true)
    if let words {
      SourceTemplateCache.shared.store(
        formattedText: text,
        for: words,
        of: Syntax(self),
        indentationWidth: format.indentationWidth,
        initialIndentation: initialIndentation
      )
    }
    return text
  }

  /// Equivalent to `self.formatted(using: format).description`.
  ///
  /// When possible, this writes the formatted source text directly instead of
  /// building a formatted syntax tree that is only used to print it.
  @_spi(MacroExpansion)
  public func formattedDescription(using format: BasicFormat) -> String {
    guard type(of: format) == BasicFormat.self, format.viewMode == .sourceAccurate, !self.hasParent, !self.hasError
    else {
      return self.formatted(using: format).description
    }
    return writeFormattedText(using: format, trimmed: false)
  }

  private func writeFormattedText(using format: BasicFormat, trimmed: Bool) -> String {
    format.reset()
    var writer = FormattedTextWriter(
      indentationWidth: format.indentationWidth,
      initialIndentation: format.currentIndentationLevel,
      trimmed: trimmed
    )
    return withExtendedLifetime(self) {
      writer.write(self.raw)
    }
  }
}

/// Performs the same formatting as ``BasicFormat`` for a tree without errors
/// but writes the result as text.
///
/// This first collects all tokens together with the information about their
/// ancestors that formatting depends on. Afterwards, the tokens can be formatted
/// in a single pass without walking up and down the tree.
private struct FormattedTextWriter {
  /// A layout node. Used to find the anchor point of a token.
  struct Node {
    let parent: Int
    /// Index of the first token in this node, if the node contains a token.
    let firstToken: Int
  }

  struct Token {
    let view: RawSyntaxTokenView
    /// The trivia of this token, only valid if `areAllTokensPlain`.
    let plainTrivia: PlainTrivia
    let spacing: TokenSpacing
    /// Index of the parent in `nodes`, or `-1` if this is the root.
    let parentNode: Int
    /// The number of indentation levels that start with this token.
    var indentationStarts: Int
    /// The number of indentation levels that end before this token.
    var indentationEnds: Int
    /// Whether an ancestor that starts with this token has to be on a new line.
    let startsOnNewline: Bool
    let isInsideStringInterpolation: Bool
    let isInsideStringLiteral: Bool
    let isLeftBraceOfClosureInStmtCondition: Bool
  }

  let indentationWidth: Trivia
  /// Whether to omit the whitespace before the first and after the last token.
  let trimmed: Bool

  // MARK: State for collecting the tokens

  private var nodes: [Node] = []
  private var tokens: [Token] = []
  /// Whether the trivia of every token can be represented as a `PlainTrivia`.
  private var areAllTokensPlain = true
  private var pendingIndentationStarts = 0
  private var pendingIndentationEnds = 0
  private var pendingNewline = false
  private var stringInterpolationLevel = 0
  private var stringLiteralLevel = 0
  private var stmtConditionLevel = 0

  // MARK: State for writing the tokens

  private var indentationStack: [(indentation: Trivia, isUserDefined: Bool)]
  /// For every token the value of `BasicFormat.anchorPoints`.
  private var anchorPoints: [Trivia?] = []
  private var output: [UInt8] = []

  init(indentationWidth: Trivia, initialIndentation: Trivia, trimmed: Bool) {
    self.indentationWidth = indentationWidth
    self.trimmed = trimmed
    self.indentationStack = [(indentation: initialIndentation, isUserDefined: false)]
  }

  mutating func write(_ root: RawSyntax) -> String {
    tokens.reserveCapacity(64)
    nodes.reserveCapacity(128)
    collect(root, parentKind: nil, index: 0, parentNode: -1)
    if tokens.isEmpty {
      return ""
    }
    output.reserveCapacity(Int(root.byteLength) * 2)
    if areAllTokensPlain, let width = Self.spaceCount(indentationWidth),
      let initialIndentation = Self.spaceCount(indentationStack[0].indentation)
    {
      writePlainTokens(indentationWidth: width, initialIndentation: initialIndentation)
    } else {
      writeTokens()
    }
    return String(decoding: output, as: UTF8.self)
  }

  // MARK: Collecting the tokens

  private mutating func collect(_ raw: RawSyntax, parentKind: SyntaxKind?, index: Int, parentNode: Int) {
    var requiresIndent = false
    var isStmtCondition = false
    if let parentKind {
      requiresIndent = LayoutSlots.requiresIndent(parent: parentKind, index: index)
      isStmtCondition = LayoutSlots.isStmtCondition(parent: parentKind, index: index)
    }

    guard let layoutView = raw.layoutView else {
      let view = raw.tokenView!
      if requiresIndent {
        pendingIndentationStarts += 1
      }
      var plainTrivia = PlainTrivia()
      if areAllTokensPlain {
        if let plain = PlainTrivia(view) {
          plainTrivia = plain
        } else {
          areAllTokensPlain = false
        }
      }
      let isClosureLeftBrace = parentKind.map { LayoutSlots.isClosureLeftBrace(parent: $0, index: index) } ?? false
      tokens.append(
        Token(
          view: view,
          plainTrivia: plainTrivia,
          spacing: TokenSpacing(tokenView: view, parent: parentKind, index: index),
          parentNode: parentNode,
          indentationStarts: pendingIndentationStarts,
          indentationEnds: pendingIndentationEnds,
          startsOnNewline: pendingNewline,
          isInsideStringInterpolation: stringInterpolationLevel > 0,
          isInsideStringLiteral: stringLiteralLevel > 0,
          isLeftBraceOfClosureInStmtCondition: isClosureLeftBrace && (stmtConditionLevel > 0 || isStmtCondition)
        )
      )
      pendingNewline = false
      pendingIndentationStarts = 0
      pendingIndentationEnds = requiresIndent ? 1 : 0
      return
    }

    let kind = raw.kind
    let firstToken = tokens.count
    let outerPendingNewline = pendingNewline
    if let parentKind, LayoutSlots.startsOnNewline(parent: parentKind, index: index) {
      pendingNewline = true
    }
    if requiresIndent {
      pendingIndentationStarts += 1
    }
    if isStmtCondition {
      stmtConditionLevel += 1
    }
    if kind == .stringLiteralExpr {
      stringLiteralLevel += 1
    } else if kind == .expressionSegment {
      stringInterpolationLevel += 1
    }

    let node = nodes.count
    nodes.append(Node(parent: parentNode, firstToken: firstToken))
    let children = layoutView.children
    for childIndex in 0..<children.count {
      if let child = children[childIndex] {
        collect(child, parentKind: kind, index: childIndex, parentNode: node)
      }
    }

    if kind == .stringLiteralExpr {
      stringLiteralLevel -= 1
    } else if kind == .expressionSegment {
      stringInterpolationLevel -= 1
    }
    if isStmtCondition {
      stmtConditionLevel -= 1
    }
    let isEmpty = tokens.count == firstToken
    if requiresIndent {
      if isEmpty {
        pendingIndentationStarts -= 1
      } else {
        pendingIndentationEnds += 1
      }
    }
    if isEmpty {
      // The next token is not the first token of this node.
      pendingNewline = outerPendingNewline
    }
  }

  // MARK: Writing the tokens

  /// The trivia of a token and what it implies for the tokens around it.
  private struct TokenTrivia {
    let leading: Trivia
    let trailing: Trivia

    init(_ view: RawSyntaxTokenView) {
      switch view.leadingTriviaByteLength {
      case 0: self.leading = Trivia.empty
      case 1: self.leading = view.leadingTrivia(Self.singleCharacterTrivia) ?? view.formLeadingTrivia()
      default: self.leading = view.formLeadingTrivia()
      }
      switch view.trailingTriviaByteLength {
      case 0: self.trailing = Trivia.empty
      case 1: self.trailing = view.trailingTrivia(Self.singleCharacterTrivia) ?? view.formTrailingTrivia()
      default: self.trailing = view.formTrailingTrivia()
      }
    }

    private static let space: Trivia = .space
    private static let newline: Trivia = .newline

    /// The most common trivia, without allocating new storage for it.
    private static func singleCharacterTrivia(_ text: SyntaxText) -> Trivia? {
      switch text.first {
      case UInt8(ascii: " "): return space
      case UInt8(ascii: "\n"): return newline
      default: return nil
      }
    }
  }

  private var currentIndentation: Trivia {
    return indentationStack.last!.indentation
  }

  private func requiresNewline(before index: Int) -> Bool {
    let second = tokens[index]
    guard index > 0 else {
      return second.startsOnNewline || TokenSpacing.requiresNewline(nil, second.spacing.kind)
    }
    let first = tokens[index - 1]
    if first.isInsideStringInterpolation,
      first.spacing.kind != .multilineStringQuote,
      second.spacing.kind != .multilineStringQuote
    {
      return false
    }
    if first.isLeftBraceOfClosureInStmtCondition {
      return false
    }
    return second.startsOnNewline || TokenSpacing.requiresNewline(first.spacing.kind, second.spacing.kind)
  }

  private func anchorPointIndentation(for token: Token) -> Trivia {
    var index = token.parentNode
    while index >= 0 {
      let node = nodes[index]
      if let indentation = anchorPoints[node.firstToken] {
        return indentation
      }
      index = node.parent
    }
    return Trivia.empty
  }

  private mutating func updateIndentation(for token: Token, trivia: TokenTrivia) {
    for _ in 0..<token.indentationEnds {
      indentationStack.removeLast()
    }
    guard token.indentationStarts > 0 else {
      return
    }
    if !trivia.leading.isEmpty,
      let tokenIndentation = trivia.leading.indentation(isOnNewline: false),
      !tokenIndentation.isEmpty,
      let lastNonUserDefinedIndentation = indentationStack.last(where: { !$0.isUserDefined })?.indentation
    {
      let indentation = lastNonUserDefinedIndentation + tokenIndentation
      for _ in 0..<token.indentationStarts {
        indentationStack.append((indentation: indentation, isUserDefined: true))
      }
    } else {
      for _ in 0..<token.indentationStarts {
        indentationStack.append((indentation: currentIndentation + indentationWidth, isUserDefined: false))
      }
    }
  }

  /// This follows ``BasicFormat/visit(_:)-(TokenSyntax)``. See there for explanations.
  private mutating func writeTokens() {
    anchorPoints = Array(repeating: nil, count: tokens.count)

    var trivia = TokenTrivia(tokens[0].view)
    var requiresNewlineBeforeToken = requiresNewline(before: 0)
    var previousTokenWillEndWithNewline = true
    var previousTokenIsStringLiteralEndingInNewline = true

    for index in tokens.indices {
      let token = tokens[index]
      let text = token.view.rawText
      let isInitialToken = index == 0
      let isLastToken = index == tokens.count - 1
      let isStringSegment = token.spacing.kind == .stringSegment
      let isStringSegmentEndingInNewline = isStringSegment && text.endsWithNewline
      updateIndentation(for: token, trivia: trivia)

      // Determine how the next token starts.
      var nextTrivia: TokenTrivia?
      var requiresNewlineBeforeNextToken = false
      var requiresWhitespaceBeforeNextToken = false
      var nextTokenWillStartWithNewline = false
      if !isLastToken {
        let nextToken = tokens[index + 1]
        let next = TokenTrivia(nextToken.view)
        nextTrivia = next
        requiresNewlineBeforeNextToken = requiresNewline(before: index + 1)
        requiresWhitespaceBeforeNextToken = TokenSpacing.requiresWhitespace(token.spacing, nextToken.spacing)
        if next.leading.isEmpty {
          let nextText = nextToken.view.rawText
          nextTokenWillStartWithNewline =
            nextText.startsWithNewline || (nextText.isEmpty && next.trailing.startsWithNewline)
        } else {
          nextTokenWillStartWithNewline = next.leading.startsWithNewline
        }
        if !nextTokenWillStartWithNewline {
          nextTokenWillStartWithNewline =
            requiresNewlineBeforeNextToken && !trivia.trailing.endsWithNewline && !isStringSegmentEndingInNewline
        }
      }

      var leadingTrivia = trivia.leading
      var trailingTrivia = trivia.trailing

      if requiresNewlineBeforeToken && !leadingTrivia.startsWithNewline && !previousTokenWillEndWithNewline {
        leadingTrivia = .newline + leadingTrivia
      }
      // `BasicFormat` adds whitespace to the trailing trivia of the previous token.

      if !isStringSegment {
        let isOnNewline = isInitialToken || previousTokenWillEndWithNewline
        if leadingTrivia.isEmpty
          ? isOnNewline : (leadingTrivia.indentationPieces(isOnNewline: isOnNewline)?.isEmpty ?? false)
        {
          anchorPoints[index] = currentIndentation
        }
      }

      if isInitialToken && !trivia.leading.isEmpty {
        // The initial token doesn't have any tokens before it, so it's always at the start of a line.
        let indentationOfLine = trivia.leading.indentation(isOnNewline: true) ?? []
        if trivia.leading.pieces.suffix(indentationOfLine.pieces.count) != indentationOfLine.pieces[...] {
          leadingTrivia += indentationOfLine
        }
      }

      if requiresWhitespaceBeforeNextToken && !trailingTrivia.endsWithWhitespace
        && !requiresNewlineBeforeNextToken && !(nextTrivia?.leading.startsWithWhitespace ?? false)
      {
        trailingTrivia = trailingTrivia.isEmpty ? .space : trailingTrivia + .space
      }

      let isOnNewline = previousTokenIsStringLiteralEndingInNewline || previousTokenWillEndWithNewline
      if !leadingTrivia.isEmpty || isOnNewline {
        let leadingTriviaIsFollowedByNewline =
          text.isEmpty
          ? trivia.trailing.startsWithNewline || (trivia.trailing.isEmpty && nextTokenWillStartWithNewline)
          : text.startsWithNewline
        let indentation =
          token.isInsideStringLiteral
            || leadingTrivia.containsIndentation(isOnNewline: previousTokenWillEndWithNewline)
          ? anchorPointIndentation(for: token) : currentIndentation
        leadingTrivia =
          leadingTrivia
          .indented(indentation: indentation, isOnNewline: isOnNewline)
          .trimmingTrailingWhitespaceBeforeNewline(isBeforeNewline: leadingTriviaIsFollowedByNewline)
      }

      if !trailingTrivia.isEmpty {
        if trailingTrivia.pieces.contains(where: \.isNewline) {
          let nextTokenLeadingWhitespace = nextTrivia?.leading.prefix(while: { $0.isSpaceOrTab }) ?? []
          let combinedTrailingTrivia = trivia.trailing + Trivia(pieces: nextTokenLeadingWhitespace)
          let indentation =
            combinedTrailingTrivia.containsIndentation(isOnNewline: previousTokenWillEndWithNewline)
            ? anchorPointIndentation(for: token) : currentIndentation
          trailingTrivia = trailingTrivia.indented(
            indentation: indentation,
            isOnNewline: false,
            addIndentationAfterLastNewline: false
          )
          trailingTrivia = trailingTrivia.trimmingTrailingWhitespaceBeforeNewline(
            isBeforeNewline: nextTokenWillStartWithNewline
          )
        } else if nextTokenWillStartWithNewline {
          trailingTrivia = trailingTrivia.trimmingTrailingWhitespaceBeforeNewline(isBeforeNewline: true)
        }
      }

      var leadingPieces = leadingTrivia.pieces[...]
      if isInitialToken && trimmed {
        leadingPieces = leadingPieces.drop(while: \.isWhitespace)
      }
      var trailingPieces = trailingTrivia.pieces[...]
      if isLastToken && trimmed {
        while trailingPieces.last?.isWhitespace ?? false {
          trailingPieces.removeLast()
        }
      }
      write(leadingPieces)
      output.append(contentsOf: text)
      write(trailingPieces)

      previousTokenIsStringLiteralEndingInNewline = isStringSegmentEndingInNewline
      previousTokenWillEndWithNewline = trivia.trailing.endsWithNewline || isStringSegmentEndingInNewline
      requiresNewlineBeforeToken = requiresNewlineBeforeNextToken
      if let nextTrivia {
        trivia = nextTrivia
      }
    }
  }

  // MARK: Writing tokens with plain trivia

  /// The trivia of a token whose leading trivia is any number of newlines followed
  /// by any number of spaces and whose trailing trivia is any number of spaces.
  ///
  /// Most trees that macros create only have tokens like that.
  struct PlainTrivia {
    var leadingNewlines = 0
    var leadingSpaces = 0
    var trailingSpaces = 0

    init() {}

    init?(_ view: RawSyntaxTokenView) {
      // The pieces of a materialized token can differ from those that parsing its
      // text gives, so only accept the case without any.
      let hasLeading = view.leadingTriviaByteLength != 0
      let hasTrailing = view.trailingTriviaByteLength != 0
      if !hasLeading && !hasTrailing {
        return
      }
      if view.isMaterialized {
        return nil
      }
      if hasLeading {
        let (newlines, spaces, isPlain) = view.leadingTrivia { text -> (Int, Int, Bool) in
          let newlines = Self.count(UInt8(ascii: "\n"), in: text, from: 0)
          let spaces = Self.count(UInt8(ascii: " "), in: text, from: newlines)
          return (newlines, spaces, newlines + spaces == text.count)
        }
        guard isPlain else { return nil }
        leadingNewlines = newlines
        leadingSpaces = spaces
      }
      if hasTrailing {
        let (spaces, isPlain) = view.trailingTrivia { text -> (Int, Bool) in
          let spaces = Self.count(UInt8(ascii: " "), in: text, from: 0)
          return (spaces, spaces == text.count)
        }
        guard isPlain else { return nil }
        trailingSpaces = spaces
      }
    }

    private static func count(_ byte: UInt8, in text: SyntaxText, from start: Int) -> Int {
      var index = start
      while index < text.count, text[index] == byte {
        index &+= 1
      }
      return index &- start
    }

    var hasLeading: Bool { leadingNewlines != 0 || leadingSpaces != 0 }
  }

  /// The number of spaces `trivia` consists of, or `nil` if it contains anything else.
  private static func spaceCount(_ trivia: Trivia) -> Int? {
    var result = 0
    for piece in trivia.pieces {
      guard case .spaces(let count) = piece else { return nil }
      result += count
    }
    return result
  }

  /// Does the same as `writeTokens`, which see for explanations, if all tokens have
  /// plain trivia and indentation is by spaces. Trivia is then just a few numbers.
  private mutating func writePlainTokens(indentationWidth: Int, initialIndentation: Int) {
    var indentationStack = [(indentation: initialIndentation, isUserDefined: false)]
    // The indentation of the anchor points; -1 for the other tokens.
    var anchorPoints = Array(repeating: -1, count: tokens.count)
    var requiresNewlineBeforeToken = requiresNewline(before: 0)
    var previousTokenEndsWithNewline = true

    for index in 0..<tokens.count {
      let token = tokens[index]
      let trivia = token.plainTrivia
      let text = token.view.rawText
      let isInitialToken = index == 0
      let isLastToken = index == tokens.count - 1
      let isStringSegment = token.spacing.kind == .stringSegment
      let isStringSegmentEndingInNewline = isStringSegment && text.endsWithNewline

      if token.indentationEnds > 0 {
        indentationStack.removeLast(token.indentationEnds)
      }
      if token.indentationStarts > 0 {
        if trivia.leadingNewlines > 0, trivia.leadingSpaces > 0,
          let base = indentationStack.last(where: { !$0.isUserDefined })?.indentation
        {
          for _ in 0..<token.indentationStarts {
            indentationStack.append((indentation: base + trivia.leadingSpaces, isUserDefined: true))
          }
        } else {
          for _ in 0..<token.indentationStarts {
            let indentation = indentationStack.last!.indentation + indentationWidth
            indentationStack.append((indentation: indentation, isUserDefined: false))
          }
        }
      }
      let currentIndentation = indentationStack.last!.indentation

      // Determine how the next token starts.
      var requiresNewlineBeforeNextToken = false
      var nextTokenWillStartWithNewline = false
      var trailingSpaces = trivia.trailingSpaces
      if !isLastToken {
        let next = tokens[index + 1]
        requiresNewlineBeforeNextToken = requiresNewline(before: index + 1)
        nextTokenWillStartWithNewline =
          (next.plainTrivia.hasLeading ? next.plainTrivia.leadingNewlines > 0 : next.view.rawText.startsWithNewline)
          || (requiresNewlineBeforeNextToken && !isStringSegmentEndingInNewline)
        if trailingSpaces == 0, !requiresNewlineBeforeNextToken, !next.plainTrivia.hasLeading,
          TokenSpacing.requiresWhitespace(token.spacing, next.spacing)
        {
          trailingSpaces = 1
        }
      }

      var newlines = trivia.leadingNewlines
      var spaces = trivia.leadingSpaces
      if requiresNewlineBeforeToken && newlines == 0 && !previousTokenEndsWithNewline {
        newlines = 1
      }
      let isOnNewline = newlines > 0 || previousTokenEndsWithNewline
      if !isStringSegment && isOnNewline && spaces == 0 {
        anchorPoints[index] = currentIndentation
      }

      if isOnNewline {
        let isFollowedByNewline =
          text.isEmpty ? trivia.trailingSpaces == 0 && nextTokenWillStartWithNewline : text.startsWithNewline
        if isFollowedByNewline {
          spaces = 0
        } else if token.isInsideStringLiteral || spaces > 0 {
          var node = token.parentNode
          while node >= 0 {
            let indentation = anchorPoints[nodes[node].firstToken]
            if indentation >= 0 {
              spaces += indentation
              break
            }
            node = nodes[node].parent
          }
        } else {
          spaces += currentIndentation
        }
      } else if spaces > 0, text.isEmpty ? trivia.trailingSpaces == 0 && nextTokenWillStartWithNewline : text.startsWithNewline {
        spaces = 0
      }
      if nextTokenWillStartWithNewline {
        trailingSpaces = 0
      }

      if !(isInitialToken && trimmed) {
        for _ in 0..<newlines { output.append(UInt8(ascii: "\n")) }
        for _ in 0..<spaces { output.append(UInt8(ascii: " ")) }
      }
      output.append(contentsOf: text)
      if !(isLastToken && trimmed) {
        for _ in 0..<trailingSpaces { output.append(UInt8(ascii: " ")) }
      }

      previousTokenEndsWithNewline = isStringSegmentEndingInNewline
      requiresNewlineBeforeToken = requiresNewlineBeforeNextToken
    }
  }

  private mutating func write(_ pieces: ArraySlice<TriviaPiece>) {
    for piece in pieces {
      switch piece {
      case .spaces(let count):
        for _ in 0..<count { output.append(UInt8(ascii: " ")) }
      case .tabs(let count):
        for _ in 0..<count { output.append(UInt8(ascii: "\t")) }
      case .newlines(let count):
        for _ in 0..<count { output.append(UInt8(ascii: "\n")) }
      default:
        var description = ""
        piece.write(to: &description)
        output.append(contentsOf: description.utf8)
      }
    }
  }
}

extension Trivia {
  fileprivate static let empty = Trivia(pieces: [TriviaPiece]())
}

extension SyntaxText {
  /// Whether the first character of this text is a newline (see `Character.isNewline`).
  fileprivate var startsWithNewline: Bool {
    guard let first else { return false }
    if first < 0x80 {
      return first >= 0x0A && first <= 0x0D
    }
    return String(syntaxText: self).first?.isNewline ?? false
  }

  /// Whether the last character of this text is a newline (see `Character.isNewline`).
  fileprivate var endsWithNewline: Bool {
    guard let last else { return false }
    if last < 0x80 {
      return last >= 0x0A && last <= 0x0D
    }
    return String(syntaxText: self).last?.isNewline ?? false
  }
}
