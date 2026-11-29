import SwiftUI
import StarCore

/// "Help improve horizon detection": whether star may ask to send a painted horizon to its developer.  The user opts in, and nothing
/// here sends anything.  Kept in `~/.star.userprefs.json` (`UserPreferences.horizonSubmissionPreference`), which the Kotlin client reads
/// and writes too; both are checked against `gherkin/ui/vectors/horizonSubmission.json`.
enum HorizonSubmissionPreference: String, Sendable {
    /// The one-time question has not been answered.  Nothing is asked or sent until it is.
    case unset
    case ask
    case never

    /// Anything but the two answers, including a value a newer version wrote, is no answer.
    init(stored: String?) {
        self = stored.flatMap(HorizonSubmissionPreference.init(rawValue:)) ?? .unset
    }

    /// What the file holds: no key at all for `unset`.
    var stored: String? { self == .unset ? nil : rawValue }

    static let privacyURL = "\(STAR_SOURCE_URL)/blob/develop/PRIVACY.md"
}

/// The one gate in front of the horizon submission prompt, and the one-time question that opens it.
///
/// The prompt is offered through `offer`: with no answer yet the question is shown first, and the prompt is held until it is answered.
@MainActor @Observable
final class HorizonSubmissionQuestion {
    private let read: @MainActor () -> HorizonSubmissionPreference
    private let write: @MainActor (HorizonSubmissionPreference) -> Void
    private var held: (@MainActor () -> Void)?

    /// Whether the question is on screen.
    private(set) var isShowing = false

    init(read: @escaping @MainActor () -> HorizonSubmissionPreference,
         write: @escaping @MainActor (HorizonSubmissionPreference) -> Void) {
        self.read = read
        self.write = write
    }

    /// Over the app's own preferences.
    convenience init() {
        self.init(read: { UserPreferencesStore.shared.preferences.horizonSubmission },
                  write: { UserPreferencesStore.shared.preferences.horizonSubmission = $0 })
    }

    /// Run `prompt` if the user wants to be asked, drop it if they do not, and ask which it is if they have not said.  Offered again
    /// while the question is up, the newer prompt replaces the held one.
    func offer(_ prompt: @escaping @MainActor () -> Void) {
        switch read() {
        case .ask:
            prompt()
        case .never:
            break
        case .unset:
            held = prompt
            isShowing = true
        }
    }

    /// The question's answer: `ask` for "Ask each time", false for "Never".
    func answer(ask: Bool) {
        guard isShowing else { return }
        let prompt = held
        held = nil
        isShowing = false
        write(ask ? .ask : .never)
        if ask { prompt?() }
    }
}

/// The one-time question.  Never is the default and what Esc answers, so a stray key never opts in.
struct HorizonSubmissionQuestionView: View {
    let answer: (_ ask: Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(localized("ui.horizon_submission.question"))
                .font(.headline)
            Text(localized("ui.horizon_submission.explanation"))
                .fixedSize(horizontal: false, vertical: true)
            Text(localized("ui.horizon_submission.change_later"))
                .foregroundColor(.gray)
                .fixedSize(horizontal: false, vertical: true)
            Link(localized("ui.horizon_submission.privacy"), destination: URL(string: HorizonSubmissionPreference.privacyURL)!)
                .accessibilityIdentifier("horizon_question.privacy")
            HStack(spacing: 12) {
                Spacer()
                Button(localized("ui.horizon_submission.ask")) { answer(true) }
                    .accessibilityIdentifier("horizon_question.ask")
                Button(localized("ui.horizon_submission.never")) { answer(false) }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("horizon_question.never")
            }
        }
        .padding(24)
        .frame(width: 460)
        // A button takes one keyboard shortcut, and Never already has Return: this one hears Esc.
        .background {
            Button(action: { answer(false) }) { EmptyView() }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .onExitCommand { answer(false) }
        .interactiveDismissDisabled()
        .starDialogStyle()
    }
}

/// The preference on the Preferences screen.  Neither choice is selected until one has been made.
struct HorizonSubmissionPreferenceCard: View {
    let selected: HorizonSubmissionPreference
    let select: (HorizonSubmissionPreference) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(localized("ui.help_improve_horizon_detection"))
                .font(.headline)
                .foregroundColor(.white)
            Text(localized("ui.horizon_submission.explanation"))
                .foregroundColor(.white)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
            if selected == .unset {
                Text(localized("ui.not_set"))
                    .foregroundColor(.gray)
                    .font(.caption)
            }
            HStack(spacing: 20) {
                choice(.ask, localized("ui.horizon_submission.ask"))
                    .accessibilityIdentifier("preferences.horizon_submission.ask")
                choice(.never, localized("ui.horizon_submission.never"))
                    .accessibilityIdentifier("preferences.horizon_submission.never")
            }
            Link(localized("ui.horizon_submission.privacy"), destination: URL(string: HorizonSubmissionPreference.privacyURL)!)
                .accessibilityIdentifier("preferences.horizon_submission.privacy")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(red: 0.12, green: 0.12, blue: 0.12))
        .cornerRadius(6)
    }

    private func choice(_ value: HorizonSubmissionPreference, _ title: String) -> some View {
        Button(action: { select(value) }) {
            HStack(spacing: 6) {
                Image(systemName: selected == value ? "largecircle.fill.circle" : "circle")
                    .foregroundColor(.blue)
                Text(title)
                    .foregroundColor(.white)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityAddTraits(selected == value ? .isSelected : [])
    }
}
