import XCTest
import simd
@testable import CanvasCore

final class HologramSceneTests: XCTestCase {
    func testGoodReplyInAFence() throws {
        let reply = "Here is a snowman.\n```json\n" + HologramCore.example + "\n```"
        let scene = try XCTUnwrap(HologramCore.scene(in: reply))
        XCTAssertEqual(scene.title, "Snowman")
        XCTAssertEqual(scene.objects.count, 3)
        XCTAssertEqual(scene.objects[0].kind, .sphere)
        XCTAssertEqual(scene.objects[0].size, SIMD3(repeating: 0.4))
        XCTAssertEqual(scene.objects[2].kind, .cone)
        XCTAssertEqual(scene.objects[2].size, SIMD3(0.06, 0.14, 0.06))
        XCTAssertEqual(scene.objects[2].rotation, SIMD3(90, 0, 0))
        XCTAssertEqual(scene.objects[2].color, HologramCore.color("orange"))
        XCTAssertEqual(HologramCore.shownText(reply), "Here is a snowman.\n\n[3D scene: Snowman, 3 objects]")
    }

    func testBareObjectAndWordsAfter() throws {
        let reply = "A red ball: {\"objects\":[{\"kind\":\"ball\",\"pos\":[0.2,0.3,0],\"color\":\"red\"}]} Enjoy!"
        let scene = try XCTUnwrap(HologramCore.scene(in: reply))
        XCTAssertEqual(scene.objects.first?.kind, .sphere)
        XCTAssertEqual(scene.objects.first?.position, SIMD3(0.2, 0.3, 0))
        XCTAssertEqual(HologramCore.shownText(reply), "A red ball:\n\n[3D scene, 1 object]\n\nEnjoy!")
    }

    func testSloppyReply() throws {
        // Unknown keys, numbers as strings, trailing commas, a comment, single quotes, other key names and casing.
        let reply = """
        Sure!
        ```
        {
          // a little tower
          'Title': 'Tower',
          "weather": "nice",
          "Objects": [
            {"Type": "Cube", "position": ["0.1", "0.2", "-0.3"], "scale": "0.5", "colour": "Sky Blue", "spin": "0.5",},
            {"shape": "ring", "at": {"x": 0, "y": 0.6}, "size": [0.4], "rotation": 45, "tube": 0.1, "arc": "180"},
            {"kind": "blob", "pos": [0, 0, 0]},
            {"kind": "text", "text": ""},
            "not an object",
          ],
        }
        ```
        """
        let scene = try XCTUnwrap(HologramCore.scene(in: reply))
        XCTAssertEqual(scene.title, "Tower")
        XCTAssertEqual(scene.objects.count, 2)
        let box = scene.objects[0]
        XCTAssertEqual(box.kind, .box)
        XCTAssertEqual(box.position, SIMD3(0.1, 0.2, -0.3))
        XCTAssertEqual(box.size, SIMD3(repeating: 0.5))
        XCTAssertEqual(box.color, HologramCore.color("skyblue"))
        XCTAssertEqual(box.spin, 0.5)
        let ring = scene.objects[1]
        XCTAssertEqual(ring.kind, .torus)
        XCTAssertEqual(ring.position, SIMD3(0, 0.6, 0))
        XCTAssertEqual(ring.size, SIMD3(repeating: 0.4))
        XCTAssertEqual(ring.rotation, SIMD3(0, 45, 0))
        XCTAssertEqual(ring.tube, 0.1)
        XCTAssertEqual(ring.arc, 180)
    }

    func testCutOffReplyKeepsFinishedObjects() throws {
        let reply = "A row of boxes.\n```json\n{\"objects\":[{\"kind\":\"box\",\"pos\":[-0.5,0.1,0]},"
            + "{\"kind\":\"box\",\"pos\":[0,0.1,0]},{\"kind\":\"box\",\"pos\":[0.5,0."
        let scene = try XCTUnwrap(HologramCore.scene(in: reply))
        XCTAssertEqual(scene.objects.count, 2)
    }

    func testGarbageGivesNil() {
        for reply in ["", "Hello there.", "{", "{}", "{\"objects\": []}", "{\"objects\": [{\"kind\": \"blob\"}]}",
                      "```json\nnot json at all\n```", "[1, 2, 3]", "```html\n<html></html>\n```",
                      "{\"objects\": \"box\"}", "Use a dict like {a: 1} in Python."] {
            XCTAssertNil(HologramCore.scene(in: reply), reply)
        }
        XCTAssertEqual(HologramCore.shownText("Hello there."), "Hello there.")
    }

    func testTriedScene() {
        XCTAssertTrue(HologramCore.triedScene("Here:\n```json\n{oops"))
        XCTAssertTrue(HologramCore.triedScene("{\"objects\": 3}"))
        XCTAssertFalse(HologramCore.triedScene("A cat is a small mammal."))
    }

    func testClampingAndDefaults() throws {
        let json = """
        {"spin": 9, "mood": "Sunset", "objects": [
          {"kind": "sphere", "pos": [5, -2, -9], "size": [0, 50, "x"], "rot": [400, -725, 0], "spin": 10, "bob": 3,
           "tube": 2, "arc": 1, "orbit": -4},
          {"kind": "cylinder"},
          {"kind": "text", "text": "\(String(repeating: "a", count: 100))"}
        ]}
        """
        let scene = try XCTUnwrap(HologramCore.parse(json))
        XCTAssertEqual(scene.spin, 1)
        XCTAssertEqual(scene.mood, .sunset)
        let a = scene.objects[0]
        XCTAssertEqual(a.position, SIMD3(1, 0, -1))
        XCTAssertEqual(a.size.x, 0.005)
        XCTAssertEqual(a.size.y, 2)
        XCTAssertEqual(a.size.z, 0.005)   // "x" reads as nothing, so the first number given fills it
        XCTAssertEqual(a.rotation, SIMD3(40, -5, 0))
        XCTAssertEqual(a.spin, 2)
        XCTAssertEqual(a.bob, 0.3)
        XCTAssertEqual(a.tube, 0.45)
        XCTAssertEqual(a.arc, 10)
        XCTAssertEqual(a.orbit, -1)
        let b = scene.objects[1]
        XCTAssertEqual(b.size, SIMD3(repeating: 0.3))
        XCTAssertEqual(b.position, SIMD3(0, 0.15, 0))   // stands on the floor
        XCTAssertEqual(b.rotation, .zero)
        XCTAssertEqual(b.color, HologramCore.palette[1])
        XCTAssertFalse(b.glow)
        XCTAssertEqual(scene.objects[2].text.count, 40)
        XCTAssertEqual(scene.objects[2].size, SIMD3(repeating: 0.15))
        XCTAssertNil(scene.title)
        XCTAssertEqual(HologramCore.parse("{\"objects\":[{\"kind\":\"box\"}]}")?.mood, .dark)
    }

    func testObjectLimit() throws {
        let many = (0..<40).map { "{\"kind\":\"box\",\"pos\":[0,\($0 % 10) ,0]}" }.joined(separator: ",")
        let scene = try XCTUnwrap(HologramCore.parse("{\"objects\":[\(many)]}"))
        XCTAssertEqual(scene.objects.count, HologramCore.maxObjects)
        // A bare list of objects is a scene too.
        XCTAssertEqual(HologramCore.parse("[{\"kind\":\"cone\"}]")?.objects.count, 1)
    }

    func testColours() {
        XCTAssertEqual(HologramCore.color("#ff0000"), HologramColor(1, 0, 0))
        XCTAssertEqual(HologramCore.color("#0F0"), HologramColor(0, 1, 0))
        XCTAssertEqual(HologramCore.color("0000ff"), HologramColor(0, 0, 1))
        XCTAssertEqual(HologramCore.color("#00ff0080"), HologramColor(0, 1, 0))
        XCTAssertEqual(HologramCore.color("White"), HologramCore.color("white"))
        XCTAssertEqual(HologramCore.color("dark-grey"), HologramCore.color("darkgray"))
        XCTAssertEqual(HologramCore.color([255, 0, 0]), HologramColor(1, 0, 0))
        XCTAssertEqual(HologramCore.color([0, 0.5, 1]), HologramColor(0, 0.5, 1))
        XCTAssertNil(HologramCore.color("#12345"))
        XCTAssertNil(HologramCore.color("blurple"))
        XCTAssertNil(HologramCore.color(nil))
        XCTAssertNil(HologramCore.color(7))
        // An unknown colour keeps the object, in a palette colour.
        XCTAssertEqual(HologramCore.parse("{\"objects\":[{\"kind\":\"box\",\"color\":\"blurple\"}]}")?.objects.first?.color,
                       HologramCore.palette[0])
    }

    func testSamplesAllParse() throws {
        XCTAssertEqual(HologramSamples.all.first?.title, "3D cat")
        for sample in HologramSamples.all {
            let scene = try XCTUnwrap(sample.scene, sample.title)
            let written = sample.json.components(separatedBy: "\"kind\"").count - 1
            XCTAssertEqual(scene.objects.count, written, sample.title)   // none dropped
            XCTAssertLessThanOrEqual(written, HologramCore.maxObjects, sample.title)
        }
        XCTAssertFalse(HologramSamples.all.contains { $0.title == "Solar system" })
        let tower = try XCTUnwrap(HologramSamples.all.first { $0.title == "Inference tower" }?.scene)
        XCTAssertEqual(tower.objects.filter { $0.kind == .box }.count, 7)          // a base and six layers
        XCTAssertEqual(tower.objects.filter { $0.bob >= 0.3 && $0.glow }.count, 2)  // two tokens hand on up the height
        XCTAssertLessThanOrEqual(tower.objects.map { $0.position.y + $0.size.y / 2 + $0.bob }.max() ?? 2, 1)
        let cat = try XCTUnwrap(HologramSamples.all[0].scene)
        XCTAssertGreaterThan(cat.spin, 0)
        let top = cat.objects.map { $0.position.y + $0.size.y / 2 }.max() ?? 0
        XCTAssertEqual(top, 0.4, accuracy: 0.07)   // about a third of the stage's height and width
    }

    func testRuleIsShortAndSaysNoHTML() {
        XCTAssertTrue(HologramCore.rule.contains("```json"))
        XCTAssertTrue(HologramCore.rule.contains("no HTML"))
        XCTAssertTrue(HologramCore.rule.contains(HologramCore.example))
        XCTAssertNotNil(HologramCore.parse(HologramCore.example))
        XCTAssertLessThan(HologramCore.rule.count, 900)
        XCTAssertEqual(CanvasCore.standingRule.contains(HologramCore.rule), HologramCore.offered)
        XCTAssertEqual(CanvasCore.choiceSuffix.contains(HologramCore.rule), HologramCore.offered)
        XCTAssertFalse(CanvasCore.turnSuffix.contains("json"))
    }

    func testSpokenStopsAtABareScene() {
        XCTAssertEqual(CanvasCore.spoken("A cat. {\"objects\":[]}"), "A cat. ")
        XCTAssertEqual(CanvasCore.spoken("A cat.\n```json\n{}"), "A cat.\n")
    }
}

final class HologramFitTests: XCTestCase {
    /// Every sample stands on the floor, in the middle, and fills the stage: a cat was 15 mm tall in the fold.
    func testSamplesFillTheStage() throws {
        for sample in HologramSamples.all {
            let fit = HologramFit(try XCTUnwrap(sample.scene))
            XCTAssertLessThanOrEqual(fit.footprint, HologramFit.radius + 1e-4, sample.title)
            let lo = fit.matrix * SIMD4<Float>(0, 0, 0, 1)
            XCTAssertEqual(lo.y, 0, accuracy: 0.05, sample.title)
            XCTAssertGreaterThan(fit.scale, 0.6, sample.title)
        }
        let tree = HologramFit(try XCTUnwrap(HologramSamples.all.first { $0.title == "Christmas tree" }?.scene))
        XCTAssertGreaterThan(0.9 * tree.scale, 0.95)   // as tall as things get
    }

    func testOneSmallThingIsBroughtUpAndABigOneDown() throws {
        let small = HologramFit(try XCTUnwrap(HologramCore.parse("{\"objects\":[{\"kind\":\"ball\",\"pos\":[0.8,0.5,0],\"size\":0.2}]}")))
        let c = small.matrix * SIMD4<Float>(0.8, 0.5, 0, 1)
        XCTAssertEqual(c.x, 0, accuracy: 1e-4)                    // to the middle
        XCTAssertEqual(c.y, 0.1 * small.scale, accuracy: 1e-4)    // and onto the floor
        XCTAssertGreaterThan(small.scale, 4)
        let big = HologramFit(try XCTUnwrap(HologramCore.parse("{\"objects\":[{\"kind\":\"box\",\"size\":[2,2,2]}]}")))
        XCTAssertLessThanOrEqual(big.footprint, HologramFit.radius + 1e-4)
        let empty = HologramFit(HologramScene(title: nil, mood: .dark, spin: 0, objects: []))
        XCTAssertTrue(empty.scale.isFinite && empty.scale > 0)
    }

    func testTheModelCanWriteATree() throws {
        XCTAssertEqual(HologramCore.parse("{\"objects\":[{\"kind\":\"Christmas tree\",\"size\":[0.6,0.9,0.6]}]}")?.objects.first?.kind, .tree)
        let f = HologramFigure.tree
        XCTAssertEqual(f.parts.map(\.count).reduce(0, +), f.mesh.indices.count)
        XCTAssertEqual(f.lights.filter(\.star).count, 1)
        XCTAssertLessThan(f.mesh.indices.count / 3, 40_000)
    }
}

final class HologramMeshTests: XCTestCase {
    func testTrianglesOfABinarySTL() {
        func head(_ count: UInt32) -> Data { Data(count: 80) + withUnsafeBytes(of: count.littleEndian) { Data($0) } }
        XCTAssertEqual(HologramMesh.stlTriangles(head: head(3_000_000), size: 150_000_084), 3_000_000)
        XCTAssertEqual(HologramMesh.stlTriangles(head: head(12), size: 84 + 600 + 2), 12)   // some programs add bytes at the end
        XCTAssertNil(HologramMesh.stlTriangles(head: head(12), size: 300))
        XCTAssertNil(HologramMesh.stlTriangles(head: Data(count: 20), size: 20))
        // A text STL says nothing here, however long it is.
        let text = Data("solid scan\n  facet normal 0 0 1\n    outer loop\n      vertex 0 0 0\n      vertex 1 0 0\n".utf8)
        XCTAssertNil(HologramMesh.stlTriangles(head: text, size: 400_000_000))
    }

    func testShapesFitTheUnitBox() {
        for kind in HologramObject.Kind.allCases {
            let m = HologramMesh.shape(kind, tube: 0.3, arc: 200)
            XCTAssertGreaterThan(m.indices.count, 0, "\(kind)")
            XCTAssertEqual(m.indices.count % 3, 0, "\(kind)")
            XCTAssertTrue(m.indices.allSatisfy { Int($0) < m.vertexCount }, "\(kind)")
            for v in 0..<m.vertexCount {
                let f = Array(m.vertices[v * 8..<v * 8 + 8])
                XCTAssertTrue(f[0...2].allSatisfy { abs($0) <= 0.5001 }, "\(kind)")
                XCTAssertEqual(simd_length(SIMD3(f[3], f[4], f[5])), 1, accuracy: 1e-3, "\(kind)")
            }
        }
    }

    func testModelMatrixPlacesAndAnimates() {
        var o = HologramObject(kind: .box, position: SIMD3(0.5, 0.2, 0), size: SIMD3(0.2, 0.4, 0.2), color: HologramColor(1, 1, 1))
        let still = HologramMesh.modelMatrix(o, time: 3) * SIMD4<Float>(0, 0.5, 0, 1)
        XCTAssertEqual(still.x, 0.5, accuracy: 1e-5)
        XCTAssertEqual(still.y, 0.4, accuracy: 1e-5)
        o.orbit = 0.25   // a quarter turn a second: after one second, +x has gone to -z
        let moved = HologramMesh.modelMatrix(o, time: 1) * SIMD4<Float>(0, 0, 0, 1)
        XCTAssertEqual(moved.x, 0, accuracy: 1e-5)
        XCTAssertEqual(moved.z, -0.5, accuracy: 1e-5)
    }
}
