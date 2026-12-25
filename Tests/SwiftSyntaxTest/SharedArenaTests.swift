//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

@_spi(RawSyntax) @testable import SwiftSyntax
import Dispatch
import Foundation
import XCTest

private final class ResultBox<T>: @unchecked Sendable {
  var value: T?
}

/// Runs `body` on another thread and waits for it.
private func onAnotherThread<T: Sendable>(_ body: @escaping @Sendable () -> T) -> T {
  let box = ResultBox<T>()
  let done = DispatchSemaphore(value: 0)
  let thread = Thread {
    box.value = body()
    done.signal()
  }
  thread.start()
  done.wait()
  return box.value!
}

final class SharedArenaTests: XCTestCase {
  /// A call `f(a: x, b: y)` built from its parts, bottom-up.
  private func makeCall(_ name: String) -> FunctionCallExprSyntax {
    let arguments = LabeledExprListSyntax([
      LabeledExprSyntax(
        label: .identifier("a"),
        colon: .colonToken(trailingTrivia: .space),
        expression: DeclReferenceExprSyntax(baseName: .identifier("x")),
        trailingComma: .commaToken(trailingTrivia: .space)
      ),
      LabeledExprSyntax(
        label: .identifier("b"),
        colon: .colonToken(trailingTrivia: .space),
        expression: DeclReferenceExprSyntax(baseName: .identifier("y"))
      ),
    ])
    return FunctionCallExprSyntax(
      calledExpression: DeclReferenceExprSyntax(baseName: .identifier(name)),
      leftParen: .leftParenToken(),
      arguments: arguments,
      rightParen: .rightParenToken()
    )
  }

  func testBuildsTheSameTrees() {
    let plain = makeCall("f")
    let shared = RawSyntaxArena.withSharedArena { makeCall("f") }
    XCTAssertEqual(shared.description, "f(a: x, b: y)")
    XCTAssertEqual(shared.description, plain.description)
    XCTAssertEqual(shared.debugDescription, plain.debugDescription)
    XCTAssertEqual(shared.tokens(viewMode: .all).map(\.text), plain.tokens(viewMode: .all).map(\.text))
    XCTAssertEqual(shared.totalLength, plain.totalLength)
  }

  func testNodesShareAnArenaOnlyInAScope() {
    let a = TokenSyntax.identifier("a")
    let b = TokenSyntax.identifier("b")
    XCTAssertFalse(a.raw.arenaReference == b.raw.arenaReference)

    RawSyntaxArena.withSharedArena {
      let c = TokenSyntax.identifier("c")
      let d = TokenSyntax.identifier("d")
      XCTAssertTrue(c.raw.arenaReference == d.raw.arenaReference)
      let call = makeCall("f")
      XCTAssertTrue(call.raw.arenaReference == c.raw.arenaReference)
      XCTAssertEqual(call.raw.arena.retainedArenaCount, 1)
      // Nested scopes continue the outer one.
      RawSyntaxArena.withSharedArena {
        XCTAssertTrue(TokenSyntax.identifier("e").raw.arenaReference == c.raw.arenaReference)
      }
      XCTAssertTrue(TokenSyntax.identifier("f").raw.arenaReference == c.raw.arenaReference)
    }

    let e = TokenSyntax.identifier("e")
    let f = TokenSyntax.identifier("f")
    XCTAssertFalse(e.raw.arenaReference == f.raw.arenaReference)
  }

  func testIdentityOfNodesInAScope() {
    RawSyntaxArena.withSharedArena {
      let first = makeCall("f")
      let second = makeCall("f")
      XCTAssertNotEqual(first.id, second.id)
      XCTAssertNotEqual(first, second)
      XCTAssertEqual(first, first)
      XCTAssertNil(first.parent)
      XCTAssertEqual(first.root.id, first.id)
      XCTAssertEqual(Syntax(first).root, Syntax(first))
      XCTAssertEqual(first.position, AbsolutePosition(utf8Offset: 0))

      // The nodes of two trees whose data lives together know their own tree.
      let x = first.arguments.first!.expression
      XCTAssertEqual(x.description, "x")
      XCTAssertEqual(x.root.id, first.id)
      XCTAssertNotEqual(x.root.id, second.id)
      XCTAssertEqual(x.parent?.parent?.parent?.id, first.id)
      XCTAssertEqual(x.position, AbsolutePosition(utf8Offset: 5))
      XCTAssertEqual(x.id, first.arguments.first!.expression.id)
      XCTAssertNotEqual(x.id, second.arguments.first!.expression.id)
      XCTAssertEqual(second.arguments.last!.expression.root.id, second.id)

      // A token is the root of its own tree, and a child once it is in a node.
      let name = TokenSyntax.identifier("name")
      XCTAssertEqual(name.root.id, name.id)
      let reference = DeclReferenceExprSyntax(baseName: name)
      XCTAssertNotEqual(reference.baseName.id, name.id)
      XCTAssertEqual(reference.baseName.root.id, reference.id)
      XCTAssertNil(name.parent)

      // Detaching and modifying give new trees.
      let detached = x.detached
      XCTAssertNil(detached.parent)
      XCTAssertEqual(detached.root.id, detached.id)
      XCTAssertNotEqual(detached.id, x.id)
      let renamed = first.with(\.calledExpression, ExprSyntax(DeclReferenceExprSyntax(baseName: .identifier("g"))))
      XCTAssertEqual(renamed.description, "g(a: x, b: y)")
      XCTAssertEqual(first.description, "f(a: x, b: y)")
      XCTAssertNotEqual(renamed.id, first.id)
      let spaced = x.with(\.leadingTrivia, .newline)
      XCTAssertEqual(spaced.root.description, "f(a: \nx, b: y)")
      XCTAssertEqual(spaced.root.id, spaced.parent?.parent?.parent?.id)
    }
  }

  func testNodesOutliveTheScope() {
    var kept: [FunctionCallExprSyntax] = []
    for index in 0..<50 {
      RawSyntaxArena.withSharedArena {
        var garbage: [FunctionCallExprSyntax] = []
        for other in 0..<20 {
          garbage.append(makeCall("g\(other)"))
        }
        kept.append(makeCall("f\(index)"))
        XCTAssertEqual(garbage.count, 20)
      }
    }
    for (index, call) in kept.enumerated() {
      XCTAssertEqual(call.description, "f\(index)(a: x, b: y)")
      XCTAssertEqual(call.arguments.count, 2)
      XCTAssertEqual(call.arguments.last?.expression.root.id, call.id)
    }
    // Nodes kept from a scope can be used to build others, in or out of a scope.
    let outside = ArrayExprSyntax(
      leftSquare: .leftSquareToken(),
      elements: ArrayElementListSyntax(kept.prefix(2).map { ArrayElementSyntax(expression: $0) }),
      rightSquare: .rightSquareToken()
    )
    XCTAssertEqual(outside.description, "[f0(a: x, b: y)f1(a: x, b: y)]")
    let inside = RawSyntaxArena.withSharedArena {
      ArrayExprSyntax(
        leftSquare: .leftSquareToken(),
        elements: ArrayElementListSyntax(kept.suffix(2).map { ArrayElementSyntax(expression: $0) }),
        rightSquare: .rightSquareToken()
      )
    }
    XCTAssertEqual(inside.description, "[f48(a: x, b: y)f49(a: x, b: y)]")
  }

  func testScopeEndsWhenBodyThrows() {
    struct Failure: Error {}
    XCTAssertThrowsError(
      try RawSyntaxArena.withSharedArena {
        _ = TokenSyntax.identifier("a")
        throw Failure()
      }
    )
    let a = TokenSyntax.identifier("a")
    let b = TokenSyntax.identifier("b")
    XCTAssertFalse(a.raw.arenaReference == b.raw.arenaReference)
  }

  func testScopeIsPerThread() {
    RawSyntaxArena.withSharedArena {
      let here = TokenSyntax.identifier("a")
      let (sharesWithEachOther, sharesWithScope) = onAnotherThread {
        let b = TokenSyntax.identifier("b")
        let c = TokenSyntax.identifier("c")
        return (b.raw.arenaReference == c.raw.arenaReference, b.raw.arenaReference == here.raw.arenaReference)
      }
      XCTAssertFalse(sharesWithEachOther)
      XCTAssertFalse(sharesWithScope)
    }
  }

  /// Once a node of the shared arena is the child of a node in another arena, a
  /// node built from that one must not go into the shared arena, which would
  /// then keep itself alive.
  func testSharedArenaWithAParentGetsNoMoreChildren() {
    weak var first: RawSyntaxArena?
    weak var second: RawSyntaxArena?
    RawSyntaxArena.withSharedArena {
      first = RawSyntaxArena.forBuilding()
      let name = TokenSyntax.identifier("a")
      XCTAssertTrue(name.raw.arenaReference == first!)

      // Built without a scope, so in an arena of its own, with the shared one as
      // its child.
      let reference = onAnotherThread { DeclReferenceExprSyntax(baseName: name) }
      XCTAssertFalse(reference.raw.arenaReference == first!)

      let argument = LabeledExprSyntax(expression: reference)
      second = RawSyntaxArena.forBuilding()
      XCTAssertFalse(argument.raw.arenaReference == first!)
      XCTAssertTrue(argument.raw.arenaReference == second!)
      XCTAssertTrue(TokenSyntax.identifier("b").raw.arenaReference == second!)
      XCTAssertEqual(argument.description, "a")
      XCTAssertEqual(argument.expression.root.id, argument.id)
    }
    XCTAssertNil(first)
    XCTAssertNil(second)
  }

  func testArenasAreFreedAfterTheScope() {
    weak var arena: RawSyntaxArena?
    var kept: FunctionCallExprSyntax?
    RawSyntaxArena.withSharedArena {
      arena = RawSyntaxArena.forBuilding()
      kept = makeCall("f")
      _ = kept?.arguments.first?.expression
    }
    XCTAssertNotNil(arena)
    XCTAssertEqual(kept?.description, "f(a: x, b: y)")
    kept = nil
    XCTAssertNil(arena)
  }

  /// A node that outlives its scope keeps a bounded amount of memory alive.
  func testSharedArenaIsReplacedWhenItIsLarge() {
    RawSyntaxArena.withSharedArena {
      let first = TokenSyntax.identifier("first")
      var last = first
      for index in 0..<20_000 {
        last = TokenSyntax.identifier("token\(index)", leadingTrivia: .spaces(index % 7))
      }
      XCTAssertFalse(first.raw.arenaReference == last.raw.arenaReference)
      XCTAssertEqual(first.text, "first")
      XCTAssertEqual(last.text, "token19999")
      // The data of the trees is replaced likewise.
      var roots: [TokenSyntax] = []
      for _ in 0..<50_000 {
        roots.append(last.detached)
      }
      XCTAssertEqual(Set(roots.map(\.id)).count, 1)
      XCTAssertEqual(roots.last?.text, "token19999")
    }
  }

  func testTreesOfAScopeAreVisitedFromManyThreads() async {
    let calls = RawSyntaxArena.withSharedArena { (0..<64).map { makeCall("f\($0)") } }
    await withTaskGroup(of: Void.self) { group in
      for task in 0..<16 {
        group.addTask {
          for (index, call) in calls.enumerated() where (index + task) % 2 == 0 {
            XCTAssertEqual(call.arguments.count, 2)
            XCTAssertEqual(call.arguments.last?.expression.description, "y")
            XCTAssertEqual(call.calledExpression.description, "f\(index)")
            XCTAssertEqual(call.tokens(viewMode: .sourceAccurate).map(\.text).joined(), "f\(index)(a:x,b:y)")
          }
        }
      }
    }
  }
}
