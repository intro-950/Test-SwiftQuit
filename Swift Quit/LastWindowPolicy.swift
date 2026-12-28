import AppKit
import ApplicationServices
import os.log

// The two GUI apps retain auxiliary windows after the last document closes.
enum LastWindowPolicy {
    static let things = "com.culturedcode.ThingsMac"
    static let networkMonitor = "at.obdev.littlesnitch.networkmonitor"

    enum State: Equatable {
        case empty
        case single(CGWindowID)
        case blocked
    }

    struct Window {
        let id: CGWindowID
        let bounds: CGRect
        let onScreen: Bool
        let layer: Int
    }

    static func usesWindowServer(_ bundleID: String?) -> Bool {
        bundleID == things || bundleID == networkMonitor
    }

    static func state(for windows: [Window], display: CGRect, bundleID: String,
                      closing: CGWindowID? = nil, minimizedOrModal: Bool = false) -> State {
        guard usesWindowServer(bundleID), !minimizedOrModal else { return .blocked }
        var visible: CGWindowID?
        var ignoredPanel = false
        var ignoredCornerPanel = false

        for window in windows {
            let frame = window.bounds
            guard !frame.isNull, !frame.isInfinite else { return .blocked }
            if frame.isEmpty { continue }
            // Things shows a small floating surface at the lower left while
            // its list is open. Never ignore a second panel or a normal window.
            if bundleID == things, window.layer == 3, window.onScreen,
               frame == CGRect(x: display.minX, y: display.maxY - 40, width: 40, height: 40) {
                guard !ignoredCornerPanel else { return .blocked }
                ignoredCornerPanel = true
                continue
            }
            if window.layer != 0 {
                // A visible floating panel, e.g. Quick Entry, still needs the app.
                if window.onScreen && window.layer > 0
                    && window.layer < Int(CGWindowLevelForKey(.mainMenuWindow)) {
                    return .blocked
                }
                continue
            }
            if window.onScreen {
                guard visible == nil else { return .blocked }
                visible = window.id
                continue
            }

            // Both apps can retain their closed window offscreen. The ID was
            // captured before the click or Command-W, never inferred afterwards.
            if window.id == closing { continue }
            if frame == CGRect(x: display.minX, y: display.maxY - 500, width: 500, height: 500),
               !ignoredPanel {
                ignoredPanel = true
                continue
            }
            if frame.height == 33, frame.width >= 500, frame.minY == display.minY {
                continue
            }
            // Unrecognized windows may be minimized or open on another Space.
            return .blocked
        }
        if let id = visible { return .single(id) }
        return .empty
    }

    // Capture the number of the only normal window *before* doing any AX
    // messaging. A global monitor can receive Command-W after AppKit has
    // already removed the window. Keep only a short-lived, per-process sample.
    struct Target {
        let pid: pid_t
        let id: CGWindowID
        let bounds: CGRect
        let time: TimeInterval

        func matchesClosePoint(_ point: CGPoint) -> Bool {
            let x = point.x - bounds.minX
            let y = point.y - bounds.minY
            return (6...27).contains(x) && (5...31).contains(y)
        }
    }

    static func lastTarget(_ windows: [Window], display: CGRect, bundleID: String,
                           pid: pid_t, now: TimeInterval, recent: Target?) -> Target? {
        let current = state(for: windows, display: display, bundleID: bundleID)
        if case let .single(id) = current,
           let window = windows.first(where: { $0.id == id }) {
            return Target(pid: pid, id: id, bounds: window.bounds, time: now)
        }
        // Never infer a close from an empty list alone. If the event arrived
        // late, only the previously visible window of the same process can match.
        guard let last = recent, last.pid == pid, now >= last.time, now - last.time <= 0.85,
              state(for: windows, display: display, bundleID: bundleID, closing: last.id) == .empty
        else { return nil }
        return last
    }

    static func snapshot(for pid: pid_t) -> [Window]? {
        guard let rows = CGWindowListCopyWindowInfo(
            [.optionAll, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]], !rows.isEmpty else { return nil }
        var owned: [Window] = []
        for row in rows where (row[kCGWindowOwnerPID as String] as? pid_t) == pid {
            guard let id = row[kCGWindowNumber as String] as? CGWindowID, id != kCGNullWindowID,
                  let layer = row[kCGWindowLayer as String] as? Int,
                  let rect = row[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: rect)
            else { return nil }
            owned.append(Window(id: id, bounds: bounds,
                                onScreen: row[kCGWindowIsOnscreen as String] as? Bool ?? false,
                                layer: layer))
        }
        return owned
    }

    static func state(for app: NSRunningApplication, accessibilityWindows: [AXUIElement],
                      closing: CGWindowID?) -> State {
        guard !app.isHidden, let bundleID = app.bundleIdentifier,
              let owned = snapshot(for: app.processIdentifier) else { return .blocked }
        let result = state(for: owned, display: CGDisplayBounds(CGMainDisplayID()),
                           bundleID: bundleID, closing: closing,
                           minimizedOrModal: hasBlockingWindow(accessibilityWindows))
        os_log("SQ4: %{public}@ AX=%ld CG=%ld state=%{public}@", type: .default,
               bundleID, accessibilityWindows.count, owned.count, String(describing: result))
        return result
    }

    private static func hasBlockingWindow(_ windows: [AXUIElement]) -> Bool {
        for window in windows {
            for attribute in [kAXMinimizedAttribute, kAXModalAttribute] {
                var value: CFTypeRef?
                let result = AXUIElementCopyAttributeValue(window, attribute as CFString, &value)
                switch result {
                case .success:
                    guard let flag = value as? Bool, !flag else { return true }
                case .attributeUnsupported, .noValue, .invalidUIElement:
                    continue
                default:
                    return true
                }
            }
        }
        return false
    }
}
