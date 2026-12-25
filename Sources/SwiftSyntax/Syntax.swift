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

#if RESILIENT_LIBRARIES
@_implementationOnly private import _SwiftSyntaxCShims
#else
private import _SwiftSyntaxCShims
#endif

// `Syntax` is a user facing tree wrapping `RawSyntax` tree. A value is a pair
// of strong reference to the `SyntaxDataArena` and a pointer to the `SyntaxData`
// allocated in the arena.
// The arena is shared between the all node in the tree, but only in the tree.
// Whenever the tree is modified, a new arena is created and it forms a new "tree".

/// A Syntax node represents a tree of nodes with tokens at the leaves.
/// Each node has accessors for its known children, and allows efficient
/// iteration over the children through its `children` property.
public struct Syntax: SyntaxProtocol, SyntaxHashable {
  // `SyntaxDataArena` is a `ManagedBuffer`, which can't conform to `Sendable`,
  // but it is safe to share: it is only mutated while its mutex is held.
  nonisolated(unsafe) let arena: SyntaxDataArena
  let dataRef: SyntaxDataReference

  static func isKindOf(_ kind: SyntaxKind) -> Bool {
    true
  }

  /// "designated" memberwise initializer of `Syntax`.
  @_transparent  // Inline early to enable certain optimzation.
  init(arena: __shared SyntaxDataArena, dataRef: SyntaxDataReference) {
    self.arena = arena
    self.dataRef = dataRef
  }

  var data: SyntaxData {
    @_transparent unsafeAddress { dataRef.pointer }
  }

  /// The raw node of this node. If this is a node made from source text that has
  /// not been parsed yet, this parses it.
  @inline(__always)
  var raw: RawSyntax {
    if let raw = SyntaxDataArena.rawIfParsed(dataRef) {
      return raw
    }
    return arena.parseRoot()
  }

  @inline(__always)
  public var root: Self {
    return Self(arena: arena, dataRef: arena.root(of: dataRef))
  }

  @inline(__always)
  public var parent: Syntax? {
    guard let parentDataRef = data.parent else {
      return nil
    }
    return Syntax(arena: arena, dataRef: parentDataRef)
  }

  @inline(__always)
  public var hasParent: Bool {
    data.parent != nil
  }

  var absoluteInfo: AbsoluteSyntaxInfo {
    data.absoluteInfo
  }

  /// Index in parent's layout. `nil` slots are counted.
  var layoutIndexInParent: Int {
    Int(absoluteInfo.layoutIndexInParent)
  }

  public var id: SyntaxIdentifier {
    return SyntaxIdentifier(
      rootId: root.raw.id,
      indexInTree: SyntaxIdentifier.SyntaxIndexInTree(indexInTree: absoluteInfo.indexInTree)
    )
  }

  /// The position of the start of this node's leading trivia
  public var position: AbsolutePosition {
    AbsolutePosition(utf8Offset: Int(absoluteInfo.offset))
  }

  /// The position of the start of this node's content, skipping its trivia
  public var positionAfterSkippingLeadingTrivia: AbsolutePosition {
    return position + raw.leadingTriviaLength
  }

  /// The end position of this node's content, before any trailing trivia.
  public var endPositionBeforeTrailingTrivia: AbsolutePosition {
    return endPosition - raw.trailingTriviaLength
  }

  /// The end position of this node, including its trivia.
  public var endPosition: AbsolutePosition {
    position + raw.totalLength
  }

  /// Creates a ``Syntax`` for a root raw node.
  ///
  /// - Parameters:
  ///   - raw: The raw node that will be the root of the tree
  ///   - rawNodeArena: The arena in which `raw` is allocated. It is passed to
  ///     make sure the arena doesn’t get de-allocated before the ``Syntax``
  ///     has a chance to retain it.
  static func forRoot(_ raw: RawSyntax, rawNodeArena: RetainedRawSyntaxArena) -> Syntax {
    precondition(rawNodeArena == raw.arenaReference)
    if let scope = SharedArenaScope.current, let shared = SyntaxDataArena.shared(in: scope, for: raw) {
      return Self(arena: shared.arena, dataRef: shared.root)
    }
    let arena = SyntaxDataArena.make(raw: raw, rawNodeArena: rawNodeArena)
    return Self(arena: arena, dataRef: arena.root)
  }

  static func forRoot(_ raw: RawSyntax, rawNodeArena: RawSyntaxArena) -> Syntax {
    return forRoot(raw, rawNodeArena: RetainedRawSyntaxArena(rawNodeArena))
  }

  /// Creates a ``Syntax`` for the root of the tree that parsing `unparsed` gives,
  /// which is only parsed once anything but its text is needed.
  @_spi(RawSyntax)
  public init(unparsed: UnparsedSyntax) {
    let arena = SyntaxDataArena.make(unparsed: unparsed)
    self.init(arena: arena, dataRef: arena.root)
  }

  /// If this node is the root of a tree made with ``init(unparsed:)``, the source
  /// text it was made from, whether or not it has been parsed in the meantime.
  @_spi(RawSyntax)
  public var unparsedSourceText: [UInt8]? {
    return unparsed?.sourceText
  }

  /// If this node is the root of a tree made with ``init(unparsed:)``, what it was
  /// made from.
  var unparsed: UnparsedSyntax? {
    guard let unparsed = arena.unparsed, dataRef.pointer == arena.root.pointer else {
      return nil
    }
    return unparsed
  }

  /// References to the children data.
  ///
  /// - Note: The buffer is managed by the arena, and thus only valid while the arena is alive.
  var layoutBuffer: SyntaxDataReferenceBuffer {
    self.arena.layout(for: self.dataRef)
  }

  /// Returns the child node at the provided index in this node's layout.
  /// - Note: This function traps if the node is a token, or the index is out of the bounds of the layout.
  ///
  /// - Parameter index: The index to create and cache.
  /// - Returns: The child's node at the provided index.
  func child(at index: Int) -> Syntax? {
    let layoutBuffer = self.layoutBuffer
    guard let dataRef = layoutBuffer[index] else {
      return nil
    }
    return Self(arena: self.arena, dataRef: dataRef)
  }

  /// Creates a copy of `self` and recursively creates ``Syntax`` nodes up to
  /// the root.
  ///
  /// - Parameters:
  ///   - newRaw: The node that should replace `self`
  ///   - rawNodeArena: The arena in which `newRaw` resides
  ///   - rawAllocationArena: The arena in which  new nodes should be allocated
  /// - Returns: A syntax tree with all parents where this node has been
  ///            replaced by `newRaw`
  func replacingSelf(
    _ newRaw: RawSyntax,
    rawNodeArena: RetainedRawSyntaxArena,
    rawAllocationArena: RawSyntaxArena
  ) -> Syntax {
    precondition(newRaw.arenaReference == rawNodeArena)
    // If we have a parent already, then ask our current parent to copy itself
    // recursively up to the root.
    if let parent {
      let newParent = parent.replacingChild(
        at: layoutIndexInParent,
        with: newRaw,
        rawNodeArena: rawNodeArena,
        rawAllocationArena: rawAllocationArena
      )
      return newParent.child(at: layoutIndexInParent)!
    } else {
      // Otherwise, we're already the root, so return the new root data.
      return .forRoot(newRaw, rawNodeArena: rawNodeArena)
    }
  }

  /// Creates a copy of `self` with the child at the provided index replaced
  /// with a new ``Syntax`` containing the raw syntax provided.
  ///
  /// - Parameters:
  ///   - index: The index pointing to where in the raw layout to place this
  ///            child.
  ///   - newChild: The raw syntax for the new child to replace.
  ///   - rawNodeArena: The arena in which `newChild` resides.
  ///   - rawAllocationArena: The arena in which the new node will be allocated.
  /// - Returns: The new root node created by this operation, and the new child
  ///            syntax data.
  /// - SeeAlso: replacingSelf(_:)
  func replacingChild(
    at index: Int,
    with newChild: RawSyntax?,
    rawNodeArena: RetainedRawSyntaxArena?,
    rawAllocationArena: RawSyntaxArena
  ) -> Syntax {
    precondition(newChild == nil || (rawNodeArena != nil && newChild!.arenaReference == rawNodeArena!))
    // After newRaw has been allocated in `allocationArena`, `rawNodeArena` will
    // be a child arena of `allocationArena` and thus, `allocationArena` will
    // keep `newChild` alive.
    let newRaw = withExtendedLifetime(rawNodeArena) {
      raw.layoutView!.replacingChild(at: index, with: newChild, arena: rawAllocationArena)
    }
    return replacingSelf(
      newRaw,
      rawNodeArena: RetainedRawSyntaxArena(rawAllocationArena),
      rawAllocationArena: rawAllocationArena
    )
  }

  /// Same as `replacingChild(at:with:rawNodeArena:rawAllocationArena:)` but takes a `__RawSyntaxArena` instead of a `RetainedRawSyntaxArena`.
  func replacingChild(
    at index: Int,
    with newChild: RawSyntax?,
    rawNodeArena: RawSyntaxArena?,
    rawAllocationArena: RawSyntaxArena
  ) -> Syntax {
    return self.replacingChild(
      at: index,
      with: newChild,
      rawNodeArena: rawNodeArena.map(RetainedRawSyntaxArena.init),
      rawAllocationArena: rawAllocationArena
    )
  }

  /// Identical to `replacingChild(at: Int, with: RawSyntax?, rawAllocationArena: RawSyntaxArena)`
  /// that ensures that the arena of`newChild` doesn’t get de-allocated before
  /// `newChild` has been addded to the result.
  func replacingChild(at index: Int, with newChild: Syntax?, rawAllocationArena: RawSyntaxArena) -> Syntax {
    return withExtendedLifetime(newChild) {
      return replacingChild(
        at: index,
        with: newChild?.raw,
        rawNodeArena: newChild?.raw.arenaReference.retained,
        rawAllocationArena: rawAllocationArena
      )
    }
  }

  func withLeadingTrivia(_ leadingTrivia: Trivia, rawAllocationArena: RawSyntaxArena) -> Syntax {
    if let raw = raw.withLeadingTrivia(leadingTrivia, arena: rawAllocationArena) {
      return replacingSelf(
        raw,
        rawNodeArena: RetainedRawSyntaxArena(rawAllocationArena),
        rawAllocationArena: rawAllocationArena
      )
    } else {
      return self
    }
  }

  func withTrailingTrivia(_ trailingTrivia: Trivia, rawAllocationArena: RawSyntaxArena) -> Syntax {
    if let raw = raw.withTrailingTrivia(trailingTrivia, arena: rawAllocationArena) {
      return replacingSelf(
        raw,
        rawNodeArena: RetainedRawSyntaxArena(rawAllocationArena),
        rawAllocationArena: rawAllocationArena
      )
    } else {
      return self
    }
  }

  func withPresence(_ presence: SourcePresence, rawAllocationArena: RawSyntaxArena) -> Syntax {
    if let raw = raw.tokenView?.withPresence(presence, arena: rawAllocationArena) {
      return replacingSelf(
        raw,
        rawNodeArena: RetainedRawSyntaxArena(rawAllocationArena),
        rawAllocationArena: rawAllocationArena
      )
    } else {
      return self
    }
  }

  func ancestorOrSelf<T>(mapping map: (Syntax) -> T?) -> T? {
    var dataRef = self.dataRef
    while true {
      if let mapped = map(Syntax(arena: self.arena, dataRef: dataRef)) {
        return mapped
      }
      guard let parent = dataRef.pointee.parent else {
        return nil
      }
      dataRef = parent
    }
  }

  /// Needed for the conformance to ``SyntaxProtocol``. Just returns `self`.
  public var _syntaxNode: Syntax {
    return self
  }

  @_spi(RawSyntax)
  public init(raw: RawSyntax, rawNodeArena: __shared RetainedRawSyntaxArena) {
    self = .forRoot(raw, rawNodeArena: rawNodeArena)
  }

  @_spi(RawSyntax)
  public init(raw: RawSyntax, rawNodeArena: __shared RawSyntaxArena) {
    self = .forRoot(raw, rawNodeArena: RetainedRawSyntaxArena(rawNodeArena))
  }

  /// Create a ``Syntax`` node from a specialized syntax node.
  // Inline always so the optimizer can optimize this to a member access on `syntax` without having to go through
  // generics.
  @_transparent
  public init(_ syntax: __shared some SyntaxProtocol) {
    self = syntax._syntaxNode
  }

  /// Creates a new ``Syntax`` node from any node that conforms to ``SyntaxProtocol``.
  public init(fromProtocol syntax: __shared SyntaxProtocol) {
    self = syntax._syntaxNode
  }

  /// Same as ``init(fromProtocol:)`` but returns `nil` if `syntax` is `nil`.
  public init?(fromProtocol syntax: __shared SyntaxProtocol?) {
    guard let syntax = syntax else { return nil }
    self = syntax._syntaxNode
  }

  /// Syntax nodes always conform to SyntaxProtocol. This API is just added
  /// for consistency.
  /// Note that this will incur an existential conversion.
  @available(*, deprecated, message: "Expression always evaluates to true")
  public func isProtocol(_: SyntaxProtocol.Protocol) -> Bool {
    return true
  }

  /// Return the non-type erased version of this syntax node.
  ///
  ///  - Note: This will incur an existential conversion. Hence,
  ///    it's unavailable in Embedded; use `.as(...)` or `.is(...)`
  ///    with a specific syntax type instead.
  @_unavailableInEmbedded
  public func asProtocol(_: SyntaxProtocol.Protocol) -> SyntaxProtocol {
    #if !hasFeature(Embedded)
    return self.raw.kind.syntaxNodeType.init(self)!
    #endif
  }

  /// Add the hash value of this node’s ID to `hasher`.
  public func hash(into hasher: inout Hasher) {
    return id.hash(into: &hasher)
  }

  /// Returns `true` if `rhs` and `lhs` have the same ID.
  ///
  /// Note `lhs` and `rhs` might have the same contents even if their IDs are
  /// different. See documentation on ``SyntaxIdentifier``.
  public static func == (lhs: Syntax, rhs: Syntax) -> Bool {
    return lhs.id == rhs.id
  }
}

extension Syntax: Identifiable {
  /// ``SyntaxIdentifier`` uniquely identifies a node.
  public typealias ID = SyntaxIdentifier
}

extension Syntax {
  /// Retrieve the syntax text as an array of bytes that models the input
  /// source even in the presence of invalid UTF-8.
  public var syntaxTextBytes: [UInt8] {
    return unparsedSourceText ?? raw.syntaxTextBytes
  }

  /// ``unparsedSourceText`` as a string, unless it contains invalid UTF-8, which
  /// is repaired one token at a time.
  var unparsedDescription: String? {
    guard let text = unparsedSourceText else {
      return nil
    }
    let description = String(decoding: text, as: UTF8.self)
    return description.utf8.count == text.count ? description : nil
  }
}

/// Source text together with the way to parse it, to make a ``Syntax`` node that
/// is parsed on demand.
///
/// Much of the syntax that a macro builds with string interpolations is only ever
/// interpolated into other syntax or printed as the result of the expansion, for
/// which its text is enough.
@_spi(RawSyntax)
public final class UnparsedSyntax: Sendable {
  let sourceText: [UInt8]
  /// Identifies the type as which `sourceText` is parsed.
  let type: ObjectIdentifier
  let parse: @Sendable ([UInt8]) -> Syntax

  /// - Parameters:
  ///   - sourceText: The source text.
  ///     It must not end with trivia.
  ///   - type: The type as which `sourceText` is parsed.
  ///   - parse: Parses `sourceText` and returns the root of the tree. The text of
  ///     this tree has to be exactly `sourceText`.
  public init(sourceText: [UInt8], type: any SyntaxProtocol.Type, parse: @escaping @Sendable ([UInt8]) -> Syntax) {
    self.sourceText = sourceText
    self.type = ObjectIdentifier(type)
    self.parse = parse
  }

  /// Whether `sourceText` certainly doesn't start with trivia. (It never ends with
  /// trivia.)
  var startsWithToken: Bool {
    guard let first = sourceText.first else {
      return true
    }
    switch first {
    case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
      UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "_"), UInt8(ascii: "."), UInt8(ascii: "@"),
      UInt8(ascii: "#"), UInt8(ascii: "\""), UInt8(ascii: "("), UInt8(ascii: "["), UInt8(ascii: "{"),
      UInt8(ascii: "$"), UInt8(ascii: "`"), UInt8(ascii: "&"), UInt8(ascii: "-"), UInt8(ascii: "!"):
      return true
    default:
      return false
    }
  }
}

typealias SyntaxDataReference = ArenaAllocatedPointer<SyntaxData>
typealias SyntaxDataReferenceBuffer = ArenaAllocatedBufferPointer<SyntaxDataReference?>

/// Node data for a `Syntax`, allocated and managed by `SyntaxDataArena`.
///
/// - Note: This type must be trivial as it is allocated by ‘BumpPtrAllocator’.
struct SyntaxData: Sendable {
  /// Underlying node of the `Syntax` node. `nil` only for the root of a tree that
  /// has not been parsed yet.
  ///
  /// - Important: This is the first field, which `SyntaxDataArena` accesses as an
  ///   `AtomicPointer` where the node can be the root.
  fileprivate let parsedRaw: RawSyntax?

  /// - Precondition: This is not the data of a root node, which may not have been
  ///   parsed. Use `Syntax.raw` for that.
  var raw: RawSyntax {
    parsedRaw!
  }

  /// Reference to the parent data. Or `nil` if this is the root.
  let parent: SyntaxDataReference?
  /// Index and position info in the tree.
  let absoluteInfo: AbsoluteSyntaxInfo
  /// Length of the children layout.
  /// This is a cached information, equals to `raw.layoutView?.logicalChildCount ?? 0`,
  /// or `unknownChildCount` for the root of a tree made from unparsed source text.
  /// This 4 bytes fits nicely after the 12 bytes `absoluteInfo`.
  let childCount: UInt32

  static let unknownChildCount = UInt32.max

  // If the childCount > 0, a pointer to the layout buffer (`UnsafePointer<SyntaxDataReference?>?`) is tail allocated.
}

/// `SyntaxDataArena` manages the entire data of a `Syntax` tree.
///
/// The data of the root node is allocated with the arena object itself, and the
/// data of the other nodes in slabs, once they are first visited. So a tree whose
/// children are never visited, like a token or a node made only to become the
/// child of another, takes one allocation.
///
/// The trees whose roots are built in the arena of a
/// ``RawSyntaxArena/withSharedArena(_:)`` scope share one `SyntaxDataArena`
/// instead, which holds the data of all their nodes in its slabs, so that such
/// a tree takes none.
final class SyntaxDataArena: ManagedBuffer<SyntaxDataArena.Header, UInt> {
  struct Header {
    /// Mutex for locking the data when populating layout buffers.
    ///
    /// - Note: `UnsafeMutableRawPointer` + casting accessor is a workaround to silence the warning 'cannot bypass resilience'.
    let mutex: UnsafeMutableRawPointer?

    /// Allocator for the data of the nodes other than the root. Mutated only
    /// while `mutex` is held.
    var allocator: BumpPtrAllocatorStorage

    /// Retaining reference to the arena of the _root_ ``RawSyntax``. `nil` while
    /// the tree has not been parsed. Mutated only while `mutex` is held.
    var rawArena: RetainedRawSyntaxArena?

    /// What the tree is parsed from, if it is parsed on demand.
    let unparsed: UnparsedSyntax?

    /// Whether this holds the data of the trees built in a scope rather than
    /// of one tree, whose root is then allocated with the arena.
    let isShared: Bool
  }

  /// The header, read in place. Reading the `header` property checks at run
  /// time that nothing is modifying it, on every access to a node.
  ///
  /// The constants in it never change. The other fields are only read or
  /// written while `mutex` is held, or before the arena is shared.
  @inline(__always)
  private var headerPointer: UnsafeMutablePointer<Header> {
    return withUnsafeMutablePointerToHeader { $0 }
  }

  /// The root of the tree that `dataRef` is in.
  @inline(__always)
  func root(of dataRef: SyntaxDataReference) -> SyntaxDataReference {
    if _fastPath(!headerPointer.pointee.isShared) {
      return root
    }
    var dataRef = dataRef
    while let parent = dataRef.pointee.parent {
      dataRef = parent
    }
    return dataRef
  }

  /// Root node, of an arena that isn't shared.
  var root: SyntaxDataReference {
    return withUnsafeMutablePointerToElements { elements in
      SyntaxDataReference(UnsafePointer(UnsafeMutableRawPointer(elements).assumingMemoryBound(to: SyntaxData.self)))
    }
  }

  private func mutex() -> PlatformMutex { PlatformMutex(opaque: headerPointer.pointee.mutex) }

  static func make(raw: RawSyntax, rawNodeArena: RetainedRawSyntaxArena) -> SyntaxDataArena {
    precondition(rawNodeArena == raw.arenaReference)

    let rootSize = Self.dataSize(childCount: raw.layoutView.map { Int($0.logicalChildCount) } ?? 0)
    let wordSize = MemoryLayout<UInt>.stride
    let buffer = Self.create(minimumCapacity: (rootSize + wordSize - 1) / wordSize) { _ in
      Header(
        mutex: PlatformMutex.create().opaque,
        allocator: BumpPtrAllocatorStorage(initialSlabSize: Self.slabSize(for: raw)),
        rawArena: rawNodeArena,
        unparsed: nil,
        isShared: false
      )
    }
    let arena = unsafeDowncast(buffer, to: SyntaxDataArena.self)
    arena.withUnsafeMutablePointerToElements { elements in
      Self.initializeData(
        at: UnsafeMutableRawPointer(elements),
        raw: raw,
        childCount: raw.layoutView?.logicalChildCount ?? 0,
        parent: nil,
        absoluteInfo: .forRoot
      )
    }
    return arena
  }

  /// How much the trees of a scope allocate in a shared arena before the next
  /// tree starts a new one, so that a node that outlives the scope keeps a
  /// bounded amount of other trees' data alive with it.
  private static var sharedByteLimit: Int { 1 << 20 }

  /// If `raw` is in the arena that the nodes of `scope` are built in, the data
  /// of a new tree with `raw` as its root, in the arena the trees of the scope
  /// share.
  static func shared(
    in scope: Unmanaged<SharedArenaScope>,
    for raw: RawSyntax
  ) -> (arena: SyntaxDataArena, root: SyntaxDataReference)? {
    return scope._withUnsafeGuaranteedRef { scope in
      guard scope.isBuilding(in: raw.arenaReference) else {
        return nil
      }
      if let arena = scope.dataArena, let root = arena.makeRoot(raw) {
        return (arena, root)
      }
      let arena = makeShared(rawNodeArena: raw.arenaReference.retained)
      scope.dataArena = arena
      return (arena, arena.makeRoot(raw)!)
    }
  }

  private static func makeShared(rawNodeArena: RetainedRawSyntaxArena) -> SyntaxDataArena {
    let buffer = Self.create(minimumCapacity: 0) { _ in
      Header(
        mutex: PlatformMutex.create().opaque,
        allocator: BumpPtrAllocatorStorage(initialSlabSize: 4096),
        rawArena: rawNodeArena,
        unparsed: nil,
        isShared: true
      )
    }
    return unsafeDowncast(buffer, to: SyntaxDataArena.self)
  }

  /// Allocates the data of the root of another tree in this shared arena,
  /// unless enough was allocated in it to start a new one.
  private func makeRoot(_ raw: RawSyntax) -> SyntaxDataReference? {
    let childCount = raw.layoutView?.logicalChildCount ?? 0
    // Other threads may be visiting the trees in this arena.
    mutex().lock()
    defer { mutex().unlock() }
    return withUnsafeMutablePointerToHeader { header -> SyntaxDataReference? in
      guard header.pointee.allocator._totalBytesAllocated < Self.sharedByteLimit else {
        return nil
      }
      let allocated = header.pointee.allocator.allocate(
        byteCount: Self.dataSize(childCount: Int(childCount)),
        alignment: MemoryLayout<SyntaxData>.alignment
      ).baseAddress!
      return Self.initializeData(at: allocated, raw: raw, childCount: childCount, parent: nil, absoluteInfo: .forRoot)
    }
  }

  /// An arena whose root is only parsed by `parseRoot()`.
  static func make(unparsed: UnparsedSyntax) -> SyntaxDataArena {
    let rootSize = Self.dataSize(childCount: Int(truncatingIfNeeded: SyntaxData.unknownChildCount))
    let wordSize = MemoryLayout<UInt>.stride
    let buffer = Self.create(minimumCapacity: (rootSize + wordSize - 1) / wordSize) { _ in
      Header(
        mutex: PlatformMutex.create().opaque,
        // Replaced once the size of the tree is known.
        allocator: BumpPtrAllocatorStorage(initialSlabSize: MemoryLayout<SyntaxData>.stride),
        rawArena: nil,
        unparsed: unparsed,
        isShared: false
      )
    }
    let arena = unsafeDowncast(buffer, to: SyntaxDataArena.self)
    arena.withUnsafeMutablePointerToElements { elements in
      Self.initializeData(
        at: UnsafeMutableRawPointer(elements),
        raw: nil,
        childCount: SyntaxData.unknownChildCount,
        parent: nil,
        absoluteInfo: .forRoot
      )
    }
    return arena
  }

  var unparsed: UnparsedSyntax? {
    headerPointer.pointee.unparsed
  }

  /// The raw node of the given node, or `nil` if it is the root of a tree that has
  /// not been parsed yet.
  @inline(__always)
  static func rawIfParsed(_ dataRef: SyntaxDataReference) -> RawSyntax? {
    // Another thread may be parsing the tree, so this has to be an atomic load.
    let raw = swiftsyntax_atomic_pointer_get(
      UnsafeRawPointer(dataRef.pointer).assumingMemoryBound(to: AtomicPointer.self)
    )
    return raw.map { RawSyntax(pointer: ArenaAllocatedPointer($0.assumingMemoryBound(to: RawSyntaxData.self))) }
  }

  /// Parses the source text this tree is made from, unless that already happened,
  /// and returns the root's raw node.
  @inline(never)
  func parseRoot() -> RawSyntax {
    mutex().lock()
    defer { mutex().unlock() }

    // Maybe some other thread parsed it before this one acquired the lock.
    if let raw = Self.rawIfParsed(root) {
      return raw
    }
    let unparsed = headerPointer.pointee.unparsed!
    let parsed = unparsed.parse(unparsed.sourceText)
    let raw = parsed.raw
    precondition(!parsed.hasParent, "parsing has to return the root of a tree")
    assert(
      raw.syntaxTextBytes == unparsed.sourceText,
      "the parsed tree has a different text: \(raw.description)"
    )
    withUnsafeMutablePointerToHeader { header in
      // Nothing has been allocated before the root is parsed.
      header.pointee.allocator = BumpPtrAllocatorStorage(initialSlabSize: Self.slabSize(for: raw))
      header.pointee.rawArena = raw.arenaReference.retained
    }
    withUnsafeMutablePointerToElements { elements in
      swiftsyntax_atomic_pointer_set(
        UnsafeMutableRawPointer(elements).assumingMemoryBound(to: AtomicPointer.self),
        UnsafeRawPointer(raw.pointer.pointer)
      )
    }
    return raw
  }

  deinit {
    withUnsafeMutablePointerToHeader { header in
      PlatformMutex(opaque: header.pointee.mutex).destroy()
      header.pointee.allocator.deallocateAll()
    }
  }

  /// Return the childen data of the given node.
  ///
  /// The layout buffer is created and cached when it's first accessed.
  func layout(for parent: SyntaxDataReference) -> SyntaxDataReferenceBuffer {
    var childCount = Int(truncatingIfNeeded: parent.pointee.childCount)
    if parent.pointee.childCount == SyntaxData.unknownChildCount {
      let raw = Self.rawIfParsed(parent) ?? parseRoot()
      childCount = raw.layoutView.map { Int($0.logicalChildCount) } ?? 0
    }

    // Return empty buffer for the node with no children.
    guard childCount != 0 else {
      return SyntaxDataReferenceBuffer()
    }

    // The storage of the buffer address is allocated next to the SyntaxData.
    let baseAddressRef = parent.advanced(by: 1)
      .unsafeRawPointer
      .assumingMemoryBound(to: AtomicPointer.self)

    // If the buffer is already populated, return it.
    if let baseAddress = swiftsyntax_atomic_pointer_get(baseAddressRef)?.assumingMemoryBound(
      to: SyntaxDataReference?.self
    ) {
      return SyntaxDataReferenceBuffer(UnsafeBufferPointer(start: baseAddress, count: childCount))
    }

    mutex().lock()
    defer { mutex().unlock() }

    // Recheck, maybe some other thread has populated the buffer during acquiring the lock.
    if let baseAddress = swiftsyntax_atomic_pointer_get(baseAddressRef)?.assumingMemoryBound(
      to: SyntaxDataReference?.self
    ) {
      return SyntaxDataReferenceBuffer(UnsafeBufferPointer(start: baseAddress, count: childCount))
    }

    let buffer = createLayoutDataImpl(parent)
    assert(buffer.count == childCount, "childCount doesn't match with RawSyntax layout length?")
    // Remeber the base address of the created buffer.
    swiftsyntax_atomic_pointer_set(
      UnsafeMutablePointer(mutating: baseAddressRef),
      UnsafeRawPointer(buffer.baseAddress)
    )

    return SyntaxDataReferenceBuffer(buffer)
  }

  /// Create the layout buffer of the node, which has an entry per position its kind
  /// names.
  private func createLayoutDataImpl(_ parent: SyntaxDataReference) -> UnsafeBufferPointer<SyntaxDataReference?> {
    let layoutView = parent.pointee.raw.layoutView!
    return withUnsafeMutablePointerToHeader { header in
      Self.createLayoutDataImpl(parent, layoutView: layoutView, allocator: &header.pointee.allocator)
    }
  }

  private static func createLayoutDataImpl(
    _ parent: SyntaxDataReference,
    layoutView: RawSyntaxLayoutView,
    allocator: inout BumpPtrAllocatorStorage
  ) -> UnsafeBufferPointer<SyntaxDataReference?> {
    let allocated = allocator.allocate(SyntaxDataReference?.self, count: Int(layoutView.logicalChildCount))
    var ptr = allocated.baseAddress!
    var absoluteInfo = parent.pointee.absoluteInfo.advancedToFirstChild()

    @inline(__always)
    func place(_ raw: RawSyntax?) {
      if let raw {
        ptr.initialize(
          to: Self.createDataImpl(allocator: &allocator, raw: raw, parent: parent, absoluteInfo: absoluteInfo)
        )
      } else {
        ptr.initialize(to: nil)
      }
      // Every position advances the layout index, occupied or not: it is the index of
      // the slot rather than of the child.
      absoluteInfo = absoluteInfo.advancedBySibling(raw)
      ptr += 1
    }

    switch layoutView.storage {
    case .flat:
      // Every slot holds a child, so the children need neither the test for an absent
      // one nor the mapping to the positions the tree describes.
      for raw in layoutView.elements {
        ptr.initialize(
          to: Self.createDataImpl(allocator: &allocator, raw: raw, parent: parent, absoluteInfo: absoluteInfo)
        )
        absoluteInfo = absoluteInfo.advancedBySibling(raw)
        ptr += 1
      }
    case .layout, .layoutWithUnexpected:
      // Written from the two regions the node keeps: a slot before each child, the
      // child, and a slot after the last.
      let (real, unexpected) = layoutView.interleavedRegions!
      if unexpected.isEmpty {
        // Nothing follows the last child, so don't ask it for its number of nodes,
        // which would parse its children if that was deferred.
        for index in 0..<max(real.count &- 1, 0) {
          place(nil)
          place(real[index])
        }
        if let last = real.last {
          place(nil)
          if let last {
            ptr.initialize(
              to: Self.createDataImpl(allocator: &allocator, raw: last, parent: parent, absoluteInfo: absoluteInfo)
            )
          } else {
            ptr.initialize(to: nil)
          }
          ptr += 1
        }
        ptr.initialize(to: nil)
      } else {
        for index in 0..<real.count {
          place(unexpected[index])
          place(real[index])
        }
        place(unexpected[real.count])
      }
    case .deferred:
      preconditionFailure("the layout of a node never has deferred storage")
    }
    return UnsafeBufferPointer(allocated)
  }

  /// Calculate the recommended slab size of `BumpPtrAllocator`.
  ///
  /// Estimate the total allocation size assuming the client visits every node in
  /// the tree. Return the estimated size, or 4096 if it's larger than 4096.
  ///
  /// Each node consumes `SyntaxData` size at least. Non-empty layout node tail
  /// allocates a pointer storage for the base address of the layout buffer.
  ///
  /// For layout buffers, each child element consumes a `SyntaxDataReference` in
  /// the parent's layout. But non-collection layout nodes, the layout is usually
  /// sparse, so we can't calculate the exact memory size until we see the RawSyntax.
  /// That being said, `SytnaxData` + 4 pointer size looks like an enough estimation.
  private static func slabSize(for raw: RawSyntax) -> Int {
    let dataSize = MemoryLayout<SyntaxData>.stride
    let pointerSize = MemoryLayout<UnsafeRawPointer>.stride

    let nodeCount = Int(raw.estimatedTotalNodes)
    assert(nodeCount != 0, "The tree needs to contain at least the root node")
    // The root's data is allocated with the arena.
    let totalSize = (dataSize + pointerSize * 4) * (nodeCount &- 1)
    // Power of 2 might look nicer, but 'BumpPtrAllocator' doesn't require that.
    return min(max(totalSize, dataSize), 4096)
  }

  /// The size of the data of a node with `childCount` children.
  private static func dataSize(childCount: Int) -> Int {
    var totalSize = MemoryLayout<SyntaxData>.stride
    if childCount != 0 {
      // Tail allocate the storage for the pointer to the lazily allocated layout data.
      totalSize &+= MemoryLayout<AtomicPointer>.size
    }
    return totalSize
  }

  /// Allocate and initialize `SyntaxData` with the trailing pointer storage for the references to the children.
  private static func createDataImpl(
    allocator: inout BumpPtrAllocatorStorage,
    raw: RawSyntax,
    parent: SyntaxDataReference?,
    absoluteInfo: AbsoluteSyntaxInfo
  ) -> SyntaxDataReference {
    let childCount = raw.layoutView.map { Int($0.logicalChildCount) } ?? 0

    // Allocate 'SyntaxData' + storage for the reference to the children data.
    // NOTE: If you change the memory layout, revisit 'slabSize(for:)' too.
    let totalSize = dataSize(childCount: childCount)
    let alignment = MemoryLayout<SyntaxData>.alignment
    let allocated = allocator.allocate(byteCount: totalSize, alignment: alignment).baseAddress!
    return initializeData(
      at: allocated,
      raw: raw,
      childCount: UInt32(truncatingIfNeeded: childCount),
      parent: parent,
      absoluteInfo: absoluteInfo
    )
  }

  /// Initialize `SyntaxData` with the trailing pointer storage for the references
  /// to the children at `allocated`, which has room for `dataSize(childCount:)`.
  private static func initializeData(
    at allocated: UnsafeMutableRawPointer,
    raw: RawSyntax?,
    childCount: UInt32,
    parent: SyntaxDataReference?,
    absoluteInfo: AbsoluteSyntaxInfo
  ) -> SyntaxDataReference {
    // Initialize the data.
    let dataRef = allocated.bindMemory(to: SyntaxData.self, capacity: 1)
    dataRef.initialize(
      to: SyntaxData(
        parsedRaw: raw,
        parent: parent,
        absoluteInfo: absoluteInfo,
        childCount: childCount
      )
    )

    if childCount != 0 {
      // Initialize the tail allocated storage with 'nil'.
      let layoutBufferBaseAddressRef =
        allocated
        .advanced(by: MemoryLayout<SyntaxData>.stride)
        .bindMemory(to: AtomicPointer.self, capacity: 1)
      swiftsyntax_atomic_pointer_set(layoutBufferBaseAddressRef, nil)
    }

    return SyntaxDataReference(UnsafePointer(dataRef))
  }
}

/// ``SyntaxNode`` used to be a pervasive type name in SwiftSyntax that has been
/// replaced by the ``Syntax`` type.
@available(*, unavailable, message: "use 'Syntax' instead")
public struct SyntaxNode {}

/// See `SyntaxMemoryLayout`.
let SyntaxMemoryLayouts: [String: SyntaxMemoryLayout.Value] = [
  "Syntax": .init(Syntax.self),
  "SyntaxData": .init(SyntaxData.self),
  "AbsoluteSyntaxInfo": .init(AbsoluteSyntaxInfo.self),
  "SyntaxDataReference?": .init(SyntaxDataReference?.self),
  "AtomicPointer": .init(AtomicPointer.self),
]
