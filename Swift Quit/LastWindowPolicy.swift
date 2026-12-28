import AppKit
import ApplicationServices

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

        for window in windows {
            let frame = window.bounds
            guard !frame.isNull, !frame.isInfinite else { return .blocked }
            if frame.isEmpty { continue }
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

            // Network Monitor can order its main window out instead of destroying it.
            // Only the exact window observed at the user's close action may disappear this way.
            if bundleID == networkMonitor && window.id == closing { continue }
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

    static func state(for app: NSRunningApplication, accessibilityWindows: [AXUIElement],
                      closing: CGWindowID?) -> State {
        guard !app.isHidden, let bundleID = app.bundleIdentifier,
              let rows = CGWindowListCopyWindowInfo(
                  [.optionAll, .excludeDesktopElements], kCGNullWindowID
              ) as? [[String: Any]], !rows.isEmpty else { return .blocked }

        let pid = app.processIdentifier
        var owned: [Window] = []
        for row in rows where (row[kCGWindowOwnerPID as String] as? pid_t) == pid {
            guard let id = row[kCGWindowNumber as String] as? CGWindowID, id != kCGNullWindowID,
                  let layer = row[kCGWindowLayer as String] as? Int,
                  let rect = row[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: rect)
            else { return .blocked }
            owned.append(Window(id: id, bounds: bounds,
                                onScreen: row[kCGWindowIsOnscreen as String] as? Bool ?? false,
                                layer: layer))
        }
        let result = state(for: owned, display: CGDisplayBounds(CGMainDisplayID()),
                           bundleID: bundleID, closing: closing,
                           minimizedOrModal: hasBlockingWindow(accessibilityWindows))
        NSLog("%@", "SQ3: \(bundleID) AX=\(accessibilityWindows.count) CG=\(owned.count) state=\(result)")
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
                case .attributeUnsupported, .noValue:
                    continue
                default:
                    return true
                }
            }
        }
        return false
    }
}
