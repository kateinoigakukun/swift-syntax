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
@_spi(RawSyntax) public import SwiftParser
internal import SwiftParserDiagnostics
@_spi(RawSyntax) internal import SwiftSyntax

#if RESILIENT_LIBRARIES
@_implementationOnly private import _SwiftSyntaxCShims
#else
private import _SwiftSyntaxCShims
#endif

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
      let unparsed = UnparsedSyntax(sourceText: source) { Syntax(Self.parseInterpolated($0)) }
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
    let cache = InterpolatedSyntaxCache.shared
    let key = InterpolatedSyntaxCache.Key(type: Self.self, source: source)
    if let key, let cached = cache.lookup(key) {
      return cached.copyingRoot().cast(Self.self)
    }
    let node = source.withUnsafeBufferPointer { buffer in
      Parser.withParser(source: buffer) { Self.parse(from: &$0) }
    }
    if let key, !node.hasError, node.raw.layoutView != nil {
      cache.store(Syntax(node), for: key)
    }
    return node
  }
}

extension Syntax {
  /// A tree with a new root node that has the children of this one, so that
  /// its nodes have their own `SyntaxIdentifier`s.
  fileprivate func copyingRoot() -> Syntax {
    let layout = raw.layoutView!
    let arena = RawSyntaxArena()
    return Syntax(raw: layout.replacingLayout(with: layout.children, arena: arena), rawNodeArena: arena)
  }
}

/// Remembers the trees parsed from the source text of string interpolations.
///
/// Macros build much of their expansions from the same small templates, often
/// with the same interpolated text, and parsing the same text as the same type
/// gives the same tree every time, so the tree parsed before is used again. It
/// gets a new root, so that it is a tree of its own, as if parsed again, with
/// its own `SyntaxIdentifier`s; the rest of it is shared, which is not
/// observable, since syntax nodes are immutable.
///
/// Only trees without errors are remembered, so that each parse that has an
/// error still logs it.
private final class InterpolatedSyntaxCache: @unchecked Sendable {
  struct Key: Hashable {
    let type: ObjectIdentifier
    let source: [UInt8]
    /// A hash of `source`, computed once.
    let sourceHash: Int

    /// Returns `nil` for a source that isn't worth remembering.
    init?(type: any SyntaxProtocol.Type, source: [UInt8]) {
      guard source.count <= InterpolatedSyntaxCache.maximumSourceCount else {
        return nil
      }
      self.type = ObjectIdentifier(type)
      self.source = source
      self.sourceHash = source.withUnsafeBytes { Self.hash($0) }
    }

    /// A hash of the bytes a word at a time, which is much cheaper than
    /// `Hasher` for a few hundred bytes.
    private static func hash(_ bytes: UnsafeRawBufferPointer) -> Int {
      var h: UInt64 = 0xcbf2_9ce4_8422_2325
      var i = 0
      while i &+ 8 <= bytes.count {
        h = (h ^ bytes.loadUnaligned(fromByteOffset: i, as: UInt64.self)) &* 0x0000_0100_0000_01b3
        h ^= h &>> 29
        i &+= 8
      }
      while i < bytes.count {
        h = (h ^ UInt64(bytes[i])) &* 0x0000_0100_0000_01b3
        i &+= 1
      }
      return Int(truncatingIfNeeded: h ^ UInt64(bytes.count))
    }

    static func == (lhs: Key, rhs: Key) -> Bool {
      return lhs.sourceHash == rhs.sourceHash && lhs.type == rhs.type && lhs.source == rhs.source
    }

    func hash(into hasher: inout Hasher) {
      hasher.combine(sourceHash)
    }
  }

  static let shared = InterpolatedSyntaxCache()

  /// Longer sources are rarely the same twice.
  static let maximumSourceCount = 1024
  /// The total number of bytes of the remembered sources, after which the
  /// cache starts over, which bounds the memory the remembered trees keep.
  static let maximumTotalSourceCount = 512 * 1024

  private let mutex = PlatformMutex.create()
  private var trees: [Key: Syntax] = [:]
  private var totalSourceCount = 0

  func lookup(_ key: Key) -> Syntax? {
    mutex.lock()
    defer { mutex.unlock() }
    return trees[key]
  }

  func store(_ tree: Syntax, for key: Key) {
    mutex.lock()
    defer { mutex.unlock() }
    if totalSourceCount + key.source.count > Self.maximumTotalSourceCount {
      trees.removeAll()
      totalSourceCount = 0
    }
    if trees.updateValue(tree, forKey: key) == nil {
      totalSourceCount += key.source.count
    }
  }
}
