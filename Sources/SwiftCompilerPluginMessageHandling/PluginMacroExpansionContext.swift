//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2023 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

internal import SwiftDiagnostics
internal import SwiftIfConfig
internal import SwiftOperators
@_spi(ExperimentalLanguageFeatures) @_spi(RawSyntax) @_spi(Testing) internal import SwiftParser
@_spi(RawSyntax) internal import SwiftSyntax
internal import SwiftSyntaxMacros

/// Caching parser for PluginMessage.Syntax
class ParsedSyntaxRegistry {
  struct Key: Hashable {
    let source: String
    let kind: PluginMessage.Syntax.Kind
    let swiftVersion: Parser.SwiftVersion
    let languageFeatures: Parser.LanguageFeatures

    /// A hash of the bytes of `source`, computed once: the cache hashes a key
    /// up to four times for a miss, and sources are often long.
    let sourceHash: Int

    init(
      source: String,
      kind: PluginMessage.Syntax.Kind,
      swiftVersion: Parser.SwiftVersion,
      languageFeatures: Parser.LanguageFeatures
    ) {
      var source = source
      self.sourceHash = source.withUTF8 { BuildConfigurationMatcher.hash($0, $0.indices) }
      self.source = source
      self.kind = kind
      self.swiftVersion = swiftVersion
      self.languageFeatures = languageFeatures
    }

    // Compare and hash the source as bytes. `String` hashing and comparison
    // normalize non-ASCII text, which is slow for long sources, and a source
    // is only parsed the same way if its bytes are the same anyway.

    static func == (lhs: Key, rhs: Key) -> Bool {
      guard lhs.sourceHash == rhs.sourceHash, lhs.kind == rhs.kind, lhs.swiftVersion == rhs.swiftVersion,
        lhs.languageFeatures == rhs.languageFeatures
      else {
        return false
      }
      var lhsSource = lhs.source
      var rhsSource = rhs.source
      return lhsSource.withUTF8 { lhsBytes in
        rhsSource.withUTF8 { rhsBytes in
          BuildConfigurationMatcher.equal(lhsBytes, lhsBytes.indices, rhsBytes, rhsBytes.indices)
        }
      }
    }

    func hash(into hasher: inout Hasher) {
      // The rest is the same for nearly all keys with the same source.
      hasher.combine(sourceHash)
    }
  }

  /// What is remembered by the shape of source text instead of by the text itself,
  /// for one way to parse it. See `SourceTemplateCache`.
  final class Templates {
    let swiftVersion: Parser.SwiftVersion
    let languageFeatures: Parser.LanguageFeatures
    let nodes = SourceTemplateCache()
    /// The same with operators folded, only for nodes that have any.
    let foldedNodes = SourceTemplateCache()

    init(swiftVersion: Parser.SwiftVersion, languageFeatures: Parser.LanguageFeatures) {
      self.swiftVersion = swiftVersion
      self.languageFeatures = languageFeatures
    }

    /// Longer source text is rarely like another one.
    static let maximumSourceCount = 4096

    /// The words of `source` if it's worth looking for source text like it.
    static func words(of source: String, kind: PluginMessage.Syntax.Kind) -> SourceWords? {
      let count = source.utf8.count
      guard count <= maximumSourceCount else {
        return nil
      }
      // A declaration with a body, which is left for later when parsing, see
      // `Parser.deferTrailingBlock`. Bodies are rarely alike.
      if kind == .declaration, count >= 64, source.utf8.last == UInt8(ascii: "}") {
        return nil
      }
      return SourceWords(Array(source.utf8))
    }
  }

  /// A parsed node, which also remembers the result of folding its operators.
  /// Both are only made when they are first needed.
  final class Entry {
    private let source: String
    private let kind: PluginMessage.Syntax.Kind
    private let swiftVersion: Parser.SwiftVersion
    private let languageFeatures: Parser.LanguageFeatures
    /// Where to look for source text like `source`, if it has `words`.
    private let templates: Templates
    private let words: SourceWords?

    private(set) lazy var node: Syntax = makeNode()

    /// `node` with its operators folded using the standard operators.
    private(set) lazy var folded: Syntax = makeFolded()

    init(
      source: String,
      kind: PluginMessage.Syntax.Kind,
      swiftVersion: Parser.SwiftVersion,
      languageFeatures: Parser.LanguageFeatures,
      templates: Templates
    ) {
      self.source = source
      self.kind = kind
      self.swiftVersion = swiftVersion
      self.languageFeatures = languageFeatures
      self.templates = templates
      self.words = Templates.words(of: source, kind: kind)
    }

    /// The type as which `source` is parsed.
    private var type: any SyntaxProtocol.Type {
      switch kind {
      case .declaration: return DeclSyntax.self
      case .statement: return StmtSyntax.self
      case .expression: return ExprSyntax.self
      case .type: return TypeSyntax.self
      case .pattern: return PatternSyntax.self
      case .attribute: return AttributeSyntax.self
      case .accessor: return AccessorDeclSyntax.self
      }
    }

    private func parse() -> Syntax {
      return ParsedSyntaxRegistry.parse(
        source: source,
        kind: kind,
        swiftVersion: swiftVersion,
        languageFeatures: languageFeatures
      )
    }

    private static func makeArena() -> ParsingRawSyntaxArena {
      return ParsingRawSyntaxArena(parseTriviaFunction: TriviaParser.parseTrivia)
    }

    private func makeNode() -> Syntax {
      guard let words else {
        return parse()
      }
      // Most attributes and small declarations only differ from an earlier one in
      // names and numbers. Their tree is made from the earlier tree.
      if let node = templates.nodes.tree(for: words, type: type, makeArena: Self.makeArena) {
        #if SWIFTSYNTAX_VERIFY_SOURCE_TEMPLATES
        SourceTemplateCache.verify(reusedTree: node, isIdenticalTo: parse(), source: words)
        #endif
        return node
      }
      let node = parse()
      templates.nodes.store(tree: node, for: words, type: type)
      return node
    }

    private func makeFolded() -> Syntax {
      // Which operators there are and how they are folded doesn't depend on names
      // and numbers either.
      if let words, let folded = templates.foldedNodes.tree(for: words, type: type, makeArena: Self.makeArena) {
        #if SWIFTSYNTAX_VERIFY_SOURCE_TEMPLATES
        SourceTemplateCache.verify(reusedTree: folded, isIdenticalTo: Self.foldOperators(of: parse()), source: words)
        #endif
        return folded
      }
      let node = self.node
      guard node.hasSequenceExpr else {
        return node
      }
      let folded = Self.foldOperators(of: node)
      if let words {
        templates.foldedNodes.store(tree: folded, for: words, type: type)
      }
      return folded
    }

    private static func foldOperators(of node: Syntax) -> Syntax {
      return OperatorTable.standardOperators.foldAll(node, errorHandler: { _ in /*ignore*/ })
    }

    /// Folds the operators of `node` anew. Unlike `folded`, this doesn't return
    /// the same node every time if there is anything to fold.
    func foldOperators() -> Syntax {
      let node = self.node
      guard node.hasSequenceExpr else {
        return node
      }
      return Self.foldOperators(of: node)
    }
  }

  private var storage: LRUCache<Key, Entry>
  private var templates = Templates(swiftVersion: Parser.defaultSwiftVersion, languageFeatures: Parser.LanguageFeatures())

  init(cacheCapacity: Int) {
    self.storage = LRUCache(capacity: cacheCapacity)
  }

  private static func parse(
    source: String,
    kind: PluginMessage.Syntax.Kind,
    swiftVersion: Parser.SwiftVersion,
    languageFeatures: Parser.LanguageFeatures
  ) -> Syntax {
    // The parse runs entirely within `withParser`, so lex directly over the
    // source without copying it into a parser-owned buffer.
    // A macro is often attached to a large declaration of which it only needs the
    // signature, so don't parse the body before the macro looks at it.
    return Parser.withParser(
      source: source,
      defersTrailingBlock: kind == .declaration,
      swiftVersion: swiftVersion,
      languageFeatures: languageFeatures
    ) { parser in
      switch kind {
      case .declaration:
        return Syntax(DeclSyntax.parse(from: &parser))
      case .statement:
        return Syntax(StmtSyntax.parse(from: &parser))
      case .expression:
        return Syntax(ExprSyntax.parse(from: &parser))
      case .type:
        return Syntax(TypeSyntax.parse(from: &parser))
      case .pattern:
        return Syntax(PatternSyntax.parse(from: &parser))
      case .attribute:
        return Syntax(AttributeSyntax.parse(from: &parser))
      case .accessor:
        return Syntax(AccessorDeclSyntax.parse(from: &parser))
      }
    }
  }

  func get(
    source: String,
    kind: PluginMessage.Syntax.Kind,
    swiftVersion: Parser.SwiftVersion?,
    languageFeatures: Parser.LanguageFeatures?
  ) -> Syntax {
    return entry(source: source, kind: kind, swiftVersion: swiftVersion, languageFeatures: languageFeatures).node
  }

  func entry(
    source: String,
    kind: PluginMessage.Syntax.Kind,
    swiftVersion: Parser.SwiftVersion?,
    languageFeatures: Parser.LanguageFeatures?
  ) -> Entry {
    let swiftVersion = swiftVersion ?? Parser.defaultSwiftVersion
    let languageFeatures = languageFeatures ?? Parser.LanguageFeatures()
    let key = Key(
      source: source,
      kind: kind,
      swiftVersion: swiftVersion,
      languageFeatures: languageFeatures
    )
    if let cached = storage[key] {
      return cached
    }

    // A compiler asks for the same version and features every time.
    if templates.swiftVersion != swiftVersion || templates.languageFeatures != languageFeatures {
      templates = Templates(swiftVersion: swiftVersion, languageFeatures: languageFeatures)
    }
    let entry = Entry(
      source: source,
      kind: kind,
      swiftVersion: swiftVersion,
      languageFeatures: languageFeatures,
      templates: templates
    )
    storage[key] = entry
    return entry
  }
}

/// Manages known source code combined with their filename/fileID. This can be
/// used to get line/column from a syntax node in the managed source code.
class SourceManager {
  class KnownSourceSyntax {
    struct Location {
      /// UTF-8 offset of the location in the file.
      var offset: Int
      var line: Int
      var column: Int
      /// A file ID consisting of the module name and file name (without full path),
      /// as would be generated by the macro expansion `#fileID`.
      var fileID: String
      /// A full path name as would be generated by the macro expansion `#filePath`,
      /// e.g., `/home/taylor/alison.swift`.
      var fileName: String
    }

    let node: Syntax
    let location: Location
    /// The source `node` was parsed from. Parsing preserves the text, so it's
    /// the text of `node`.
    let source: String

    init(node: Syntax, location: Location, source: String) {
      self.node = node
      self.location = location
      self.source = source
    }

    /// The UTF-8 offset after every line break in `source`.
    ///
    /// Line breaks are `\n`, `\r` and `\r\n`, as for `SourceLocationConverter`.
    /// This scans the text once instead of walking the syntax tree and
    /// copying its text, which is all `SourceLocationConverter` needs here.
    lazy var lineEnds: [Int] = {
      var source = source
      return source.withUTF8 { bytes in
        var lineEnds: [Int] = []
        var index = 0
        let count = bytes.count
        while index < count {
          let byte = bytes[index]
          index += 1
          if byte == UInt8(ascii: "\n") {
            lineEnds.append(index)
          } else if byte == UInt8(ascii: "\r") {
            if index < count && bytes[index] == UInt8(ascii: "\n") {
              index += 1
            }
            lineEnds.append(index)
          }
        }
        return lineEnds
      }
    }()

    /// The 1-based physical line and UTF-8 column of `offset` in `source`.
    func lineAndColumn(of offset: Int) -> (line: Int, column: Int) {
      // The number of line ends at or before `offset`.
      var low = 0
      var high = lineEnds.count
      while low < high {
        let mid = (low + high) / 2
        if lineEnds[mid] <= offset {
          low = mid + 1
        } else {
          high = mid
        }
      }
      let lineStart = low == 0 ? 0 : lineEnds[low - 1]
      return (low + 1, offset - lineStart + 1)
    }
  }

  struct SourcePosition {
    var fileName: String
    var utf8Offset: Int
  }

  struct SourceRange {
    var fileName: String
    var startUTF8Offset: Int
    var endUTF8Offset: Int
  }

  /// Caching syntax parser.
  private let syntaxRegistry: ParsedSyntaxRegistry

  /// Syntax added by `add(_:)` method. A request only has a few, so they aren't
  /// worth a dictionary.
  private var knownSourceSyntax: [KnownSourceSyntax] = []

  init(syntaxRegistry: ParsedSyntaxRegistry) {
    self.syntaxRegistry = syntaxRegistry
  }

  /// The syntax most recently added by `add(_:)` whose node has the given `id`.
  private func knownSourceSyntax(for id: Syntax.ID) -> KnownSourceSyntax? {
    return knownSourceSyntax.last { $0.node.id == id }
  }

  /// Convert syntax information to a ``Syntax`` node. The location informations
  /// are cached in the source manager to provide `location(of:)` et al.
  ///
  /// If `foldOperators`, the operators in the node are folded using the
  /// standard operators.
  func add(
    _ syntaxInfo: PluginMessage.Syntax,
    swiftVersion: Parser.SwiftVersion?,
    languageFeatures: Parser.LanguageFeatures?,
    foldOperators: Bool
  ) -> Syntax {
    let entry = syntaxRegistry.entry(
      source: syntaxInfo.source,
      kind: syntaxInfo.kind,
      swiftVersion: swiftVersion,
      languageFeatures: languageFeatures
    )
    var node = foldOperators ? entry.folded : entry.node
    if foldOperators, knownSourceSyntax(for: node.id) != nil {
      // The same source was already added, probably from another location. Nodes
      // are told apart by their identity, so use another one if possible.
      node = entry.foldOperators()
    }

    // Copy the location info from the plugin message.
    let location = KnownSourceSyntax.Location(
      offset: syntaxInfo.location.offset,
      line: syntaxInfo.location.line,
      column: syntaxInfo.location.column,
      fileID: syntaxInfo.location.fileID,
      fileName: syntaxInfo.location.fileName
    )

    knownSourceSyntax.append(KnownSourceSyntax(node: node, location: location, source: syntaxInfo.source))

    return node
  }

  /// Get position (file name + UTF-8 offset) of `node` in the known root nodes.
  /// The root node of `node` must be one of the returned value from `add(_:)`.
  func position(
    of node: Syntax,
    at kind: PositionInSyntaxNode
  ) -> SourcePosition? {
    guard let base = knownSourceSyntax(for: node.root.id) else {
      return nil
    }
    let localPosition = node.position(at: kind)
    let positionOffset = base.location.offset
    return SourcePosition(
      fileName: base.location.fileName,
      utf8Offset: localPosition.advanced(by: positionOffset).utf8Offset
    )
  }

  /// Get ``SourceRange`` (file name + UTF-8 offset range) of `node` in the known root nodes.
  /// The root node of `node` must be one of the returned value from `add(_:)`.
  func range(
    of node: Syntax,
    from startKind: PositionInSyntaxNode = .afterLeadingTrivia,
    to endKind: PositionInSyntaxNode = .beforeTrailingTrivia
  ) -> SourceRange? {
    range(node.position(at: startKind)..<node.position(at: endKind), in: node)
  }

  /// Get ``SourceRange`` (file name + UTF-8 offset range) of `localRange` in `node`'s root node, which must be one
  /// of the returned values from `add(_:)`.
  func range(
    _ localRange: @autoclosure () -> Range<AbsolutePosition>,
    in node: some SyntaxProtocol
  ) -> SourceRange? {
    guard let base = knownSourceSyntax(for: node.root.id) else {
      return nil
    }
    let positionOffset = base.location.offset
    let localRange = localRange()
    return SourceRange(
      fileName: base.location.fileName,
      startUTF8Offset: localRange.lowerBound.advanced(by: positionOffset).utf8Offset,
      endUTF8Offset: localRange.upperBound.advanced(by: positionOffset).utf8Offset
    )
  }

  /// Get location of `node` in the known root nodes.
  /// The root node of `node` must be one of the returned value from `add(_:)`.
  func location(
    of node: Syntax,
    at kind: PositionInSyntaxNode,
    filePathMode: SourceLocationFilePathMode
  ) -> SourceLocation? {
    guard let base = knownSourceSyntax(for: node.root.id) else {
      return nil
    }
    let file: String
    switch filePathMode {
    case .fileID: file = base.location.fileID
    case .filePath: file = base.location.fileName
    #if RESILIENT_LIBRARIES
    @unknown default: fatalError()
    #endif
    }

    // Clamp the position to the tree, as `SourceLocationConverter` does.
    let localPosition = max(base.node.position, min(node.position(at: kind), base.node.endPosition))
    let localLineAndColumn = base.lineAndColumn(of: localPosition.utf8Offset)
    let localLocation = (
      line: localLineAndColumn.line,
      column: localLineAndColumn.column,
      offset: localPosition.utf8Offset
    )

    let positionOffset = base.location.offset
    // NOTE '- 1' because base.location.{line|column} are 1-based.
    let lineOffset = base.location.line - 1
    let columnOffset = localLocation.line == 1 ? (base.location.column - 1) : 0

    return SourceLocation(
      // NOTE: IUO because 'localLocation' is created by a location converter
      // which guarantees non-nil line/column.
      line: localLocation.line + lineOffset,
      column: localLocation.column + columnOffset,
      offset: localLocation.offset + positionOffset,
      file: file
    )
  }
}

fileprivate extension Syntax {
  /// Get a position in the node by ``PositionInSyntaxNode``.
  func position(at pos: PositionInSyntaxNode) -> AbsolutePosition {
    switch pos {
    case .beforeLeadingTrivia:
      return self.position
    case .afterLeadingTrivia:
      return self.positionAfterSkippingLeadingTrivia
    case .beforeTrailingTrivia:
      return self.endPositionBeforeTrailingTrivia
    case .afterTrailingTrivia:
      return self.endPosition
    #if RESILIENT_LIBRARIES
    @unknown default:
      fatalError()
    #endif
    }
  }
}

class PluginMacroExpansionContext {
  private var sourceManager: SourceManager

  /// The lexical context of the macro expansion described by this context.
  let lexicalContext: [Syntax]

  /// The macro expansion discriminator, which is used to form unique names
  /// when requested.
  ///
  /// The expansion discriminator is combined with the `uniqueNames` counters
  /// to produce unique names.
  private var expansionDiscriminator: String

  /// The static build configuration, if any, that will be used for the
  /// macro-expanded code.
  private var staticBuildConfiguration: StaticBuildConfiguration?

  /// Counter for each of the uniqued names.
  ///
  /// Used in conjunction with `expansionDiscriminator`.
  private var uniqueNames: [String: Int] = [:]

  /// The set of diagnostics that were emitted as part of expanding the
  /// macro.
  internal private(set) var diagnostics: [Diagnostic] = []

  init(
    sourceManager: SourceManager,
    lexicalContext: [Syntax],
    expansionDiscriminator: String = "",
    staticBuildConfiguration: StaticBuildConfiguration?
  ) {
    self.sourceManager = sourceManager
    self.lexicalContext = lexicalContext
    self.expansionDiscriminator = expansionDiscriminator
    self.staticBuildConfiguration = staticBuildConfiguration
  }
}

extension PluginMacroExpansionContext: MacroExpansionContext {
  /// Generate a unique name for use in the macro.
  public func makeUniqueName(_ providedName: String) -> TokenSyntax {
    // If provided with an empty name, substitute in something.
    let name = providedName.isEmpty ? "__local" : providedName

    // Grab a unique index value for this name.
    let uniqueIndex = uniqueNames[name, default: 0]
    uniqueNames[name] = uniqueIndex + 1

    // Start with the discriminator.
    var resultString = expansionDiscriminator

    // Mangle the name
    resultString += "\(name.count)\(name)"

    // Mangle the operator for unique macro names.
    resultString += "fMu"

    // Mangle the index.
    if uniqueIndex > 0 {
      resultString += "\(uniqueIndex - 1)"
    }
    resultString += "_"

    return TokenSyntax(.identifier(resultString), presence: .present)
  }

  /// Produce a diagnostic while expanding the macro.
  public func diagnose(_ diagnostic: Diagnostic) {
    diagnostics.append(diagnostic)
  }

  public func location(
    of node: some SyntaxProtocol,
    at positionMode: PositionInSyntaxNode,
    filePathMode: SourceLocationFilePathMode
  ) -> AbstractSourceLocation? {
    guard let location = sourceManager.location(of: Syntax(node), at: positionMode, filePathMode: filePathMode) else {
      return nil
    }
    return AbstractSourceLocation(location)
  }

  public var buildConfiguration: (any BuildConfiguration)? {
    staticBuildConfiguration
  }
}
