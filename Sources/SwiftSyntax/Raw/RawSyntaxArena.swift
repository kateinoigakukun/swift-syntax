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

/// A syntax arena owns the memory for all syntax nodes within it.
///
/// The following is only relevant if you are accessing the raw syntax tree using
/// `RawSyntax` nodes. When working with syntax trees using SwiftSyntax’s API,
/// the usage of a ``RawSyntaxArena`` is transparent.
///
/// Contrary to Swift’s usual memory model, syntax node's are not individually
/// reference-counted. Instead, they live in an arena. That arena allocates a
/// chunk of memory at a time, which it can then use to store syntax nodes in.
/// This way, only a single memory allocation needs to be performed for multiple
/// syntax nodes and since memory allocations have a non-trivial cost, this
/// significantly speeds up parsing.
///
/// As a consequence, syntax nodes cannot be freed individually but the memory
/// will get freed once the owning ``RawSyntaxArena`` gets freed. Thus, it needs to
/// be manually ensured that the ``RawSyntaxArena`` is not deallocated while any
/// of its nodes are being accessed. The `SyntaxData` type ensures this as
/// follows:
/// - The root node has a strong reference to its ``RawSyntaxArena``
/// - Each node retains its parent `SyntaxData`, thus keeping it alive.
/// - If any node is allocated within a different ``RawSyntaxArena``,  that arena
///   is added to the root's `childRefs` property and thus kept a live as long
///   as the parent tree is alive.
///
/// As an added benefit of the ``RawSyntaxArena``, `RawSyntax` nodes don’t need to
/// be reference-counted, further improving the performance of ``SwiftSyntax``
/// when worked with at that level.
@_spi(RawSyntax)
public class RawSyntaxArena {
  /// Bump-pointer allocator for all "intern" methods, stored inline rather
  /// than as a ``BumpPtrAllocator`` object to save an allocation per arena.
  // `@exclusivity(unchecked)`: an arena is used by one thread at a time.
  @exclusivity(unchecked)
  private final var allocator: BumpPtrAllocatorStorage

  /// If the syntax tree that’s allocated in this arena references nodes from
  /// other arenas, `childRefs` contains references to the arenas. Child arenas
  /// are retained in `addChild()` and are released in `deinit`.
  // `@exclusivity(unchecked)`: an arena is used by one thread at a time, and
  // the dynamic checks are a large part of the cost of building small trees.
  //
  // Most arenas have at most two children, so the first two are kept inline.
  // A node made from nodes of its own, like one a macro builds, has a few more,
  // one per child: those are kept inline too and searched linearly. Only what
  // doesn't fit there goes in a set, which then doesn't need storage, hashing or
  // growing for any but an unusually wide node.
  @exclusivity(unchecked)
  private var firstChildRef: RawSyntaxArenaRef?
  @exclusivity(unchecked)
  private var secondChildRef: RawSyntaxArenaRef?
  /// The children after the second, in the first `fewChildRefsCount` elements.
  @exclusivity(unchecked)
  private var fewChildRefs: FewChildRefs
  @exclusivity(unchecked)
  private var fewChildRefsCount: Int
  @exclusivity(unchecked)
  private var childRefs: Set<RawSyntaxArenaRef>
  /// The arena most recently added to `childRefs`. The children of a node
  /// usually come from the same few arenas, so checking it first avoids most
  /// lookups in `childRefs`.
  @exclusivity(unchecked)
  private var lastChildRef: RawSyntaxArenaRef?

  /// For an arena that the nodes built in a scope share, see
  /// ``withSharedArena(_:)``, whether it has been added to another arena as a
  /// child, after which nothing is built in it anymore. `nil` for other arenas.
  ///
  /// Unlike `_hasParent` it exists in all builds, and may be set by a thread
  /// other than the one that builds in the arena.
  fileprivate let sharedArenaHasParent: UnsafeMutablePointer<AtomicBool>?

  #if DEBUG || SWIFTSYNTAX_ENABLE_ASSERTIONS
  /// Whether or not this arena has been added to other arenas as a child.
  /// Used to make sure we don’t introduce retain cycles between arenas.
  ///
  /// - Important: This is only intended to be used for assertions to catch
  ///   retain cycles in syntax arenas.
  /// - Note: `UnsafeMutableRawPointer` + casting accessor is a workaround to silence the warning 'cannot bypass resilience'.
  private let _hasParent: UnsafeMutableRawPointer
  fileprivate func hasParent() -> UnsafeMutablePointer<AtomicBool> {
    _hasParent.assumingMemoryBound(to: AtomicBool.self)
  }
  #endif

  /// Construct a new ``RawSyntaxArena`` in which syntax nodes can be allocated.
  public convenience init() {
    self.init(slabSize: 128)
  }

  fileprivate init(slabSize: Int, isShared: Bool = false) {
    self.allocator = BumpPtrAllocatorStorage(initialSlabSize: slabSize)
    self.sharedArenaHasParent = isShared ? swiftsyntax_atomic_bool_create(false) : nil
    self.firstChildRef = nil
    self.secondChildRef = nil
    self.fewChildRefs = (nil, nil, nil, nil, nil, nil, nil, nil)
    self.fewChildRefsCount = 0
    self.childRefs = []
    self.lastChildRef = nil
    #if DEBUG || SWIFTSYNTAX_ENABLE_ASSERTIONS
    self._hasParent = UnsafeMutableRawPointer(swiftsyntax_atomic_bool_create(false))
    #endif
  }

  deinit {
    allocator.deallocateAll()
    forEachChildRef { $0.release() }
    if let sharedArenaHasParent {
      swiftsyntax_atomic_bool_destroy(sharedArenaHasParent)
    }
    #if DEBUG || SWIFTSYNTAX_ENABLE_ASSERTIONS
    swiftsyntax_atomic_bool_destroy(self.hasParent())
    #endif
  }

  /// Allocates a buffer of ``RawTriviaPiece`` with the given count, then returns
  /// the uninitialized memory range as a `UnsafeMutableBufferPointer<RawTriviaPiece>`.
  func allocateRawTriviaPieceBuffer(
    count: Int
  ) -> UnsafeMutableBufferPointer<RawTriviaPiece> {
    return allocator.allocate(RawTriviaPiece.self, count: count)
  }

  /// Allocates a buffer of `UInt8` with the given count, then returns the
  /// uninitialized memory range as a `UnsafeMutableBufferPointer<UInt8>`.
  func allocateTextBuffer(count: Int) -> UnsafeMutableBufferPointer<UInt8> {
    return allocator.allocate(UInt8.self, count: count)
  }

  /// Copies the contents of a ``SyntaxText`` to the memory this arena manages,
  /// and return the ``SyntaxText`` in the destination.
  public func intern(_ value: SyntaxText) -> SyntaxText {
    // Return the passed-in value if it's already managed by this arena. A
    // shared arena has too many slabs to look for it: copying is cheaper.
    if sharedArenaHasParent == nil, self.contains(text: value) {
      return value
    }

    let allocated = allocateTextBuffer(count: value.count)
    _ = allocated.initialize(from: value)
    return SyntaxText(baseAddress: allocated.baseAddress, count: allocated.count)
  }

  /// Copies a UTF8 sequence of `String` to the memory this arena manages, and
  /// returns the copied string as a ``SyntaxText``
  public func intern(_ value: String) -> SyntaxText {
    if value.isEmpty { return SyntaxText() }
    var value = value
    return value.withUTF8 { utf8 in
      let allocated = allocateTextBuffer(count: utf8.count)
      _ = allocated.initialize(from: utf8)
      return SyntaxText(baseAddress: allocated.baseAddress, count: utf8.count)
    }
  }

  /// Allocates `byteCount` bytes for one node, aligned for a node's header and
  /// for anything its tail can hold, and returns the uninitialized memory.
  ///
  /// A node is a header followed by a tail whose shape and size depend on which
  /// of the three kinds of node it is, so its size is not a type's size.
  func allocateNode(byteCount: Int) -> UnsafeMutableRawPointer {
    return allocator.allocate(byteCount: byteCount, alignment: Self.nodeAlignment).baseAddress!
  }

  /// The alignment of every node, and so the most that a node's header or the
  /// fields in its tail may ask for.
  @inline(__always)
  static var nodeAlignment: Int { 8 }

  /// Adds an ``RawSyntaxArena`` to this arena as a "child". Do nothing if `arenaRef`
  /// refers `self`.
  ///
  /// When an arena added to another arena, it's owned and is never released
  /// until the parent arena is deinitialized. This can be used when the syntax
  /// tree managed by this arena want to hold a subtree owned by other arena.
  /// See also `RawSyntax.layout()`.
  func addChild(_ otherRef: RawSyntaxArenaRef) {
    if RawSyntaxArenaRef(self) == otherRef { return }

    #if DEBUG || SWIFTSYNTAX_ENABLE_ASSERTIONS
    precondition(
      !swiftsyntax_atomic_bool_get(self.hasParent()),
      "an arena can't have a new child once it's owned by other arenas"
    )
    #endif

    if lastChildRef == otherRef { return }
    lastChildRef = otherRef
    let inserted: Bool
    if firstChildRef == nil {
      firstChildRef = otherRef
      inserted = true
    } else if firstChildRef == otherRef {
      inserted = false
    } else if secondChildRef == nil {
      secondChildRef = otherRef
      inserted = true
    } else if secondChildRef == otherRef {
      inserted = false
    } else {
      inserted = insertAfterSecondChild(otherRef)
    }
    if inserted {
      otherRef.retain()
      otherRef.noteAddedAsChild()
      #if DEBUG || SWIFTSYNTAX_ENABLE_ASSERTIONS
      otherRef.setHasParent(true)
      #endif
    }
  }

  /// As many children after the second as are kept without a set.
  private typealias FewChildRefs = (
    RawSyntaxArenaRef?, RawSyntaxArenaRef?, RawSyntaxArenaRef?, RawSyntaxArenaRef?,
    RawSyntaxArenaRef?, RawSyntaxArenaRef?, RawSyntaxArenaRef?, RawSyntaxArenaRef?
  )

  @inline(__always)
  private static var fewChildRefsCapacity: Int { 8 }

  /// Calls `body` with the elements of `fewChildRefs`.
  @inline(__always)
  private func withFewChildRefs<T>(_ body: (UnsafeMutablePointer<RawSyntaxArenaRef?>) -> T) -> T {
    return withUnsafeMutablePointer(to: &fewChildRefs) { tuple in
      // A tuple of elements of one type is laid out like an array of them.
      tuple.withMemoryRebound(to: RawSyntaxArenaRef?.self, capacity: Self.fewChildRefsCapacity, body)
    }
  }

  /// Adds a child that is neither the first nor the second. Returns whether it
  /// wasn't a child yet.
  private func insertAfterSecondChild(_ otherRef: RawSyntaxArenaRef) -> Bool {
    let count = fewChildRefsCount
    let found = withFewChildRefs { refs -> Bool in
      for i in 0..<count where refs[i] == otherRef {
        return true
      }
      if count < Self.fewChildRefsCapacity {
        refs[count] = otherRef
      }
      return false
    }
    if found {
      return false
    }
    guard count < Self.fewChildRefsCapacity else {
      return childRefs.insert(otherRef).inserted
    }
    fewChildRefsCount = count + 1
    return true
  }

  /// Calls `body` with each child arena once.
  private func forEachChildRef(_ body: (RawSyntaxArenaRef) -> Void) {
    if let firstChildRef { body(firstChildRef) }
    if let secondChildRef { body(secondChildRef) }
    let count = fewChildRefsCount
    if count != 0 {
      withFewChildRefs { refs in
        for i in 0..<count { body(refs[i]!) }
      }
    }
    // Most arenas have no more children. Iterating the empty set would still
    // retain and release its storage.
    if !childRefs.isEmpty {
      for childRef in childRefs { body(childRef) }
    }
  }

  /// Checks if the given syntax text is managed by this arena.
  ///
  /// "managed" means it's empty, a part of "source buffer", or in the memory
  /// allocated by the underlying arena.
  func contains(text: SyntaxText) -> Bool {
    return (text.isEmpty || allocator.contains(address: text.baseAddress!))
  }

  /// Number of distinct arenas (this one plus retained child arenas) that the
  /// tree rooted in this arena keeps alive.
  public var retainedArenaCount: Int {
    var seen: Set<RawSyntaxArenaRef> = [RawSyntaxArenaRef(self)]
    var stack: [RawSyntaxArena] = [self]
    while let arena = stack.popLast() {
      arena.forEachChildRef { childRef in
        if seen.insert(childRef).inserted {
          stack.append(childRef.value)
        }
      }
    }
    return seen.count
  }
}

// MARK: - Arena shared by the nodes built in a scope

extension RawSyntaxArena {
  /// The slab size of an arena that the nodes built in a scope share.
  private static var sharedArenaSlabSize: Int { 8 << 10 }

  /// How much is allocated in a shared arena before the next node starts a new
  /// one, so that a node that outlives the scope keeps a bounded amount of
  /// other nodes' memory alive with it.
  private static var sharedArenaByteLimit: Int { 1 << 20 }

  /// Calls `body`, during which the nodes that this thread builds from other
  /// nodes — with a node's initializer, by setting a child or trivia, by
  /// rewriting — are allocated together in one arena instead of each in an arena
  /// of its own.
  ///
  /// A node built on its own takes an arena, a slab for its memory, the data of
  /// its root, and the bookkeeping to keep the arenas of its children alive; and
  /// gives all of it back when it goes away. Code that builds a tree bottom-up,
  /// like a macro expansion, does that once per node, although the nodes live
  /// and die together. Within this scope such a node costs the bytes it needs.
  ///
  /// The trees built are the same as without the scope. What differs is when
  /// their memory is freed: a node built in the scope keeps the memory of the
  /// other nodes built in it alive for as long as it lives, up to about a
  /// megabyte. So this is for a bounded piece of work whose results are used
  /// together.
  ///
  /// Scopes nest; an inner one continues the outer one's arena.
  @_spi(RawSyntax)
  public static func withSharedArena<T>(_ body: () throws -> T) rethrows -> T {
    if swiftsyntax_thread_local_arena_get() != nil {
      return try body()
    }
    let scope = SharedArenaScope()
    swiftsyntax_thread_local_arena_set(Unmanaged.passUnretained(scope).toOpaque())
    defer {
      swiftsyntax_thread_local_arena_set(nil)
      // The thread-local slot doesn't retain the scope.
      withExtendedLifetime(scope) {}
    }
    return try body()
  }

  /// The arena to allocate a node in that is built from other nodes: the one
  /// shared by the nodes of the current scope, see ``withSharedArena(_:)``, or
  /// outside of such a scope a new arena.
  ///
  /// - Important: Ask for it right before building the node, and don't keep it
  ///   for a node built later: once a node of a shared arena has become the
  ///   child of a node in another arena, the shared arena must not get new
  ///   children, which could then include its own parent.
  @_spi(RawSyntax)
  public static func forBuilding() -> RawSyntaxArena {
    guard let scope = SharedArenaScope.current else {
      return RawSyntaxArena()
    }
    return scope._withUnsafeGuaranteedRef { scope in
      let arena = scope.rawArena
      if !swiftsyntax_atomic_bool_get(arena.sharedArenaHasParent!),
        arena.allocator._totalBytesAllocated < Self.sharedArenaByteLimit
      {
        return arena
      }
      let replacement = RawSyntaxArena(slabSize: Self.sharedArenaSlabSize, isShared: true)
      scope.rawArena = replacement
      scope.dataArena = nil
      return replacement
    }
  }

  fileprivate static func makeShared() -> RawSyntaxArena {
    return RawSyntaxArena(slabSize: Self.sharedArenaSlabSize, isShared: true)
  }
}

/// What the nodes built on a thread during ``RawSyntaxArena/withSharedArena(_:)``
/// share. Only that thread uses it.
final class SharedArenaScope {
  /// The arena that nodes are currently built in.
  @exclusivity(unchecked)
  fileprivate(set) var rawArena: RawSyntaxArena

  /// The data of the trees whose root is in `rawArena`, once there is one.
  @exclusivity(unchecked)
  var dataArena: SyntaxDataArena?

  fileprivate init() {
    self.rawArena = RawSyntaxArena.makeShared()
    self.dataArena = nil
  }

  /// The scope this thread is in, if any. Kept alive by `withSharedArena`.
  @inline(__always)
  static var current: Unmanaged<SharedArenaScope>? {
    guard let scope = swiftsyntax_thread_local_arena_get() else {
      return nil
    }
    return Unmanaged<SharedArenaScope>.fromOpaque(scope)
  }

  /// Whether `arena` is the one that nodes are currently built in.
  @inline(__always)
  func isBuilding(in arena: RawSyntaxArenaRef) -> Bool {
    return arena == RawSyntaxArenaRef(rawArena)
  }
}

/// RawSyntaxArena for parsing.
@_spi(RawSyntax)
public final class ParsingRawSyntaxArena: RawSyntaxArena {
  public typealias ParseTriviaFunction = (_ source: SyntaxText, _ position: TriviaPosition) -> [RawTriviaPiece]

  /// Function to parse trivia.
  ///
  /// - Important: Must never be changed to a mutable value. See `RawSyntaxArenaRef.parseTrivia`.
  private let parseTriviaFunction: ParseTriviaFunction

  /// For each node in this arena that the parser recorded for reuse by an
  /// incremental parse, the number of UTF-8 bytes the parser looked ahead to
  /// parse the node, measured from the start of the node's leading trivia.
  ///
  /// Only the parser allocating into this arena writes to it; after the parse
  /// it is only read. Keeping the lengths here ties each entry's lifetime to the
  /// node it describes, so no entry can outlive its node and be mistaken for a
  /// node allocated at the same address.
  @_spi(RawSyntax)
  public var lookaheadLengths: [RawSyntax.ID: Int] = [:]

  /// Parses the text of a node whose children weren't parsed with the rest of
  /// its tree. The arena returned is the one the node returned lives in.
  public typealias ParseDeferredLayoutFunction = @Sendable (_ text: SyntaxText) -> (
    raw: RawSyntax, arena: ParsingRawSyntaxArena
  )

  /// The node in this arena whose children are parsed when they are first
  /// needed, and the function to parse it, if there is one.
  ///
  /// Only the parser allocating into this arena writes to it; after the parse it
  /// is only read, also by other threads.
  private var deferredLayout: (node: RawSyntax, parse: ParseDeferredLayoutFunction)? = nil

  func setDeferredLayout(_ node: RawSyntax, parse: @escaping ParseDeferredLayoutFunction) {
    precondition(self.deferredLayout == nil, "an arena can only hold one deferred node")
    self.deferredLayout = (node, parse)
  }

  fileprivate func parseDeferredLayout(text: SyntaxText) -> (raw: RawSyntax, arena: ParsingRawSyntaxArena) {
    // Must never access mutable state.
    return self.deferredLayout!.parse(text)
  }

  deinit {
    // The arena of the parsed node is retained when the node is stored, see
    // `RawSyntax.parsedDeferredLayout`.
    self.deferredLayout?.node.alreadyParsedDeferredLayout?.arenaReference.release()
  }

  /// The size of slab to take when nothing is known about what will be
  /// allocated.
  private static let defaultSlabSize = 4096

  /// The largest slab to take, so that a large file does not ask the system for
  /// one enormous block.
  private static let maximumSlabSize = 4 << 20

  /// The size of slab to take while parsing a source file of `sourceByteCount`
  /// bytes.
  ///
  /// A full parse allocates roughly 26 times the source here, in nodes, text and
  /// trivia — measured between 19 and 28 times across the parser's own sources
  /// and the performance test inputs. A slab the size of the source therefore
  /// fills in about twenty allocations, where the 4 KB a parse starts with
  /// otherwise takes hundreds of them, doubling only every 128.
  ///
  /// Doubled up from the default rather than computed, so that a slab is always a
  /// power of two, and bounded at both ends: a small file is no worse off than it
  /// was, and what a large one wastes is bounded by one slab, measured at 4.4% of
  /// the memory a parse takes. Sizing the slab at twice the source instead saves
  /// no measurable time and wastes twice as much.
  private static func slabSize(forSourceOf sourceByteCount: Int) -> Int {
    var size = Self.defaultSlabSize
    while size < Self.maximumSlabSize, size < sourceByteCount {
      size *= 2
    }
    return size
  }

  /// - Parameter sourceByteCount: The size of the source that this arena will
  ///   hold a full parse of, if that is known, so that the slabs can be sized for
  ///   it. `nil` for an incremental reparse, where what gets allocated bears no
  ///   relation to the size of the source, and for any other use.
  public init(parseTriviaFunction: @escaping ParseTriviaFunction, sourceByteCount: Int? = nil) {
    self.parseTriviaFunction = parseTriviaFunction
    super.init(slabSize: sourceByteCount.map(Self.slabSize(forSourceOf:)) ?? Self.defaultSlabSize)
  }

  /// Parse `source` into a list of ``RawTriviaPiece`` using `parseTriviaFunction`.
  public func parseTrivia(source: SyntaxText, position: TriviaPosition) -> [RawTriviaPiece] {
    // Must never access mutable state. See `RawSyntaxArenaRef.parseTrivia`.
    return self.parseTriviaFunction(source, position)
  }
}

/// An opaque wrapper around `RawSyntaxArena` that keeps the arena alive.
@_spi(RawSyntax)
public struct RetainedRawSyntaxArena: @unchecked Sendable {
  // Unchecked conformance to sendable is fine because `arena` is not
  // accessible. It is just used to keep the arena alive.
  private let arena: RawSyntaxArena

  init(_ arena: RawSyntaxArena) {
    self.arena = arena
  }

  fileprivate func arenaRef() -> RawSyntaxArenaRef {
    return RawSyntaxArenaRef(arena)
  }

  /// Number of arenas (self + retained children) kept alive by this tree.
  public var retainedArenaCount: Int {
    arena.retainedArenaCount
  }
}

/// Unsafely unowned reference to ``RawSyntaxArena``. The user is responsible to
/// maintain the lifetime of the ``RawSyntaxArena``.
///
/// `RawSyntaxData` holds its ``RawSyntaxArena`` in this form to prevent their cyclic
/// strong references. Also, passing around ``RawSyntaxArena`` in this form doesn't
/// cause any ref-counting traffic.
struct RawSyntaxArenaRef: Hashable, @unchecked Sendable {
  private let _value: Unmanaged<RawSyntaxArena>

  init(_ value: __shared RawSyntaxArena) {
    self._value = .passUnretained(value)
  }

  /// Returns the ``RawSyntaxArena``
  fileprivate var value: RawSyntaxArena {
    self._value.takeUnretainedValue()
  }

  /// Assuming that this references a `ParsingRawSyntaxArena`,
  func parseTrivia(source: SyntaxText, position: TriviaPosition) -> [RawTriviaPiece] {
    // It is safe to access `_value` here because `parseTrivia` only accesses
    // `parseTriviaFunction`, which is a constant.
    (value as! ParsingRawSyntaxArena).parseTrivia(source: source, position: position)
  }

  /// Assuming that this references a `ParsingRawSyntaxArena` that holds a node
  /// with deferred storage, parses that node.
  func parseDeferredLayout(text: SyntaxText) -> (raw: RawSyntax, arena: ParsingRawSyntaxArena) {
    (value as! ParsingRawSyntaxArena).parseDeferredLayout(text: text)
  }

  func retain() {
    _ = self._value.retain()
  }

  /// Called when the arena becomes the child of another arena.
  @inline(__always)
  fileprivate func noteAddedAsChild() {
    if let hasParent = value.sharedArenaHasParent {
      swiftsyntax_atomic_bool_set(hasParent, true)
    }
  }

  func release() {
    self._value.release()
  }

  /// Get an opaque wrapper that keeps the syntax arena alive.
  var retained: RetainedRawSyntaxArena {
    return RetainedRawSyntaxArena(value)
  }

  /// Copies a UTF8 sequence of `String` to the memory the referenced arena manages, and
  /// returns the copied string as a ``SyntaxText``
  func intern(_ value: String) -> SyntaxText {
    self.value.intern(value)
  }

  #if DEBUG || SWIFTSYNTAX_ENABLE_ASSERTIONS
  /// Accessor for the underlying's `RawSyntaxArena.hasParent`
  var hasParent: Bool {
    swiftsyntax_atomic_bool_get(value.hasParent())
  }

  /// Sets the `RawSyntaxArena.hasParent` on the referenced arena.
  func setHasParent(_ newValue: Bool) {
    swiftsyntax_atomic_bool_set(value.hasParent(), newValue)
  }
  #endif

  func hash(into hasher: inout Hasher) {
    hasher.combine(_value.toOpaque())
  }

  static func == (lhs: RawSyntaxArenaRef, rhs: RawSyntaxArenaRef) -> Bool {
    return lhs._value.toOpaque() == rhs._value.toOpaque()
  }

  static func == (lhs: RawSyntaxArenaRef, rhs: __shared RawSyntaxArena) -> Bool {
    return lhs == RawSyntaxArenaRef(rhs)
  }

  static func == (lhs: __shared RawSyntaxArena, rhs: RawSyntaxArenaRef) -> Bool {
    return rhs == lhs
  }

  static func == (lhs: RawSyntaxArenaRef, rhs: RetainedRawSyntaxArena) -> Bool {
    return lhs == rhs.arenaRef()
  }

  static func == (lhs: RetainedRawSyntaxArena, rhs: RawSyntaxArenaRef) -> Bool {
    return rhs == lhs
  }
}

extension RawSyntax {
  /// The lookahead length the parser recorded for this node in its arena, or
  /// `nil` if it recorded none. See ``ParsingRawSyntaxArena/lookaheadLengths``.
  @_spi(RawSyntax)
  public var lookaheadLength: Int? {
    return (arenaReference.value as? ParsingRawSyntaxArena)?.lookaheadLengths[id]
  }
}
