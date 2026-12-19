import Foundation
import RivetAgent
import RivetDesignSystem
import SwiftUI

/// Native iOS 27 modal sheet presenting 1–4 structured clarification questions from `agent.ask_user`
/// with tap-to-select options, optional free-text answers, and deterministic Submit / Cancel handling.
struct AgentClarificationSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let request: AgentClarificationRequest
    let onSubmit: (AgentClarificationResponse) -> Void
    let onCancel: () -> Void

    @State private var selectedOptionsByID: [String: [String]] = [:]
    @State private var freeTextByID: [String: String] = [:]

    private var hasAnyResponse: Bool {
        request.questions.contains { question in
            let hasSelection = !(selectedOptionsByID[question.id] ?? []).isEmpty
            let hasFreeText = !(freeTextByID[question.id] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
            return hasSelection || hasFreeText
        }
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        NavigationStack {
            Form {
                ForEach(request.questions) { question in
                    questionSection(question, palette: palette)
                }

                Section {
                    Button {
                        submitResponse()
                    } label: {
                        Text("Submit Answers")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(palette.accent)
                    .disabled(!hasAnyResponse)
                }
            }
            .formStyle(.grouped)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .navigationTitle(request.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) {
                        onCancel()
                    }
                }
            }
        }
        .interactiveDismissDisabled(true)
        .tint(palette.accent)
    }

    // MARK: - Question Section

    @ViewBuilder
    private func questionSection(
        _ question: AgentClarificationQuestion,
        palette: RivetPalette
    ) -> some View {
        let selected = selectedOptionsByID[question.id] ?? []

        Section {
            ForEach(question.options, id: \.self) { option in
                let isSelected = selected.contains(option)
                Button {
                    toggleOption(option, for: question)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: selectionIcon(isSelected: isSelected, multiple: question.allowsMultipleSelection))
                            .font(.body)
                            .foregroundStyle(isSelected ? palette.accent : palette.tertiaryText)
                            .accessibilityHidden(true)

                        Text(option)
                            .font(.subheadline)
                            .foregroundStyle(palette.primaryText)
                            .multilineTextAlignment(.leading)

                        Spacer(minLength: 4)
                    }
                    .contentShape(.rect)
                }
                .tint(palette.primaryText)
            }

            if question.allowsFreeText {
                TextField(
                    question.options.isEmpty ? "Enter your answer…" : "Optional additional note…",
                    text: freeTextBinding(for: question.id),
                    axis: .vertical
                )
                .font(.subheadline)
                .lineLimit(1...4)
            }
        } header: {
            Text(question.prompt)
                .textCase(nil)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.primaryText)
        } footer: {
            if question.allowsMultipleSelection && !question.options.isEmpty {
                Text("Select one or more options.")
            }
        }
    }

    // MARK: - Helpers

    private func selectionIcon(isSelected: Bool, multiple: Bool) -> String {
        if multiple {
            return isSelected ? "checkmark.circle.fill" : "circle"
        }
        return isSelected ? "largecircle.fill.circle" : "circle"
    }

    private func toggleOption(_ option: String, for question: AgentClarificationQuestion) {
        var current = selectedOptionsByID[question.id] ?? []
        if question.allowsMultipleSelection {
            if let idx = current.firstIndex(of: option) {
                current.remove(at: idx)
            } else {
                current.append(option)
            }
        } else {
            current = (current == [option]) ? [] : [option]
        }
        selectedOptionsByID[question.id] = current
    }

    private func freeTextBinding(for questionID: String) -> Binding<String> {
        Binding(
            get: { freeTextByID[questionID] ?? "" },
            set: { freeTextByID[questionID] = $0 }
        )
    }

    private func submitResponse() {
        var cleanedFreeText: [String: String] = [:]
        for (key, value) in freeTextByID {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                cleanedFreeText[key] = trimmed
            }
        }
        let response = AgentClarificationResponse(
            requestID: request.id,
            answers: selectedOptionsByID.filter { !$0.value.isEmpty },
            freeTextByQuestionID: cleanedFreeText,
            wasCancelled: false
        )
        onSubmit(response)
    }
}
