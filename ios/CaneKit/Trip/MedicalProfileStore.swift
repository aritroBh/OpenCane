//
//  MedicalProfileStore.swift
//  CaneKit
//
//  Medical ID card and mobility fitness store. Provides Apple Health-style emergency
//  identification (visual impairment alert, blood type, allergies, medications, emergency
//  contacts, home address) and daily mobility fitness metrics (today's steps, distance, active time).
//
//  Owner: `AppModel.medicalProfile` (one instance).
//  Step 68: an empty emergency contact phone falls back to the git-ignored Secrets.plist keys
//  `EMERGENCY_CONTACT_NAME` / `EMERGENCY_CONTACT_PHONE` (`EmergencyContactSeed`, CaneKitLogic, pinned
//  by `EmergencyContactSeedTests`), so a real number never enters git and a number typed on the
//  Profile tab always wins. Review round Steps 67–68 (Codex #2, Antigravity #5, Muse #3): the fallback
//  is `effectiveEmergencyContact`, computed on read — never written into `profile`, so UserDefaults
//  and the cloud mirror (`onProfileSaved` → `CloudSync.saveMedicalProfile`) only ever see what the
//  walker typed. Read by `ProfilePage` and `ConversationCoordinator` (EmergencyConfirm).
//  Module `navigation-trip` in docs/CODE_REFERENCE.md.
//

import CaneKitLogic
import CoreMotion
import Foundation
import Observation

/// The persisted emergency Medical ID data.
public struct CKMedicalProfile: Codable, Sendable, Equatable {
    public var name: String
    public var emergencyNotes: String
    public var dateOfBirth: String
    public var bloodType: String
    public var height: String
    public var weight: String
    public var allergies: String
    public var medications: String
    public var homeAddress: String
    public var emergencyContactName: String
    public var emergencyContactPhone: String
    public var emergencyContactRelation: String
    public var caneType: String
    public var organDonor: Bool

    /// A privacy-safe first-run profile. Real identity, medical and contact values are entered by
    /// the walker (or a trusted helper) in the editor; no person's PII is shipped in the binary.
    /// Existing profiles remain on-device and are never overwritten by this default.
    public static let standardDefault = CKMedicalProfile(
        name: "Not set",
        emergencyNotes: "White cane user — add emergency notes",
        dateOfBirth: "Not set",
        bloodType: "Not set",
        height: "Not set",
        weight: "Not set",
        allergies: "Not set",
        medications: "Not set",
        homeAddress: "Not set",
        emergencyContactName: "Not set",
        emergencyContactPhone: "",
        emergencyContactRelation: "Not set",
        caneType: "Not set",
        organDonor: false
    )
}

/// Mobility and fitness metrics for daily cane use.
public struct CKMobilityStats: Sendable, Equatable {
    public var todaySteps: Int = 0
    public var todayDistanceMeters: Double = 0
    public var todayActiveSeconds: TimeInterval = 0
    public var completedTrips: Int = 0
    public var averagePaceMps: Double = 0
    public var lastUpdated: Date = Date()
}

@MainActor
@Observable
public final class MedicalProfileStore {
    private static let profileKey = "opencane_medical_profile"
    private static let tripsKey = "opencane_completed_trips_count"
    /// The fake number an earlier build shipped with; `init` clears it rather than copying a
    /// contact into a new binary. A number the walker typed is left untouched.
    private static let placeholderPhone = "+1 (555) 234-5678"
    /// Set once the one-time seed correction in `init` has run (Step 70).
    private static let seedFixKey = "opencane_medical_profile_seed_fix_done"

    public var profile: CKMedicalProfile {
        didSet {
            save()                       // Step 70: `save()` already calls `onProfileSaved` (was uploaded twice)
        }
    }

    /// The Medical ID after every edit, for the cloud mirror (`CloudSync.saveMedicalProfile`).
    /// Set once by `AppModel.startCloudMirror()`; nil = no mirror, and the profile stays on the
    /// phone exactly as before.
    @ObservationIgnored public var onProfileSaved: ((CKMedicalProfile) -> Void)?

    /// Today's mobility numbers after every pedometer refresh.
    ///
    /// ⚠ Since Step 60 the far end is a no-op seam (`CloudSync.saveMobility`): `mobility_days` was
    /// dropped, so these numbers never leave the phone. The hook stays wired so the call site does
    /// not have to be found again if a mobility mirror returns.
    @ObservationIgnored public var onMobilityRefreshed: ((CKMobilityStats) -> Void)?

    public var mobilityStats = CKMobilityStats()
    public private(set) var isFetchingPedometer = false

    @ObservationIgnored private let pedometer = CMPedometer()

    public init() {
        if let data = UserDefaults.standard.data(forKey: Self.profileKey),
           var decoded = try? JSONDecoder().decode(CKMedicalProfile.self, from: data) {
            // Step 70: the seed-correction below (old seeded "O+" → "A-", old seeded "Rolling
            // Ball" cane) ran on EVERY launch and was never saved, so a walker who typed their
            // real blood type "O+" in the editor saw it silently turn into "A-" at the next launch
            // — wrong medical data on the screen a paramedic reads. It now runs once per install,
            // and the corrected profile is written back so it never has to run again.
            if !UserDefaults.standard.bool(forKey: Self.seedFixKey) {
                if decoded.bloodType == "O+" {
                    decoded.bloodType = "A-"
                }
                if decoded.caneType.contains("Rolling Ball") {
                    decoded.caneType = "130 cm · Standard Tip"
                }
                if let fixed = try? JSONEncoder().encode(decoded) {
                    UserDefaults.standard.set(fixed, forKey: Self.profileKey)
                }
                UserDefaults.standard.set(true, forKey: Self.seedFixKey)
            }
            // Remove only the old seeded placeholder. A number the walker typed is kept.
            if decoded.emergencyContactPhone == Self.placeholderPhone {
                decoded.emergencyContactPhone = ""
            }
            self.profile = decoded
        } else {
            // Step 70 (review): a fresh install has no old seed to correct. Mark the fix done
            // now, or the walker's first saved "O+" would be turned into "A-" at the next launch
            // (the key was only ever set on the branch above).
            UserDefaults.standard.set(true, forKey: Self.seedFixKey)
            self.profile = .standardDefault
        }
        let trips = UserDefaults.standard.integer(forKey: Self.tripsKey)
        self.mobilityStats.completedTrips = max(trips, 0)
        refreshMobilityStats()
    }

    /// The emergency contact to show, prompt and dial: the stored contact when its phone is not
    /// blank, else the Secrets.plist one (`fromSetup` — the Profile card captions it), else the stored
    /// "no contact" (`EmergencyContactSeed.effective`). Computed on every read and never assigned to
    /// `profile`: the Secrets number must not reach UserDefaults or the cloud mirror (review round
    /// Steps 67–68). Callers: `ProfilePage.medicalIDCard` (name, number, Call link, Announce),
    /// `ConversationCoordinator` (`.emergency` prompt, confirm / timeout log names).
    public var effectiveEmergencyContact: EmergencyContactSeed.Contact {
        EmergencyContactSeed.effective(storedName: profile.emergencyContactName,
                                       storedPhone: profile.emergencyContactPhone,
                                       secretName: Secrets.string("EMERGENCY_CONTACT_NAME"),
                                       secretPhone: Secrets.string("EMERGENCY_CONTACT_PHONE"))
    }

    /// Saves the medical profile to UserDefaults, then hands it to the cloud mirror.
    public func save() {
        if let data = try? JSONEncoder().encode(profile) {
            UserDefaults.standard.set(data, forKey: Self.profileKey)
        }
        onProfileSaved?(profile)
    }

    /// Increments the count of completed walks.
    public func recordCompletedTrip() {
        mobilityStats.completedTrips += 1
        UserDefaults.standard.set(mobilityStats.completedTrips, forKey: Self.tripsKey)
        onMobilityRefreshed?(mobilityStats)
    }

    /// Queries CMPedometer for today's steps and walking distance from midnight to now.
    /// ⚠ The handler must stay `@Sendable`: CMPedometerHandler is called on CoreMotion's background queue,
    /// so without `@Sendable` the closure is inferred `@MainActor` under default isolation and traps
    /// (`_dispatch_assert_queue_fail`, signal 5).
    public func refreshMobilityStats() {
        guard CMPedometer.isStepCountingAvailable() else { return }
        let now = Date()
        let startOfDay = Calendar.current.startOfDay(for: now)

        isFetchingPedometer = true
        pedometer.queryPedometerData(from: startOfDay, to: now) { @Sendable [weak self] data, error in
            let steps = data?.numberOfSteps.intValue
            let dist = data?.distance?.doubleValue
            let pace = data?.currentPace?.doubleValue
            let isSuccess = (error == nil && data != nil)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isFetchingPedometer = false
                guard isSuccess else { return }
                if let steps { self.mobilityStats.todaySteps = steps }
                if let dist { self.mobilityStats.todayDistanceMeters = dist }
                if let pace, pace > 0 {
                    self.mobilityStats.averagePaceMps = 1.0 / pace
                } else if let dist, dist > 0 {
                    let seconds = now.timeIntervalSince(startOfDay)
                    self.mobilityStats.averagePaceMps = min(2.0, dist / max(60, seconds))
                }
                self.mobilityStats.lastUpdated = now
                self.onMobilityRefreshed?(self.mobilityStats)
            }
        }
    }
}
