import AppKit
import XCTest
@testable import LiveCaption

final class WindowAttachmentTests: XCTestCase {
    func testQuartzCocoaCoordinateRoundTripPrimaryAndSecondaryDisplays() {
        let primaryHeight: CGFloat = 900

        // Standard window on primary display (Quartz top-left at y=100, height=500 -> Cocoa bottom at 300).
        let quartzPrimary = CGRect(x: 200, y: 100, width: 800, height: 500)
        let cocoaPrimary = WindowGeometry.quartzToCocoa(quartzPrimary, primaryDisplayHeight: primaryHeight)
        XCTAssertEqual(cocoaPrimary, NSRect(x: 200, y: 300, width: 800, height: 500))
        XCTAssertEqual(WindowGeometry.cocoaToQuartz(cocoaPrimary, primaryDisplayHeight: primaryHeight), quartzPrimary)

        // Window on a secondary display positioned above the primary display (negative Quartz y).
        let quartzAbove = CGRect(x: 50, y: -600, width: 1000, height: 400)
        let cocoaAbove = WindowGeometry.quartzToCocoa(quartzAbove, primaryDisplayHeight: primaryHeight)
        XCTAssertEqual(cocoaAbove, NSRect(x: 50, y: 1100, width: 1000, height: 400))
        XCTAssertEqual(WindowGeometry.cocoaToQuartz(cocoaAbove, primaryDisplayHeight: primaryHeight), quartzAbove)
    }

    func testRelativePlacementPreservesPositionAcrossResizeAndFullscreen() {
        let windowedUHF = NSRect(x: 100, y: 120, width: 1000, height: 600)
        // User places an 800x100 caption bar horizontally centered, 42pt above the bottom edge.
        let placed = NSRect(x: 200, y: 162, width: 800, height: 100)

        let rel = WindowGeometry.relativePlacement(for: placed, in: windowedUHF, autoAttach: true)
        XCTAssertEqual(rel.centerXRatio, 0.5, accuracy: 0.001)
        XCTAssertEqual(rel.bottomMarginRatio, 42.0 / 600.0, accuracy: 0.001)
        XCTAssertEqual(rel.widthRatio, 0.8, accuracy: 0.001)
        XCTAssertTrue(rel.autoAttach)

        // Expand UHF to fullscreen (2560x1440): captions stay centered, proportional width, same bottom ratio.
        let fullscreenUHF = NSRect(x: 0, y: 0, width: 2560, height: 1440)
        let resolvedFS = WindowGeometry.resolveCaptionFrame(
            placement: rel, in: fullscreenUHF, currentHeight: 100
        )
        XCTAssertEqual(resolvedFS.midX, fullscreenUHF.midX, accuracy: 1.0)
        XCTAssertEqual(resolvedFS.width, 2048, accuracy: 1.0)
        XCTAssertEqual(resolvedFS.minY, round(1440 * (42.0 / 600.0)), accuracy: 1.0)
        XCTAssertEqual(resolvedFS.height, 100, accuracy: 1.0)

        // Shrink UHF to a narrow window (320x240): width clamps cleanly inside target bounds.
        let tinyUHF = NSRect(x: 50, y: 50, width: 320, height: 240)
        let resolvedTiny = WindowGeometry.resolveCaptionFrame(
            placement: rel, in: tinyUHF, currentHeight: 100
        )
        XCTAssertGreaterThanOrEqual(resolvedTiny.minX, tinyUHF.minX)
        XCTAssertLessThanOrEqual(resolvedTiny.maxX, tinyUHF.maxX)
        XCTAssertGreaterThanOrEqual(resolvedTiny.minY, tinyUHF.minY)
        XCTAssertLessThanOrEqual(resolvedTiny.maxY, tinyUHF.maxY)
    }

    func testMagneticCenterSnapAndDetachHysteresis() {
        let target = NSRect(x: 200, y: 100, width: 1000, height: 600) // midX = 700
        let panelSize = NSSize(width: 600, height: 100)

        // Proposed center at 712 (within 24pt threshold) snaps cleanly to 700 (origin.x = 400).
        let nearCenter = WindowGeometry.magneticSnapOrigin(
            proposedOrigin: NSPoint(x: 412, y: 150),
            panelSize: panelSize,
            targetFrame: target
        )
        XCTAssertTrue(nearCenter.snappedCenter)
        XCTAssertEqual(nearCenter.origin.x, 400)
        XCTAssertEqual(nearCenter.origin.y, 150)

        // Proposed center at 760 (outside 24pt threshold) stays unsnapped.
        let offCenter = WindowGeometry.magneticSnapOrigin(
            proposedOrigin: NSPoint(x: 460, y: 150),
            panelSize: panelSize,
            targetFrame: target
        )
        XCTAssertFalse(offCenter.snappedCenter)
        XCTAssertEqual(offCenter.origin.x, 460)

        // Small edge nudge (center 20pt outside bottom) does NOT detach (margin = 36pt).
        let slightOut = NSRect(x: 400, y: 30, width: 600, height: 100) // midY = 80 (20pt below minY=100)
        XCTAssertFalse(WindowGeometry.shouldDetach(captionFrame: slightOut, from: target))

        // Dragging clearly away (center 60pt outside bottom) DOES detach.
        let farOut = NSRect(x: 400, y: -10, width: 600, height: 100) // midY = 40 (60pt below minY=100)
        XCTAssertTrue(WindowGeometry.shouldDetach(captionFrame: farOut, from: target))
    }

    func testOcclusionIgnoresSameAppAndCornerOverlapDetectsCoveredCaptions() {
        let uhfFrame = NSRect(x: 100, y: 100, width: 1200, height: 700)
        let captionFrame = NSRect(x: 220, y: 140, width: 960, height: 90)
        let uhfPID: pid_t = 4242

        // Same-app overlay (e.g. UHF channel drawer or playback sheet) must NOT hide captions.
        let ownSheet = TrackedWindowInfo(
            windowID: 2, ownerPID: uhfPID, bundleIdentifier: "com.nakiostudio.uhf.ios",
            ownerName: "UHF", title: "", frame: uhfFrame, isFullscreen: false
        )
        XCTAssertFalse(WindowGeometry.isOccluded(
            captionFrame: captionFrame, targetFrame: uhfFrame, targetPID: uhfPID,
            windowsAbove: [ownSheet]
        ))

        // Small foreign window tucked in the top-right corner does NOT hide bottom captions.
        let cornerChat = TrackedWindowInfo(
            windowID: 3, ownerPID: 9999, bundleIdentifier: "com.apple.MobileSMS",
            ownerName: "Messages", title: "",
            frame: NSRect(x: 950, y: 500, width: 350, height: 300), isFullscreen: false
        )
        XCTAssertFalse(WindowGeometry.isOccluded(
            captionFrame: captionFrame, targetFrame: uhfFrame, targetPID: uhfPID,
            windowsAbove: [cornerChat]
        ))

        // Foreign window covering the bottom caption zone DOES auto-hide captions.
        let coveringTerminal = TrackedWindowInfo(
            windowID: 4, ownerPID: 8888, bundleIdentifier: "com.apple.Terminal",
            ownerName: "Terminal", title: "",
            frame: NSRect(x: 200, y: 100, width: 800, height: 300), isFullscreen: false
        )
        XCTAssertTrue(WindowGeometry.isOccluded(
            captionFrame: captionFrame, targetFrame: uhfFrame, targetPID: uhfPID,
            windowsAbove: [coveringTerminal]
        ))
    }

    func testFullscreenFrameDetection() {
        let screens = [
            NSRect(x: 0, y: 0, width: 1512, height: 982),
            NSRect(x: 1512, y: 0, width: 2560, height: 1440),
        ]
        XCTAssertTrue(WindowGeometry.isFullscreenFrame(
            NSRect(x: 0, y: 0, width: 1512, height: 982), screenFrames: screens
        ))
        XCTAssertTrue(WindowGeometry.isFullscreenFrame(
            NSRect(x: 1512, y: 0, width: 2560, height: 1440), screenFrames: screens
        ))
        XCTAssertFalse(WindowGeometry.isFullscreenFrame(
            NSRect(x: 100, y: 100, width: 1200, height: 700), screenFrames: screens
        ))
    }

    func testAttachmentStorePersistenceAndBrowserHeuristics() {
        let suiteName = "LiveCaptionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertTrue(AttachmentStore.defaultAutoAttach(forAppKey: "com.nakiostudio.uhf.ios"))
        XCTAssertTrue(AttachmentStore.defaultAutoAttach(forAppKey: "org.videolan.vlc"))
        XCTAssertFalse(AttachmentStore.defaultAutoAttach(forAppKey: "com.apple.Safari"))
        XCTAssertFalse(AttachmentStore.defaultAutoAttach(forAppKey: "com.google.Chrome"))

        let store = AttachmentStore(defaults: defaults)
        let uhfPlacement = RelativePlacement(
            centerXRatio: 0.5, bottomMarginRatio: 0.07, widthRatio: 0.82, autoAttach: true
        )
        store.save(uhfPlacement, forAppKey: "com.nakiostudio.uhf.ios")
        XCTAssertEqual(store.count, 1)

        // Reload in a fresh AttachmentStore instance backed by the same defaults.
        let reloaded = AttachmentStore(defaults: defaults)
        XCTAssertEqual(reloaded.placement(forAppKey: "com.nakiostudio.uhf.ios"), uhfPlacement)

        reloaded.removeAll()
        XCTAssertEqual(reloaded.count, 0)
        XCTAssertNil(AttachmentStore(defaults: defaults).placement(forAppKey: "com.nakiostudio.uhf.ios"))
    }

    func testAttachNotifiesAttachmentChangedBeforeEmittingFrame() {
        let suiteName = "LiveCaptionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = WindowAttachmentManager(store: AttachmentStore(defaults: defaults))
        var events: [String] = []
        manager.onAttachmentChanged = { target in
            events.append(target == nil ? "detached" : "attached")
        }
        manager.onFrameUpdate = { _, _ in
            events.append("frame")
        }

        let target = TrackedWindowInfo(
            windowID: 101,
            ownerPID: 5555,
            bundleIdentifier: "com.nakiostudio.uhf.ios",
            ownerName: "UHF",
            title: "UHF",
            frame: NSRect(x: 100, y: 100, width: 1200, height: 700),
            isFullscreen: false
        )
        manager.attach(to: target)
        XCTAssertEqual(events, ["attached", "frame"])
    }

    func testActiveAudioMatchesHelperProcessesAndWebKitAndRejectsFinder() {
        let vivaldiWin = TrackedWindowInfo(
            windowID: 1, ownerPID: 100, bundleIdentifier: "com.vivaldi.Vivaldi",
            ownerName: "Vivaldi", title: "YouTube", frame: NSRect(x: 0, y: 0, width: 1200, height: 800), isFullscreen: false
        )
        let safariWin = TrackedWindowInfo(
            windowID: 2, ownerPID: 200, bundleIdentifier: "com.apple.Safari",
            ownerName: "Safari", title: "Video", frame: NSRect(x: 0, y: 0, width: 1200, height: 800), isFullscreen: false
        )
        let finderWin = TrackedWindowInfo(
            windowID: 3, ownerPID: 300, bundleIdentifier: "com.apple.finder",
            ownerName: "Finder", title: "Documents", frame: NSRect(x: 0, y: 0, width: 900, height: 600), isFullscreen: false
        )

        let vivaldiHelper = AudioProcessSnapshot(pid: 101, bundleID: "com.vivaldi.Vivaldi.helper", isRunningOutput: true)
        let webkitGPU = AudioProcessSnapshot(pid: 205, bundleID: "com.apple.WebKit.GPU", isRunningOutput: true)

        XCTAssertTrue(ActiveAudioDetector.matches(window: vivaldiWin, audioProcess: vivaldiHelper))
        XCTAssertTrue(ActiveAudioDetector.matches(window: safariWin, audioProcess: webkitGPU))
        XCTAssertFalse(ActiveAudioDetector.matches(window: finderWin, audioProcess: vivaldiHelper))
        XCTAssertFalse(ActiveAudioDetector.matches(window: finderWin, audioProcess: webkitGPU))
    }

    func testRecentAudioGraceWindowAllowsBriefPauseThenExpires() {
        let uhfWin = TrackedWindowInfo(
            windowID: 10, ownerPID: 500, bundleIdentifier: "com.nakiostudio.uhf.ios",
            ownerName: "UHF", title: "UHF", frame: NSRect(x: 0, y: 0, width: 1200, height: 700), isFullscreen: false
        )
        var playing = true
        let detector = ActiveAudioDetector {
            playing
                ? [AudioProcessSnapshot(pid: 500, bundleID: "com.nakiostudio.uhf.ios", isRunningOutput: true)]
                : []
        }

        detector.refresh(force: true, now: 100.0)
        XCTAssertTrue(detector.isCurrentlyPlaying(uhfWin))
        XCTAssertTrue(detector.isEligibleForSnap(uhfWin, now: 100.0))

        // Pause playback: 4s later still within 10s grace window for snapping, but not actively playing.
        playing = false
        detector.refresh(force: true, now: 104.0)
        XCTAssertFalse(detector.isCurrentlyPlaying(uhfWin))
        XCTAssertTrue(detector.isEligibleForSnap(uhfWin, now: 104.0))

        // After 10s grace window expires, no longer eligible for snap.
        detector.refresh(force: true, now: 112.0)
        XCTAssertFalse(detector.isEligibleForSnap(uhfWin, now: 112.0))
    }

    func testAutoAttachSkipsSilentSavedFinderAndConnectsToPlayingUHF() {
        let suiteName = "LiveCaptionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = AttachmentStore(defaults: defaults)
        store.save(.defaultBottomCenter(autoAttach: true), forAppKey: "com.apple.finder")
        store.save(.defaultBottomCenter(autoAttach: true), forAppKey: "com.nakiostudio.uhf.ios")

        let detector = ActiveAudioDetector {
            [AudioProcessSnapshot(pid: 500, bundleID: "com.nakiostudio.uhf.ios", isRunningOutput: true)]
        }
        let manager = WindowAttachmentManager(store: store, audioDetector: detector)

        let finderWin = TrackedWindowInfo(
            windowID: 1, ownerPID: 300, bundleIdentifier: "com.apple.finder",
            ownerName: "Finder", title: "Downloads", frame: NSRect(x: 0, y: 0, width: 400, height: 300), isFullscreen: false
        )
        let uhfWin = TrackedWindowInfo(
            windowID: 2, ownerPID: 500, bundleIdentifier: "com.nakiostudio.uhf.ios",
            ownerName: "UHF", title: "UHF", frame: NSRect(x: 500, y: 100, width: 1200, height: 700), isFullscreen: false
        )

        manager.tryAutoAttach(in: [finderWin, uhfWin])
        XCTAssertEqual(manager.attachedWindow?.windowID, uhfWin.windowID)
        XCTAssertEqual(manager.attachedWindow?.bundleIdentifier, "com.nakiostudio.uhf.ios")
    }
}
