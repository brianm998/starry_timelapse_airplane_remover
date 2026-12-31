// SPDX-License-Identifier: GPL-3.0-or-later

import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import HorizonReviewKit

/// Save and restore against a stand-in for `review.py`: it keeps the request and the image it was given, then
/// copies `new-mask.png` (when there is one) over the mask and prints `answer.json` with the status in `status`.
@MainActor
final class MaskSaveTests: XCTestCase {
  private static let script = """
    import json, os, shutil, sys
    here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    def at(name): return os.path.join(here, name)
    request = json.load(sys.stdin)
    with open(at("request.json"), "w") as f:
        json.dump({"argv": sys.argv[1:], "corpus": os.environ.get("STAR_HORIZON_CORPUS"), **request}, f)
    if "from" in request:
        shutil.copy(request["from"], at("received.png"))
    if os.path.exists(at("new-mask.png")):
        shutil.copy(at("new-mask.png"), at("corpus/incoming/a/masks/m.png"))
    sys.stdout.write(open(at("answer.json")).read())
    sys.exit(int(open(at("status")).read()))
    """

  private var root = URL(filePath: "/nowhere")
  private var folder: URL { root.appending(path: "corpus/incoming/a") }
  private let loader = FrameImageLoader(thumbnailFolder: FileManager.default.temporaryDirectory
    .appending(path: "horizon-review-thumbnails-\(UUID().uuidString)"))
  private let edits = MaskEditStore()
  private var submissions: SubmissionStore!
  private var queue: DecisionQueue!
  private var saver: MaskSaver!
  private var app: AppModel!
  private let listRunner = FakeRunner()

  /// 40×20, sky in the top `rows`.
  private func writeMask(rows: Int, to url: URL) throws {
    let image = try ImageFixtures.image(width: 40, height: 20, bits: 8, channels: 1) { _, y in [y < rows ? 255 : 0] }
    try ImageFixtures.write(image, to: url, type: .png)
  }

  private func entry(findings: [String], revised: Bool = false) -> [String: Any] {
    var mask: [String: Any] = ["file": "masks/m.png", "applies_to": "all", "precision": "exact", "tags": []]
    if revised { mask["revised"] = true }
    return ["id": "a", "folder": folder.path, "origin": "local", "can_decide": true, "precision": "exact",
            "kind": "stationary", "findings": ["lines": findings, "duplicate_of": [:], "first_fit": []],
            "frames": [["name": "f.png", "file": "frames/f.png"], ["name": "g.png", "file": "frames/g.png"]],
            "masks": [mask]]
  }

  private func respond(ok: Bool, message: String = "Saved.", submission: [String: Any]? = nil) throws {
    var answer: [String: Any] = ["ok": ok, "message": message, "output": ok ? "" : "details"]
    if let submission { answer["submission"] = submission }
    try JSONSerialization.data(withJSONObject: answer).write(to: root.appending(path: "answer.json"))
    try Data((ok ? "0" : "1").utf8).write(to: root.appending(path: "status"))
  }

  private func request() throws -> [String: Any] {
    let data = try Data(contentsOf: root.appending(path: "request.json"))
    return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  override func setUp() async throws {
    root = try ImageFixtures.folder(self)
    try FileManager.default.createDirectory(at: root.appending(path: "horizon_corpus"),
                                            withIntermediateDirectories: true)
    try Data(Self.script.utf8).write(to: root.appending(path: AppSettings.reviewScript))
    for name in ["frames/f.png", "frames/g.png"] {
      let frame = try ImageFixtures.image(width: 40, height: 20, bits: 8, channels: 3) { _, _ in [9, 9, 9] }
      try ImageFixtures.write(frame, to: folder.appending(path: name), type: .png)
    }
    try writeMask(rows: 5, to: folder.appending(path: "masks/m.png"))
    try Data("{}".utf8).write(to: folder.appending(path: "submission.json"))

    let settings = AppSettings(defaults: UserDefaults(suiteName: "horizon-review-\(UUID().uuidString)")!,
                               environment: ["STAR_HORIZON_CORPUS": root.appending(path: "corpus").path],
                               homeDirectory: "/Users/someone", loginItem: FakeLoginItem())
    settings.checkoutOverride = root.path
    app = AppModel()
    listRunner.answer(try SubmissionFixtures.answer([entry(findings: ["old finding"])]))
    submissions = SubmissionStore(model: app, settings: settings, runner: listRunner)
    await submissions.refresh()
    queue = makeQueue(FakeRunner())
    saver = MaskSaver(settings: settings, runner: ScriptRunner(), submissions: submissions, edits: edits,
                      queue: queue)
  }

  private var submission: Submission { submissions.submissions[0] }

  private func viewer() async -> ViewerModel {
    let model = ViewerModel(source: loader)
    model.setEditContext(MaskEditContext(store: edits, submission: "a"))
    model.resize(viewSize: CGSize(width: 40, height: 20), displayScale: 1)
    model.show(submission.viewerItems, selection: nil)
    await model.idle()
    return model
  }

  /// Turns the ten lower rows to sky with the line tool.
  private func paint(_ model: ViewerModel) {
    model.beginEditing()
    model.tool = .line
    model.pointerDown(at: model.transform.viewPoint(fromImage: CGPoint(x: 0, y: 15)), option: false)
    model.pointerDragged(to: model.transform.viewPoint(fromImage: CGPoint(x: 40, y: 15)), option: false)
    model.pointerUp()
  }

  private func skyRows(_ pixels: [UInt8]) -> Int { pixels.count { $0 != 0 } / 40 }

  func testSaveSendsTheMaskAndTheBuffer() async throws {
    let model = await viewer()
    paint(model)
    let buffer = try XCTUnwrap(model.currentEdit?.model.pixels)
    XCTAssertEqual(skyRows(buffer), 15)
    // one edit for the mask both frames share
    model.step(1)
    await model.idle()
    XCTAssertEqual(model.currentEdit?.model.pixels, buffer)
    try respond(ok: true, submission: entry(findings: [], revised: true))
    await saver.save("a", mask: "masks/m.png")?.value

    let sent = try request()
    XCTAssertEqual(sent["argv"] as? [String], ["revise", "--json"])
    XCTAssertEqual(sent["corpus"] as? String, root.appending(path: "corpus").path)
    XCTAssertEqual(sent["id"] as? String, "a")
    XCTAssertEqual(sent["mask"] as? String, "masks/m.png")
    XCTAssertNil(sent["revert"])
    let path = try XCTUnwrap(sent["from"] as? String)
    XCTAssertFalse(FileManager.default.fileExists(atPath: path), "the temporary file is deleted")
    XCTAssertFalse(FileManager.default.fileExists(atPath: (path as NSString).deletingLastPathComponent))

    let source = try XCTUnwrap(CGImageSourceCreateWithURL(root.appending(path: "received.png") as CFURL, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    XCTAssertEqual([image.width, image.height, image.bitsPerComponent, image.bitsPerPixel], [40, 20, 8, 8])
    let data = try XCTUnwrap(image.dataProvider?.data) as Data
    let received = (0..<20).flatMap { y in (0..<40).map { data[y * image.bytesPerRow + $0] } }
    XCTAssertEqual(received, buffer.map { $0 == 0 ? 0 : 255 })
  }

  func testAFailedSaveKeepsTheEditsAndTheUndoStack() async throws {
    let model = await viewer()
    paint(model)
    let buffer = try XCTUnwrap(model.currentEdit?.model.pixels)
    try respond(ok: false, message: "a drain pass is still running")
    await saver.save("a", mask: "masks/m.png")?.value

    XCTAssertEqual(saver.failures["a"],
                   MaskSaver.Failure(mask: "masks/m.png", message: "a drain pass is still running", output: "details"))
    XCTAssertFalse(edits.isSaving("a"))
    XCTAssertTrue(edits.isEdited("a", "masks/m.png"))
    XCTAssertEqual(submission.findings.lines, ["old finding"])
    model.beginEditing()
    XCTAssertEqual(model.currentEdit?.model.pixels, buffer)
    XCTAssertEqual(model.currentEdit?.model.canUndo, true)
    model.undo()
    XCTAssertEqual(model.currentEdit.map { skyRows($0.model.pixels) }, 5)
  }

  func testEditingAndDecidingAreLockedWhileSaving() async throws {
    let model = await viewer()
    paint(model)
    try respond(ok: false)
    let context = DecisionContext(model: app, store: submissions, queue: queue, edits: edits, saver: saver)
    var form = DecisionForm(submission)
    let task = try XCTUnwrap(saver.save("a", mask: "masks/m.png"))
    // locked at once, before the command has run
    XCTAssertTrue(edits.isSaving("a"))
    XCTAssertNil(saver.save("a", mask: "masks/m.png"))
    XCTAssertNil(saver.restore("a", mask: "masks/m.png"))
    model.undo()
    XCTAssertEqual(model.currentEdit.map { skyRows($0.model.pixels) }, 15)
    XCTAssertEqual(context.approveBlocked(submission, form), "Saving the mask…")
    context.deny(submission, &form)
    XCTAssertFalse(form.confirmingDeny)
    await task.value
    XCTAssertFalse(edits.isSaving("a"))
  }

  func testNothingIsSavedWithoutAnEditOrWithADecisionQueued() async throws {
    let model = await viewer()
    XCTAssertNil(saver.save("a", mask: "masks/m.png"))
    paint(model)
    let runner = FakeRunner()
    runner.hold()
    queue = makeQueue(runner)
    let settings = AppSettings(defaults: UserDefaults(suiteName: "horizon-review-\(UUID().uuidString)")!,
                               environment: [:], homeDirectory: "/Users/someone", loginItem: FakeLoginItem())
    saver = MaskSaver(settings: settings, runner: ScriptRunner(), submissions: submissions, edits: edits,
                      queue: queue)
    queue.add(.deny, submission, precision: nil, tags: [])
    XCTAssertNil(saver.save("a", mask: "masks/m.png"))
    XCTAssertNil(saver.restore("a", mask: "masks/m.png"))
    queue.remove("a")
    runner.release()
  }

  func testAfterASaveTheChecksAndTheMaskAreTheNewOnesAndApproveWorks() async throws {
    let model = await viewer()
    let decide = FakeRunner()
    decide.answer(answered(true, "done").output)
    let context = DecisionContext(model: app, store: submissions, queue: makeQueue(decide), edits: edits,
                                  saver: saver)
    var form = context.form(for: submission)
    form.setTag("snow", true, of: nil)
    context.keep(form, for: submission)
    paint(model)
    XCTAssertEqual(context.approveBlocked(submission, form), MaskEditStore.approveBlocked)

    // what the tool does: the mask and submission.json are rewritten
    try writeMask(rows: 15, to: root.appending(path: "new-mask.png"))
    try Data("{\"revised\": 1}".utf8).write(to: folder.appending(path: "submission.json"))
    try respond(ok: true, submission: entry(findings: ["new finding"], revised: true))
    let before = submission
    await saver.save("a", mask: "masks/m.png")?.value

    XCTAssertNil(saver.failures["a"])
    XCTAssertEqual(submission.findings.lines, ["new finding"])
    XCTAssertTrue(submission.isRevised(mask: "masks/m.png"))
    XCTAssertNotEqual(submission, before, "so the digest is read again")
    XCTAssertNil(edits.edit("a", "masks/m.png"), "the undo stack is gone")
    XCTAssertEqual(context.form(for: submission).tags, ["snow"], "the choices stay")
    model.show(submission.viewerItems, selection: nil)
    await model.idle()
    XCTAssertEqual(model.maskImage.map { skyRows($0.pixels) }, 15)

    // a listing made afterwards keeps the reload mark
    listRunner.answer(try SubmissionFixtures.answer([entry(findings: ["new finding"], revised: true)]))
    let marked = submission.maskRevision
    await submissions.refresh()
    XCTAssertEqual(submission.maskRevision, marked)

    XCTAssertNil(context.approveBlocked(submission, context.form(for: submission)))
    context.approve(submission, context.form(for: submission))
    try await eventually { decide.inputs.count == 1 }
  }

  func testAMaskSaveKeepsTheShownCameraAndNotes() async throws {
    var listed = entry(findings: [])
    listed["camera"] = "Sony a9"
    listed["camera_source"] = "name"
    listed["owner_notes"] = "mine"
    listRunner.answer(try SubmissionFixtures.answer([listed]))
    await submissions.refresh()
    let before = submission.catalog

    let fresh = try SubmissionList(json: Data(try SubmissionFixtures.answer([entry(findings: [])]).utf8))
    submissions.maskSaved("a", fresh.submissions[0])
    XCTAssertEqual(submission.catalog, before)
  }

  func testRestoreRunsWithRevertAndDropsTheEdit() async throws {
    let model = await viewer()
    paint(model)
    try respond(ok: true, message: "Restored.", submission: entry(findings: []))
    await saver.restore("a", mask: "masks/m.png")?.value
    let sent = try request()
    XCTAssertEqual(sent["revert"] as? Bool, true)
    XCTAssertNil(sent["from"])
    XCTAssertEqual(sent["mask"] as? String, "masks/m.png")
    XCTAssertFalse(edits.hasUnsaved("a"))
  }

  func testRevisedIsReadFromTheListing() throws {
    XCTAssertTrue(try SubmissionFixtures.submission(entry(findings: [], revised: true)).isRevised(mask: "masks/m.png"))
    XCTAssertFalse(try SubmissionFixtures.submission(entry(findings: [])).isRevised(mask: "masks/m.png"))
  }

  /// A file renamed over another with the same size and time is read again, and the old one is not kept.
  func testTheLoaderDropsAReplacedMask() async throws {
    let url = folder.appending(path: "masks/m.png")
    let file = FolderFile(folder: folder, path: "masks/m.png")
    let first = try await loader.mask(file)
    let bytes = await loader.cachedBytes
    let other = root.appending(path: "other.png")
    try writeMask(rows: 15, to: other)
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    XCTAssertEqual(rename(other.path, url.path), 0)
    try FileManager.default.setAttributes([.modificationDate: attributes[.modificationDate]!], ofItemAtPath: url.path)
    let second = try await loader.mask(file)
    XCTAssertEqual([skyRows(first.pixels), skyRows(second.pixels)], [5, 15])
    let after = await loader.cachedBytes
    XCTAssertEqual(after, bytes)
  }
}
