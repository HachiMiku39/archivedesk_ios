import SwiftUI

struct ArchivePasswordView: View {
    @ObservedObject var model: WorkspaceModel
    @State private var password = ""
    @Environment(\.dynamicTypeSize) private var textSize
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "key.fill")
                            .foregroundStyle(ArchivePalette.accent)
                            .accessibilityHidden(true)
                        SecureField("Password", text: $password)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .submitLabel(.continue).onSubmit(submit)
                            .accessibilityIdentifier("archivePassword")
                    }
                    Text("The password is used only for this operation. It is not saved in settings, history, or logs.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let error = model.passwordError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote).foregroundStyle(.red)
                            .accessibilityIdentifier("passwordError")
                    }
                }
                Section {
                    Button(action: submit) {
                        Text("Continue")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 28)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .tint(ArchivePalette.primaryFill)
                    .disabled(model.isBusy || password.isEmpty)
                    .accessibilityIdentifier("submitArchivePassword")
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }
            }
            .scrollContentBackground(.hidden)
            .background(ArchiveBackground())
            .navigationTitle("Password required")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", role: .cancel) { password = ""; model.cancelPassword() }
            } }
        }
        .tint(ArchivePalette.accent)
        .onDisappear { password = "" }
        .presentationDetents(textSize.isAccessibilitySize ? [.large] : [.medium, .large])
    }
    private func submit() {
        guard !model.isBusy, !password.isEmpty else { return }
        let current = password
        password = ""
        model.submitPassword(current)
    }
}
