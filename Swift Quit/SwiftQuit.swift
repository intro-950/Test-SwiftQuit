//
//  SwiftQuit.swift
//  Swift Quit
//
//  Created by Johnny Baird on 5/25/22.
//

import Foundation
import AppKit
import ApplicationServices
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
            pending.removeAll()
        }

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

        NSLog("SQ3: event-driven closing enabled")

        if mouseMonitor == nil {
            NSLog("SQ3: mouse monitor unavailable")
        }

        if keyboardMonitor == nil {
            NSLog("SQ3: keyboard monitor unavailable")
        }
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

        guard let point = event.cgEvent?.location,
              let button = closeButtonAt(point)
        else { return }

        var pid: pid_t = 0

        guard AXUIElementGetPid(button, &pid) == .success,
              let app = NSRunningApplication(
                  processIdentifier: pid
              ),
              app.activationPolicy == .regular,
              isEligible(app),
              case let .single(windowID) = windowState(app)
        else { return }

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
              case let .single(windowID) = windowState(app)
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

        pending[pid] = token

        NSLog("%@", "SQ3: close action: \(name), \(reason)")

        let delay = max(
            0,
            Int(swiftQuitSettings["closeDelay"] ?? "2") ?? 2
        )

        DispatchQueue.main.asyncAfter(
            deadline: .now() + 0.35
        ) {

            guard pending[pid] == token else { return }

            guard isEligible(app),
                  windowState(app, closing: windowID) == .empty
            else {

                pending.removeValue(forKey: pid)
                NSLog("%@", "SQ3: cancelled: \(name)")
                return
            }

            DispatchQueue.main.asyncAfter(
                deadline: .now() + max(0.3, Double(delay))
            ) {

                guard pending[pid] == token else { return }

                pending.removeValue(forKey: pid)

                guard isEligible(app),
                      windowState(app, closing: windowID) == .empty
                else {

                    NSLog("%@", "SQ3: final check cancelled: \(name)")
                    return
                }

                NSLog("%@", "SQ3: terminating: \(name)")
                terminateApplication(app: app)
            }
        }
    }

    class func shouldCloseApplication(applicationName:String) -> Bool {
        return (swiftQuitSettings["excludeBehaviour"] == "excludeApps" && !swiftQuitExcludedApps.contains(applicationName)) || (swiftQuitSettings["excludeBehaviour"] == "includeApps" && swiftQuitExcludedApps.contains(applicationName))
    }
    
    class func terminateApplication(app:NSRunningApplication) {
        print("Terminated " + (app.localizedName ?? "<no_name>"))
        app.terminate()
    }
    
    class func hideMenu(){
        statusItem.isVisible = false
    }
    
    class func showMenu(){
        statusItem.isVisible = true
    }
    
    
}
