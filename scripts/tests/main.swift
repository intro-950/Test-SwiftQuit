import AppKit

typealias Policy = LastWindowPolicy
let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
let panel = Policy.Window(id: 584, bounds: CGRect(x: 0, y: 456, width: 500, height: 500),
                          onScreen: false, layer: 0)
let menu = Policy.Window(id: 595, bounds: CGRect(x: 0, y: 0, width: 1470, height: 33),
                         onScreen: false, layer: 0)
let list = Policy.Window(id: 579, bounds: CGRect(x: 820, y: 52, width: 630, height: 885),
                         onScreen: true, layer: 0)
let monitor = Policy.Window(id: 1540, bounds: CGRect(x: 499, y: 34, width: 820, height: 872),
                            onScreen: true, layer: 0)
let retained = Policy.Window(id: monitor.id, bounds: CGRect(x: 89, y: 34, width: 820, height: 872),
                             onScreen: false, layer: 0)
let other = Policy.Window(id: 1550, bounds: retained.bounds, onScreen: false, layer: 0)
let quickEntry = Policy.Window(id: 590, bounds: panel.bounds, onScreen: true, layer: 3)
let visibleSquare = Policy.Window(id: 591, bounds: panel.bounds, onScreen: true, layer: 0)
let empty = Policy.Window(id: 578, bounds: .zero, onScreen: false, layer: 0)

func check(_ windows: [Policy.Window], _ expected: Policy.State, closing: CGWindowID? = nil,
           blocked: Bool = false, bundleID: String = Policy.things, line: UInt = #line) {
    let state = Policy.state(for: windows, display: screen, bundleID: bundleID,
                             closing: closing, minimizedOrModal: blocked)
    precondition(state == expected, "Unexpected result at line \\(line): \\(state)")
}

check([list, panel, empty], .single(list.id))
check([panel, menu, menu, empty], .empty, closing: list.id)
check([list, monitor, panel], .blocked)
check([monitor, panel], .single(monitor.id))
check([list, other], .blocked)
check([other, panel], .blocked)
check([panel, quickEntry], .blocked)
check([visibleSquare], .single(visibleSquare.id))
check([panel, panel], .blocked)
check([panel], .blocked, blocked: true)
check([list], .blocked, blocked: true)
check([], .empty)
check([monitor, panel, menu], .single(monitor.id), bundleID: Policy.networkMonitor)
check([retained, panel, menu], .empty, closing: monitor.id, bundleID: Policy.networkMonitor)
check([retained, panel], .blocked, bundleID: Policy.networkMonitor)
check([other, panel], .blocked, closing: monitor.id, bundleID: Policy.networkMonitor)
check([retained, panel], .blocked, closing: monitor.id, blocked: true, bundleID: Policy.networkMonitor)
check([monitor, panel], .single(monitor.id), closing: monitor.id, bundleID: Policy.networkMonitor)
check([retained, panel, list], .single(list.id), closing: monitor.id, bundleID: Policy.networkMonitor)
check([retained], .empty, closing: monitor.id)
check([retained, other], .blocked, closing: monitor.id)
check([retained, panel], .blocked, closing: monitor.id, blocked: true)
check([list, panel], .single(list.id), closing: list.id)
check([list, panel], .blocked, closing: list.id, blocked: true)
check([retained], .blocked, closing: monitor.id, bundleID: Policy.networkMonitor + ".agent")
precondition(!Policy.usesWindowServer("at.obdev.littlesnitch.agent"))
precondition(!Policy.usesWindowServer("at.obdev.littlesnitch"))
precondition(!Policy.usesWindowServer(nil))
print("Things and Little Snitch Network Monitor checks passed.")

// Global shortcut delivery may race with the last window being ordered out.
for bundle in [Policy.things, Policy.networkMonitor] {
    func advance(_ windows: [Policy.Window], _ prior: Policy.Target?, _ now: Double,
                 _ pid: pid_t = 199) -> Policy.Target? {
        Policy.lastTarget(windows, display: screen, bundleID: bundle, pid: pid, now: now, recent: prior)
    }
    let before = advance([monitor, panel, menu], nil, 1)
    precondition(before?.id == monitor.id)
    precondition(advance([retained, panel, menu], before, 1.15)?.id == monitor.id)
    precondition(advance([panel, menu], before, 1.15)?.id == monitor.id)
    precondition(advance([retained, panel], before, 2.3) == nil)
    precondition(advance([retained, panel], before, 1.2, 299) == nil)
    precondition(advance([retained, panel], nil, 1.2) == nil)
    precondition(advance([retained, other], before, 1.2) == nil)
    precondition(advance([monitor, list], before, 1.2) == nil)
    precondition(before!.matchesClosePoint(CGPoint(x: monitor.bounds.minX + 16, y: monitor.bounds.minY + 16)))
    precondition(!before!.matchesClosePoint(CGPoint(x: monitor.bounds.minX + 37, y: monitor.bounds.minY + 16)))
    precondition(!before!.matchesClosePoint(CGPoint(x: monitor.bounds.midX, y: monitor.bounds.midY)))
}
print("Last-window event timing and click checks passed.")

let corner = Policy.Window(id: 577, bounds: CGRect(x: 0, y: 916, width: 40, height: 40),
                           onScreen: true, layer: 3)
check([panel, menu, list, corner], .single(list.id))
check([panel, menu, corner], .empty)
check([corner, list, monitor], .blocked)
check([corner, corner], .blocked)
check([corner, list], .blocked, blocked: true)
check([corner, monitor], .blocked, bundleID: Policy.networkMonitor)
check([list, Policy.Window(id: 9, bounds: corner.bounds, onScreen: true, layer: 0)], .blocked)
print("Things corner panel checks passed")
