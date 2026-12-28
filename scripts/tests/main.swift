import AppKit

let display = CGRect(x: 0, y: 0, width: 1470, height: 956)
let hiddenPanel = ThingsWindows.Window(bounds: CGRect(x: 0, y: 456, width: 500, height: 500),
                                       onScreen: false, layer: 0)
let menu = ThingsWindows.Window(bounds: CGRect(x: 0, y: 0, width: 1470, height: 33),
                                onScreen: false, layer: 0)
let list = ThingsWindows.Window(bounds: CGRect(x: 820, y: 52, width: 630, height: 885),
                                onScreen: true, layer: 0)
let secondList = ThingsWindows.Window(bounds: CGRect(x: 10, y: 10, width: 700, height: 650),
                                      onScreen: true, layer: 0)
let offSpace = ThingsWindows.Window(bounds: secondList.bounds, onScreen: false, layer: 0)
let quickEntry = ThingsWindows.Window(bounds: hiddenPanel.bounds, onScreen: true, layer: 3)
let visibleSquare = ThingsWindows.Window(bounds: hiddenPanel.bounds, onScreen: true, layer: 0)
let empty = ThingsWindows.Window(bounds: .zero, onScreen: false, layer: 0)

func count(_ windows: [ThingsWindows.Window], blocked: Bool = false) -> Int? {
    ThingsWindows.count(windows, display: display, minimizedOrModal: blocked)
}

precondition(count([list, hiddenPanel, empty]) == 1)
precondition(count([hiddenPanel, menu, menu, empty]) == 0)
precondition(count([list, secondList, hiddenPanel]) == 2)
precondition(count([secondList, hiddenPanel]) == 1)
precondition(count([list, offSpace]) == nil)
precondition(count([offSpace, hiddenPanel]) == nil)
precondition(count([hiddenPanel, quickEntry]) == nil)
precondition(count([visibleSquare]) == 1)
precondition(count([hiddenPanel, hiddenPanel]) == nil)
precondition(count([hiddenPanel], blocked: true) == nil)
precondition(count([list], blocked: true) == nil)
precondition(count([]) == 0)
print("Things window checks passed.")
