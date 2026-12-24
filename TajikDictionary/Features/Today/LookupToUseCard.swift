import SwiftUI

/// Minimal LU-01–05 Today card. Production stays gated behind editorial HOLD
/// via `TodayView`'s optional default-`nil` controller parameter.
struct LookupToUseCard: View {
    @Bindable var controller: LookupToUseSessionController

    @State private var responseText = ""
    @State private var revealedHint: String?

    var body: some View {
        AppCard(cornerRadius: 20, borderColor: cardBorderColor) {
            VStack(alignment: .leading, spacing: 12) {
                headerRow

                switch controller.phase {
                case .blocked:
                    Text(AppLanguage.localized("This phrase practice is not available for the current profile."))
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.textSecondary)

                case .offered:
                    Text(controller.lesson.content.prompt)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.textPrimary)

                    HStack(spacing: 8) {
                        Button(AppLanguage.localized("Start")) {
                            revealedHint = nil
                            responseText = ""
                            _ = controller.start()
                        }
                        .buttonStyle(.adaptiveBorderedProminent)

                        Button(AppLanguage.localized("Later")) {
                            _ = controller.deferLater()
                        }
                        .buttonStyle(.adaptiveBordered)

                        Button(AppLanguage.localized("Skip")) {
                            _ = controller.skip()
                        }
                        .buttonStyle(.adaptivePlain)
                        .foregroundStyle(AppTheme.textSecondary)
                    }

                case .activeFirstAttempt:
                    Text(controller.lesson.content.prompt)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.textPrimary)

                    Text(AppLanguage.localized("Model answer stays hidden until you try."))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)

                    if let revealedHint {
                        Text(revealedHint)
                            .font(.caption)
                            .foregroundStyle(AppTheme.accent)
                            .padding(8)
                            .background(AppTheme.accentSoft.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                    } else if controller.canRevealHint {
                        Button(AppLanguage.localized("Show hint")) {
                            revealedHint = controller.revealHint()
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.adaptiveBordered)
                    }

                    NoSuggestionsTextField(placeholder: AppLanguage.localized("Type your response"),
                        text: Binding(get: { responseText }, set: { value in
                            guard controller.phase == .activeFirstAttempt else { return }
                            responseText = value
                        }), isEnabled: controller.phase == .activeFirstAttempt,
                        returnKeyType: .done, capitalization: .sentences, dismissOnReturn: true, allowEmptyReturn: true)
                        .id(ObjectIdentifier(controller))

                    HStack(spacing: 8) {
                        Button(AppLanguage.localized("Submit")) {
                            _ = controller.submitAttempt(responseText)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                        .disabled(responseText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button(AppLanguage.localized("Later")) {
                            _ = controller.deferLater()
                        }
                        .buttonStyle(.adaptiveBordered)

                        Button(AppLanguage.localized("Skip")) {
                            _ = controller.skip()
                        }
                        .buttonStyle(.adaptivePlain)
                        .foregroundStyle(AppTheme.textSecondary)
                    }

                case .awaitingDay7(let schedule, _, let feedback):
                    VStack(alignment: .leading, spacing: 6) {
                        Label(AppLanguage.localized("First attempt"), systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.success)

                        Text(feedback)
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textPrimary)

                        if controller.isModelAnswerVisible {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(AppLanguage.localized("Initial attempt saved. Model answer:"))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                                Text(controller.lesson.content.modelAnswer)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(AppTheme.textPrimary)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 10))
                        }

                        Text(
                            String(
                                format: AppLanguage.localized("Day 7 transfer scheduled for %@"),
                                Self.dateFormatter.string(from: schedule.dueAt)
                            )
                        )
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                    }

                case .activeDay7Transfer:
                    VStack(alignment: .leading, spacing: 8) {
                        Text(AppLanguage.localized("Day 7 no-hint transfer"))
                            .font(.caption.weight(.bold))
                            .foregroundStyle(AppTheme.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(AppTheme.accentSoft, in: Capsule())

                        Text(controller.lesson.content.prompt)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.textPrimary)

                        Text(AppLanguage.localized("No hints before your Day 7 attempt."))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)

                        NoSuggestionsTextField(placeholder: AppLanguage.localized("Type your response"),
                            text: Binding(get: { responseText }, set: { value in
                                guard case .activeDay7Transfer = controller.phase else { return }
                                responseText = value
                            }), returnKeyType: .done, capitalization: .sentences, dismissOnReturn: true,
                            allowEmptyReturn: true)
                            .id(ObjectIdentifier(controller))

                        Button(AppLanguage.localized("Submit")) {
                            _ = controller.submitAttempt(responseText)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                        .disabled(responseText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                case .completed(_, _, let feedback):
                    VStack(alignment: .leading, spacing: 6) {
                        Label(AppLanguage.localized("Day 7 transfer"), systemImage: "checkmark.seal.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.success)

                        Text(feedback)
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textPrimary)

                        HStack(spacing: 12) {
                            Label(AppLanguage.localized("First attempt"), systemImage: "1.circle.fill")
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                            Label(AppLanguage.localized("Day 7 transfer"), systemImage: "7.circle.fill")
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                    }

                case .deferredLater:
                    VStack(alignment: .leading, spacing: 8) {
                        Text(AppLanguage.localized("Saved for later. You can start whenever you are ready."))
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                        Button(AppLanguage.localized("Start")) {
                            _ = controller.start()
                        }
                        .buttonStyle(.adaptiveBordered)
                    }

                case .skipped:
                    Text(AppLanguage.localized("Skipped for now."))
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.textSecondary)

                case .persistUnconfirmed:
                    VStack(alignment: .leading, spacing: 8) {
                        Text(AppLanguage.localized("Not saved yet — no credit counted. Please try again."))
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                        Button(AppLanguage.localized("Try again")) {
                            _ = controller.start()
                        }
                        .buttonStyle(.adaptiveBordered)
                    }
                }
            }
            .padding(16)
        }
        .onAppear { controller.refresh() }
        .onChange(of: controller.phase) { _, phase in
            // Never prefill a transfer exercise with the original response.
            switch phase {
            case .activeFirstAttempt, .persistUnconfirmed: break
            default:
                responseText = ""
                revealedHint = nil
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            Label(AppLanguage.localized("Saved phrase practice"), systemImage: "text.bubble")
                .font(.headline)
                .foregroundStyle(AppTheme.textPrimary)
            Spacer(minLength: 8)
            if controller.isPreview {
                Text(AppLanguage.localized("Preview · Demo only"))
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.14), in: Capsule())
            }
        }
    }

    private var cardBorderColor: Color {
        controller.isPreview ? Color.orange.opacity(0.45) : AppTheme.accent.opacity(0.28)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()
}
