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
@_spi(RawSyntax) internal import SwiftSyntax
#else
@_spi(RawSyntax) import SwiftSyntax
#endif

/// Identifies the children of syntax nodes that ``BasicFormat`` treats specially
/// by the kind of their parent and their index in the parent's layout.
///
/// Comparing a node's `keyPathInParent` to key path literals is expensive: it
/// instantiates the key paths of the parent and compares key paths one by one.
/// Comparing the kind of the parent and an index is just two integer comparisons.
///
/// `LayoutSlotsTests` checks the indices against the structure of the nodes.
enum LayoutSlots {
  /// Whether the contents of this child should be indented.
  static func requiresIndent(parent: SyntaxKind, index: Int) -> Bool {
    switch parent {
    case .accessorBlock: return index == 3  // accessors
    case .arrayExpr: return index == 3  // elements
    case .closureExpr: return index == 5  // statements
    case .closureParameterClause: return index == 3  // parameters
    case .codeBlock: return index == 3  // statements
    case .dictionaryElement: return index == 5  // value
    case .dictionaryExpr: return index == 3  // content
    case .enumCaseParameterClause: return index == 3  // parameters
    case .functionCallExpr: return index == 5  // arguments
    case .functionType: return index == 3  // parameters
    case .memberBlock: return index == 3  // members
    case .functionParameterClause: return index == 3  // parameters
    case .switchCase: return index == 5  // statements
    case .tupleExpr: return index == 3  // elements
    case .tupleType: return index == 3  // elements
    default: return false
    }
  }

  /// Whether this child is the left brace of a closure.
  static func isClosureLeftBrace(parent: SyntaxKind, index: Int) -> Bool {
    return parent == .closureExpr && index == 1  // leftBrace
  }

  /// Whether this child is an expression that is parsed with `ExprFlavor.stmtCondition`.
  static func isStmtCondition(parent: SyntaxKind, index: Int) -> Bool {
    switch parent {
    case .catchItem: return index == 1  // pattern
    case .conditionElement: return index == 1  // condition
    case .expressionPattern: return index == 1  // expression
    case .forStmt: return index == 17 || index == 19  // sequence, whereClause
    case .switchExpr: return index == 3  // subject
    default: return false
    }
  }

  /// Whether this child is on a new line regardless of the tokens around it.
  static func startsOnNewline(parent: SyntaxKind, index: Int) -> Bool {
    switch parent {
    case .accessorDeclList, .codeBlockItemList, .ifConfigClauseList, .memberBlockItemList, .switchCaseList:
      return true
    case .ifConfigClause:
      return index == 5  // elements
    default:
      return false
    }
  }

  /// Whether this colon is the colon of a ternary expression.
  static func isTernaryColon(parent: SyntaxKind, index: Int) -> Bool {
    switch parent {
    case .ternaryExpr: return index == 7  // colon
    case .unresolvedTernaryExpr: return index == 5  // colon
    default: return false
    }
  }

  /// Whether this left parenthesis may be separated from the previous token by whitespace.
  static func allowsWhitespaceBeforeLeftParen(parent: SyntaxKind, index: Int) -> Bool {
    switch parent {
    case .closureParameterClause: return index == 1  // leftParen
    case .functionType: return index == 1  // leftParen
    case .tupleExpr: return index == 1  // leftParen
    case .tuplePattern: return index == 1  // leftParen
    case .tupleType: return index == 1  // leftParen
    default: return false
    }
  }

  /// Whether this token must not be followed by whitespace.
  static func forbidsWhitespaceAfter(parent: SyntaxKind, index: Int) -> Bool {
    switch parent {
    case .expressionSegment: return index == 1 || index == 9  // backslash, rightParen
    case .declNameArgument: return index == 3  // colon
    case .simpleStringLiteralExpr: return index == 1  // openingQuote
    case .stringLiteralExpr: return index == 3  // openingQuote
    case .regexLiteralExpr: return index == 3  // openingSlash
    default: return false
    }
  }
}

/// The parts of a token that determine the whitespace around it.
struct TokenSpacing {
  let kind: RawTokenKind
  private let tokenView: RawSyntaxTokenView
  /// The kind of the token's parent, `nil` if the token is the root.
  let parent: SyntaxKind?
  /// The index of the token in the layout of its parent.
  let index: Int

  @inline(__always)
  init(tokenView: RawSyntaxTokenView, parent: SyntaxKind?, index: Int) {
    self.kind = tokenView.rawKind
    self.tokenView = tokenView
    self.parent = parent
    self.index = index
  }

  init(_ token: TokenSyntax) {
    let slot = token.layoutSlotInParent
    self.init(tokenView: token.tokenView, parent: slot?.parent, index: slot?.index ?? 0)
  }

  /// Whether these adjacent tokens are separated by a newline independent of
  /// where they are in the tree.
  static func requiresNewline(_ first: RawTokenKind?, _ second: RawTokenKind?) -> Bool {
    switch second {
    case .poundElse, .poundElseif, .poundEndif, .rightBrace:
      return true
    default:
      break
    }
    switch first {
    case .poundEndif:
      return true
    case .multilineStringQuote:
      // string interpolation segment inside a multi-line string literal,
      // empty multi-line string literal, or
      // segment starting a multi-line string literal
      return second == .backslash || second == .multilineStringQuote || second == .stringSegment
    case .stringSegment, .rightParen:
      // ending a multi-line string literal
      return second == .multilineStringQuote
    default:
      return false
    }
  }

  /// Whether these adjacent tokens need to be separated by whitespace.
  static func requiresWhitespace(_ first: TokenSpacing, _ second: TokenSpacing) -> Bool {
    switch first.kind {
    case .atSign, .backslash, .backtick, .endOfFile, .leftParen, .leftSquare, .period, .pound, .prefixAmpersand,
      .prefixOperator, .regexLiteralPattern, .stringSegment:
      return false
    default:
      break
    }
    switch second.kind {
    case .comma, .ellipsis, .endOfFile, .exclamationMark, .postfixOperator, .postfixQuestionMark, .rightParen,
      .rightSquare, .semicolon:
      return false
    default:
      break
    }

    keyword: switch first.kind {
    case .colonColon:
      if second.kind == .identifier { return false }
    case .dollarIdentifier,  // a.b
      .exclamationMark,  // myOptionalBar!.foo()
      .integerLiteral,  // macOS 11.2.1
      .floatLiteral,  // canImport(A, _version: 8.0.4)
      .rightAngle,  // Foo<T>.bar
      .rightParen,  // foo().bar
      .rightSquare:  // myArray[1].someProperty
      if second.kind == .period { return false }
    case .identifier:
      switch second.kind {
      case .colonColon,
        .leftAngle,  // MyType<Int>
        .leftSquare,  // myArray[1]
        .period:  // a.b
        return false
      default:
        break
      }
    case .keyword:
      switch second.kind {
      case .period, .leftAngle, .leftSquare:
        break
      default:
        // No keyword is special before other tokens, so don't look it up.
        break keyword
      }
      switch Keyword(first.tokenView.rawText) {
      case .Any, .super:  // Any.Type, super.someProperty
        if second.kind == .period { return false }
      case .`init`:  // init<T>()
        if second.kind == .leftAngle { return false }
      case .self, .Self:  // self.someProperty, self[]
        if second.kind == .period || second.kind == .leftSquare { return false }
      default:
        break
      }
    case .leftBrace:  // {}
      if second.kind == .rightBrace { return false }
    case .multilineStringQuote, .singleQuote:  // closing raw string delimiter should never be separate by a space
      if second.kind == .rawStringPoundDelimiter { return false }
    case .stringQuote:  // closing raw string delimiter and "test".lowercased
      if second.kind == .rawStringPoundDelimiter || second.kind == .period { return false }
    case .postfixQuestionMark:  // init?<T>() and someOptional?.someProperty
      if second.kind == .leftAngle || second.kind == .period { return false }
    case .rawStringPoundDelimiter:  // opening raw string delimiter should never be separate by a space
      switch second.kind {
      case .multilineStringQuote, .singleQuote, .stringQuote, .period:
        return false
      default:
        break
      }
    case .regexPoundDelimiter:  // opening extended regex delimiter and #/myRegex/#.someMember
      if second.kind == .regexSlash || second.kind == .period { return false }
    case .regexSlash:  // closing extended regex delimiter and /myRegex/.someMember
      if second.kind == .regexPoundDelimiter || second.kind == .period { return false }
    default:
      break
    }

    if second.kind == .colon {
      guard let parent = second.parent, LayoutSlots.isTernaryColon(parent: parent, index: second.index) else {
        return false
      }
    } else if first.kind == .leftAngle && second.kind != .rightAngle {
      // `<` and `>` need to be separated by a space because otherwise they become an operator
      return false
    } else if second.kind == .rightAngle && first.kind != .leftAngle {
      // `<` and `>` need to be separated by a space because otherwise they become an operator
      return false
    } else if second.kind == .leftParen {
      guard let parent = second.parent, LayoutSlots.allowsWhitespaceBeforeLeftParen(parent: parent, index: second.index)
      else {
        return false
      }
    }

    if let parent = first.parent {
      return !LayoutSlots.forbidsWhitespaceAfter(parent: parent, index: first.index)
    }
    return true
  }
}
