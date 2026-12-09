#!/usr/bin/env python3
"""Apply opt-in order experiments to a temporary audit-instrumented player."""
import pathlib, sys
if len(sys.argv) != 3: raise SystemExit('usage: make_order.py input.swift output.swift')
s=pathlib.Path(sys.argv[1]).read_text()
def once(a,b):
 global s
 if s.count(a)!=1: raise SystemExit('order instrumentation anchor changed: '+repr(a))
 s=s.replace(a,b,1)
once('import AppKit','import AppKit\nimport QuartzCore')
once('    let startupMode = ProcessInfo.processInfo.environment["BOO_STARTUP_MODE"] ?? "gate"', '''    let orderMode = ProcessInfo.processInfo.environment["BOO_ORDER_MODE"] ?? "baseline"
    var orderInFlight = false
    var orderDisplayLink: CADisplayLink?
    var orderTicks = 0
    var orderLastSize = CGSize.zero
    let startupMode = ProcessInfo.processInfo.environment["BOO_STARTUP_MODE"] ?? "gate"''')
once('        view.delegate = self', '''        if orderMode == "ready" || orderMode == "combined" { view.isPaused = true }
        view.delegate = self''')
once('    func start() throws {', '''    @objc func orderDisplayTick(_ link: CADisplayLink) {
        let size = view.drawableSize
        if window.isVisible && window.occlusionState.contains(.visible) && view.window != nil && size.width > 0 && size.height > 0 {
            if size == orderLastSize { orderTicks += 1 } else { orderTicks = 1; orderLastSize = size }
        } else { orderTicks = 0 }
        if orderTicks >= 10 {
            link.invalidate(); orderDisplayLink = nil
            PlaybackAudit.shared.gateEvent("order_ready",self,0,UInt64(orderTicks))
            view.isPaused = false
        }
    }
    func start() throws {''')
once('        window.makeKeyAndOrderFront(nil)', '''        if orderMode == "animation" { window.animationBehavior = .none }
        window.makeKeyAndOrderFront(nil)''')
once('        NSApp.activate(ignoringOtherApps: true)', '''        NSApp.activate(ignoringOtherApps: true)
        if orderMode == "ready" || orderMode == "combined" {
            let link = window.displayLink(target:self, selector:#selector(orderDisplayTick(_:)))
            orderDisplayLink = link; link.add(to:.main, forMode:.common)
        }''')
once('    func draw(in view: MTKView) {', '''    func draw(in view: MTKView) {
        if (orderMode == "serial" || orderMode == "combined") && firstPresentationGate.state == .waiting && orderInFlight { return }''')
once('            command.present(drawable); command.commit(); renderedFrames += 1', '''            if (orderMode == "serial" || orderMode == "combined") && firstPresentationGate.state == .waiting {
                orderInFlight = true
                drawable.addPresentedHandler { [weak self] _ in DispatchQueue.main.async { self?.orderInFlight = false } }
            }
            command.present(drawable); command.commit(); renderedFrames += 1''')
once('        firstPresentationGate.cancel();view.isPaused=true;PlaybackAudit.shared.gateEvent("gate_window_closed",self,0,0)', '''        orderDisplayLink?.invalidate();orderDisplayLink=nil
        firstPresentationGate.cancel();view.isPaused=true;PlaybackAudit.shared.gateEvent("gate_window_closed",self,0,0)''')
pathlib.Path(sys.argv[2]).write_text(s)
print('PASS presentation-order instrumentation anchors')
