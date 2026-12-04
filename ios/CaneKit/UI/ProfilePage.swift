//
//  ProfilePage.swift
//  CaneKit
//
//  Profile, Apple Health-style Medical ID card, and mobility fitness tracking.
//  Provides emergency medical identification for first responders (white cane user status,
//  blood type, allergies, medications, emergency contacts, residence) and daily mobility
//  metrics (steps, distance walked, active time, trips completed).
//
//  Owner: `ContentView.page` switch (tab `.profile`).
//  Module `ui-views` in docs/CODE_REFERENCE.md.
//

import CaneKitLogic
import SwiftUI
#if canImport(UIKit)
import UIKit   // Step 70: `UITextContentType` / `UIKeyboardType` in `EditMedicalIDSheet.field`
#endif

/// Profile page: Emergency Medical ID card, mobility fitness stats, and profile editor.
struct ProfilePage: View {
    @Environment(AppModel.self) private var model
    @State private var showingEditor = false
    @State private var showingShareSheet = false
    /// Metric values stay glanceable at the default size while respecting the user's Dynamic Type
    /// setting; a fixed 28-point font made the Profile tiles the one page that ignored it.
    @ScaledMetric(relativeTo: .title2) private var metricValueSize: CGFloat = 28
    /// Accessibility text sizes stack the side-by-side rows (header, info rows, contact) so a
    /// label and its value are not squeezed into two half-width columns (Step 70).
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        @Bindable var model = model
        // UI audit 2026-09-13: Medical ID first (what a responder needs), then Activity, then
        // Privacy. `testAccessibilityLabelsExist` waits for each label, which scrolls nothing but
        // finds off-screen elements in this non-lazy stack.
        pageScroll {
            medicalIDCard
            mobilityFitnessCard
            privacyCard(model: $model)
        }
        .sheet(isPresented: $showingEditor) {
            EditMedicalIDSheet(store: model.medicalProfile)
        }
    }

    /// Privacy control for the optional Supabase mirror. The default is off; the copy names the
    /// categories that include location and Medical ID data so consent is informed and reversible.
    ///
    /// ⚠ **The hint must name only what the app actually uploads.** Step 60 cut the mirror to seven
    /// tables, so mobility statistics, route geometry and the detailed trip log no longer leave the
    /// phone at all — a consent line still promising them describes an app that does not exist, and
    /// this one is read aloud to a blind walker deciding whether to opt in. When a writer in
    /// `CloudSync` stops being a no-op seam, this sentence changes in the same commit.
    private func privacyCard(model: Bindable<AppModel>) -> some View {
        CKCard(title: "Privacy", systemImage: "lock.fill") {
            CKToggleRow(title: "Share data with OpenCane cloud", subtitle: "Medical ID, family contacts and walk summaries",
                        isOn: model.cloudSharingEnabled)
                .accessibilityHint("When on, uploads your Medical ID, family contacts, a summary of each walk with where it started and ended, and any hazard the cane detects, with its photo. The detailed trip log, your settings and anything you say stay on this phone. Off stops future uploads.")
                .disabled(!self.model.cloud.isConfigured)
            Text(self.model.cloud.isConfigured
                 ? (self.model.cloudSharingEnabled
                    ? "Cloud sharing is on. Turn it off any time to stop future uploads."
                    : "Cloud sharing is off. Medical ID, family contacts and walk summaries stay on this phone.")
                 : "Cloud sharing isn't set up, so everything stays on this phone.")
                .font(CKFont.secondary)
                .foregroundStyle(CKColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(self.model.cloud.isConfigured
                                    ? (self.model.cloudSharingEnabled ? "Cloud sharing is on" : "Cloud sharing is off")
                                    : "Cloud sharing isn't set up, so everything stays on this phone")
        }
    }

    // MARK: - Medical ID Card

    private var medicalIDCard: some View {
        let p = model.medicalProfile.profile
        // Typed contact, else the one from this phone's Secrets.plist (review round Steps 67–68):
        // shown and dialled, never saved — the editor below still edits only the stored profile.
        let contact = model.medicalProfile.effectiveEmergencyContact
        return CKCard(title: "EMERGENCY MEDICAL ID") {
            // Profile Header. Step 70: stacked at accessibility sizes — in one row the 22 pt-plus
            // name, the photo and the Edit button left the name a few letters wide.
            let headerLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: CKSpacing.md))
                : AnyLayout(HStackLayout(spacing: CKSpacing.md))
            headerLayout {
                #if canImport(UIKit)
                if let uiImage = UIImage(named: "AritroProfile") {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 56, height: 56)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(CKColor.accent, lineWidth: 2))
                        .accessibilityLabel("Profile photo of \(p.name)")
                } else {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 52))
                        .foregroundStyle(CKColor.accent)
                        .accessibilityHidden(true)
                }
                #else
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(CKColor.accent)
                    .accessibilityHidden(true)
                #endif

                VStack(alignment: .leading, spacing: CKSpacing.xs) {
                    Text(p.name)
                        .font(CKFont.instruction)
                        .foregroundStyle(CKColor.textPrimary)

                    HStack(spacing: CKSpacing.xs) {
                        Image(systemName: "staroflife.fill")
                            .font(.subheadline)
                            .foregroundStyle(CKColor.danger)
                            .accessibilityHidden(true)
                        Text("Emergency ID")
                            .font(CKFont.secondary.weight(.semibold))
                            .foregroundStyle(CKColor.textSecondary)
                    }
                }

                if !typeSize.isAccessibilitySize { Spacer() }

                Button {
                    showingEditor = true
                } label: {
                    // 44 pt tall: the old capsule was ~28 pt, under every touch-target rule.
                    Text("Edit")
                        .font(CKFont.secondary.weight(.semibold))
                        .foregroundStyle(CKColor.textPrimary)
                        .padding(.horizontal, CKSpacing.lg)
                        .frame(minHeight: 44)
                        .background(CKColor.surfaceRaised, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Edit Medical ID")
                .accessibilityHint("Opens the form to change the medical details and emergency contact")
            }

            // High-visibility Emergency Alert Banner
            HStack(alignment: .top, spacing: CKSpacing.md) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.title2)
                    .foregroundStyle(CKColor.danger)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: CKSpacing.xs) {
                    Text("Blind · uses a white cane")
                        .font(CKFont.label)
                        .foregroundStyle(CKColor.textPrimary)
                    Text(p.emergencyNotes)
                        .font(CKFont.secondary)
                        .foregroundStyle(CKColor.textPrimary)
                }
            }
            .padding(CKSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CKColor.surfaceRaised, in: RoundedRectangle(cornerRadius: CKRadius.button))

            // Medical Details Grid
            VStack(spacing: CKSpacing.sm) {
                infoRow(label: "Date of birth", value: p.dateOfBirth, icon: "calendar")
                CKRowDivider()
                infoRow(label: "Blood type", value: p.bloodType, icon: "drop.fill")
                CKRowDivider()
                infoRow(label: "Height & weight", value: "\(p.height) · \(p.weight)", icon: "ruler.fill")
                CKRowDivider()
                infoRow(label: "Allergies", value: p.allergies, icon: "exclamationmark.triangle.fill")
                CKRowDivider()
                infoRow(label: "Medications", value: p.medications, icon: "pills.fill")
                CKRowDivider()
                infoRow(label: "Home", value: p.homeAddress, icon: "house.fill")
                CKRowDivider()
                infoRow(label: "Cane", value: p.caneType, icon: "figure.walk")
            }

            // Emergency Contact Row
            VStack(alignment: .leading, spacing: CKSpacing.xs) {
                Text("EMERGENCY CONTACT")
                    .font(CKFont.pill)
                    .kerning(0.6)
                    .foregroundStyle(CKColor.textSecondary)

                // Step 70: stacked at accessibility sizes, like the header.
                let contactLayout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: CKSpacing.sm))
                    : AnyLayout(HStackLayout())
                contactLayout {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(contact.name)
                            .font(CKFont.label)
                            .foregroundStyle(CKColor.textPrimary)
                        Text("\(p.emergencyContactRelation) · \(contact.phone)")
                            .font(CKFont.secondary)
                            .foregroundStyle(CKColor.textSecondary)
                        if contact.fromSetup {
                            Text("From this phone's setup")
                                .font(CKFont.secondary)
                                .foregroundStyle(CKColor.textSecondary)
                        }
                    }

                    if !typeSize.isAccessibilitySize { Spacer() }

                    // Same digits the voice call dials (`EmergencyConfirm.telDigits`, Step 59).
                    // Step 70: no Call button for an empty number ("tel:" is a valid URL that dials nothing).
                    if !EmergencyConfirm.telDigits(contact.phone).isEmpty,
                       let phoneURL = URL(string: "tel:\(EmergencyConfirm.telDigits(contact.phone))") {
                        Link(destination: phoneURL) {
                            HStack(spacing: CKSpacing.xs) {
                                Image(systemName: "phone.fill")
                                Text("Call")
                            }
                            .font(CKFont.pill)
                            .padding(.horizontal, CKSpacing.lg)
                            .frame(minHeight: 44)
                            .background(CKColor.accent, in: Capsule())
                            // Was `ink` on the `accent` fill: ink on ink in light mode (invisible).
                            .foregroundStyle(CKColor.onAccent)
                        }
                        .accessibilityLabel("Call emergency contact \(contact.name)")
                        .accessibilityHint("Opens the phone app to call \(contact.phone)")
                    }
                }
                .padding(CKSpacing.md)
                .background(CKColor.surfaceRaised, in: RoundedRectangle(cornerRadius: CKRadius.button))
            }

            // Spoken Summary Button
            CKBigButton(
                title: "Announce Medical ID",
                systemImage: "speaker.wave.2.fill",
                role: .secondary,
                hint: "Reads emergency medical identification aloud"
            ) {
                let summary = "\(p.name). White cane user, legally blind. Blood type \(p.bloodType). Allergies: \(p.allergies). Emergency contact: \(contact.name), \(contact.phone)."
                // `.scene`, not `.obstacle` (Step 47 audit): this is a user-requested paragraph,
                // and `.obstacle` is the hazard band of AGENTS.md hard rule 8 / design.md §5.1 —
                // an obstacle name or a route line must be able to cut it, never the reverse.
                model.speech.say(summary, .scene, ttl: 20)
            }
        }
    }

    // MARK: - Mobility & Fitness Card

    private var mobilityFitnessCard: some View {
        let stats = model.medicalProfile.mobilityStats
        let activeSteps = stats.todaySteps > 0 ? stats.todaySteps : (model.trip.steps ?? 0)
        let activeDistKm = stats.todayDistanceMeters > 0 ? (stats.todayDistanceMeters / 1000.0) : (model.trip.distanceM / 1000.0)

        return CKCard(title: "Today's activity", systemImage: "figure.walk") {
            HStack {
                Text("Walking with your cane today")
                    .font(CKFont.secondary)
                    .foregroundStyle(CKColor.textSecondary)

                Spacer()

                Button {
                    model.medicalProfile.refreshMobilityStats()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(CKColor.textPrimary)
                        .frame(width: 44, height: 44)
                        .background(CKColor.surfaceRaised, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Refresh activity")
            }

            // Large Glanceable Metrics
            HStack(spacing: CKSpacing.md) {
                metricTile(
                    title: "Steps Today",
                    value: "\(activeSteps.formatted())",
                    icon: "shoeprints.fill"
                )

                metricTile(
                    title: "Distance",
                    value: String(format: "%.1f km", activeDistKm),
                    icon: "figure.walk"
                )
            }

            HStack(spacing: CKSpacing.md) {
                metricTile(
                    title: "Trips",
                    value: "\(stats.completedTrips)",
                    icon: "flag.checkered"
                )

                // Step 70: `averagePaceMps` is only set by a successful CMPedometer query
                // (`MedicalProfileStore.refreshMobilityStats`); without one (simulator, Motion
                // permission denied) this tile showed a made-up 1.2 m/s, read aloud as a fact.
                // Now: the stored pedometer pace when there is one, else this trip's real pace once
                // it has a minute and ten metres behind it, else "—".
                metricTile(
                    title: "Pace",
                    value: paceMps.map { String(format: "%.1f m/s", $0) } ?? "—",
                    icon: "speedometer",
                    spokenValue: paceMps.map { String(format: "%.1f meters per second", $0) } ?? "no walk measured yet"
                )
            }

            // Active Route Live Telemetry
            if model.nav.isNavigating {
                VStack(alignment: .leading, spacing: CKSpacing.xs) {
                    Text("WALKING NOW")
                        .font(CKFont.pill)
                        .foregroundStyle(CKColor.textSecondary)

                    HStack {
                        Text(model.nav.route?.name ?? "Current Walk")
                            .font(CKFont.label)
                            .foregroundStyle(CKColor.textPrimary)
                        Spacer()
                        Text("\(Int(model.trip.elapsed / 60)) min elapsed")
                            .font(CKFont.secondary)
                            .foregroundStyle(CKColor.textSecondary)
                    }
                }
                .padding(CKSpacing.md)
                .background(CKColor.surfaceRaised, in: RoundedRectangle(cornerRadius: CKRadius.button))
            }
        }
    }

    // MARK: - Helpers

    /// Walking pace for the Pace tile, m/s: `CKMobilityStats.averagePaceMps` when positive, else the
    /// current / last trip's distance over time once it has ≥ 60 s and ≥ 10 m (shorter samples
    /// are GPS jitter), else nil (the tile shows "—"). Display only; nothing acts on it.
    private var paceMps: Double? {
        let stored = model.medicalProfile.mobilityStats.averagePaceMps
        if stored > 0 { return stored }
        let trip = model.trip
        guard trip.elapsed >= 60, trip.distanceM >= 10 else { return nil }
        return trip.distanceM / trip.elapsed
    }

    /// One "label … value" row of the Medical ID. Stacks label over value at accessibility text
    /// sizes (Step 70). One VoiceOver element: "<label>: <value>", or "<label>: not set" when empty.
    private func infoRow(label: String, value: String, icon: String) -> some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: CKSpacing.xs))
            : AnyLayout(HStackLayout(spacing: CKSpacing.md))
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return layout {
            HStack(spacing: CKSpacing.md) {
                Image(systemName: icon)
                    .font(.body)
                    .foregroundStyle(CKColor.textSecondary)
                    .frame(width: 24)
                    .accessibilityHidden(true)

                Text(label)
                    .font(CKFont.body)
                    .foregroundStyle(CKColor.textSecondary)
            }

            if !stacked { Spacer() }

            Text(trimmed.isEmpty ? "—" : value)
                .font(CKFont.body.weight(.medium))
                .foregroundStyle(CKColor.textPrimary)
                .multilineTextAlignment(stacked ? .leading : .trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(trimmed.isEmpty ? "not set" : value)")
    }

    /// One glanceable stat tile. `spokenValue` replaces `value` for VoiceOver when the visible
    /// form is a symbol or unit VoiceOver would misread ("—", "m/s").
    private func metricTile(title: String, value: String, icon: String,
                            spokenValue: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: CKSpacing.xs) {
            HStack(spacing: CKSpacing.xs) {
                Image(systemName: icon)
                    .font(.caption)
                    .foregroundStyle(CKColor.textSecondary)
                    .accessibilityHidden(true)
                Text(title)
                    .font(CKFont.pill)
                    .foregroundStyle(CKColor.textSecondary)
            }

            // Step 70: one line that shrinks, never wraps — at accessibility sizes a half-width
            // tile broke "12,345" or "1.4 m/s" across lines.
            Text(value)
                .font(CKFont.hero(metricValueSize))
                .foregroundStyle(CKColor.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.4)
        }
        .padding(CKSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CKColor.surfaceRaised, in: RoundedRectangle(cornerRadius: CKRadius.button))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(spokenValue ?? value)")
    }
}

// MARK: - Edit Medical ID Sheet

struct EditMedicalIDSheet: View {
    @Environment(\.dismiss) private var dismiss
    var store: MedicalProfileStore

    @State private var name: String = ""
    @State private var emergencyNotes: String = ""
    @State private var dateOfBirth: String = ""
    @State private var bloodType: String = ""
    @State private var height: String = ""
    @State private var weight: String = ""
    @State private var allergies: String = ""
    @State private var medications: String = ""
    @State private var homeAddress: String = ""
    @State private var emergencyContactName: String = ""
    @State private var emergencyContactPhone: String = ""
    @State private var emergencyContactRelation: String = ""
    @State private var caneType: String = ""

    var body: some View {
        NavigationStack {
            Form {
                // Step 70: every field is labelled on screen. A bare `TextField("Full Name")` shows
                // its title only as a placeholder, so once the profile was filled in a sighted
                // helper editing it saw thirteen values and no names for them.
                Section("Identity") {
                    field("Full name", $name, content: .name)
                    field("Emergency notes", $emergencyNotes)
                    field("Date of birth", $dateOfBirth)
                    field("Home address", $homeAddress, content: .fullStreetAddress)
                }

                Section("Medical") {
                    field("Blood type", $bloodType)
                    field("Height", $height)
                    field("Weight", $weight)
                    field("Allergies", $allergies)
                    field("Medications", $medications)
                }

                Section("Emergency Contact") {
                    field("Contact name", $emergencyContactName)
                    field("Relationship", $emergencyContactRelation)
                    field("Phone number", $emergencyContactPhone, keyboard: .phonePad)   // no AutoFill: it offers the walker's own number
                }

                Section("Cane") {
                    field("Cane type", $caneType)
                }
            }
            .navigationTitle("Edit Medical ID")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saveChanges()
                        dismiss()
                    }
                    .fontWeight(.bold)
                }
            }
            .onAppear {
                let p = store.profile
                name = p.name
                emergencyNotes = p.emergencyNotes
                dateOfBirth = p.dateOfBirth
                bloodType = p.bloodType
                height = p.height
                weight = p.weight
                allergies = p.allergies
                medications = p.medications
                homeAddress = p.homeAddress
                emergencyContactName = p.emergencyContactName
                emergencyContactPhone = p.emergencyContactPhone
                emergencyContactRelation = p.emergencyContactRelation
                caneType = p.caneType
            }
        }
    }

    /// One labelled form row: the title on the leading side (visible even when the field is
    /// filled), the editable value trailing. The text field's VoiceOver label is `title`.
    /// - Parameters:
    ///   - title: the visible label and the field's accessibility label.
    ///   - text: the bound draft value.
    ///   - content: optional `UITextContentType` for AutoFill.
    ///   - keyboard: keyboard type (`.phonePad` for the phone number).
    private func field(_ title: String, _ text: Binding<String>,
                       content: UITextContentType? = nil,
                       keyboard: UIKeyboardType = .default) -> some View {
        LabeledContent(title) {
            TextField(title, text: text)
                .multilineTextAlignment(.trailing)
                .textContentType(content)
                .keyboardType(keyboard)
                .accessibilityLabel(title)
        }
    }

    private func saveChanges() {
        var p = store.profile
        p.name = name
        p.emergencyNotes = emergencyNotes
        p.dateOfBirth = dateOfBirth
        p.bloodType = bloodType
        p.height = height
        p.weight = weight
        p.allergies = allergies
        p.medications = medications
        p.homeAddress = homeAddress
        p.emergencyContactName = emergencyContactName
        p.emergencyContactPhone = emergencyContactPhone
        p.emergencyContactRelation = emergencyContactRelation
        p.caneType = caneType
        store.profile = p
    }
}
