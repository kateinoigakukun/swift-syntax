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

internal import SwiftDiagnostics
@_spi(RawSyntax) @_spi(Testing) public import SwiftParser
internal import SwiftParserDiagnostics
@_spi(RawSyntax) internal import SwiftSyntax

// Don't introduce a dependency on OSLog when building SwiftSyntax using CMake
// for the compiler.
#if canImport(os) && !SWIFTSYNTAX_NO_OSLOG_DEPENDENCY
private import os
#endif

/// Only set from `withStringInterpolationParsingErrorsSuppressed`, which is only intended for testing purposes that are
/// single-threaded.
private nonisolated(unsafe) var suppressStringInterpolationParsingErrors = false

/// Run the body, disabling any runtime warnings about syntax error in string
/// interpolation inside the body.
///
/// Used to test the behavior of string interpolation with syntax errors.
@_spi(Testing)
public func withStringInterpolationParsingErrorsSuppressed<T>(_ body: () throws -> T) rethrows -> T {
  suppressStringInterpolationParsingErrors = true
  defer {
    suppressStringInterpolationParsingErrors = false
  }
  return try body()
}

extension SyntaxParseable {
  public typealias StringInterpolation = SyntaxStringInterpolation

  /// Assuming that this node contains a syntax error, log it using OSLog if we
  /// are on a platform that supports OSLog, otherwise don't do anything.
  private func logStringInterpolationParsingError() {
    #if canImport(OSLog) && !SWIFTSYNTAX_NO_OSLOG_DEPENDENCY
    if #available(macOS 11.0, iOS 14.0, tvOS 14.0, watchOS 7.0, macCatalyst 14.0, *),
      !suppressStringInterpolationParsingErrors
    {
      let diagnostics = ParseDiagnosticsGenerator.diagnostics(for: self)
      let formattedDiagnostics = DiagnosticsFormatter().annotatedSource(tree: self, diags: diagnostics)
      Logger(subsystem: "org.swift.swift-syntax", category: "ParseError").fault(
        """
        Parsing a `\(Self.self)` node from string interpolation produced the following parsing errors.
        Set a breakpoint in `SyntaxParseable.logStringInterpolationParsingError()` to debug the failure.

        To explicitly support parsing of invalid source code, import SwiftParser and invoke the parser as follows
          var parser = Parser(source)
          \(Self.self).parse(from: &parser)
        \(formattedDiagnostics, privacy: .private)
        """
      )
    }
    #endif
  }

  /// Initialize the syntax node from a string interpolation.
  ///
  /// - Important: This assumes that the string interpolation produces a valid
  ///              syntax tree. If the syntax tree is not valid, a fault will
  ///              be logged using OSLog on Darwin platforms.
  public init(stringInterpolation: SyntaxStringInterpolation) {
    let source = stringInterpolation.sourceText
    #if canImport(OSLog) && !SWIFTSYNTAX_NO_OSLOG_DEPENDENCY
    // Errors are logged, so the source has to be parsed to find them.
    let parsesOnDemand = false
    #else
    let parsesOnDemand = source.withUnsafeBufferPointer { UnparsedSourceText.isTextOfParsedTree($0) }
    #endif
    if parsesOnDemand {
      let unparsed = UnparsedSyntax(sourceText: source, type: Self.self) { Syntax(Self.parseInterpolated($0)) }
      self = Self.uncheckedCast(Syntax(unparsed: unparsed))
      return
    }
    self = Self.parseInterpolated(source)
    if self.hasError {
      self.logStringInterpolationParsingError()
    }
  }

  /// `node`, which is known to be the result of parsing a `Self`, as a `Self`
  /// without looking at its kind, which would parse it.
  private static func uncheckedCast(_ node: Syntax) -> Self {
    // Every syntax node is a struct whose only stored property is a `Syntax`.
    precondition(MemoryLayout<Self>.size == MemoryLayout<Syntax>.size)
    return unsafeBitCast(node, to: Self.self)
  }

  /// Parses the source text of a string interpolation.
  private static func parseInterpolated(_ source: [UInt8]) -> Self {
    // A remembered tree gets a new root, so that the result is a tree of its own,
    // as if parsed again; the rest of it can be shared, which is not observable,
    // since syntax nodes are immutable. Only trees without errors are remembered, so
    // that each parse that has an error still logs it.
    let cache = SourceTemplateCache.shared
    let words = SourceWords(source)
    if let words,
      let tree = cache.tree(
        for: words,
        type: Self.self,
        makeArena: { ParsingRawSyntaxArena(parseTriviaFunction: TriviaParser.parseTrivia) }
      )
    {
      #if SWIFTSYNTAX_VERIFY_SOURCE_TEMPLATES
      let parsed = source.withUnsafeBufferPointer { buffer in
        Parser.withParser(source: buffer) { Self.parse(from: &$0) }
      }
      SourceTemplateCache.verify(reusedTree: tree, isIdenticalTo: Syntax(parsed), source: words)
      #endif
      return tree.cast(Self.self)
    }
    let node = source.withUnsafeBufferPointer { buffer in
      Parser.withParser(source: buffer) { Self.parse(from: &$0) }
    }
    if let words {
      cache.store(tree: Syntax(node), for: words, type: Self.self)
    }
    return node
  }
}
