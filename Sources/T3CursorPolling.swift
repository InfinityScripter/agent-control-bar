import Foundation

extension StatusController {
    func pollT3Cursor(now: Double, force: Bool = false) {
        guard t3CursorEnabled else {
            if force || t3CursorPollID != nil || !t3CursorSessions.isEmpty {
                t3CursorPollID = nil
                nextT3CursorPoll = 0
                t3CursorSnapshot = T3CursorSnapshot()
                reloadSessions()
            }
            return
        }
        guard t3CursorPollID == nil, force || now >= nextT3CursorPoll else { return }
        nextT3CursorPoll = now + 4
        let request = UUID()
        t3CursorPollID = request
        let configuredHome = ProcessInfo.processInfo.environment["T3CODE_HOME"] ?? ""
        let home = URL(fileURLWithPath: configuredHome.isEmpty ? T3Sessions.defaultHome :
                           (configuredHome as NSString).expandingTildeInPath, isDirectory: true)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = T3CursorSnapshot.read(home: home)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.t3CursorPollID == request, self.t3CursorEnabled else { return }
                self.t3CursorPollID = nil
                self.t3CursorSnapshot = result
            }
        }
    }
}
