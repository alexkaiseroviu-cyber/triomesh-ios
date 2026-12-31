import XCTest

final class TRIOMESHUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
    }

    override func tearDownWithError() throws {
        app = nil
    }

    private func attachScreenshot(named name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testLaunchAndWorkspaceChrome() throws {
        let title = app.staticTexts["triomesh.header.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10), "Header title should be visible on launch")

        let viewport = app.otherElements["triomesh.viewport"]
        XCTAssertTrue(viewport.waitForExistence(timeout: 10), "3D Metal viewport should be visible on launch")

        let undoButton = app.buttons["triomesh.action.undo"]
        let redoButton = app.buttons["triomesh.action.redo"]
        XCTAssertTrue(undoButton.exists, "Undo button should exist")
        XCTAssertTrue(redoButton.exists, "Redo button should exist")
        XCTAssertFalse(undoButton.isEnabled, "Undo should be disabled before any edit")
        XCTAssertFalse(redoButton.isEnabled, "Redo should be disabled before any edit")

        XCTAssertTrue(app.buttons["triomesh.add.box"].exists, "Add Box button should exist")
        XCTAssertTrue(app.buttons["triomesh.add.sphere"].exists, "Add Sphere button should exist")
        XCTAssertTrue(app.buttons["triomesh.add.cone"].exists, "Add Cone button should exist")

        attachScreenshot(named: "01-launch-workspace")
    }

    func testAddPrimitivesAndUndoRedo() throws {
        let addSphere = app.buttons["triomesh.add.sphere"]
        XCTAssertTrue(addSphere.waitForExistence(timeout: 10))
        addSphere.tap()

        let addCone = app.buttons["triomesh.add.cone"]
        XCTAssertTrue(addCone.exists)
        addCone.tap()

        let undoButton = app.buttons["triomesh.action.undo"]
        let redoButton = app.buttons["triomesh.action.redo"]
        XCTAssertTrue(undoButton.isEnabled, "Undo should be enabled after adding primitives")

        attachScreenshot(named: "02-primitives-added")

        undoButton.tap()
        XCTAssertTrue(redoButton.isEnabled, "Redo should be enabled after Undo")

        redoButton.tap()
        XCTAssertTrue(undoButton.isEnabled, "Undo should remain enabled after Redo")
    }

    func testModelingTargetsAndViewportInteraction() throws {
        let viewport = app.otherElements["triomesh.viewport"]
        XCTAssertTrue(viewport.waitForExistence(timeout: 10))

        // Switch selection targets
        for id in ["triomesh.target.face", "triomesh.target.edge", "triomesh.target.vertex", "triomesh.target.object"] {
            let button = app.buttons[id]
            XCTAssertTrue(button.exists, "Selection target \(id) should exist")
            button.tap()
        }

        // Toggle wireframe, snap, and sculpt modes
        let wireframe = app.buttons["triomesh.toggle.wireframe"]
        XCTAssertTrue(wireframe.exists)
        wireframe.tap()

        let snap = app.buttons["triomesh.toggle.snap"]
        XCTAssertTrue(snap.exists)
        snap.tap()

        let sculpt = app.buttons["triomesh.toggle.sculpt"]
        XCTAssertTrue(sculpt.exists)
        sculpt.tap()

        attachScreenshot(named: "03-wireframe-and-sculpt")

        // Turn sculpt back off and orbit the viewport
        sculpt.tap()
        let start = viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5))
        let end = viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.45))
        start.press(forDuration: 0.05, thenDragTo: end)
        viewport.doubleTap()

        wireframe.tap()
    }

    func testInspectorDuplicateDeleteAndMenu() throws {
        // Add an object so we can safely duplicate and delete
        let addBox = app.buttons["triomesh.add.box"]
        XCTAssertTrue(addBox.waitForExistence(timeout: 10))
        addBox.tap()

        // On compact iPhone, open the Inspector sheet; on regular iPad, Inspector is already inline
        let inspectorButton = app.buttons["triomesh.action.inspector"]
        if inspectorButton.exists && inspectorButton.isHittable {
            inspectorButton.tap()
        }

        let duplicateButton = app.buttons["triomesh.action.duplicate"]
        XCTAssertTrue(duplicateButton.waitForExistence(timeout: 8), "Duplicate button should be accessible in Inspector")
        if !duplicateButton.isHittable {
            app.swipeUp()
        }
        attachScreenshot(named: "04-inspector")

        duplicateButton.tap()

        let deleteButton = app.buttons["triomesh.action.delete"]
        XCTAssertTrue(deleteButton.exists, "Delete button should be accessible in Inspector")
        if !deleteButton.isHittable {
            app.swipeUp()
        }
        deleteButton.tap()

        // Dismiss sheet if we opened it on compact iPhone
        if inspectorButton.exists && !inspectorButton.isHittable {
            app.swipeDown()
        }

        // Open Project Actions menu and verify core actions exist
        let menuButton = app.buttons["triomesh.action.menu"]
        if menuButton.waitForExistence(timeout: 5) && menuButton.isHittable {
            menuButton.tap()
            let resetView = app.buttons["Reset View"]
            XCTAssertTrue(resetView.waitForExistence(timeout: 5), "Reset View menu action should appear")
            attachScreenshot(named: "05-project-menu")
            resetView.tap()
        }
    }
}
