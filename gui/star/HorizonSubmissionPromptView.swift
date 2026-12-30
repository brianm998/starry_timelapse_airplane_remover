import SwiftUI
import ImageIO
import StarCore

/// The offer to send a corrected horizon (desktop `HorizonSubmissionPromptDialog`).  Esc is "Not now"; no button has Return,
/// so a stray key never sends anything.
struct HorizonSubmissionPromptView: View {
    @Bindable var model: HorizonSubmissionDialogModel
    @FocusState private var stripFocused: Bool

    static func tagName(_ tag: String) -> String { localized("ui.horizon_submission.tag.\(tag)") }

    static func title(_ count: Int) -> String {
        count > 1 ? localized("ui.horizon_submission.title_many", count) : localized("ui.horizon_submission.title")
    }

    /// Nothing for one horizon.
    static func setExplanation(_ count: Int) -> String? {
        count > 1 ? localized("ui.horizon_submission.set_explanation", count) : nil
    }

    static func precisionQuestion(_ count: Int) -> String {
        localized(count > 1 ? "ui.horizon_submission.precision_question_many" : "ui.horizon_submission.precision_question")
    }

    static func sendTitle(_ count: Int) -> String {
        count > 1 ? localized("ui.horizon_submission.send_many", count) : localized("ui.horizon_submission.send")
    }

    static func precisionNeededMessage(_ count: Int) -> String {
        localized(count > 1 ? "ui.horizon_submission.precision_needed.message_many"
                            : "ui.horizon_submission.precision_needed.message")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(Self.title(model.horizonCount))
                .font(.headline)
            if let explanation = Self.setExplanation(model.horizonCount) {
                Text(explanation)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("horizon_submission.set_explanation")
            }
            HorizonSubmissionPreview(image: model.preview, line: model.shownLine?.line ?? [],
                                     lineWidth: (model.shownLine ?? model.request.preview).width,
                                     lineHeight: (model.shownLine ?? model.request.preview).height)
                .frame(height: 220)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("horizon_submission.preview")
            if model.showsStrip {
                strip
            }
            if model.showsStrip {
                scope
            }
            precision
            Text(localized("ui.horizon_submission.tags"))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3),
                      alignment: .leading, spacing: 6) {
                ForEach(HorizonSubmissionPrompt.tags, id: \.self) { tag in
                    Toggle(Self.tagName(tag), isOn: Binding(get: { model.editedTags.contains(tag) },
                                                            set: { _ in model.toggle(tag: tag) }))
                        .toggleStyle(.checkbox)
                        // the family "horizon_submission.tag.*" of gherkin/ui/ids.json, one per tag
                        .accessibilityIdentifier("horizon_submission.tag.\(tag)")
                }
            }
            if model.isStationary {
                HStack(spacing: 8) {
                    Text(localized("ui.horizon_submission.extra_frames"))
                    ForEach(HorizonSubmissionPrompt.extraFrameChoices, id: \.self) { count in
                        // the family "horizon_submission.extra.*" of gherkin/ui/ids.json, one per count
                        choice(verbatim: "\(count)", selected: model.extraFrames == count) { model.extraFrames = count }
                            .accessibilityIdentifier("horizon_submission.extra.\(count)")
                    }
                }
                Toggle(localized("ui.horizon_submission.full_resolution"), isOn: $model.fullResolution)
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("horizon_submission.full_resolution")
            }
            if let estimateText {
                Text(estimateText)
                    .foregroundColor(.gray)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("horizon_submission.estimate")
            }
            Text(localized("ui.horizon_submission.licence"))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("horizon_submission.licence")
            HStack(spacing: 12) {
                Spacer()
                Button(localized("ui.horizon_submission.not_now")) { model.notNow() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("horizon_submission.not_now")
                Button(Self.sendTitle(model.horizonCount)) { model.send() }
                    .disabled(model.horizonCount == 0)
                    .accessibilityIdentifier("horizon_submission.send")
            }
        }
        .padding(20)
        .frame(width: 620)
        .onExitCommand { model.notNow() }
        .interactiveDismissDisabled()
        .onAppear { model.appear() }
        .starDialogStyle()
        // On the prompt view itself, not on edit mode. No button is the default, so Return sends nothing.
        .alert(localized("ui.horizon_submission.precision_needed.title"), isPresented: $model.askingPrecision) {
            Button(localized("ui.horizon_submission.exact")) { model.answerPrecisionExact() }
                .accessibilityIdentifier("horizon_submission.precision_needed.exact")
            Button(localized("ui.horizon_submission.approximate")) { model.answerPrecisionApproximate() }
                .accessibilityIdentifier("horizon_submission.precision_needed.approximate")
            Button(localized("ui.cancel"), role: .cancel) { model.cancelPrecisionQuestion() }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("horizon_submission.precision_needed.cancel")
        } message: {
            Text(Self.precisionNeededMessage(model.horizonCount))
        }
    }

    /// Every painted frame of a moving sequence: a click shows one large, its checkbox says whether it is sent.
    @ViewBuilder
    private var strip: some View {
        HStack {
            Text(localized("ui.horizon_submission.frame_position",
                           model.shownFrame, model.shownPosition, model.frames.count))
            Spacer()
            if !model.excluded.isEmpty {
                Button(localized("ui.horizon_submission.include_all")) { model.includeAll() }
                    .accessibilityIdentifier("horizon_submission.include_all")
            }
        }
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(model.frames, id: \.self) { frame in
                        cell(frame).id(frame)
                    }
                }
                .padding(3)
            }
            .frame(height: 118)
            .focusable()
            .focused($stripFocused)
            .onKeyPress(.leftArrow) { model.moveShown(by: -1); return .handled }
            .onKeyPress(.rightArrow) { model.moveShown(by: 1); return .handled }
            .onChange(of: model.shownFrame) { _, frame in scroll.scrollTo(frame) }
        }
    }

    /// The mark of a frame with details of its own, and its effective precision; empty for one that follows the set.
    static func overrideLabel(overridden: Bool, precision: HorizonSubmissionPrecision?) -> String {
        guard overridden else { return "" }
        switch precision {
        case .exact:       return "● " + localized("ui.horizon_submission.exact")
        case .approximate: return "● " + localized("ui.horizon_submission.approximate")
        case nil:          return "●"
        }
    }

    /// Whether the precision and tag controls are the set's or the shown frame's.
    private var scope: some View {
        HStack(spacing: 20) {
            choice(verbatim: localized("ui.horizon_submission.scope.all"), selected: model.scope == .allFrames) {
                model.scope = .allFrames
            }
            .accessibilityIdentifier("horizon_submission.scope.all")
            choice(verbatim: localized("ui.horizon_submission.scope.frame"), selected: model.scope == .thisFrame) {
                model.scope = .thisFrame
            }
            .accessibilityIdentifier("horizon_submission.scope.frame")
            Spacer()
            if model.overrides[model.shownFrame] != nil {
                Button(localized("ui.horizon_submission.use_set")) { model.useSetDetails() }
                    .accessibilityIdentifier("horizon_submission.use_set")
            }
        }
    }

    private func cell(_ frame: Int) -> some View {
        let included = !model.excluded.contains(frame)
        let line = model.lines[frame]
        return VStack(spacing: 4) {
            Button {
                stripFocused = true
                model.show(frame)
            } label: {
                HorizonSubmissionPreview(image: model.thumbnails[frame], line: line?.line ?? [],
                                         lineWidth: (line ?? model.request.preview).width,
                                         lineHeight: (line ?? model.request.preview).height)
                    .frame(width: 96, height: 64)
                    .opacity(included ? 1 : 0.35)
                    .overlay(Rectangle().stroke(Color.accentColor, lineWidth: model.shownFrame == frame ? 3 : 0))
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
            // the family "horizon_submission.frame.*" of gherkin/ui/ids.json, one per painted frame
            .accessibilityIdentifier("horizon_submission.frame.\(frame)")
            .accessibilityAddTraits(model.shownFrame == frame ? .isSelected : [])
            Toggle(isOn: Binding(get: { included }, set: { model.setIncluded(frame, $0) })) {
                Text(verbatim: "\(frame)")
            }
            .toggleStyle(.checkbox)
            .disabled(!model.canChoose)
            // the family "horizon_submission.include.*" of gherkin/ui/ids.json, one per painted frame
            .accessibilityIdentifier("horizon_submission.include.\(frame)")
            // always there, so marking a frame moves nothing
            Text(verbatim: Self.overrideLabel(overridden: model.overrides[frame] != nil,
                                              precision: model.precision(of: frame)))
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: 96, height: 14)
        }
        .onAppear { model.loadCell(frame) }
    }

    @ViewBuilder
    private var precision: some View {
        Text(Self.precisionQuestion(model.editsShownFrame ? 1 : model.horizonCount))
            .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 20) {
            choice(verbatim: localized("ui.horizon_submission.exact"), selected: model.editedPrecision == .exact) {
                model.choose(precision: .exact)
            }
            .accessibilityIdentifier("horizon_submission.precision.exact")
            choice(verbatim: localized("ui.horizon_submission.approximate"), selected: model.editedPrecision == .approximate) {
                model.choose(precision: .approximate)
            }
            .accessibilityIdentifier("horizon_submission.precision.approximate")
        }
        if model.precision(of: model.shownFrame) == .approximate {
            Text(localized("ui.horizon_submission.ground_instruction"))
                .foregroundColor(.yellow)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("horizon_submission.instruction")
            Button(localized("ui.horizon_submission.back_to_painting")) { model.backToPainting() }
                .accessibilityIdentifier("horizon_submission.back")
        }
    }

    private var estimateText: String? {
        switch model.estimate {
        case .estimating:         localized("ui.horizon_submission.estimating")
        case .ready(let size):    localized("ui.horizon_submission.estimate", size.frames,
                                            HorizonSubmissionPrompt.sizeText(size.bytes))
        case .failed(let reason): localized("ui.horizon_submission.estimate_failed", reason)
        case .noSelection:        nil
        }
    }

    private func choice(verbatim title: String, selected: Bool, _ select: @escaping () -> Void) -> some View {
        Button(action: select) {
            HStack(spacing: 5) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundColor(.blue)
                Text(verbatim: title)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The frame with the saved horizon drawn over it.
struct HorizonSubmissionPreview: View {
    let image: CGImage?
    let line: [Int?]
    let lineWidth: Int
    let lineHeight: Int

    /// The picture's size, drawn as large as `space` allows.
    static func fitted(width: Int, height: Int, in space: CGSize) -> CGRect {
        guard width > 0, height > 0 else { return .zero }
        let scale = min(space.width / CGFloat(width), space.height / CGFloat(height))
        let size = CGSize(width: CGFloat(width) * scale, height: CGFloat(height) * scale)
        return CGRect(x: (space.width - size.width) / 2, y: (space.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// The line scaled into `rect`, broken where a column has no horizon.
    static func path(line: [Int?], width: Int, height: Int, in rect: CGRect) -> Path {
        var path = Path()
        guard width > 0, height > 0 else { return path }
        var drawing = false
        for (x, y) in line.enumerated() {
            guard let y else { drawing = false; continue }
            let point = CGPoint(x: rect.minX + CGFloat(x) * rect.width / CGFloat(width),
                                y: rect.minY + CGFloat(y) * rect.height / CGFloat(height))
            if drawing { path.addLine(to: point) } else { path.move(to: point) }
            drawing = true
        }
        return path
    }

    /// The frame at `path`, shrunk so that neither side is over `maxPixelSize`.
    static func load(_ path: String, maxPixelSize: Int) async -> CGImage? {
        await Task.detached(priority: .userInitiated) { () -> CGImage? in
            let url = URL(fileURLWithPath: path) as CFURL
            guard let source = CGImageSourceCreateWithURL(url, nil) else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }.value
    }

    var body: some View {
        Canvas { context, size in
            let rect = Self.fitted(width: lineWidth, height: lineHeight, in: size)
            if let image {
                context.draw(Image(decorative: image, scale: 1), in: rect)
            } else {
                context.fill(Path(rect), with: .color(Color(white: 0.15)))
            }
            context.stroke(Self.path(line: line, width: lineWidth, height: lineHeight, in: rect),
                           with: .color(.green), lineWidth: 2)
        }
    }
}
