import AppKit
import SwiftUI

/// Borderless always-on-top panel that doesn't steal focus from the call app.
final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The "call detected" prompt, the recording indicator and the "Summarize this meeting?" question,
/// stacked in the top-right corner.
@MainActor
final class FloatingPanels {
    private var promptPanel: FloatingPanel?
    private var hudPanel: FloatingPanel?
    private var summaryPanel: FloatingPanel?

    func showPrompt<V: View>(_ view: V) {
        promptPanel?.close()
        promptPanel = make(view)
        layout()
    }

    func hidePrompt() {
        promptPanel?.close()
        promptPanel = nil
        layout()
    }

    func showHUD<V: View>(_ view: V) {
        hudPanel?.close()
        hudPanel = make(view)
        layout()
    }

    func hideHUD() {
        hudPanel?.close()
        hudPanel = nil
        layout()
    }

    func showSummaryQuestion<V: View>(_ view: V) {
        summaryPanel?.close()
        summaryPanel = make(view)
        layout()
    }

    func hideSummaryQuestion() {
        summaryPanel?.close()
        summaryPanel = nil
        layout()
    }

    private func make<V: View>(_ view: V) -> FloatingPanel {
        let hosting = NSHostingView(rootView: view.modifier(DragsWindow()))
        let size = hosting.fittingSize
        let panel = FloatingPanel(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        // Keep Hootnote's own UI out of screen shares and recordings.
        panel.sharingType = .none
        panel.contentView = hosting
        panel.orderFrontRegardless()
        return panel
    }

    private func layout() {
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        var top = visible.maxY - 10
        for panel in [hudPanel, promptPanel, summaryPanel].compactMap({ $0 }) {
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: visible.maxX - size.width - 10, y: top - size.height))
            top -= size.height + 8
        }
    }
}

/// Lets a floating panel be dragged from anywhere that isn't a control. On macOS 27, dragging the
/// background (isMovableByWindowBackground) stopped moving these panels, so from macOS 15 on
/// SwiftUI's window drag gesture moves them instead. Buttons keep their clicks.
private struct DragsWindow: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content
                .gesture(WindowDragGesture())
                // The panel never activates the app, so take the drag on the first click.
                .allowsWindowActivationEvents(true)
        } else {
            content
        }
    }
}

// MARK: - Call detected prompt

struct CallPromptView: View {
    @EnvironmentObject var state: AppState
    let app: MeetingApp
    let isSwitch: Bool
    /// The calendar has this call's meeting link, so Hootnote can join it as a notetaker before recording.
    var offersNotetaker = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Rectangle().fill(Theme.ruleStrong).frame(height: 2)
            HStack(alignment: .top, spacing: 12) {
                AppIcon(app: app, size: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.isBrowser ? "Call detected in \(app.name)" : "\(app.name) call detected")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text(isSwitch ? "Stop the current recording and record this call instead?"
                         : offersNotetaker ? "Record and transcribe this call? With the notetaker, Hootnote joins the call first, where everyone can see it, and recording starts once it's in."
                         : "Record and transcribe this call? It stays on this Mac. Let others know you're recording.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !offersNotetaker { buttons.padding(.top, 8) }
                }
            }
            // Three choices need the panel's whole width.
            if offersNotetaker { buttons }
        }
        .padding(14)
        .frame(width: offersNotetaker ? 410 : 350)
        .background(Theme.ground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.rule))
    }
}

extension CallPromptView {
    private var buttons: some View {
        HStack(spacing: 8) {
            if offersNotetaker {
                // No Return-key shortcut here: a stray keypress shouldn't send a guest into a meeting.
                Button("Record with notetaker") { state.acceptPromptWithNotetaker() }
                    .buttonStyle(PillButtonStyle(fill: Theme.signal, foreground: Theme.onSignal))
                    .help("Hootnote joins as “\(state.settings.notetakerName)”. Recording starts once it's in the call.")
                Button("Record only") { state.acceptPrompt(always: false) }
                    .buttonStyle(PillButtonStyle(fill: Theme.rule, foreground: Theme.ink))
                    .help("Record without Hootnote joining the call")
            } else {
                Button {
                    state.acceptPrompt(always: false)
                } label: {
                    Label("Record", systemImage: "record.circle.fill")
                }
                .buttonStyle(PillButtonStyle(fill: Theme.signal, foreground: Theme.onSignal))
                .keyboardShortcut(.defaultAction)
            }
            Button("Not now") { state.declinePrompt() }
                .buttonStyle(PillButtonStyle(fill: Theme.rule, foreground: Theme.ink))
                .keyboardShortcut(.cancelAction)
            Spacer(minLength: 0)
            Menu {
                Button("Always record \(app.name) calls") { state.acceptPrompt(always: true) }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(Theme.inkSecondary)
            .accessibilityLabel("More options")
        }
    }
}

// MARK: - Waiting for the notetaker before recording

/// After "Record with notetaker": where the notetaker is, until it's in the call and recording starts.
struct NotetakerStartView: View {
    @EnvironmentObject var state: AppState
    let app: MeetingApp
    @ObservedObject var notetaker: NotetakerGuest

    private var failure: String? {
        switch notetaker.phase {
        case .left(let why), .needsYou(let why): return why
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Rectangle().fill(Theme.ruleStrong).frame(height: 2)
            HStack(alignment: .top, spacing: 12) {
                AppIcon(app: app, size: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(failure != nil ? "The notetaker couldn't join"
                         : notetaker.phase == .waiting ? "The notetaker is waiting to be let in" : "The notetaker is joining the call")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text(failure.map { "\($0). Nothing is being recorded yet." }
                         ?? (notetaker.phase == .waiting
                             ? "Let “\(state.settings.notetakerName)” in from \(app.name). Recording starts once it's in the call."
                             : "Recording starts once “\(state.settings.notetakerName)” is in the call."))
                        .font(Theme.caption)
                        .foregroundStyle(failure != nil ? Theme.caution : Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button(failure != nil ? "Record without it" : "Record now") { state.recordWithoutWaiting() }
                            .buttonStyle(PillButtonStyle(fill: failure != nil ? Theme.signal : Theme.rule,
                                                         foreground: failure != nil ? Theme.onSignal : Theme.ink))
                            .help(failure != nil ? "Record this call without the notetaker" : "Start recording before the notetaker is in the call")
                        Button(failure != nil ? "Not now" : "Cancel") { state.cancelNotetakerStart() }
                            .buttonStyle(PillButtonStyle(fill: Theme.rule, foreground: Theme.ink))
                            .keyboardShortcut(.cancelAction)
                            .help("Don't record this call, and take the notetaker out")
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 8)
                }
            }
        }
        .padding(14)
        .frame(width: 350)
        .background(Theme.ground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.rule))
    }
}

// MARK: - Summarize this meeting?

/// Asked when a recording ends, so summaries are written only for meetings that need one.
struct SummaryPromptView: View {
    @EnvironmentObject var state: AppState
    let meetingID: UUID
    let title: String
    /// "ChatGPT" or "Claude": who would write it.
    let service: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Rectangle().fill(Theme.ruleStrong).frame(height: 2)
            VStack(alignment: .leading, spacing: 3) {
                Text("Summarize this meeting?")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text(title)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.inkSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Summarize") { state.answerSummaryQuestion(meetingID, summarize: true) }
                        .buttonStyle(PillButtonStyle(fill: Theme.ink, foreground: Theme.ground))
                    Button("No thanks") { state.answerSummaryQuestion(meetingID, summarize: false) }
                        .buttonStyle(PillButtonStyle(fill: Theme.rule, foreground: Theme.ink))
                    Spacer(minLength: 0)
                    Text("With \(service)")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.inkTertiary)
                }
                .padding(.top, 8)
            }
        }
        .padding(14)
        .frame(width: 350)
        .background(Theme.ground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.rule))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Summarize \(title)?")
    }
}

// MARK: - Recording indicator

struct RecordingHUDView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var session: RecordingSession

    var body: some View {
        HStack(spacing: 10) {
            // Red means live: while paused for a dropped call nothing is captured, so the dot and clock go quiet.
            if session.isPaused {
                Image(systemName: "pause.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.caution)
                    .frame(width: 10, height: 10)
                    .accessibilityLabel("Paused")
            } else {
                PulsingDot()
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(session.elapsed.clockString)
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(session.isPaused ? Theme.ink : Theme.signal)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    if let ending = session.endingAt {
                        let left = ending.timeIntervalSinceNow.countdownString
                        Text(session.isPaused ? "Paused · stops in \(left)" : "Call ended? Stops in \(left)")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.caution)
                    } else {
                        NotetakerStatusLine(notetaker: state.notetaker, fallback: session.app.name)
                    }
                }
            }
            .frame(width: 150, alignment: .leading)
            LevelBar(level: session.isPaused ? 0 : session.micLevel, help: "Your microphone")
            if session.app.id != MeetingApps.manual.id {
                LevelBar(level: session.isPaused ? 0 : session.systemLevel, help: "Call audio")
            }
            if session.endingAt != nil {
                Button("Keep") { session.keepRecording = true }
                    .buttonStyle(PillButtonStyle(fill: Theme.caution, foreground: Theme.onCaution))
                    .help("Keep recording")
            }
            if session.app.id != MeetingApps.manual.id {
                NotetakerButton(notetaker: state.notetaker)
            }
            Button {
                state.stopRecording(.manual(from: "the floating indicator"))
            } label: {
                Image(systemName: "stop.fill")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Theme.ink)
            .help("Stop and transcribe")
            .accessibilityLabel("Stop and transcribe")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Theme.ground, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.rule))
        .fixedSize()
    }
}

// MARK: - Notetaker on the recording indicator

/// The indicator's second line: the notetaker's progress while it's joining or in the call, else the app.
private struct NotetakerStatusLine: View {
    @ObservedObject var notetaker: NotetakerGuest
    let fallback: String

    var body: some View {
        let status = Self.status(notetaker.phase)
        Text(status?.text ?? fallback)
            .font(Theme.caption)
            .foregroundStyle(status?.color ?? Theme.inkSecondary)
            .lineLimit(1)
    }

    static func status(_ phase: NotetakerGuest.Phase) -> (text: String, color: Color)? {
        switch phase {
        case .idle: return nil
        case .joining: return ("Notetaker joining…", Theme.inkSecondary)
        case .waiting: return ("Waiting to be let in", Theme.inkSecondary)
        case .inCall: return ("Notetaker in the call", Theme.ready)
        case .needsYou: return ("Notetaker needs you", Theme.caution)
        case .left: return ("Notetaker left", Theme.caution)
        }
    }
}

/// Adds Hootnote to the call as a visible notetaker, then shows where it is and lets you remove it.
private struct NotetakerButton: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var notetaker: NotetakerGuest

    var body: some View {
        Group {
            switch notetaker.phase {
            case .idle:
                Button { state.addNotetaker() } label: { icon("person.crop.circle.badge.plus", Theme.ink) }
                    .help("Add Hootnote to this call as a notetaker the others can see. It finds the meeting in your calendar and joins by itself.")
                    .accessibilityLabel("Add Hootnote to the call")
            case .left(let why):
                Button { state.addNotetaker() } label: { icon("person.crop.circle.badge.xmark", Theme.caution) }
                    .help("\(why). Click to add it again.")
                    .accessibilityLabel("Notetaker left: \(why). Add it again")
            case .needsYou(let why):
                Button { notetaker.showWindow() } label: { icon("person.crop.circle.badge.exclamationmark", Theme.caution) }
                    .help("\(why). Click to show its window and finish joining.")
                    .accessibilityLabel("Notetaker needs you: \(why). Show its window")
                    .contextMenu { removeButton }
            case .joining, .waiting, .inCall:
                let inCall = notetaker.phase == .inCall
                // A plain button opening an AppKit menu: SwiftUI's Menu would draw the icon without its colour.
                Button { popUpMenu() } label: {
                    icon(inCall ? "person.crop.circle.badge.checkmark" : "person.crop.circle.badge.clock",
                         inCall ? Theme.ready : Theme.inkSecondary)
                }
                .help(inCall ? "Hootnote is in the call as “\(state.settings.notetakerName)”"
                      : notetaker.phase == .waiting ? "Waiting for the host to let Hootnote in" : "Hootnote is joining the call")
                .accessibilityLabel(inCall ? "Notetaker in the call" : "Notetaker joining")
                .accessibilityHint("Shows options to show its window or remove it from the call")
            }
        }
        .buttonStyle(.borderless)
        .fixedSize()
        // One size in every state: the indicator's panel is sized once, when it appears.
        .frame(width: 24, height: 20)
    }

    private func icon(_ name: String, _ color: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 15))
            .foregroundStyle(color)
            .frame(width: 20, height: 18)
    }

    private var removeButton: some View {
        Button("Remove from Call") { notetaker.leave() }
    }

    /// Show or hide its window, or remove it from the call, at the click.
    private func popUpMenu() {
        guard let event = NSApp.currentEvent, let view = event.window?.contentView else { return }
        let menu = NSMenu()
        let shown = notetaker.isWindowShown
        menu.addItem(ActionMenuItem(shown ? "Hide the Notetaker Window" : "Show the Notetaker Window") { [notetaker] in
            shown ? notetaker.hideWindow() : notetaker.showWindow()
        })
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Remove from Call") { [notetaker] in notetaker.leave() })
        menu.popUp(positioning: nil, at: view.convert(event.locationInWindow, from: nil), in: view)
    }
}

/// A menu item that runs a closure.
final class ActionMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(_ title: String, _ run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func fire() { MainActor.assumeIsolated { run() } }
}

// MARK: - Small shared views

/// Explicitly colored button: floating panels never become the key window, and the system's
/// prominent style turns gray in non-key windows.
struct PillButtonStyle: ButtonStyle {
    var fill: Color
    var foreground: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(fill.opacity(configuration.isPressed ? 0.7 : 1), in: Capsule())
            .contentShape(Capsule())
    }
}

struct AppIcon: View {
    let app: MeetingApp
    var size: CGFloat = 20

    var body: some View {
        if let icon = app.icon {
            Image(nsImage: icon).resizable().frame(width: size, height: size)
        } else {
            Image(systemName: app.id == MeetingApps.manual.id ? "person.2.circle.fill" : "phone.circle.fill")
                .resizable()
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }
}

struct PulsingDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var on = false

    var body: some View {
        Circle()
            .fill(Theme.signal)
            .frame(width: 10, height: 10)
            .opacity(reduceMotion || on ? 1 : 0.35)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: on)
            .onAppear { on = true }
            .accessibilityHidden(true)
    }
}

/// A small vertical level meter.
struct LevelBar: View {
    let level: Float
    let help: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // RMS 0.003 (-50 dB) … 0.3 (-10 dB) mapped onto the bar.
        let db = 20 * log10(max(Double(level), 1e-5))
        let fraction = min(1, max(0, (db + 50) / 40))
        ZStack(alignment: .bottom) {
            Capsule().fill(.quaternary)
            Capsule().fill(fraction > 0.85 ? Theme.caution : Theme.ready)
                .frame(height: max(2, 22 * fraction))
        }
        .frame(width: 5, height: 22)
        .animation(reduceMotion ? nil : .linear(duration: 0.1), value: fraction)
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(help)
        .accessibilityValue(fraction < 0.05 ? "silent" : "\(Int(fraction * 100)) percent")
    }
}
