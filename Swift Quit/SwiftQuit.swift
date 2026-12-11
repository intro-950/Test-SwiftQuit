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


    private static var fallbackTimer: Timer?

    private static var tracked: [
        Int32: (
            app: NSRunningApplication,
            count: Int?,
            lastActive: Date
        )
    ] = [:]

    private static var pending: [Int32: UUID] = [:]

    @objc class func activateAutomaticAppClosing() {

        swindler.on { (event: WindowDestroyedEvent) in
            let pid = event.window.application.processIdentifier

            DispatchQueue.main.async {
                guard let app = NSRunningApplication(
                    processIdentifier: pid
                ) else { return }

                if windowCount(app) == 0 {
                    requestClose(app)
                }
            }
        }

        guard fallbackTimer == nil else { return }

        let timer = Timer(
            timeInterval: 0.5,
            repeats: true
        ) { _ in
            pollActiveWindows()
        }

        fallbackTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        print("Native AX fallback enabled")
    }

    private static func windowCount(
        _ app: NSRunningApplication
    ) -> Int? {

        guard !app.isTerminated else { return nil }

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
        else { return nil }

        return windows.count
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

    private static func pollActiveWindows() {

        let now = Date()

        if let app = NSWorkspace.shared.frontmostApplication,
           app.activationPolicy == .regular,
           isEligible(app) {

            let pid = app.processIdentifier

            if var entry = tracked[pid] {
                entry.lastActive = now
                tracked[pid] = entry
            } else {
                tracked[pid] = (app, nil, now)
            }
        }

        tracked = tracked.filter {
            !$0.value.app.isTerminated
            && now.timeIntervalSince($0.value.lastActive) <= 3
        }

        let candidates = tracked.sorted {
            $0.value.lastActive > $1.value.lastActive
        }.prefix(2)

        for (pid, entry) in candidates {

            guard isEligible(entry.app),
                  let count = windowCount(entry.app)
            else { continue }

            if count > 0 {
                pending.removeValue(forKey: pid)
            }

            if let previous = entry.count,
               previous > 0,
               count == 0 {

                print("AX fallback: last window closed")
                requestClose(entry.app)
            }

            tracked[pid] = (
                entry.app,
                count,
                entry.lastActive
            )
        }
    }

    private static func requestClose(
        _ app: NSRunningApplication
    ) {

        guard isEligible(app) else { return }

        let pid = app.processIdentifier

        guard pending[pid] == nil else { return }

        let token = UUID()
        pending[pid] = token

        let delay = max(
            0,
            Int(swiftQuitSettings["closeDelay"] ?? "2") ?? 2
        )

        DispatchQueue.main.asyncAfter(
            deadline: .now() + .seconds(delay)
        ) {
            guard pending[pid] == token else { return }

            pending.removeValue(forKey: pid)

            guard isEligible(app),
                  windowCount(app) == 0
            else { return }

            terminateApplication(app: app)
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
