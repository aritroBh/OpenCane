//
//  Step70RegressionTests.swift
//  CaneKitLogicTests
//
//  Step 70 (idea-fair bug sweep): one failing test per Logic bug fixed in that step, outside the
//  files that already had their own new tests (FallDetector, EmergencyConfirm, SettingVerbSafety).
//

import Foundation
import Testing
@testable import CaneKitLogic

@Test func threatWatchHandlesContractionsCurlyApostrophesAndPlurals() {
    #expect(ThreatWatch.sighting(in: "I don't see a gun.") == nil)
    #expect(ThreatWatch.sighting(in: "There isn\u{2019}t a weapon on the path.") == nil)
    #expect(ThreatWatch.sighting(in: "Nobody is holding a knife.") == nil)
    #expect(ThreatWatch.sighting(in: "Two men with guns are ahead.")?.term == "guns")
    #expect(ThreatWatch.sighting(in: "A man is waving knives.")?.term == "knives")
    #expect(ThreatWatch.sighting(in: "No cars, but a man with a gun.")?.term == "gun")
}

@Test func headOnlyBlindNeverColdStarts() {
    var hold = NearHold()
    let g = hold.apply(LaneGrid(head: [.infinity, .infinity, .infinity],
                                torso: [.infinity, .infinity, .infinity],
                                centerDepth: .infinity, headBlind: [1, 1, 1], torsoBlind: [0, 0, 0],
                                torsoCoverage: [false, false, false], bandMode: .metric))
    #expect(!g.headHeld.contains(true))
}

@Test func straightWalkYawWrapsAcross180() {
    var s = StraightWalkDetector()
    _ = s.update(speed: 1, accuracy: 5, heading: 0, headYaw: 179)
    _ = s.update(speed: 1, accuracy: 5, heading: 0, headYaw: -179)
    let third = s.update(speed: 1, accuracy: 5, heading: 0, headYaw: 179)
    #expect(third)
}

@Test func wrap360NeverReturns360() {
    #expect(GeoMath.wrap360(-1e-14) < 360)
    #expect(GeoMath.wrap360(-1e-14) >= 0)
}

@Test func arrivalHintOutlivesTheStaleFixPause() {
    #expect(!NavigationHealth.isFresh(timestamp: 0, now: 25))
    #expect(NavigationHealth.usableForArrivalHint(timestamp: 0, now: 25))
    #expect(!NavigationHealth.usableForArrivalHint(timestamp: 0, now: 61))
    #expect(!NavigationHealth.usableForArrivalHint(timestamp: 10, now: 5))
}

@Test func oneMeterIsSingular() {
    #expect(SpokenDistance.meters(1) == "1 meter")
    #expect(SpokenDistance.meters(0) == "0 meters")
    #expect(SpokenDistance.meters(12) == "12 meters")
}
