import CoreGraphics
import Foundation

/// High-frequency 120Hz sub-pixel smooth scroll interpolator for discrete mechanical thumb side-wheels
/// (such as Rapoo MT750PRO) and notched vertical mouse wheels when smooth glide is toggled on.
/// Emits proper `scrollWheelEventScrollPhase` (`began -> changed -> ended`) using a persistent `CGEventSource`
/// so AppKit / Safari / Chrome `NSScrollView`s never stutter.
public final class SmoothThumbWheelAnimator {
    private let lock = NSLock()
    private var pendingX: Double = 0
    private var pendingY: Double = 0
    private var timer: DispatchSourceTimer?
    private var isTimerRunning = false
    private var isFirstFrameInGesture = true
    private let eventSource: CGEventSource? = CGEventSource(stateID: .privateState)

    public static let basePixelsPerSideNotch: Double = 26.0
    public static let basePixelsPerVerticalNotch: Double = 30.0

    private let dampingPerTick: Double = 0.25
    private let snapEpsilon: Double = 0.35

    public init() {}

    public func enqueueHorizontalPixels(_ deltaX: Double) {
        guard deltaX != 0, deltaX.isFinite else { return }
        lock.lock()
        if (pendingX > 0 && deltaX < 0) || (pendingX < 0 && deltaX > 0) {
            pendingX = 0
        }
        pendingX += deltaX
        ensureTimerLocked()
        lock.unlock()
    }

    public func enqueueVerticalPixels(_ deltaY: Double) {
        guard deltaY != 0, deltaY.isFinite else { return }
        lock.lock()
        if (pendingY > 0 && deltaY < 0) || (pendingY < 0 && deltaY > 0) {
            pendingY = 0
        }
        pendingY += deltaY
        ensureTimerLocked()
        lock.unlock()
    }

    public func stopAll() {
        lock.lock()
        pendingX = 0
        pendingY = 0
        stopTimerLocked()
        lock.unlock()
    }

    private func ensureTimerLocked() {
        guard !isTimerRunning else { return }
        isFirstFrameInGesture = true
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInteractive))
        t.schedule(deadline: .now(), repeating: .microseconds(8333), leeway: .microseconds(800))
        t.setEventHandler { [weak self] in
            self?.tick()
        }
        self.timer = t
        self.isTimerRunning = true
        t.resume()
    }

    private func stopTimerLocked() {
        if let t = timer {
            t.cancel()
            timer = nil
        }
        isTimerRunning = false
    }

    private func tick() {
        lock.lock()
        var stepX: Double = 0
        var stepY: Double = 0

        if abs(pendingX) <= snapEpsilon {
            stepX = pendingX
            pendingX = 0
        } else {
            stepX = pendingX * dampingPerTick
            pendingX -= stepX
        }

        if abs(pendingY) <= snapEpsilon {
            stepY = pendingY
            pendingY = 0
        } else {
            stepY = pendingY * dampingPerTick
            pendingY -= stepY
        }

        let isBegan = isFirstFrameInGesture
        isFirstFrameInGesture = false
        let allDone = (pendingX == 0 && pendingY == 0)
        if allDone {
            stopTimerLocked()
        }
        lock.unlock()

        if stepX != 0 || stepY != 0 {
            // NSEvent.Phase: began = 1, changed = 2, ended = 4
            let phase: Int64 = isBegan ? 1 : 2
            postSmoothScrollFrame(dx: stepX, dy: stepY, phase: phase)
        }
        if allDone {
            postSmoothScrollFrame(dx: 0, dy: 0, phase: 4)
        }
    }

    private func postSmoothScrollFrame(dx: Double, dy: Double, phase: Int64) {
        let intY = Int32(dy.rounded())
        let intX = Int32(dx.rounded())
        guard let ev = CGEvent(
            scrollWheelEvent2Source: eventSource,
            units: .pixel,
            wheelCount: 2,
            wheel1: intY,
            wheel2: intX,
            wheel3: 0
        ) else {
            return
        }
        ev.setIntegerValueField(.eventSourceUserData, value: IPCConstants.syntheticSmoothEventTag)
        ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        ev.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        ev.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: dy)
        ev.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: dx)
        ev.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(intY))
        ev.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(intX))
        ev.post(tap: .cgSessionEventTap)
    }
}
