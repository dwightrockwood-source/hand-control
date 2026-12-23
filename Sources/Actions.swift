// Actions.swift — what each gesture does on the Mac (ported from control_server.py).
// minimize/close/restore use System Events (needs Accessibility permission for Hand Control).
import Foundation

final class Actions {
    private let lock = NSLock()
    private var minimizeStack: [(String, String)] = []   // (process, window title), newest last

    @discardableResult
    static func run(_ exe: String, _ args: [String], timeout: Double = 15) -> (Int32, String, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        do { try p.run() } catch { return (1, "", "\(error.localizedDescription)") }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(20_000) }
        if p.isRunning { p.terminate(); return (1, "", "command timed out (waiting on a permission dialog?)") }
        let o = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let e = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (p.terminationStatus, o.trimmingCharacters(in: .whitespacesAndNewlines), e.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func osa(_ script: String) -> (Int32, String, String) { run("/usr/bin/osascript", ["-e", script]) }

    static func friendly(_ err: String) -> String {
        let l = err.lowercased()
        if err.contains("1002") || err.contains("-1743") || l.contains("assistive") || l.contains("not allowed") || l.contains("not authorized") {
            return "macOS blocked it: allow Hand Control in System Settings › Privacy & Security › Accessibility (and Automation › System Events)."
        }
        return err.isEmpty ? "action failed" : err
    }

    static func q(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static let minimizeScript = """
    tell application "System Events"
      set frontProc to first application process whose frontmost is true
      set procName to name of frontProc
      if (count of windows of frontProc) is 0 then return "nowindow"
      set target to front window of frontProc
      set winName to ""
      try
        set winName to name of target
      end try
      set value of attribute "AXMinimized" of target to true
      return procName & linefeed & winName
    end tell
    """

    static let globalRestoreScript = """
    tell application "System Events"
      repeat with proc in (application processes whose visible is true)
        try
          set theWins to (windows of proc whose value of attribute "AXMinimized" is true)
          if (count of theWins) > 0 then
            set value of attribute "AXMinimized" of item 1 of theWins to false
            set frontmost of proc to true
            return "restored"
          end if
        end try
      end repeat
      return "none"
    end tell
    """

    static func restoreScript(_ proc: String, _ win: String) -> String {
        """
        tell application "System Events"
          if not (exists application process \(q(proc))) then return "gone"
          tell application process \(q(proc))
            set theWins to (windows whose value of attribute "AXMinimized" is true)
            if (count of theWins) is 0 then return "gone"
            set target to item 1 of theWins
            try
              repeat with w in theWins
                if name of w is \(q(win)) then
                  set target to w
                  exit repeat
                end if
              end repeat
            end try
            set value of attribute "AXMinimized" of target to false
          end tell
          set frontmost of application process \(q(proc)) to true
          return "restored"
        end tell
        """
    }

    static let closeScript = """
    tell application "System Events"
      set procName to name of first application process whose frontmost is true
      if procName is in {"Google Chrome", "Safari", "Hand Control"} then return "blocked:" & procName
      keystroke "w" using command down
      return "closed"
    end tell
    """

    static let focusChromeScript = """
    tell application "System Events"
      if not (exists application process "Google Chrome") then return "none"
      tell application process "Google Chrome"
        if (count of windows) is 0 then return "none"
        set w to window 1
        try
          set value of attribute "AXMinimized" of w to false
        end try
        perform action "AXRaise" of w
        set frontmost to true
        return "focused"
      end tell
      return "none"
    end tell
    """

    static let openCommands: [GestureAction: [[String]]] = [
        .safari: [["-a", "Safari"]],
        // Brings Chrome forward (or launches it if it is not running).
        .google: [["-a", "Google Chrome"]],
        .grok: [["-b", "com.anysphere.sand"], ["-a", "Grok Bot"]],   // /Applications/Grok Bot.app
        .messages: [["-a", "Messages"]],
    ]

    /// Runs an action (blocking — call off the main thread). Returns nil on success or an error message.
    func perform(_ a: GestureAction) -> String? {
        switch a {
        case .minimize:
            let (rc, out, err) = Actions.osa(Actions.minimizeScript)
            if rc != 0 { return Actions.friendly(err) }
            if out == "nowindow" { return "no window to minimize" }
            let parts = out.components(separatedBy: "\n") + [""]
            lock.lock(); minimizeStack.append((parts[0], parts[1])); if minimizeStack.count > 30 { minimizeStack.removeFirst() }; lock.unlock()
            return nil
        case .restore:
            while true {
                lock.lock(); let item = minimizeStack.popLast(); lock.unlock()
                guard let (proc, win) = item else { break }
                let (rc, out, err) = Actions.osa(Actions.restoreScript(proc, win))
                if rc != 0 { return Actions.friendly(err) }
                if out == "restored" { return nil }
            }
            let (rc, out, err) = Actions.osa(Actions.globalRestoreScript)
            if rc != 0 { return Actions.friendly(err) }
            return out == "restored" ? nil : "no minimized window to bring back"
        case .close:
            let (rc, out, err) = Actions.osa(Actions.closeScript)
            if rc != 0 { return Actions.friendly(err) }
            if out.hasPrefix("blocked:") { return "fist doesn't close \(out.dropFirst(8)) — it's protected" }
            return nil
        case .google:
            let (rc, out, _) = Actions.osa(Actions.focusChromeScript)
            if rc == 0 && out == "focused" { return nil }
            return openApp(a)
        default:
            return openApp(a)
        }
    }

    private func openApp(_ a: GestureAction) -> String? {
        var error = "action failed"
        for args in Actions.openCommands[a] ?? [] {
            let (rc, _, err) = Actions.run("/usr/bin/open", args)
            if rc == 0 { return nil }
            if !err.isEmpty { error = err }
        }
        return Actions.friendly(error)
    }
}
