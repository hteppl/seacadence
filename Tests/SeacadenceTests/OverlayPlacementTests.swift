import Foundation
import Testing
@testable import Seacadence

struct OverlayPlacementTests {
    let main = OverlayScreen(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                             visibleFrame: CGRect(x: 0, y: 70, width: 1440, height: 800))
    let left = OverlayScreen(id: 2, frame: CGRect(x: -1280, y: -250, width: 1280, height: 800),
                             visibleFrame: CGRect(x: -1200, y: -250, width: 1200, height: 770))
    let compact = CGSize(width: 164, height: 46)

    @Test func defaultLocationAndSizeFollowTheContents() {
        var placement = OverlayPlacement()
        let frame = placement.frame(for: compact, on: main, recording: true)
        #expect(frame == CGRect(x: 638, y: 98, width: 164, height: 46))
        let expanded = CGSize(width: 253, height: 46)
        placement.remember(CGRect(origin: .init(x: 0, y: 70), size: expanded), on: main, resized: false)
        #expect(placement.frame(for: compact, on: main, recording: true).size == compact)
        #expect(placement.frame(for: expanded, on: main, recording: true).size == expanded)
    }

    @Test func dragFollowsPointerAcrossScreensAndAvoidsDockAndMenuBar() throws {
        let initial = OverlayPlacement().frame(for: compact, on: main, recording: true)
        let start = CGPoint(x: initial.midX, y: initial.midY)
        let drag = OverlayDrag(initial: initial, start: start)
        #expect(!drag.resizing)
        let pointer = CGPoint(x: -1270, y: 540)
        let screen = try #require(drag.screen(at: pointer, in: [main, left]))
        #expect(screen.id == left.id)
        let frame = drag.frame(at: pointer, on: screen, minimum: compact)
        #expect(frame.minX == left.visibleFrame.minX)
        #expect(frame.maxY == left.visibleFrame.maxY)
        #expect(frame.size == compact)
        #expect(drag.frame(at: start, on: main, minimum: compact) == initial)
    }

    @Test func resizingKeepsTopLeftFixedAndLimitsBothDimensions() {
        let initial = CGRect(x: 100, y: 200, width: 292, height: 46)
        let drag = OverlayDrag(initial: initial, start: CGPoint(x: 380, y: 210))
        #expect(drag.resizing)
        let grown = drag.frame(at: CGPoint(x: 500, y: 180), on: main, minimum: initial.size)
        #expect(grown == CGRect(x: 100, y: 170, width: 412, height: 76))
        let far = CGPoint(x: 2000, y: -2000)
        let largest = drag.frame(at: far, on: main, minimum: initial.size)
        #expect(largest.size == CGSize(width: 640, height: 104))
        #expect(main.visibleFrame.contains(largest))
        let leftEdge = CGPoint(x: -500, y: 500)
        #expect(drag.screen(at: leftEdge, in: [left, main])?.id == main.id)
        #expect(drag.frame(at: leftEdge, on: main, minimum: initial.size) == initial)
        let small = CGSize(width: 180, height: 46)
        let reduced = drag.frame(at: leftEdge, on: main, minimum: small)
        var saved = OverlayPlacement()
        saved.remember(reduced, on: main, resized: true)
        #expect(saved.frame(for: initial.size, on: main, recording: true, minimum: small).size == small)
    }

    @Test func savedSizeSurvivesReviewScreenChangesAndDisconnectedDisplay() throws {
        let suite = "OverlayPlacementTests.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        var placement = OverlayPlacement.load(from: store)
        let custom = CGRect(x: -430, y: -250, width: 430, height: 92)
        placement.remember(custom, on: left, resized: true)
        placement.save(to: store)
        let restored = OverlayPlacement.load(from: store)
        #expect(restored == placement)
        #expect(restored.screen(in: [main, left])?.id == left.id)
        #expect(restored.screen(in: []) == nil)
        let fallback = try #require(restored.screen(in: [main]))
        let frame = restored.frame(for: compact, on: fallback, recording: true)
        #expect(frame.size == custom.size)
        #expect(frame.maxX == main.visibleFrame.maxX)
        #expect(frame.minY == main.visibleFrame.minY)
        let review = CGSize(width: 416, height: 196)
        let preview = restored.frame(for: review, on: fallback, recording: false)
        #expect(preview.size == review)
        #expect(main.visibleFrame.contains(preview))
        #expect(restored.frame(for: compact, on: left, recording: true) == custom)
        let tiny = CGRect(x: 40, y: 40, width: 300, height: 80)
        let reduced = OverlayScreen(id: left.id, frame: left.frame, visibleFrame: tiny)
        #expect(restored.frame(for: compact, on: reduced, recording: true) == tiny)
    }
}
