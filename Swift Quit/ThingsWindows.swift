import AppKit
import ApplicationServices

// Things 3 can keep a hidden Quick Entry window when its last list closes.
// Count the same process on all Spaces. A minimized document must still veto quit.
enum ThingsWindows {
    static let bundleID = "com.culturedcode.ThingsMac"

    struct Window {
        let bounds: CGRect
        let onScreen: Bool
        let layer: Int
    }

    static func count(_ windows: [Window], display: CGRect, minimizedOrModal: Bool) -> Int? {
        guard !minimizedOrModal else { return nil }

        var visible = 0
        var ignoredPanel = false
        for window in windows {
            let frame = window.bounds
            guard !frame.isNull, !frame.isInfinite else { return nil }
            if frame.isEmpty { continue }
            if window.layer != 0 {
                // A visible floating panel, e.g. Quick Entry, still needs the app.
                if window.onScreen && window.layer > 0
                    && window.layer < Int(CGWindowLevelForKey(.mainMenuWindow)) {
                    return nil
                }
                continue
            }
            if window.onScreen {
                visible += 1
                continue
            }
            // Only the known offscreen panel at the AppKit origin and menu-bar
            // surfaces are incidental. An unknown offscreen window blocks quit.
            if frame == CGRect(x: display.minX, y: display.maxY - 500, width: 500, height: 500),
               !ignoredPanel {
                ignoredPanel = true
                continue
            }
            if frame.height == 33, frame.width >= 500, frame.minY == display.minY {
                continue
            }
            return nil
        }
        return visible
    }

    static func count(for pid: pid_t, accessibilityWindows: [AXUIElement]) -> Int? {
        guard let rows = CGWindowListCopyWindowInfo(
            [.optionAll, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]], !rows.isEmpty else { return nil }

        var owned: [Window] = []
        for row in rows where (row[kCGWindowOwnerPID as String] as? pid_t) == pid {
            guard let layer = row[kCGWindowLayer as String] as? Int,
                  let rect = row[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: rect)
            else { return nil }
            owned.append(Window(bounds: bounds,
                                onScreen: row[kCGWindowIsOnscreen as String] as? Bool ?? false,
                                layer: layer))
        }
        let count = count(owned, display: CGDisplayBounds(CGMainDisplayID()),
                          minimizedOrModal: hasBlockingWindow(accessibilityWindows))
        NSLog("SQ3: Things AX=%ld CG=%ld count=%ld", accessibilityWindows.count, owned.count, count ?? -1)
        return count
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
