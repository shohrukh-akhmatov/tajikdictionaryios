import SwiftUI
import UIKit

extension LearnerProfile {
    var localizedDisplayName: String {
        if id == Self.defaultProfileId && name == Self.defaultName {
            return AppLanguage.localized( "Me")
        }
        return name
    }
}

extension Color {
    static func fromProfileHex(_ hex: String) -> Color {
        let clean = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard let rgb = UInt64(clean, radix: 16) else {
            return AppTheme.accent
        }
        let r = Double((rgb >> 16) & 0xFF) / 255.0
        let g = Double((rgb >> 8) & 0xFF) / 255.0
        let b = Double(rgb & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}

struct ProfileAvatarCircle: View {
    let avatar: String
    let colorHex: String
    var size: CGFloat = 36
    var fontSize: CGFloat = 18

    var body: some View {
        let color = Color.fromProfileHex(colorHex)
        Text(avatar)
            .font(.system(size: fontSize))
            .frame(width: size, height: size)
            .background(color.opacity(0.18), in: Circle())
            .overlay(
                Circle().strokeBorder(color.opacity(0.55), lineWidth: 1.5)
            )
    }
}

/// Top-bar pill on the Learn screen showing the active learner and opening the switcher in 1 tap.
struct ProfileHeaderChip: View {
    let activeProfile: LearnerProfile
    let profileCount: Int
    let action: () -> Void

    var body: some View {
        let accent = Color.fromProfileHex(activeProfile.colorHex)
        Button(action: action) {
            HStack(spacing: 6) {
                ProfileAvatarCircle(
                    avatar: activeProfile.avatar,
                    colorHex: activeProfile.colorHex,
                    size: 26,
                    fontSize: 14
                )
                Text(activeProfile.localizedDisplayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                if activeProfile.isChild {
                    Text(AppLanguage.localized( "Kid mode"))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.2), in: Capsule())
                } else if profileCount > 1 {
                    Text("\(profileCount)/\(LearnerProfile.maxProfiles)")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.textSecondary)
                }
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(AppTheme.textSecondary)
            }
            .padding(.leading, 5)
            .padding(.trailing, 10)
            .padding(.vertical, 4)
            .background(accent.opacity(0.12), in: Capsule())
            .overlay(
                Capsule().strokeBorder(accent.opacity(0.35), lineWidth: 1)
            )
        }
        .buttonStyle(.adaptivePlain)
    }
}

/// Multi-user card on the Learn page:
/// - When 2..3 profiles exist: shows the Family & Learners board with streaks, XP, today's star, and 1-tap switching.
/// - When 1 profile exists: shows an invite card to add a family member (up to 3 local profiles).
struct FamilyLearnersCard: View {
    let profiles: [LearnerProfile]
    let activeProfile: LearnerProfile
    let activeSummary: GamificationSummary
    let statsByProfile: [String: ProfileStatsSnapshot]
    let onSelectProfile: (String) -> Void
    let onOpenSwitcher: () -> Void
    let onAddProfile: () -> Void

    private var todayKey: String {
        WordGameEngine.dateKey(for: .now)
    }

    private var rankedRows: [(profile: LearnerProfile, stat: ProfileStatsSnapshot)] {
        profiles.map { profile in
            let stat: ProfileStatsSnapshot
            if profile.id == activeProfile.id {
                stat = ProfileStatsSnapshot(
                    profileId: profile.id,
                    currentStreakDays: activeSummary.currentStreakDays,
                    longestStreakDays: activeSummary.longestStreakDays,
                    totalXp: activeSummary.totalXp,
                    masteredCount: activeSummary.masteredCount,
                    knownWordsCount: activeSummary.estimatedKnownWords,
                    todayReviewed: activeSummary.todayReviewed,
                    dailyGoal: activeSummary.dailyGoal,
                    cefrCode: activeSummary.cefrLevel.rawValue,
                    lastActiveDateKey: activeSummary.todayReviewed > 0 ? todayKey : statsByProfile[profile.id]?.lastActiveDateKey
                )
            } else {
                stat = statsByProfile[profile.id] ?? ProfileStatsSnapshot(
                    profileId: profile.id,
                    dailyGoal: profile.kind.defaultDailyGoal
                )
            }
            return (profile, stat)
        }
        .sorted { lhs, rhs in
            if lhs.stat.totalXp != rhs.stat.totalXp {
                return lhs.stat.totalXp > rhs.stat.totalXp
            }
            return lhs.stat.currentStreakDays > rhs.stat.currentStreakDays
        }
    }

    var body: some View {
        if profiles.count <= 1 {
            AppCard {
                HStack(spacing: 12) {
                    Image(systemName: "person.2.fill")
                        .font(.headline)
                        .foregroundStyle(AppTheme.accent)
                        .frame(width: 42, height: 42)
                        .background(AppTheme.accentSoft, in: Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(AppLanguage.localized( "Learning with family?"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AppTheme.textPrimary)
                            Text("1/\(LearnerProfile.maxProfiles)")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(AppTheme.textSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(AppTheme.cardSubtle, in: Capsule())
                        }
                        Text(AppLanguage.localized( "Add up to \(LearnerProfile.maxProfiles) local profiles on this phone — each with their own streak, level & saved words."))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }

                    Spacer(minLength: 0)

                    if !activeProfile.isChild {
                        Button(action: onAddProfile) {
                            Label(AppLanguage.localized( "Add learner"), systemImage: "person.badge.plus")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                        .controlSize(.small)
                    }
                }
                .padding(14)
            }
        } else {
            AppCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text(AppLanguage.localized( "Family & Learners"))
                                    .font(.headline)
                                    .foregroundStyle(AppTheme.textPrimary)
                                Text(AppLanguage.localized( "\(profiles.count) / \(LearnerProfile.maxProfiles) profiles"))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(AppTheme.accent)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(AppTheme.accentSoft, in: Capsule())
                            }
                            Text(AppLanguage.localized( "Tap any learner to switch in one tap"))
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        Spacer()
                        Button(AppLanguage.localized( "Switch learner"), action: onOpenSwitcher)
                            .font(.caption.weight(.semibold))
                    }

                    ForEach(rankedRows, id: \.profile.id) { row in
                        let profile = row.profile
                        let stat = row.stat
                        let isCurrent = profile.id == activeProfile.id
                        let accent = Color.fromProfileHex(profile.colorHex)
                        let practicedToday = stat.practicedToday(todayDateKey: todayKey)

                        Button {
                            if !isCurrent {
                                onSelectProfile(profile.id)
                            } else {
                                onOpenSwitcher()
                            }
                        } label: {
                            HStack(spacing: 10) {
                                ProfileAvatarCircle(
                                    avatar: profile.avatar,
                                    colorHex: profile.colorHex,
                                    size: 38,
                                    fontSize: 19
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(profile.localizedDisplayName)
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(AppTheme.textPrimary)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.65)
                                        if isCurrent {
                                            Text(AppLanguage.localized( "Active"))
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(accent, in: Capsule())
                                        }
                                        if profile.isChild {
                                            Text(AppLanguage.localized( "Kid mode"))
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(accent)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(accent.opacity(0.18), in: Capsule())
                                        }
                                    }
                                    Text("\(stat.totalXp) XP · \(stat.knownWordsCount) \(AppLanguage.localized( "words"))")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                                Spacer(minLength: 0)
                                if practicedToday {
                                    Image(systemName: "star.fill")
                                        .font(.caption)
                                        .foregroundStyle(.yellow)
                                        .accessibilityLabel(AppLanguage.localized( "Practised today"))
                                }
                                HStack(spacing: 3) {
                                    Image(systemName: "flame.fill")
                                        .font(.caption)
                                        .foregroundStyle(stat.currentStreakDays > 0 ? .orange : AppTheme.textSecondary)
                                    Text("\(stat.currentStreakDays)d")
                                        .font(.caption.weight(.bold).monospacedDigit())
                                        .foregroundStyle(stat.currentStreakDays > 0 ? .orange : AppTheme.textSecondary)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(
                                isCurrent ? accent.opacity(0.12) : AppTheme.cardSubtle,
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(isCurrent ? accent.opacity(0.5) : .clear, lineWidth: 1.5)
                            )
                        }
                        .buttonStyle(.adaptivePlain)
                    }

                    if profiles.count < LearnerProfile.maxProfiles && !activeProfile.isChild {
                        Button(action: onAddProfile) {
                            Label(AppLanguage.localized( "Add learner"), systemImage: "plus")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBordered)
                    }
                }
                .padding(16)
            }
        }
    }
}

/// Sheet listing all local learner profiles (up to 3), with 1-tap switching, add, and edit.
struct ProfileSwitcherSheet: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.dismiss) private var dismiss

    @State private var editorLaunch: ProfileEditorLaunch?
    @State private var pendingSwitch: ProfileSwitchLaunch?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(AppLanguage.localized( settings.studyPlan == .pro ? "Tap a profile to switch streaks, progress and saved words." : "Your learner profile"))
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                        Spacer()
                        Text(AppLanguage.localized( "\(min(settings.profiles.count, settings.studyPlan.profileLimit)) / \(settings.studyPlan.profileLimit) profiles"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(AppTheme.accentSoft, in: Capsule())
                    }

                    let visibleProfiles: [LearnerProfile] = {
                        if settings.studyPlan == .pro { return settings.profiles }
                        if settings.activeProfile.isChild {
                            return settings.profiles.filter { $0.id == settings.activeProfile.id || !$0.isChild }
                        }
                        return [settings.activeProfile]
                    }()
                    ForEach(visibleProfiles) { profile in
                        let isSelected = profile.id == settings.activeProfile.id
                        let accent = Color.fromProfileHex(profile.colorHex)
                        let stat = settings.profileStats[profile.id]
                        let renderedSwitch = settings.captureProfileSwitch(profile)
                        let renderedEdit = settings.captureProfileEditor(profile)

                        HStack(spacing: 12) {
                            Button {
                                guard editorLaunch == nil, pendingSwitch == nil, let request = renderedSwitch,
                                      settings.isCurrentProfileSwitch(request) else { return }
                                if request.needsParent {
                                    guard pendingSwitch == nil else { return }
                                    pendingSwitch = ProfileSwitchLaunch(receipt: request)
                                } else if settings.switchProfileFromSheet(request) {
                                    dismiss()
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    ProfileAvatarCircle(
                                        avatar: profile.avatar,
                                        colorHex: profile.colorHex,
                                        size: 46,
                                        fontSize: 22
                                    )
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(profile.localizedDisplayName)
                                                .font(.headline)
                                                .foregroundStyle(AppTheme.textPrimary)
                                            if profile.isChild {
                                                Text(AppLanguage.localized( "Kid mode"))
                                                    .font(.caption2.weight(.bold))
                                                    .foregroundStyle(accent)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(accent.opacity(0.2), in: Capsule())
                                            }
                                        }
                                        let subText: String = {
                                            if let stat {
                                                return "🔥 \(stat.currentStreakDays)d · \(stat.totalXp) XP · \(stat.cefrCode)"
                                            }
                                            return profile.isChild
                                                ? AppLanguage.localized( "6-word rounds · multiple choice · no ads")
                                                : AppLanguage.localized( "10-word rounds · choice & typing")
                                        }()
                                        Text(subText)
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.textSecondary)
                                    }
                                    Spacer(minLength: 0)
                                    if isSelected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(accent)
                                            .font(.title3)
                                    }
                                }
                            }
                            .buttonStyle(.adaptivePlain)
                            .disabled(renderedSwitch == nil)

                            Button {
                                guard editorLaunch == nil, pendingSwitch == nil, let original = renderedEdit,
                                      settings.isCurrentProfileEditor(original) else { return }
                                editorLaunch = ProfileEditorLaunch(receipt: original)
                            } label: {
                                Image(systemName: "pencil")
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.textSecondary)
                                    .frame(width: 34, height: 34)
                                    .background(AppTheme.cardSubtle, in: Circle())
                            }
                            .buttonStyle(.adaptivePlain)
                            .accessibilityLabel(AppLanguage.localized( "Edit profile"))
                            .disabled(renderedEdit == nil)
                        }
                        .padding(14)
                        .background(
                            isSelected ? accent.opacity(0.14) : AppTheme.cardSubtle,
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(isSelected ? accent : .clear, lineWidth: 2)
                        )
                    }

                    if settings.studyPlan != .pro {
                        StudyUpgrade("Use up to 3 profiles on this phone. Each learner has separate progress and saved words.", pro: true)
                    } else if let renderedAdd = settings.captureProfileEditor(nil) {
                        Button {
                            guard editorLaunch == nil, pendingSwitch == nil,
                                  settings.isCurrentProfileEditor(renderedAdd) else { return }
                            editorLaunch = ProfileEditorLaunch(receipt: renderedAdd)
                        } label: {
                            Label(AppLanguage.localized( "Add learner"), systemImage: "person.badge.plus")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                        .controlSize(.large)
                    } else if settings.profiles.count >= LearnerProfile.maxProfiles {
                        Text(AppLanguage.localized( "Limit of \(LearnerProfile.maxProfiles) profiles per phone reached."))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    Divider()

                    HStack(spacing: 10) {
                        Image(systemName: "icloud.and.arrow.up")
                            .foregroundStyle(AppTheme.accent)
                        Text(AppLanguage.localized("Export your profiles anytime from Settings."))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }
                .padding(20)
            }
            .background(AppTheme.background)
            .navigationTitle(AppLanguage.localized( "Who's learning?"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(AppLanguage.localized( "Done")) {
                        settings.recordProfileConfirmed()
                        dismiss()
                    }
                }
            }
            .sheet(item: $editorLaunch) { launch in
                ProfileEditorSheet(launch: launch).id(launch.id)
            }
            .sheet(item: $pendingSwitch) { launch in
                ParentGateSheet {
                    guard pendingSwitch?.id == launch.id else { return }
                    pendingSwitch = nil
                    if settings.switchProfileFromSheet(launch.receipt, parentConfirmed: true) { dismiss() }
                }
                .id(launch.id)
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// A parent challenge belongs to one unique switch presentation, never a
/// different request even when both refer to the very same learner.
private struct ProfileSwitchLaunch: Identifiable {
    let id = UUID()
    let receipt: SettingsStore.ProfileSwitchReceipt
}

/// One rendered action, carried unchanged into the newly presented editor.
struct ProfileEditorLaunch: Identifiable {
    let id = UUID()
    let receipt: SettingsStore.ProfileEditorReceipt
}

/// A live receipt proves the original target, while a foreground visit only
/// admits current presentation. Inactivity alone must not regrant or erase it.
enum ProfileEditorDisplayAdmission {
    static func permits(receiptCurrent: Bool, visible: Bool, foreground: Bool, visit: UUID?) -> Bool {
        receiptCurrent && visible && foreground && visit != nil
    }

    static func permitsAction(rendered: UUID?, current: UUID?, presentationCurrent: Bool) -> Bool {
        presentationCurrent && rendered != nil && rendered == current
    }
}

/// Sheet to create a new learner profile or edit/delete an existing profile.
struct ProfileEditorSheet: View {
    let launch: ProfileEditorLaunch
    private var initialProfile: LearnerProfile? { launch.receipt.target }

    @Environment(SettingsStore.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var name: String = ""
    @State private var avatar: String = LearnerProfile.defaultAvatar
    @State private var colorHex: String = LearnerProfile.defaultColor
    @State private var receipt: SettingsStore.ProfileEditorReceipt?
    @State private var didMount = false
    @State private var confirmDelete = false
    @State private var visible = false
    @State private var foregroundVisit: UUID?

    private var receiptCurrent: Bool {
        receipt.map { settings.isCurrentProfileEditor($0) } == true
    }

    private var foreground: Bool {
        scenePhase == .active && UIApplication.shared.applicationState == .active
    }

    private var canDisplay: Bool {
        ProfileEditorDisplayAdmission.permits(receiptCurrent: receiptCurrent,
            visible: visible, foreground: foreground, visit: foregroundVisit)
    }

    private func canAct(_ renderedVisit: UUID?) -> Bool {
        ProfileEditorDisplayAdmission.permitsAction(rendered: renderedVisit, current: foregroundVisit,
            presentationCurrent: canDisplay)
    }

    private var canDelete: Bool {
        canDisplay && receipt?.mayDelete == true && settings.profiles.count > 1
    }

    private func suspendVisit() {
        foregroundVisit = nil
        confirmDelete = false
    }

    private func resumeVisitIfCurrent() {
        guard visible, foreground, receiptCurrent, foregroundVisit == nil else { return }
        foregroundVisit = UUID()
    }

    private func retireEditor() {
        suspendVisit()
        receipt = nil
        name = ""
        avatar = LearnerProfile.defaultAvatar
        colorHex = LearnerProfile.defaultColor
    }

    var body: some View {
        let renderedVisit = foregroundVisit
        let renderedReceipt = receipt
        return NavigationStack {
            Group {
                if canDisplay {
                    Form {
                        Section(AppLanguage.localized( "Learner name")) {
                            HStack(spacing: 12) {
                                ProfileAvatarCircle(avatar: avatar, colorHex: colorHex, size: 48, fontSize: 24)
                                TextField(AppLanguage.localized( "e.g. Zarina"), text: Binding(
                                    get: { canAct(renderedVisit) ? name : "" },
                                    set: { proposed in
                                        guard canAct(renderedVisit) else { return }
                                        name = proposed
                                    }
                                ))
                                    .onChange(of: name) { _, newValue in
                                        if canAct(renderedVisit), newValue.count > 24 {
                                            name = String(newValue.prefix(24))
                                        }
                                    }
                            }
                        }

                        Section(AppLanguage.localized( "Avatar")) {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 10)], spacing: 10) {
                                ForEach(LearnerProfile.avatars, id: \.self) { item in
                                    let selected = item == avatar
                                    let accent = Color.fromProfileHex(colorHex)
                                    Button {
                                        guard canAct(renderedVisit) else { return }
                                        avatar = item
                                    } label: {
                                        Text(item)
                                            .font(.title3)
                                            .frame(width: 42, height: 42)
                                            .background(selected ? accent.opacity(0.22) : AppTheme.cardSubtle, in: Circle())
                                            .overlay(
                                                Circle().strokeBorder(selected ? accent : .clear, lineWidth: 2)
                                            )
                                    }
                                    .buttonStyle(.adaptivePlain)
                                }
                            }
                            .padding(.vertical, 4)
                        }

                        Section(AppLanguage.localized( "Color")) {
                            HStack(spacing: 14) {
                                ForEach(LearnerProfile.colors, id: \.self) { hex in
                                    let c = Color.fromProfileHex(hex)
                                    let selected = hex.caseInsensitiveCompare(colorHex) == .orderedSame
                                    Button {
                                        guard canAct(renderedVisit) else { return }
                                        colorHex = hex
                                    } label: {
                                        ZStack {
                                            Circle()
                                                .fill(c)
                                                .frame(width: 34, height: 34)
                                            if selected {
                                                Image(systemName: "checkmark")
                                                    .font(.caption.weight(.bold))
                                                    .foregroundStyle(.white)
                                            }
                                        }
                                    }
                                    .buttonStyle(.adaptivePlain)
                                }
                            }
                            .padding(.vertical, 4)
                        }

                        if canDelete {
                            Section {
                                Button(role: .destructive) {
                                    guard canAct(renderedVisit), canDelete else { return }
                                    confirmDelete = true
                                } label: {
                                    Label(AppLanguage.localized( "Delete profile"), systemImage: "trash")
                                }
                            }
                        }
                    }
                } else if didMount && !receiptCurrent {
                    ContentUnavailableView(AppLanguage.localized("Saved data unavailable"),
                        systemImage: "exclamationmark.triangle",
                        description: Text(AppLanguage.localized("Close this screen and try again.")))
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(
                canDisplay && initialProfile == nil
                    ? AppLanguage.localized( "Add learner")
                    : AppLanguage.localized( "Edit profile")
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(AppLanguage.localized( "Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(AppLanguage.localized( "Save")) {
                        guard canAct(renderedVisit), let original = renderedReceipt,
                              original == receipt, settings.isCurrentProfileEditor(original) else { return }
                        let finalName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let resolvedName = finalName.isEmpty ? LearnerProfile.defaultName : finalName
                        let storedName = initialProfile.map {
                            finalName == $0.localizedDisplayName ? $0.name : resolvedName
                        } ?? resolvedName
                        if settings.saveProfileEditor(original, name: storedName, avatar: avatar, colorHex: colorHex) {
                            dismiss()
                        } else {
                            retireEditor()
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(!canDisplay)
                }
            }
            .onAppear {
                visible = true
                if !didMount {
                    didMount = true
                    guard settings.isCurrentProfileEditor(launch.receipt) else { return }
                    receipt = launch.receipt
                    if let p = initialProfile {
                        name = p.localizedDisplayName
                        avatar = p.avatar
                        colorHex = p.colorHex
                    } else {
                        let count = settings.profiles.count
                        name = ""
                        avatar = LearnerProfile.avatars[count % LearnerProfile.avatars.count]
                        colorHex = LearnerProfile.colors[count % LearnerProfile.colors.count]
                    }
                }
                resumeVisitIfCurrent()
            }
            .onDisappear {
                visible = false
                suspendVisit()
            }
            .onChange(of: receiptCurrent) { _, current in
                if didMount && !current { retireEditor() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { resumeVisitIfCurrent() }
                else { suspendVisit() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                suspendVisit()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                resumeVisitIfCurrent()
            }
            .alert(
                canDisplay
                    ? AppLanguage.localized("Delete \(initialProfile?.localizedDisplayName ?? "")?")
                    : AppLanguage.localized("Saved data unavailable"),
                isPresented: Binding(get: { canDisplay && confirmDelete }, set: { proposed in
                    if !proposed { confirmDelete = false }
                })
            ) {
                Button(AppLanguage.localized( "Remove"), role: .destructive) {
                    guard canAct(renderedVisit), canDelete, let original = renderedReceipt,
                          original == receipt, settings.isCurrentProfileEditor(original) else { return }
                    if settings.deleteProfileFromEditor(original) {
                        dismiss()
                    } else {
                        retireEditor()
                    }
                }
                Button(AppLanguage.localized( "Cancel"), role: .cancel) {}
            } message: {
                if canDisplay {
                    Text(AppLanguage.localized( "This removes all learning progress and saved words for \(initialProfile?.localizedDisplayName ?? "") on this device."))
                }
            }
        }
    }
}
