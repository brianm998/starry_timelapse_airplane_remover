import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import StarCore
import StarDaemonMessages
import SwiftProtobuf
import logging

// Ensure a frame's outlier groups are in memory before an outlier op. They are not there on a frame of a
// reopened sequence, nor on one a run or the session's window (`SessionOutlierWindow.swift`) released; this
// reloads them from the persisted binary (no-op when already loaded, or when the frame has no outliers on
// disk). Mirrors the macOS app reloading outliers via FrameViewModel.setOutlierGroups when entering a frame.
// Shared by the Outlier.* and Frame.GetOutlierLabelImage handlers. Call it inside `Session.usingOutliers`,
// so they are not released while in use.
// Throws when the saved file is there and cannot be read (`OutlierFileUnreadable`), which the client is told as
// an error: "not ready" would have it ask again for ever.
func ensureOutliersLoaded(_ frame: FrameAirplaneRemover) async throws {
    if await frame.getOutlierGroups() == nil {
        try await frame.loadOutliers(loadOnly: true)
    }
}

/// The decision tree sweep's answer, gathered frame by frame.
private actor FrameInfos {
    var frames: [Star_V1_FrameInfo] = []
    func append(_ info: Star_V1_FrameInfo) { frames.append(info) }
}

enum OutlierHandlers {

    // Write the frame's finished image from its current decisions (the macOS "Render this frame") and
    // return the preview of what was written.  nil if it could not be written.
    private static func renderPreview(session: Session, frame: FrameAirplaneRemover) async -> Star_V1_ImageRef? {
        try? await ensureOutliersLoaded(frame) // the save loads them again, and fails there
        guard await session.renderNow(frame) else { return nil }
        return await PreviewFiles.ref(for: frame, mode: .final)
    }

    /// One frame of a multi-frame decision that failed; the answer still tells what the others did.
    private static func frameError(_ frameIndex: Int, _ error: Error) -> Star_V1_FrameError {
        var ret = Star_V1_FrameError()
        ret.frameIndex = Int32(frameIndex)
        ret.message = "\(error)"
        return ret
    }

    // Make an edit of one frame and record it as edited, also when the edit throws: it has been made
    // in memory by then, and its decisions still want saving.
    private static func edit(_ frame: FrameAirplaneRemover, of session: Session,
                             _ body: () async throws -> Void) async throws {
        do {
            try await body()
        } catch {
            await frame.markAsChanged()
            await session.frameEdited(frame)
            throw error
        }
        await frame.markAsChanged()
        await session.frameEdited(frame)
    }

    // Re-run the decision-tree classifier over one frame's outlier groups.
    static func applyDecisionTree(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        do {
            let req = try Star_V1_ApplyDecisionTreeRequest(serializedBytes: payload)
            guard let session = await sessions.get(id: req.sessionID) else {
                await transport.sendError(id: id, message: "session not found", code: 404); return
            }
            guard let frame = await session.frame(at: Int(req.frameIndex)) else {
                await transport.sendError(id: id, message: "frame index out of range", code: 404); return
            }
            try await session.usingOutliers(at: Int(req.frameIndex)) {
                try await ensureOutliersLoaded(frame)
                await frame.loadOutliersWithNeighbours() // the features read them
                let minSize = req.minimumSize > 0 ? Int(req.minimumSize) : nil
                try await edit(frame, of: session) {
                    if req.autoOnly {
                        try await frame.applyDecisionTreeToAutoSelectedOutliers(includingTrash: req.includingTrash, overwrite: req.overwrite, minimumSize: minSize)
                    } else {
                        await frame.applyDecisionTreeToAllOutliers(overwrite: req.overwrite, minimumSize: minSize)
                    }
                }
                var resp = Star_V1_ApplyDecisionTreeResponse()
                resp.frame = await session.frameInfo(frame, outlierGroups: await frame.getOutlierGroups())
                if req.rerender, let ref = await renderPreview(session: session, frame: frame) {
                    resp.preview = ref
                }
                try await transport.respond(id: id, payload: resp.serializedData())
            }
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }

    // Keep All / Remove All / Clear Undecided: set every outlier of one frame (macOS `userSelectAllOutliers` /
    // `userSelectUndecidedOutliers`), including the trash when asked to.
    static func setAll(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        do {
            let req = try Star_V1_SetAllOutliersRequest(serializedBytes: payload)
            guard let session = await sessions.get(id: req.sessionID) else {
                await transport.sendError(id: id, message: "session not found", code: 404); return
            }
            guard let frame = await session.frame(at: Int(req.frameIndex)) else {
                await transport.sendError(id: id, message: "frame index out of range", code: 404); return
            }
            try await session.usingOutliers(at: Int(req.frameIndex)) {
                try await ensureOutliersLoaded(frame)
                try await edit(frame, of: session) {
                    if req.undecidedOnly {
                        _ = try await frame.userSelectUndecidedOutliers(toShouldRemove: req.shouldRemove, includingTrash: req.includingTrash)
                    } else {
                        _ = try await frame.userSelectAllOutliers(toShouldRemove: req.shouldRemove, includingTrash: req.includingTrash)
                    }
                }
                // frameEdited only warns when the decisions cannot be written: tell the client the edit failed
                try await frame.saveOutliersRemoveReasons()
                var resp = Star_V1_SetOutlierDecisionsResponse()
                resp.frame = await session.frameInfo(frame, outlierGroups: await frame.getOutlierGroups())
                try await transport.respond(id: id, payload: resp.serializedData())
            }
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }

    // Re-run the decision-tree classifier over every frame's outlier groups.
    static func applyDecisionTreeAllFrames(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        do {
            let req = try Star_V1_ApplyDecisionTreeAllFramesRequest(serializedBytes: payload)
            guard let session = await sessions.get(id: req.sessionID) else {
                await transport.sendError(id: id, message: "session not found", code: 404); return
            }
            try await session.usingOutliers(at: nil) {
                let minSize = req.minimumSize > 0 ? Int(req.minimumSize) : nil
                let count = await session.frameCount
                var frames: [FrameAirplaneRemover] = []
                for i in 0..<count {
                    if let frame = await session.frame(at: i) { frames.append(frame) }
                }
                let collected = FrameInfos()
                await applyDecisionTreeSweep(
                  over: frames, overwrite: req.overwrite, minimumSize: minSize,
                  mayRelease: { _, loadedHere in loadedHere }, // the window decides about the rest, afterwards
                  visited: { frame, changed in
                      if changed { await session.frameEdited(frame) }
                      await collected.append(await session.frameInfo(frame, outlierGroups: await frame.getOutlierGroups()))
                  })
                var resp = Star_V1_ApplyDecisionTreeAllFramesResponse()
                resp.frames = await collected.frames
                try await transport.respond(id: id, payload: resp.serializedData())
            }
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }

    // Bulk keep/remove for outliers inside a rectangular AREA across a frame range.
    static func setDecisionsInArea(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        do {
            let req = try Star_V1_SetOutlierDecisionsInAreaRequest(serializedBytes: payload)
            guard let session = await sessions.get(id: req.sessionID) else {
                await transport.sendError(id: id, message: "session not found", code: 404); return
            }
            try await session.usingOutliers(at: nil) {
                let count = await session.frameCount
                let start = max(0, Int(req.startIndex)), end = min(count - 1, Int(req.endIndex))
                let a = CGPoint(x: req.startLocation.x, y: req.startLocation.y)
                let b = CGPoint(x: req.endLocation.x, y: req.endLocation.y)
                var resp = Star_V1_MultiFrameDecisionsResponse()
                var changed: [FrameAirplaneRemover] = []
                if start <= end {
                    for i in start...end {
                        guard let frame = await session.frame(at: i) else { continue }
                        // a frame that cannot be read does not stop the others being edited
                        do {
                            try await ensureOutliersLoaded(frame)
                        } catch {
                            resp.errors.append(frameError(i, error))
                            continue
                        }
                        let didChange: Bool
                        if req.overlapping {
                            // For each group touching the area, propagate the decision to groups overlapping it.
                            didChange = await frame.foreachOutlierGroupMulti(between: a, and: b, includingTrash: req.includingTrash) { group, _ in
                                await frame.userSelectAllOutliers(toShouldRemove: req.shouldRemove, overlapping: group)
                            }
                        } else {
                            // a frame that cannot be written does not stop the others being edited
                            do {
                                didChange = try await frame.userSelectAllOutliers(toShouldRemove: req.shouldRemove, between: a, and: b, includingTrash: req.includingTrash)
                            } catch {
                                resp.errors.append(frameError(i, error))
                                didChange = true // only a write of what changed throws
                            }
                        }
                        if didChange {
                            await session.frameEdited(frame)
                            changed.append(frame)
                        }
                        resp.frames.append(await session.frameInfo(frame, outlierGroups: await frame.getOutlierGroups()))
                    }
                }
                // Every edit is made before the first frame is rendered: rendering gives up this request's turn.
                if req.rerender {
                    for frame in changed {
                        if let ref = await renderPreview(session: session, frame: frame) { resp.previews.append(ref) }
                    }
                }
                try await transport.respond(id: id, payload: resp.serializedData())
            }
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }

    // Bulk keep/remove for outliers OVERLAPPING a reference group, across a frame range.
    static func setDecisionsOverlapping(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        do {
            let req = try Star_V1_SetOutlierDecisionsOverlappingRequest(serializedBytes: payload)
            guard let session = await sessions.get(id: req.sessionID) else {
                await transport.sendError(id: id, message: "session not found", code: 404); return
            }
            guard let refFrame = await session.frame(at: Int(req.referenceFrame)) else {
                await transport.sendError(id: id, message: "reference frame out of range", code: 404); return
            }
            try await session.usingOutliers(at: Int(req.referenceFrame)) {
                try await ensureOutliersLoaded(refFrame)
                // a group id is 16 bits on disk; the wire field is 32, so a larger one cannot name a group
                guard let refGroupID = UInt16(exactly: req.referenceGroupID) else {
                    await transport.sendError(id: id, message: "reference outlier group id out of range", code: 400); return
                }
                guard let refGroups = await refFrame.getOutlierGroups(),
                      let refGroup = await refGroups.get(with: refGroupID) else {
                    await transport.sendError(id: id, message: "reference outlier group not found", code: 404); return
                }
                let count = await session.frameCount
                let start = max(0, Int(req.startIndex)), end = min(count - 1, Int(req.endIndex))
                var resp = Star_V1_MultiFrameDecisionsResponse()
                var changed: [FrameAirplaneRemover] = []
                if start <= end {
                    for i in start...end {
                        guard let frame = await session.frame(at: i) else { continue }
                        // a frame that cannot be read does not stop the others being edited
                        do {
                            try await ensureOutliersLoaded(frame)
                        } catch {
                            resp.errors.append(frameError(i, error))
                            continue
                        }
                        if await frame.userSelectAllOutliers(toShouldRemove: req.shouldRemove, overlapping: refGroup) {
                            await session.frameEdited(frame)
                            changed.append(frame)
                        }
                        resp.frames.append(await session.frameInfo(frame, outlierGroups: await frame.getOutlierGroups()))
                    }
                }
                // Every edit is made before the first frame is rendered: rendering gives up this request's turn.
                if req.rerender {
                    for frame in changed {
                        if let ref = await renderPreview(session: session, frame: frame) { resp.previews.append(ref) }
                    }
                }
                try await transport.respond(id: id, payload: resp.serializedData())
            }
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }

    // Single-frame area editing tools (razor / shovel / trash / get-from-trash). Each acts on the
    // rectangle [start_location, end_location] of [frame_index]; mirrors the macOS FrameEditView drag.
    static func applyAreaTool(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        do {
            let req = try Star_V1_ApplyOutlierAreaToolRequest(serializedBytes: payload)
            guard let session = await sessions.get(id: req.sessionID) else {
                await transport.sendError(id: id, message: "session not found", code: 404); return
            }
            guard let frame = await session.frame(at: Int(req.frameIndex)) else {
                await transport.sendError(id: id, message: "frame index out of range", code: 404); return
            }
            try await session.usingOutliers(at: Int(req.frameIndex)) {
                try await ensureOutliersLoaded(frame)
                let a = CGPoint(x: req.startLocation.x, y: req.startLocation.y)
                let b = CGPoint(x: req.endLocation.x, y: req.endLocation.y)
                let bounds = BoundingBox(between: a, and: b)

                // Each StarCore op persists (writes the outliers binary) and marks the frame as needed itself,
                // EXCEPT dumpInTrash — so only the TRASH branch writes/marks here (mirrors macOS, where
                // FrameViewModel.dumpInTrash writes the binary while applyRazor/promoteDust do it internally).
                switch req.tool {
                case .areaToolRazor:
                    // applyRazor writes the binary, markAsChanged, and updateCombineSubjects internally (when it changes anything).
                    try await frame.applyRazor(in: bounds, includingTrash: req.includingTrash)
                case .areaToolShovel:
                    // findOutliers(within:) writes the binary; mirror macOS by completing the frame and marking it changed.
                    try await frame.findOutliers(within: bounds)
                    await frame.set(state: .complete)
                    await frame.markAsChanged()
                case .areaToolTrash:
                    if let groups = await frame.getOutlierGroups() {
                        if req.groupID > 0 {
                            // Single-tap: dump exactly the tapped group by id. Use the array overload — the single
                            // dumpInTrash(_:) only adds to trash without removing from members. macOS likewise passes
                            // a 1-element array (FrameViewModel.dumpInTrash(_ badGroup:) → OutlierGroups.dumpInTrash([…])).
                            // an id that does not fit in 16 bits names no group (and must not trap)
                            if let tappedID = UInt16(exactly: req.groupID),
                               let g = await groups.get(with: tappedID) { await groups.dumpInTrash([g]) }
                        } else {
                            // Drag: dump every member group whose bounding box is fully inside the rectangle (macOS dumpInTrash(between:and:)).
                            let inside = await groups.getMembers().values.filter { bounds.contains(other: $0.bounds) }
                            await groups.dumpInTrash(Array(inside))
                        }
                        await frame.updateCombineSubjects()
                        await frame.markAsChanged()
                        // a write that fails goes back to the client, or the group is silently back on reopen
                        try await groups.writeOutliersBinary(to: await frame.outliersDirname)
                    }
                case .areaToolExtractTrash:
                    // promoteDust writes the binary, markAsChanged, and updateCombineSubjects internally.
                    _ = try await frame.promoteDust(in: bounds)
                case .areaToolUnspecified, .UNRECOGNIZED:
                    await transport.sendError(id: id, message: "unspecified area tool", code: 400); return
                }

                await session.frameEdited(frame)

                var resp = Star_V1_ApplyOutlierAreaToolResponse()
                resp.frame = await session.frameInfo(frame, outlierGroups: await frame.getOutlierGroups())
                if req.rerender, let ref = await renderPreview(session: session, frame: frame) {
                    resp.preview = ref
                }
                try await transport.respond(id: id, payload: resp.serializedData())
            }
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }

    /// A group as the client sees it: its size, bounds, decision and (worked out now, if it had not been) its line.
    static func protoGroup(_ group: OutlierGroup) async -> Star_V1_OutlierGroup {
        var pg = Star_V1_OutlierGroup()
        pg.id = UInt32(group.id)
        pg.size = UInt64(group.size)
        pg.bounds = Mapping.protoBoundingBox(group.bounds)
        pg.brightness = UInt64(group.brightness)
        let rr = await group.shouldRemove()
        pg.shouldRemove = Mapping.protoRemoveReason(rr)

        if let rr, case .fromClassifier(let score) = rr {
            pg.classificationScore = score
        }

        if let line = await group.line() { pg.line = Mapping.protoLine(line) }
        return pg
    }

    static func list(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        do {
            let req = try Star_V1_FrameRef(serializedBytes: payload)
            guard let session = await sessions.get(id: req.sessionID) else {
                await transport.sendError(id: id, message: "session not found", code: 404); return
            }
            guard let frame = await session.frame(at: Int(req.frameIndex)) else {
                await transport.sendError(id: id, message: "frame index out of range", code: 404); return
            }
            try await session.usingOutliers(at: Int(req.frameIndex)) {
                try await ensureOutliersLoaded(frame)
                guard let groups = await frame.getOutlierGroups() else {
                    await transport.sendError(id: id, message: "outlier groups not yet loaded", code: StdioTransport.notReadyCode); return
                }
                var list = Star_V1_OutlierGroupList()
                for group in await groups.members.values {
                    list.groups.append(await protoGroup(group))
                }
                try await transport.respond(id: id, payload: list.serializedData())
            }
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }

    /// The frame's trashed groups, which `Outlier.List` leaves out: what an Information box lists as well while Show Trash is on.
    static func listTrash(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        do {
            let req = try Star_V1_FrameRef(serializedBytes: payload)
            guard let session = await sessions.get(id: req.sessionID) else {
                await transport.sendError(id: id, message: "session not found", code: 404); return
            }
            guard let frame = await session.frame(at: Int(req.frameIndex)) else {
                await transport.sendError(id: id, message: "frame index out of range", code: 404); return
            }
            try await session.usingOutliers(at: Int(req.frameIndex)) {
                try await ensureOutliersLoaded(frame)
                guard let groups = await frame.getOutlierGroups() else {
                    await transport.sendError(id: id, message: "outlier groups not yet loaded", code: StdioTransport.notReadyCode); return
                }
                var list = Star_V1_OutlierGroupList()
                for group in await groups.getTrash().values {
                    list.groups.append(await protoGroup(group))
                }
                try await transport.respond(id: id, payload: list.serializedData())
            }
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }

    // What the outlier window tabulates: every decision-tree feature of each requested group of a frame, and the classifier's score.
    static func getFeatures(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        do {
            let req = try Star_V1_GetOutlierFeaturesRequest(serializedBytes: payload)
            guard let session = await sessions.get(id: req.sessionID) else {
                await transport.sendError(id: id, message: "session not found", code: 404); return
            }
            guard let frame = await session.frame(at: Int(req.frameIndex)) else {
                await transport.sendError(id: id, message: "frame index out of range", code: 404); return
            }
            try await session.usingOutliers(at: Int(req.frameIndex)) {
                try await ensureOutliersLoaded(frame)
                await frame.loadOutliersWithNeighbours() // the features read them
                guard let groups = await frame.getOutlierGroups() else {
                    await transport.sendError(id: id, message: "outlier groups not yet loaded", code: StdioTransport.notReadyCode); return
                }
                let members = await groups.members
                let wanted: [OutlierGroup]
                if req.groupIds.isEmpty {
                    wanted = Array(members.values)
                } else {
                    // a named group may be in the trash (`Outlier.ListTrash`)
                    let trash = await groups.getTrash()
                    wanted = req.groupIds.compactMap { UInt16(exactly: $0).flatMap { members[$0] ?? trash[$0] } }
                }
                var resp = Star_V1_OutlierFeaturesResponse()
                resp.rows = await featureRows(for: wanted, classifier: await currentClassifier.get(for: .all))
                try await transport.respond(id: id, payload: resp.serializedData())
            }
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }

    /// One row per group, in group id order: its value for every `OutlierGroupFeature` (keyed by the feature's name) and the
    /// classifier's score for it (0 without a classifier).  The groups are worked out side by side; each caches what it computes.
    static func featureRows(for groups: [OutlierGroup], classifier: (any OutlierGroupClassifier)?) async -> [Star_V1_OutlierFeatureRow] {
        // reads other frames' originals: once for the frame rather than once for each group below
        await SkyPersistence.prepare(groups)
        var rows = await withTaskGroup(of: Star_V1_OutlierFeatureRow.self) { tasks in
            for group in groups {
                tasks.addTask {
                    var row = Star_V1_OutlierFeatureRow()
                    row.groupID = UInt32(group.id)
                    for feature in OutlierGroupFeature.allCases {
                        row.features[feature.rawValue] = await group.decisionTreeValueAsync(for: feature)
                    }
                    if let classifier { row.classification = await classifier.classification(of: group) }
                    return row
                }
            }
            var rows: [Star_V1_OutlierFeatureRow] = []
            for await row in tasks { rows.append(row) }
            return rows
        }
        rows.sort { $0.groupID < $1.groupID }
        return rows
    }

    static func setDecisions(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        do {
            let req = try Star_V1_SetOutlierDecisionsRequest(serializedBytes: payload)
            guard let session = await sessions.get(id: req.sessionID) else {
                await transport.sendError(id: id, message: "session not found", code: 404); return
            }
            guard let frame = await session.frame(at: Int(req.frameIndex)) else {
                await transport.sendError(id: id, message: "frame index out of range", code: 404); return
            }
            try await session.usingOutliers(at: Int(req.frameIndex)) {
                try await ensureOutliersLoaded(frame)
                guard let groups = await frame.getOutlierGroups() else {
                    await transport.sendError(id: id, message: "outlier groups not yet loaded", code: StdioTransport.notReadyCode); return
                }

                let membersDict = await groups.members

                for decision in req.decisions {
                    if let groupID = UInt16(exactly: decision.groupID),
                       let group = membersDict[groupID],
                       let reason = Mapping.removeReason(from: decision.decision) {
                        _ = await group.shouldRemove(reason)
                    }
                }

                await frame.markAsChanged()
                await session.frameEdited(frame)

                var resp = Star_V1_SetOutlierDecisionsResponse()
                resp.frame = await session.frameInfo(frame, outlierGroups: groups)

                if req.rerender, let ref = await renderPreview(session: session, frame: frame) {
                    resp.preview = ref
                }

                try await transport.respond(id: id, payload: resp.serializedData())
            }
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }

    // The macOS "Render this frame": write the finished image from the frame's current decisions, and
    // answer with its preview.
    static func renderFrame(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        do {
            let req = try Star_V1_FrameRef(serializedBytes: payload)
            guard let session = await sessions.get(id: req.sessionID) else {
                await transport.sendError(id: id, message: "session not found", code: 404); return
            }
            guard let frame = await session.frame(at: Int(req.frameIndex)) else {
                await transport.sendError(id: id, message: "frame index out of range", code: 404); return
            }
            try await session.usingOutliers(at: Int(req.frameIndex)) {
                guard let ref = await renderPreview(session: session, frame: frame) else {
                    await transport.sendError(id: id, message: "frame \(req.frameIndex) could not be rendered"); return
                }
                try await transport.respond(id: id, payload: ref.serializedData())
            }
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }
}
