//
//  SettingVerbSafetyTests.swift
//  CaneKitLogicTests
//
//  Step 70: a question about a feature, or a negated command, must never switch a safety feature
//  off. Before the fix rules 2, 4, 5 and 5b matched "stop" / "turn off haptics" as substrings, so
//  "is there a drop off near the bus stop" disabled drop-off detection and "don't turn off haptics"
//  silenced the cane.
//

import Foundation
import Testing
@testable import CaneKitLogic

@Test func dropOffQuestionsNeverDisableDetection() {
    for q in ["Is there a drop off near the bus stop?", "is the drop off ahead, should I stop",
              "don't stop detecting drop offs", "why did hazard watch stop",
              "do not turn off hazard watch", "never disable nod to talk"] {
        let a = FastPathIntentClassifier.classify(query: q)
        if case .updateSetting(_, false) = a { Issue.record("\(q) → \(String(describing: a))") }
    }
}

@Test func negatedSilenceDoesNotSilence() {
    for q in ["don't turn off haptics", "please don't turn off haptics", "never silence haptics",
              "do not silence cane"] {
        #expect(FastPathIntentClassifier.classify(query: q) != .silenceCane(silenced: true), "\(q)")
    }
}

@Test func plainSettingCommandsStillWork() {
    #expect(FastPathIntentClassifier.classify(query: "turn off drop offs") == .updateSetting(option: "dropOffs", enabled: false))
    #expect(FastPathIntentClassifier.classify(query: "stop hazard watch") == .updateSetting(option: "hazardWatch", enabled: false))
    #expect(FastPathIntentClassifier.classify(query: "Can you turn on hazard watch?") == .updateSetting(option: "hazardWatch", enabled: true))
    #expect(FastPathIntentClassifier.classify(query: "please disable nod to talk") == .updateSetting(option: "nodToTalk", enabled: false))
    #expect(FastPathIntentClassifier.classify(query: "turn off haptics") == .silenceCane(silenced: true))
}

@Test func commonStopFormsStop() {
    for q in ["stop the route", "stop stop", "Stop, stop!", "cancel the route", "end the route",
              "stop guidance", "cancel navigation", "end navigation", "stop my route"] {
        #expect(FastPathIntentClassifier.classify(query: q) == .stopRoute, "\(q)")
    }
}

