import AppKit
import Darwin

/// Hootnote's visible seat in a Zoom, Teams or Google Meet call. It joins only when you click (Record with
/// notetaker on the call prompt, or the notetaker button on the recording indicator), as a guest named for
/// you (Settings > Recording > Notetaker) whose camera shows the notetaker card. It has no microphone,
/// plays nothing, and records nothing; Hootnote's recording works as before. It leaves when the
/// recording stops.
///
/// The joining is done by a helper (NotetakerJoin/, built into the app's Resources): a Node script that
/// starts Google Chrome hidden and gets it into the call with Vexa's open-source join code. This class
/// starts the helper, hands it the meeting, the name and the card, and turns what it reports into `phase`.
/// The helper needs Node.js and Google Chrome on this Mac. Chrome runs in its ordinary automation mode:
/// the notetaker joins as an automated guest, and the meeting's own rules for those (the host's
/// approval, or a block) apply. When it's refused, `phase` says so in the meeting page's own words.
@MainActor
final class NotetakerGuest: NSObject, ObservableObject {
    enum Phase: Equatable {
        case idle
        case joining
        /// In the waiting room or lobby, until the host lets it in.
        case waiting
        case inCall
        /// Stuck on something only you can do; the words say what.
        case needsYou(String)
        /// Out of the call on its own (ended, removed, never let in); the words say why.
        case left(String)
    }

    @Published private(set) var phase: Phase = .idle
    /// The calendar title of the meeting it joined, when known.
    @Published private(set) var meetingTitle: String?
    @Published private(set) var isWindowShown = false

    /// True while the helper, and so its Chrome, is running (it goes on for a few seconds after `leave`).
    var isRunning: Bool { process != nil }

    // What the helper last reported, for the diagnostics.
    private(set) var started: [String: Any]?
    private(set) var selfTestResults: [String: Any]?
    private(set) var lastShot: [String: Any]?
    private(set) var lastEnd: (code: String, said: String?, detail: String?)?
    private(set) var chromePID: pid_t?

    private var process: Process?
    private var commands: FileHandle?
    /// The card and the silence Chrome uses as camera and microphone.
    private var media: URL?
    private var stdoutBuffer = Data()
    private var stderrBuffer = Data()
    /// The helper's own log (Vexa's steps), most recent last; written to the log when a join fails.
    private var helperLog: [String] = []
    /// Bumped whenever a helper is started or dropped, so a late message can't act on the wrong one.
    private var generation = 0
    /// Set by `leave`: what the helper says after that changes nothing on screen.
    private var leaving = false
    private var whenGone: [() -> Void] = []

    static let waitTimeout: TimeInterval = 15 * 60

    var isActive: Bool {
        switch phase {
        case .joining, .waiting, .inCall, .needsYou: return true
        case .idle, .left: return false
        }
    }

    // MARK: - Joining and leaving

    func join(_ link: MeetingLink, name: String, cardLine: String, title: String?) {
        log.notice("Notetaker joining a \(link.service.rawValue, privacy: .public) meeting")
        guard let url = link.helperURL else {
            drop()
            meetingTitle = title
            setPhase(.left("The notetaker can't join from a Zoom personal link. Use the meeting's numbered link"))
            return
        }
        start(job: ["mode": "join",
                    "meetingUrl": url.absoluteString,
                    "platform": link.service.helperPlatform,
                    "botName": name,
                    "waitingRoomTimeoutMs": Int(Self.waitTimeout * 1000)],
              cardLine: cardLine, title: title)
    }

    /// For the notetaker diagnostic: the helper's own check of Chrome's camera and microphone, with no
    /// meeting. Results arrive in `started` and `selfTestResults`; `isRunning` turns false when it's done.
    func selfTest(cardLine: String, out: URL) {
        start(job: ["mode": "selftest", "out": out.path], cardLine: cardLine, title: nil)
    }

    /// For the notetaker diagnostic: joins like `join`, and keeps pictures of the page in `out`.
    func probe(_ link: MeetingLink, name: String, cardLine: String, out: URL) {
        guard let url = link.helperURL else { setPhase(.left("Not a link the notetaker can join")); return }
        start(job: ["mode": "join", "meetingUrl": url.absoluteString, "platform": link.service.helperPlatform,
                    "botName": name, "waitingRoomTimeoutMs": Int(Self.waitTimeout * 1000), "out": out.path],
              cardLine: cardLine, title: nil)
    }

    /// For the notetaker diagnostic: asks the helper for a picture of its page (arrives in `lastShot`).
    func takeShot() { send("shot") }

    private func start(job: [String: Any], cardLine: String, title: String?) {
        drop()
        generation += 1
        let gen = generation
        meetingTitle = title
        started = nil
        selfTestResults = nil
        lastShot = nil
        lastEnd = nil
        helperLog = []
        leaving = false

        guard let script = Self.helperScript else {
            log.error("Notetaker: the join helper isn't in this build (Resources/NotetakerJoin)")
            setPhase(.left("This copy of Hootnote was built without the notetaker's join helper"))
            return
        }
        guard let node = Self.node else {
            log.error("Notetaker: Node.js not found")
            setPhase(.left("The notetaker needs Node.js, which isn't installed on this Mac"))
            return
        }
        guard let media = Self.makeMedia(cardLine: cardLine) else {
            setPhase(.left("The notetaker's card couldn't be made"))
            return
        }
        self.media = media

        var job = job
        job["video"] = media.appendingPathComponent("card.mjpeg").path
        job["audio"] = media.appendingPathComponent("silence.wav").path
        guard let line = try? JSONSerialization.data(withJSONObject: job) else { return }

        let p = Process()
        p.executableURL = node
        p.arguments = [script.path]
        p.currentDirectoryURL = script.deletingLastPathComponent()
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = stderr
        // The pipes' handlers run off the main thread. Their data comes to the main thread in order, and
        // the end of the helper's output (an empty read) is what says it has gone: nothing can be missed.
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == gen else { return }
                    data.isEmpty ? self.helperGone() : self.received(data)
                }
            }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == gen else { return }
                    self.receivedLog(data)
                }
            }
        }
        do {
            try p.run()
        } catch {
            log.error("Notetaker: couldn't start the join helper: \(error.localizedDescription, privacy: .public)")
            try? FileManager.default.removeItem(at: media)
            self.media = nil
            setPhase(.left("The notetaker's join helper couldn't be started"))
            return
        }
        process = p
        commands = stdin.fileHandleForWriting
        setPhase(.joining)
        write(line + Data("\n".utf8))
    }

    /// Clicks Leave so the tile disappears at once, then closes its browser. `done` runs when Chrome has gone.
    func leave(then done: (() -> Void)? = nil) {
        guard let process else {
            phase = .idle
            done?()
            return
        }
        log.notice("Notetaker leaving the call")
        if let done { whenGone.append(done) }
        send("leave")
        leaving = true
        phase = .idle
        isWindowShown = false
        // The helper clicks Leave and closes Chrome within a few seconds. If it hasn't, stop it.
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == gen, self.process === process else { return }
                log.error("Notetaker: the join helper didn't leave in time; stopping it")
                self.drop()
            }
        }
    }

    /// Brings the notetaker's Chrome window on screen so you can finish what it couldn't.
    func showWindow() {
        guard process != nil else { return }
        send("show")
        isWindowShown = true
    }

    /// Hides it again. The call goes on in it.
    func hideWindow() {
        guard process != nil else { return }
        send("hide")
        isWindowShown = false
    }

    // MARK: - What the helper says

    private func received(_ data: Data) {
        stdoutBuffer.append(data)
        while let newline = stdoutBuffer.firstIndex(of: 0x0A) {
            let line = stdoutBuffer.subdata(in: stdoutBuffer.startIndex..<newline)
            stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...newline)
            if let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] { handle(event) }
        }
    }

    private func handle(_ event: [String: Any]) {
        switch event["type"] as? String {
        case "started":
            started = event
            chromePID = (event["chromePid"] as? Int).map { pid_t($0) }
            let launcher = event["launcher"] as? [String: Any]
            log.notice("Notetaker: Chrome \(launcher?["chrome"] as? String ?? "?", privacy: .public) started, hidden \(event["hidden"] as? Bool ?? false, privacy: .public)")
        case "state":
            if leaving { break }
            switch event["state"] as? String {
            case "joining": setPhase(.joining)
            case "awaiting_admission": setPhase(.waiting)
            case "admitted": setPhase(.inCall)
            case "blocked": setPhase(.needsYou("The meeting page wants to check it's a person"))
            case "needs_human_help": setPhase(.needsYou("It needs a hand to join"))
            default: break
            }
        case "camera":
            if event["on"] as? Bool == false { log.error("Notetaker: it's in the call, but its camera couldn't be turned on") }
        case "window":
            isWindowShown = event["shown"] as? Bool ?? false
        case "selftest":
            selfTestResults = event["results"] as? [String: Any]
        case "shot":
            lastShot = event
        case "end":
            lastEnd = (event["code"] as? String ?? "stopped", event["said"] as? String, event["detail"] as? String)
        default:
            break
        }
    }

    private func receivedLog(_ data: Data) {
        stderrBuffer.append(data)
        while let newline = stderrBuffer.firstIndex(of: 0x0A) {
            let line = stderrBuffer.subdata(in: stderrBuffer.startIndex..<newline)
            stderrBuffer.removeSubrange(stderrBuffer.startIndex...newline)
            // Vexa logs one JSON object a line; the words are in "msg".
            let text = ((try? JSONSerialization.jsonObject(with: line)) as? [String: Any])?["msg"] as? String
                ?? String(data: line, encoding: .utf8) ?? ""
            if text.isEmpty || text.contains("Still in ") || text.contains("Polling for admission") { continue }
            helperLog.append(Self.withoutLinks(text))
            if helperLog.count > 80 { helperLog.removeFirst(helperLog.count - 80) }
        }
    }

    /// The helper has exited: Chrome is closed (or is closed here if it isn't).
    private func helperGone() {
        let end = lastEnd ?? ("stopped", nil, nil)
        let wasInCall = phase == .inCall
        let asked = leaving
        let done = whenGone
        tidy()
        if !asked, !["left", "selftest_done"].contains(end.code) {
            log.error("Notetaker ended: \(end.code, privacy: .public) · \(end.detail ?? "", privacy: .public) · last steps: \(self.helperLog.suffix(12).joined(separator: " | "), privacy: .public)")
            setPhase(.left(Self.reason(code: end.code, said: end.said, wasInCall: wasInCall)))
        } else {
            phase = .idle
        }
        done.forEach { $0() }
    }

    /// Why the notetaker is out of the call, for the indicator and the start panel. No full stop at the end.
    static func reason(code: String, said: String?, wasInCall: Bool) -> String {
        let why: String
        var quote = true
        switch code {
        case "removed": why = "The meeting ended or it was removed"; quote = false
        case "lobby_timeout": why = "Nobody let it in"; quote = false
        case "refused": why = "It wasn't let in"
        case "sign_in_required": why = "This meeting only lets signed-in people join"; quote = false
        case "google_account_required": why = "This Google Meet only lets in people signed in to Google"; quote = false
        case "name_refused": why = "The meeting wouldn't accept the notetaker's name"
        case "no_chrome": why = "The notetaker needs Google Chrome, which isn't installed on this Mac"; quote = false
        case "chrome_failed": why = "Google Chrome couldn't be started for the notetaker"; quote = false
        case "closed", "crashed": why = wasInCall ? "Its browser closed" : "Its browser closed before it could join"; quote = false
        case "join_failure": why = "It couldn't join the meeting"
        default: why = "The notetaker stopped unexpectedly"; quote = false
        }
        let words = (said ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard quote, !words.isEmpty else { return why }
        return "\(why). The meeting page said: “\(words.trimmingCharacters(in: CharacterSet(charactersIn: ".")))”"
    }

    // MARK: - Progress

    /// For the snapshot diagnostic: shows a state on the indicator without joining anything.
    func pretend(_ phase: Phase) { self.phase = phase }

    /// For the notetaker diagnostic: behaves as if its window were open, without putting it on screen.
    func pretendWindowShown() { isWindowShown = true }

    private func setPhase(_ new: Phase) {
        guard new != phase else { return }
        phase = new
        log.notice("Notetaker: \(String(describing: new), privacy: .public)")
        // You finished what it couldn't: back out of sight.
        if isWindowShown, new == .waiting || new == .inCall { hideWindow() }
    }

    // MARK: - The helper process

    private func send(_ command: String) { write(Data((command + "\n").utf8)) }

    private func write(_ data: Data) {
        guard let commands else { return }
        do { try commands.write(contentsOf: data) } catch { log.error("Notetaker: the join helper isn't listening") }
    }

    /// Forgets a finished helper and clears up after it.
    private func tidy() {
        generation += 1
        try? commands?.close()
        commands = nil
        process = nil
        stdoutBuffer = Data()
        stderrBuffer = Data()
        whenGone = []
        leaving = false
        isWindowShown = false
        if let media { try? FileManager.default.removeItem(at: media) }
        media = nil
        // The helper closes its Chrome before it exits. If it died first, Chrome would stay in the call.
        if let chromePID, Self.isChrome(chromePID) { kill(chromePID, SIGTERM) }
        chromePID = nil
    }

    /// Stops a helper that's still running (a new join, or one that didn't leave when asked) without
    /// waiting for it: it's told to leave, and stopped outright a few seconds later if it hasn't.
    private func drop() {
        guard let process else { return }
        let chrome = chromePID
        let done = whenGone
        send("leave")
        chromePID = nil
        tidy()
        DispatchQueue.global().asyncAfter(deadline: .now() + 8) {
            if process.isRunning { process.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                if let chrome, Self.isChrome(chrome) { kill(chrome, SIGTERM) }
            }
        }
        done.forEach { $0() }
    }

    /// Whether a process is (still) a Google Chrome, so a recycled process id is never signalled.
    private nonisolated static func isChrome(_ pid: pid_t) -> Bool {
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
        return String(cString: path).contains("Google Chrome")
    }

    private static func withoutLinks(_ text: String) -> String {
        text.replacingOccurrences(of: #"https?://\S+"#, with: "(link)", options: .regularExpression)
    }

    // MARK: - What the helper needs

    /// The helper's script: in the app's Resources, or wherever HOOTNOTE_NOTETAKER_JOIN points (for a
    /// bare `swift build` binary, which has no bundle).
    static var helperScript: URL? {
        let fm = FileManager.default
        if let override = ProcessInfo.processInfo.environment["HOOTNOTE_NOTETAKER_JOIN"], fm.fileExists(atPath: override) {
            return URL(fileURLWithPath: override)
        }
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("NotetakerJoin/notetaker-join.js"),
              fm.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Node.js. An app started from the Dock doesn't get the shell's PATH, so the usual places are tried,
    /// then the login shell is asked.
    static let node: URL? = {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var places: [String] = []
        if let override = ProcessInfo.processInfo.environment["HOOTNOTE_NODE"] { places.append(override) }
        places += ["/opt/homebrew/bin/node", "/usr/local/bin/node", "\(home)/.volta/bin/node", "\(home)/.local/bin/node", "/usr/bin/node"]
        // nvm keeps one folder a version: the newest.
        let nvm = "\(home)/.nvm/versions/node"
        if let versions = try? fm.contentsOfDirectory(atPath: nvm) {
            places += versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(nvm)/\($0)/bin/node" }
        }
        places += (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { "\($0)/node" }
        if let found = places.first(where: { fm.isExecutableFile(atPath: $0) }) { return URL(fileURLWithPath: found) }

        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-lc", "command -v node"]
        let out = Pipe()
        shell.standardOutput = out
        shell.standardError = FileHandle.nullDevice
        guard (try? shell.run()) != nil else { return nil }
        let deadline = Date().addingTimeInterval(4)
        while shell.isRunning, Date() < deadline { usleep(50_000) }
        if shell.isRunning { shell.terminate(); return nil }
        let path = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return fm.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
    }()

    /// A folder holding what Chrome uses as camera and microphone: the card (one JPEG, which Chrome plays
    /// as video when the file is named .mjpeg) and a second of silence.
    private static func makeMedia(cardLine: String) -> URL? {
        guard let card = NotetakerCard.jpeg(line: cardLine) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hootnote-notetaker-media-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try card.write(to: folder.appendingPathComponent("card.mjpeg"))
            try silence().write(to: folder.appendingPathComponent("silence.wav"))
            return folder
        } catch {
            log.error("Notetaker: couldn't write its card: \(error.localizedDescription, privacy: .public)")
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
    }

    /// One second of silence as a 16-bit mono 48 kHz WAV file.
    private static func silence() -> Data {
        let rate: UInt32 = 48_000, bytes: UInt32 = rate * 2
        var d = Data()
        func le<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(Data("RIFF".utf8)); le(36 + bytes); d.append(Data("WAVEfmt ".utf8))
        le(UInt32(16)); le(UInt16(1)); le(UInt16(1)); le(rate); le(rate * 2); le(UInt16(2)); le(UInt16(16))
        d.append(Data("data".utf8)); le(bytes)
        d.append(Data(count: Int(bytes)))
        return d
    }
}

// MARK: - What the helper is given for each kind of link

extension MeetingLink.Service {
    /// The helper's (Vexa's) name for the service.
    var helperPlatform: String {
        switch self {
        case .zoom: "zoom"
        case .teams: "teams"
        case .meet: "google_meet"
        }
    }
}

extension MeetingLink {
    /// The link the helper opens. Vexa's join code turns an ordinary Zoom link (zoom.us/j/<number>) into
    /// Zoom's web client itself, so it gets that link as found; other Zoom links (webinars, zoomgov.com,
    /// links that came as zoommtg:) go to the web-client page worked out here. A Zoom personal link
    /// (/my/name) has no meeting number and can't be joined this way. Teams links go as found; Meet links
    /// in English.
    var helperURL: URL? {
        switch service {
        case .teams:
            return url
        case .meet:
            return joinURL
        case .zoom:
            let host = url.host?.lowercased() ?? ""
            let parts = url.path.split(separator: "/").map(String.init)
            let web = ["http", "https"].contains(url.scheme?.lowercased() ?? "")
            if web, host == "zoom.us" || host.hasSuffix(".zoom.us"), parts.count >= 2, parts[0] == "j" { return url }
            return joinURL.path.contains("/wc/") ? joinURL : nil
        }
    }
}
