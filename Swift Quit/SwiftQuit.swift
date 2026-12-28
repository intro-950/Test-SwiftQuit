//
//  SwiftQuit.swift
//  Swift Quit
//
//  Created by Johnny Baird on 5/25/22.
//

import Foundation
import AppKit
import ApplicationServices
import os.log
import AXSwift
import Swindler
import PromiseKit

class SwiftQuit {
    
    /*
     Settings
     */
    
    @objc class func getSettings() -> [String:String] {
        return userDefaults.object(forKey: "SwiftQuitSettings") as? [String:String] ?? ["launchAtLogin":"false","menubarIconEnabled":"true","excludeBehaviour":"excludeApps","launchHidden":"true","closeDelay":"2"]
    }
    
    @objc class func updateSettings(){
        userDefaults.set(swiftQuitSettings, forKey: "SwiftQuitSettings")
    }
    
    @objc class func getExcludedApps() -> [String] {
        return userDefaults.object(forKey: "SwiftQuitExcludedApps") as? [String] ?? []
    }
    
    @objc class func updateExcludedApps(){
        userDefaults.set(swiftQuitExcludedApps, forKey: "SwiftQuitExcludedApps")
    }
    
    @objc class func enableExcludedApps(){
        swiftQuitSettings["excludeBehaviour"] = "excludeApps"
        updateSettings()
    }
    
    @objc class func enableIncludedApps(){
        swiftQuitSettings["excludeBehaviour"] = "includeApps"
        updateSettings()
    }
    
    @objc class func enableMenubarIcon(){
        swiftQuitSettings["menubarIconEnabled"] = "true"
        updateSettings()
    }
    @objc class func disableMenubarIcon(){
        swiftQuitSettings["menubarIconEnabled"] = "false"
        updateSettings()
    }
    
    @objc class func enableLaunchAtLogin(){
        swiftQuitSettings["launchAtLogin"] = "true"
        updateSettings()
    }
    @objc class func disableLaunchAtLogin(){
        swiftQuitSettings["launchAtLogin"] = "false"
        updateSettings()
    }
    
    @objc class func enableLaunchHidden(){
        swiftQuitSettings["launchHidden"] = "true"
        updateSettings()
    }
    @objc class func disableLaunchHidden(){
        swiftQuitSettings["launchHidden"] = "false"
        updateSettings()
    }

    @objc class func setCloseDelay(_ delay: String){
        swiftQuitSettings["closeDelay"] = delay
        updateSettings()
    }



    private static var mouseMonitor: Any?
    private static var keyboardMonitor: Any?

    private static var pending: [Int32: UUID] = [:]
    private static var spaceObserver: NSObjectProtocol?
    private static var activationObserver: NSObjectProtocol?
    private static var targetTimer: Timer?
    private static var recentTarget: LastWindowPolicy.Target?

    private struct CloseClick {
        let app: NSRunningApplication
        let windowID: CGWindowID
        let position: CGPoint
        let timestamp: TimeInterval
    }

    private static var closeClick: CloseClick?

    @objc class func activateAutomaticAppClosing() {

        guard mouseMonitor == nil else { return }

        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { _ in
            // A Space transition can also make a window disappear from the screen.
            closeClick = nil
            recentTarget = nil
            pending.removeAll()
        }

        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { _ in
            trackFrontmostWindow()
        }
        trackFrontmostWindow()

        mouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseUp]
        ) { event in

            if event.type == .leftMouseDown {
                handleMouseDown(event)
            } else if event.type == .leftMouseUp {
                handleMouseUp(event)
            }
        }

        keyboardMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: .keyDown
        ) { event in

            handleKeyboardClose(event)
        }

        NSLog("SQ4: event-driven closing enabled")

        if mouseMonitor == nil {
            NSLog("SQ4: mouse monitor unavailable")
        }

        if keyboardMonitor == nil {
            NSLog("SQ4: keyboard monitor unavailable")
        }
    }

    // Sampling only records a potential target in these two apps. It never
    // requests termination. A close click or Command-W is still required.
    private static func trackFrontmostWindow() {
        targetTimer?.invalidate()
        targetTimer = nil
        recentTarget = nil
        guard let app = NSWorkspace.shared.frontmostApplication,
              LastWindowPolicy.usesWindowServer(app.bundleIdentifier),
              app.activationPolicy == .regular, isEligible(app) else { return }

        func capture() {
            recentTarget = observedTarget(app)
        }
        capture()
        let timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { timer in
            guard app.isActive, !app.isTerminated else {
                timer.invalidate()
                return
            }
            capture()
        }
        timer.tolerance = 0.08
        targetTimer = timer
    }

    private static func observedTarget(_ app: NSRunningApplication) -> LastWindowPolicy.Target? {
        guard !app.isHidden, let bundleID = app.bundleIdentifier,
              let windows = LastWindowPolicy.snapshot(for: app.processIdentifier)
        else { return nil }
        return LastWindowPolicy.lastTarget(
            windows, display: CGDisplayBounds(CGMainDisplayID()), bundleID: bundleID,
            pid: app.processIdentifier, now: ProcessInfo.processInfo.systemUptime, recent: recentTarget
        )
    }

    private static func closeTarget(_ app: NSRunningApplication) -> CGWindowID? {
        if LastWindowPolicy.usesWindowServer(app.bundleIdentifier) {
            return observedTarget(app)?.id
        }
        guard case let .single(id) = windowState(app) else { return nil }
        return id
    }

    private static func closeButtonAt(
        _ point: CGPoint
    ) -> AXUIElement? {

        let system = AXUIElementCreateSystemWide()
        var hit: AXUIElement?

        guard AXUIElementCopyElementAtPosition(
            system,
            Float(point.x),
            Float(point.y),
            &hit
        ) == .success else { return nil }

        guard var element = hit else { return nil }

        for _ in 0..<4 {

            var subrole: CFTypeRef?

            if AXUIElementCopyAttributeValue(
                element,
                kAXSubroleAttribute as CFString,
                &subrole
            ) == .success,
               let role = subrole as? String,
               role == kAXCloseButtonSubrole {

                return element
            }

            var parent: CFTypeRef?

            guard AXUIElementCopyAttributeValue(
                element,
                kAXParentAttribute as CFString,
                &parent
            ) == .success,
                  let value = parent,
                  CFGetTypeID(value) == AXUIElementGetTypeID()
            else { return nil }

            element = value as! AXUIElement
        }

        return nil
    }

    private static func handleMouseDown(
        _ event: NSEvent
    ) {

        closeClick = nil

        guard let point = event.cgEvent?.location else { return }
        let front = NSWorkspace.shared.frontmostApplication
        let before = front.flatMap { app -> LastWindowPolicy.Target? in
            guard LastWindowPolicy.usesWindowServer(app.bundleIdentifier),
                  app.activationPolicy == .regular, isEligible(app) else { return nil }
            return observedTarget(app)
        }

        let app: NSRunningApplication
        let windowID: CGWindowID
        if let button = closeButtonAt(point) {
            var pid: pid_t = 0
            guard AXUIElementGetPid(button, &pid) == .success,
                  let owner = NSRunningApplication(processIdentifier: pid),
                  owner.activationPolicy == .regular, isEligible(owner)
            else { return }
            app = owner
            if let target = before, target.pid == pid {
                windowID = target.id
            } else {
                guard let id = closeTarget(owner) else { return }
                windowID = id
            }
        } else {
            // Some custom title bars omit AXCloseButton. A click alone is never
            // enough: the observed window must disappear and stay closed.
            guard let owner = front, let target = before,
                  target.matchesClosePoint(point),
                  let click = event.cgEvent,
                  click.getIntegerValueField(.mouseEventWindowUnderMousePointer) == Int64(target.id)
            else { return }
            app = owner
            windowID = target.id
        }

        closeClick = CloseClick(
            app: app,
            windowID: windowID,
            position: point,
            timestamp: event.timestamp
        )
    }

    private static func handleMouseUp(
        _ event: NSEvent
    ) {

        guard let click = closeClick else { return }

        closeClick = nil

        guard let point = event.cgEvent?.location
        else { return }

        let distance = hypot(
            Double(point.x - click.position.x),
            Double(point.y - click.position.y)
        )

        let elapsed = event.timestamp - click.timestamp

        guard distance <= 8,
              elapsed >= 0,
              elapsed <= 3
        else { return }

        requestClose(click.app, windowID: click.windowID, reason: "close button")
    }

    private static func handleKeyboardClose(
        _ event: NSEvent
    ) {

        let modifiers = event.modifierFlags.intersection(
            [.command, .shift, .option, .control]
        )

        guard modifiers == .command,
              !event.isARepeat,
              event.charactersIgnoringModifiers?.lowercased() == "w"
                || event.characters?.lowercased() == "w"
                || (event.keyCode == 13 && event.charactersIgnoringModifiers?.lowercased() == "ц"),
              let app = NSWorkspace.shared.frontmostApplication,
              app.activationPolicy == .regular,
              isEligible(app),
              let windowID = closeTarget(app)
        else { return }

        requestClose(app, windowID: windowID, reason: "Command-W")
    }

    private static func windowState(
        _ app: NSRunningApplication, closing: CGWindowID? = nil
    ) -> LastWindowPolicy.State {

        guard !app.isTerminated else { return .blocked }

        let element = AXUIElementCreateApplication(
            app.processIdentifier
        )

        _ = AXUIElementSetMessagingTimeout(element, 0.2)

        var value: CFTypeRef?

        let result = AXUIElementCopyAttributeValue(
            element,
            kAXWindowsAttribute as CFString,
            &value
        )

        if result == .noValue, let id = closing,
           LastWindowPolicy.usesWindowServer(app.bundleIdentifier), AXIsProcessTrusted() {
            return LastWindowPolicy.state(for: app, accessibilityWindows: [], closing: id)
        }
        guard result == .success,
              let windows = value as? [AXUIElement]
        else { return .blocked }

        if LastWindowPolicy.usesWindowServer(app.bundleIdentifier) {
            return LastWindowPolicy.state(for: app, accessibilityWindows: windows, closing: closing)
        }
        switch windows.count {
        case 0: return .empty
        case 1: return .single(kCGNullWindowID)
        default: return .blocked
        }
    }

    private static func isEligible(
        _ app: NSRunningApplication
    ) -> Bool {

        guard !app.isTerminated,
              app.isFinishedLaunching,
              app.processIdentifier !=
                ProcessInfo.processInfo.processIdentifier,
              let url = app.bundleURL
        else { return false }

        var path = url.absoluteString

        if path.hasSuffix("/") {
            path.removeLast()
        }

        path = path
            .replacingOccurrences(of: "file://", with: "")
            .replacingOccurrences(of: "%20", with: " ")

        let excludedServices = [
            "/System/Library/CoreServices/Spotlight.app",
            "/System/Library/CoreServices/Finder.app",
            "/System/Library/CoreServices/NotificationCenter.app"
        ]

        return !excludedServices.contains(path)
            && shouldCloseApplication(applicationName: path)
    }


    private static func requestClose(
        _ app: NSRunningApplication,
        windowID: CGWindowID,
        reason: String
    ) {

        guard isEligible(app) else { return }

        let pid = app.processIdentifier
        let token = UUID()
        let name = app.localizedName ?? "Unknown"
        let special = LastWindowPolicy.usesWindowServer(app.bundleIdentifier)
        if special {
            recentTarget = nil
            os_log("SQ4: %{public}@ gesture=%{public}@ window=%u", type: .default,
                   app.bundleIdentifier ?? "", reason, windowID)
        }

        pending[pid] = token

        NSLog("%@", "SQ4: close action: \(name), \(reason)")

        let delay = max(
            0,
            Int(swiftQuitSettings["closeDelay"] ?? "2") ?? 2
        )

        func checkAfterAnimation(_ attemptsLeft: Int) {
            guard pending[pid] == token else { return }
            guard isEligible(app) else { pending.removeValue(forKey: pid); return }

            let state = windowState(app, closing: windowID)
            if special && attemptsLeft > 0 && (state == .single(windowID) || state == .blocked) {
                // AppKit sometimes still reports the closing window during animation.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    checkAfterAnimation(attemptsLeft - 1)
                }
                return
            }
            guard state == .empty else {
                pending.removeValue(forKey: pid)
                return
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.3, Double(delay))) {
                guard pending[pid] == token else { return }
                pending.removeValue(forKey: pid)
                guard isEligible(app),
                      windowState(app, closing: windowID) == .empty
                else { return }
                if special {
                    os_log("SQ4: %{public}@ requesting quit", type: .default, app.bundleIdentifier ?? "")
                }
                terminateApplication(app: app)
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            checkAfterAnimation(special ? 3 : 0)
        }
    }

    class func shouldCloseApplication(applicationName:String) -> Bool {
        return (swiftQuitSettings["excludeBehaviour"] == "excludeApps" && !swiftQuitExcludedApps.contains(applicationName)) || (swiftQuitSettings["excludeBehaviour"] == "includeApps" && swiftQuitExcludedApps.contains(applicationName))
    }
    
    class func terminateApplication(app:NSRunningApplication) {
        print("Terminated " + (app.localizedName ?? "<no_name>"))
        let accepted = app.terminate()
        if LastWindowPolicy.usesWindowServer(app.bundleIdentifier) {
            os_log("SQ4: %{public}@ quit accepted=%{public}@", type: .default,
                   app.bundleIdentifier ?? "", String(accepted))
        }
    }
    
    class func hideMenu(){
        statusItem.isVisible = false
    }
    
    class func showMenu(){
        statusItem.isVisible = true
    }
    
    
}
