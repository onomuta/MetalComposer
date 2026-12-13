import XCTest
@testable import MetalComposerKit
@testable import MetalComposerEditor

final class UndoTests: XCTestCase {
    func testUndoKeepsPatchesThatAreStillThere() {
        let c = Composition()
        let number = c.root.put(NumberPatch.self, 0, 0, ["value": .number(1)])
        let macro = c.root.put(MacroPatch.self, 200, 0)
        let inner = macro.contents.put(MathPatch.self, 0, 0, ["b": .number(3)])

        c.setParam(number, "value", .number(5))
        c.setParam(inner, "b", .number(9))
        c.undo() // both edits are separate steps, but undo the last: inner.b
        c.undo()

        XCTAssertTrue(c.root.nodes.contains { $0 === number }, "the same patch instance, so its state survives")
        XCTAssertTrue(c.root.nodes.contains { $0 === macro })
        XCTAssertTrue(macro.contents.nodes.contains { $0 === inner })
        XCTAssertEqual(number.params["value"]?.number, 1)
        XCTAssertEqual(inner.params["b"]?.number, 3)

        c.redo()
        XCTAssertEqual(number.params["value"]?.number, 5)
    }

    func testUndoDeleteBringsThePatchAndItsWiresBack() {
        let c = Composition()
        let a = c.root.put(NumberPatch.self, 0, 0, ["value": .number(4)], name: "A")
        let b = c.root.put(NumberPatch.self, 200, 0)
        c.root.link(a, "value", b, "value")
        c.selection = [a.id]
        c.deleteSelection()
        XCTAssertEqual(c.root.nodes.count, 1)

        c.undo()
        let restored = c.root.node(a.id)
        XCTAssertNotNil(restored)
        XCTAssertEqual(restored?.params["value"]?.number, 4)
        XCTAssertEqual(restored?.customTitle, "A")
        XCTAssertEqual(c.root.connections.count, 1)
        XCTAssertTrue(c.root.node(b.id) === b)
    }
}
