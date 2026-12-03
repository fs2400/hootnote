import AppKit

/// Hidden diagnostic: `Hootnote --notetaker-test <output folder>`. Checks the notetaker without a meeting:
/// link parsing and what the join helper is given for each kind of link, the name, the card, the words
/// shown when a join fails, and the join helper itself. For the helper: Node.js and the helper are found;
/// Chrome starts hidden with its sandbox on; its camera is the card and its microphone silence; the page
/// can see that Chrome is automated; Chrome neither plays nor records sound; nothing is left running.
/// Writes card.jpg and selftest.png to the folder. Exits 1 if anything failed.
///
/// Getting into a call is Vexa's code reading the real Zoom, Teams and Meet pages, which change without
/// notice. Only a real meeting proves it: see `probe`.
@MainActor
enum NotetakerTest {
    private static var failures = 0

    private static func check(_ ok: Bool, _ what: String) {
        print((ok ? "PASS  " : "FAIL  ") + what)
        if !ok { failures += 1 }
    }

    static func run(out: URL) async -> Bool {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        setvbuf(stdout, nil, _IOLBF, 0)
        links()
        names()
        card(out)
        reasons()
        await helper(out)
        print(failures == 0 ? "All notetaker checks passed." : "\(failures) notetaker check(s) failed.")
        return failures == 0
    }

    // MARK: - Probe

    /// Hidden diagnostic: `Hootnote --notetaker-probe <link> <output folder> [seconds] join`. Sends the
    /// notetaker to a real meeting the way the app does and prints where it gets to, with pictures of its
    /// page in the folder; it leaves after `seconds`. It really asks to join (people in the meeting see it
    /// in the lobby), so it only goes ahead when `join` is given: use it on a meeting you host.
    static func probe(link text: String, out: URL, seconds: TimeInterval, join: Bool, name: String) async {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        setvbuf(stdout, nil, _IOLBF, 0)
        guard let link = MeetingLink.first(in: text) else { print("Not a Zoom, Teams or Meet link."); return }
        guard join else {
            print("This sends “\(name)” to the \(link.service.name) meeting's lobby, where the people in it see it. Add the word join to go ahead.")
            return
        }
        let guest = NotetakerGuest()
        print("Sending “\(name)” to a \(link.service.name) meeting for \(Int(seconds)) s")
        guest.probe(link, name: name, cardLine: AppSettings.shared.notetakerCardLine, out: out)
        let start = Date()
        var last = "", nextShot = Date().addingTimeInterval(8), shots = 0
        while Date().timeIntervalSince(start) < seconds {
            try? await Task.sleep(nanoseconds: 500_000_000)
            let at = Int(Date().timeIntervalSince(start))
            let phase = String(describing: guest.phase)
            if phase != last {
                last = phase
                print("[\(at) s] \(phase)")
                nextShot = Date().addingTimeInterval(3)
            }
            if !guest.isRunning { break }
            if Date() >= nextShot {
                nextShot = Date().addingTimeInterval(15)
                guest.takeShot()
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                if let shot = guest.lastShot, (shot["file"] as? String).map({ !$0.hasSuffix("shot-\(shots).png") }) ?? false {
                    shots += 1
                    print("[\(at) s] picture \(shots): camera \(shot["camera"] as? String ?? "?"), Chrome hidden \(shot["hidden"] as? Bool ?? false), page says: \(shot["says"] as? String ?? "nothing in particular")")
                }
            }
        }
        if guest.isRunning {
            print("Leaving")
            guest.leave()
            let asked = Date()
            while guest.isRunning, Date().timeIntervalSince(asked) < 25 { try? await Task.sleep(nanoseconds: 300_000_000) }
        }
        if let end = guest.lastEnd { print("Ended: \(end.code)\(end.said.map { " · page said: \($0)" } ?? "")\(end.detail.map { " · \($0)" } ?? "")") }
        print("Ending in phase \(guest.phase); helper still running: \(guest.isRunning)")
    }

    // MARK: - Links

    private static func links() {
        let teams = "https://teams.microsoft.com/l/meetup-join/19%3ameeting_abc%40thread.v2/0?context=%7b%22Tid%22%3a%22x%22%7d"
        // The text, the page worked out for a browser, and the link the join helper is given.
        let cases: [(String, String?, String?)] = [
            ("https://us02web.zoom.us/j/81234567890?pwd=abcDEF123.1", "https://us02web.zoom.us/wc/join/81234567890?pwd=abcDEF123.1",
             "https://us02web.zoom.us/j/81234567890?pwd=abcDEF123.1"),
            ("Join Zoom Meeting\nhttps://acme.zoom.us/j/91234567890\nMeeting ID: 912 3456 7890", "https://acme.zoom.us/wc/join/91234567890",
             "https://acme.zoom.us/j/91234567890"),
            ("zoommtg://zoom.us/join?action=join&confno=81234567890&pwd=xyz", "https://zoom.us/wc/join/81234567890?pwd=xyz",
             "https://zoom.us/wc/join/81234567890?pwd=xyz"),
            ("https://zoom.us/w/81234567890", "https://zoom.us/wc/join/81234567890", "https://zoom.us/wc/join/81234567890"),
            ("https://acme.zoomgov.com/j/1612345678", "https://acme.zoomgov.com/wc/join/1612345678", "https://acme.zoomgov.com/wc/join/1612345678"),
            ("https://zoom.us/my/someone", "https://zoom.us/my/someone", nil),
            ("Microsoft Teams meeting\nJoin: <\(teams)>\nMeeting ID: 123", teams, teams),
            ("https://teams.microsoft.com/meet/2345678901234?p=AbCdEf", "https://teams.microsoft.com/meet/2345678901234?p=AbCdEf",
             "https://teams.microsoft.com/meet/2345678901234?p=AbCdEf"),
            ("https://nam12.safelinks.protection.outlook.com/?url=https%3A%2F%2Fteams.microsoft.com%2Fl%2Fmeetup-join%2F19%253ameeting_abc%2540thread.v2%2F0&data=x",
             "https://teams.microsoft.com/l/meetup-join/19%3ameeting_abc%40thread.v2/0", "https://teams.microsoft.com/l/meetup-join/19%3ameeting_abc%40thread.v2/0"),
            ("https://zoom.us/download", nil, nil),
            ("https://meet.google.com/abc-defg-hij", "https://meet.google.com/abc-defg-hij?hl=en", "https://meet.google.com/abc-defg-hij?hl=en"),
            ("Join with Google Meet\nmeet.google.com/abc-defg-hij\nOr dial: (US) +1 555-0100", "https://meet.google.com/abc-defg-hij?hl=en",
             "https://meet.google.com/abc-defg-hij?hl=en"),
            ("https://meet.google.com/ABC-DEFG-HIJ?authuser=1&hs=122", "https://meet.google.com/abc-defg-hij?hl=en", "https://meet.google.com/abc-defg-hij?hl=en"),
            ("https://meet.google.com/lookup/weekly-sync", "https://meet.google.com/lookup/weekly-sync?hl=en", "https://meet.google.com/lookup/weekly-sync?hl=en"),
            ("https://www.google.com/url?q=https://meet.google.com/abc-defg-hij&sa=D", "https://meet.google.com/abc-defg-hij?hl=en",
             "https://meet.google.com/abc-defg-hij?hl=en"),
            ("https://meet.google.com/landing", nil, nil),
            ("no link here", nil, nil),
        ]
        for (text, page, given) in cases {
            let link = MeetingLink.first(in: text)
            let gotPage = link?.joinURL.absoluteString
            let gotGiven = link?.helperURL?.absoluteString
            let shown = text.prefix(60).replacingOccurrences(of: "\n", with: " ")
            check(gotPage == page, "link: \(shown) → \(gotPage ?? "none")")
            check(gotGiven == given, "      the join helper is given \(gotGiven ?? "nothing")")
        }
        check(MeetingLink.Service.zoom.helperPlatform == "zoom" && MeetingLink.Service.teams.helperPlatform == "teams"
              && MeetingLink.Service.meet.helperPlatform == "google_meet", "services are named as the join helper expects")
    }

    // MARK: - Name

    /// Teams turns down a guest name with anything but letters, numbers, spaces and - ' . _ @ in it.
    private static func names() {
        let teamsAllows = try! NSRegularExpression(pattern: #"^[\p{L}\p{N} \-'._@]+$"#)
        for (organization, expected) in [("Agency LLC", "Agent C - Notetaker for Agency LLC"),
                                         ("  Smith, Jones & Co. (NY)  ", "Agent C - Notetaker for Smith Jones Co. NY"),
                                         ("", "Agent C - Notetaker")] {
            let name = AppSettings.notetakerName(for: organization)
            let ok = teamsAllows.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
            check(name == expected && ok, "name for “\(organization)” → \(name)")
        }
    }

    // MARK: - Card

    private static func card(_ out: URL) {
        let jpeg = NotetakerCard.jpeg(line: "Taking notes for Agency LLC")
        check((jpeg?.count ?? 0) > 10_000, "card renders (\((jpeg?.count ?? 0) / 1024) KB)")
        check(Bundle.main.image(forResource: "NotetakerAvatar") != nil, "the card uses the notetaker's own mark (NotetakerAvatar.png)")
        try? jpeg?.write(to: out.appendingPathComponent("card.jpg"))
    }

    // MARK: - Why it left

    private static func reasons() {
        let cases: [(String, String?, Bool, String)] = [
            ("refused", "Sorry, you can't join this meeting.", false, "It wasn't let in. The meeting page said: “Sorry, you can't join this meeting”"),
            ("refused", nil, false, "It wasn't let in"),
            ("lobby_timeout", "Someone will let you in shortly", false, "Nobody let it in"),
            ("removed", nil, true, "The meeting ended or it was removed"),
            ("join_failure", "Join your Teams meeting", false, "It couldn't join the meeting. The meeting page said: “Join your Teams meeting”"),
            ("sign_in_required", "Sign in", false, "This meeting only lets signed-in people join"),
            ("google_account_required", nil, false, "This Google Meet only lets in people signed in to Google"),
            ("no_chrome", nil, false, "The notetaker needs Google Chrome, which isn't installed on this Mac"),
            ("closed", nil, true, "Its browser closed"),
            ("closed", nil, false, "Its browser closed before it could join"),
            ("stopped", nil, false, "The notetaker stopped unexpectedly"),
        ]
        for (code, said, wasInCall, expected) in cases {
            let got = NotetakerGuest.reason(code: code, said: said, wasInCall: wasInCall)
            check(got == expected, "reason for \(code)\(said == nil ? "" : " with the page's words")\(wasInCall ? " (was in the call)" : "") → \(got)")
        }
    }

    // MARK: - The join helper

    private static func helper(_ out: URL) async {
        let script = NotetakerGuest.helperScript, node = NotetakerGuest.node
        check(script != nil, "join helper is in the app\(script.map { ": \($0.path)" } ?? " (Resources/NotetakerJoin; built by scripts/build_notetaker_join.sh)")")
        check(node != nil, "Node.js found\(node.map { ": \($0.path)" } ?? "")")
        guard script != nil, node != nil else { return }

        let guest = NotetakerGuest()
        var phases: [String] = []
        guest.selfTest(cardLine: "Taking notes for Agency LLC", out: out)
        let begun = Date()
        func note() { let p = String(describing: guest.phase); if phases.last != p { phases.append(p) } }
        while guest.started == nil, guest.isRunning, Date().timeIntervalSince(begun) < 45 {
            note()
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        guard let started = guest.started else {
            check(false, "Chrome starts (\(guest.lastEnd.map { "\($0.code) \($0.detail ?? "")" } ?? "no word from the helper"))")
            return
        }
        let launcher = started["launcher"] as? [String: Any] ?? [:]
        let args = launcher["args"] as? [String] ?? []
        check(true, "Chrome \(launcher["chrome"] as? String ?? "?") starts, driven by playwright-core \(launcher["playwrightCore"] as? String ?? "?")")
        print("      started by: \(launcher["startedBy"] as? String ?? "?")")
        check(launcher["sandboxed"] as? Bool == true, "Chrome's sandbox is on")
        check(started["hidden"] as? Bool == true, "Chrome is hidden")
        check(args.contains("--use-fake-device-for-media-stream")
              && args.contains { $0.hasPrefix("--use-file-for-fake-video-capture=") && $0.hasSuffix("card.mjpeg") }
              && args.contains { $0.hasPrefix("--use-file-for-fake-audio-capture=") && $0.hasSuffix("silence.wav") },
              "Chrome's camera is the card file and its microphone the silent file, not the Mac's")
        check(args.contains("--mute-audio") && args.contains("--disable-audio-output"), "Chrome's sound is muted and it's told to open no sound output")
        check(!args.contains { $0.contains("AutomationControlled") }, "no setting hides that Chrome is automated")

        // While its camera and microphone are open: Chrome must not play or record anything real.
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        let chrome = guest.chromePID
        let family = chrome.map { descendants(of: $0) } ?? []
        let clients = AudioClientProcess.snapshot().filter { family.contains($0.pid) }
        for p in clients { print("      its audio client: pid \(p.pid) \(p.bundleID) input=\(p.isRunningInput) output=\(p.isRunningOutput)") }
        check(chrome != nil && guest.isRunning, "its Chrome is running (\(family.count) processes)")
        check(!clients.contains { $0.isRunningOutput }, "no sound from the notetaker's Chrome")
        check(!clients.contains { $0.isRunningInput }, "the notetaker's Chrome doesn't use the Mac's microphone")

        while guest.isRunning, Date().timeIntervalSince(begun) < 90 {
            note()
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        note()
        check(!guest.isRunning, "the helper finishes by itself (\(phases.joined(separator: " → ")))")
        guard let r = guest.selfTestResults else {
            check(false, "the helper reports what its page got (\(guest.lastEnd.map { "\($0.code) \($0.detail ?? "")" } ?? "nothing"))")
            return
        }
        let size = r["frameSize"] as? [Int] ?? []
        let corner = r["cornerColour"] as? [Int] ?? []
        let devices = r["devices"] as? [String] ?? []
        print("      page got: camera \(URL(fileURLWithPath: r["videoLabel"] as? String ?? "?").lastPathComponent), microphone \(r["audioLabel"] as? String ?? "?"), devices \(devices.map { URL(fileURLWithPath: $0).lastPathComponent })")
        check(size == [1280, 720], "the card plays as the camera at 1280 × 720 (\(size))")
        check(corner.count == 3 && corner.allSatisfy { $0 > 235 }, "the picture is the card: white at its corner (\(corner))")
        check((r["cameraFramesIn3s"] as? Int ?? 0) >= 45, "the card keeps playing while Chrome is hidden (\(r["cameraFramesIn3s"] ?? 0) frames in 3 s)")
        check(r["chromeHidden"] as? Bool == true, "Chrome stays hidden")
        check(r["visibility"] as? String == "visible", "the page counts as visible while hidden")
        check((r["audioPeak"] as? Double ?? 1) == 0, "the microphone is silent (peak \(r["audioPeak"] ?? "?"))")
        check(!devices.isEmpty && devices.allSatisfy { $0.contains("Fake") || $0.hasSuffix("card.mjpeg") }, "the page is offered only stand-in devices")
        check(r["webdriver"] as? Bool == true, "the page can see that Chrome is automated")
        check(FileManager.default.fileExists(atPath: out.appendingPathComponent("selftest.png").path), "picture of the page saved (selftest.png)")
        check(guest.phase == .idle && guest.lastEnd?.code == "selftest_done", "ends cleanly (\(guest.lastEnd?.code ?? "no end"))")
        try? await Task.sleep(nanoseconds: 500_000_000)
        check(family.allSatisfy { kill($0, 0) != 0 }, "its Chrome has closed")
    }

    /// A process and everything it started.
    private static func descendants(of root: pid_t) -> Set<pid_t> {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-Ao", "pid=,ppid="]
        let out = Pipe()
        ps.standardOutput = out
        guard (try? ps.run()) != nil else { return [root] }
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        var children: [pid_t: [pid_t]] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ").compactMap { pid_t($0) }
            if parts.count == 2 { children[parts[1], default: []].append(parts[0]) }
        }
        var family: Set<pid_t> = [root], queue = [root]
        while let next = queue.popLast() {
            for child in children[next] ?? [] where family.insert(child).inserted { queue.append(child) }
        }
        return family
    }
}
