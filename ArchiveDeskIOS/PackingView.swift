import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct PackingView: View {
    @ObservedObject var model: WorkspaceModel
    @State private var sourcesPresented = false
    @State private var destinationChoice = false
    @State private var destinationPresented = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Form {
            Section {
                Button { sourcesPresented = true } label: {
                    Label("Add files or folders…", systemImage: "folder.badge.plus")
                        .labelStyle(ArchivePrimaryActionLabelStyle())
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .tint(ArchivePalette.primaryFill)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 14))
                .disabled(model.isBusy)
                .accessibilityIdentifier("addPackingSources")
                ForEach(model.packingSources) { source in
                    HStack(spacing: 12) {
                        let isDir = source.items.first?.isDirectory == true
                        Image(systemName: isDir ? "folder.fill" : "doc.fill")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(isDir ? ArchivePalette.accent : .secondary)
                            .frame(width: 32, height: 32)
                            .background((isDir ? ArchivePalette.accent : Color.secondary).opacity(0.12), in: .rect(cornerRadius: 8))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: source.name)
                                .fontWeight(isDir ? .semibold : .regular)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(source.bytes.formatted(.byteCount(style: .file)))
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("packingSource.\(source.name)")
                    .deleteDisabled(model.isBusy)
                }.onDelete(perform: model.removePackingSources)
            } header: {
                HStack {
                    Text("Sources")
                    if !model.packingSources.isEmpty {
                        Spacer()
                        Text(model.packingSources.count, format: .number).monospacedDigit()
                    }
                }
                .accessibilityElement(children: .combine)
            } footer: {
                if model.packingSources.isEmpty {
                    Text("Add files and folders from different locations. Each source is copied into a private snapshot; originals are not changed.")
                }
            }
            Section {
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                    : AnyLayout(HStackLayout(spacing: 14))
                layout {
                    Image(ArchiveActionIcon.create)
                        .resizable().scaledToFit().padding(10)
                        .frame(width: 52, height: 52)
                        .foregroundStyle(.white)
                        .background(
                            LinearGradient(colors: [ArchivePalette.ink, ArchivePalette.teal],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 13)
                        )
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Archive name").font(.caption).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        HStack(spacing: 6) {
                            TextField("Archive name", text: $model.packingName)
                                .font(.headline)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .accessibilityIdentifier("packingName")
                            let suffix = "." + model.packingFormat.rawValue
                            if !model.packingName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasSuffix(suffix) {
                                Text(verbatim: suffix)
                                    .font(.callout.monospaced()).foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }
                .padding(.vertical, 3)
                Picker("Format", selection: $model.packingFormat) {
                    Text("ZIP").tag(PackingFormat.zip)
                    Text("TAR").tag(PackingFormat.tar)
                }.pickerStyle(.segmented).accessibilityIdentifier("packingFormat")
                Button { destinationChoice = true } label: {
                    Label("Create archive", image: ArchiveActionIcon.create)
                        .labelStyle(ArchivePrimaryActionLabelStyle())
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 14))
                .controlSize(.large)
                .tint(ArchivePalette.primaryFill)
                .disabled(model.packingSources.isEmpty || model.sanitizedPackingName.isEmpty)
                .accessibilityIdentifier("createArchive")
            } header: {
                Text("Archive options")
            } footer: {
                Text("ZIP uses Deflate. TAR is uncompressed. Password creation and RAR creation are not available.")
            }
            .disabled(model.isBusy)
            if let receipt = model.packingReceipt {
                Section {
                    Label {
                        Text("Archive created").font(.headline)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    .accessibilityIdentifier("packingReceipt")
                    Text(verbatim: receipt).font(.callout).textSelection(.enabled)
                        .accessibilityLabel(Text(verbatim: receipt))
                        .accessibilityIdentifier("packingOutputPath")
                } header: {
                    Text("Export")
                } footer: {
                    Text("Open the destination in Files to view the archive.")
                }
            }
            if !model.isBusy { PerformanceSection(model: model) }
        }
        .listSectionSpacing(.compact)
        .scrollContentBackground(.hidden)
        .background(ArchiveBackground())
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Create archive")
        .sheet(isPresented: $sourcesPresented) {
            PackingSourcePicker { urls in
                sourcesPresented = false
                model.addPackingSources(urls)
            } onCancel: { sourcesPresented = false }
            .safeAreaInset(edge: .bottom) {
                Button("Cancel", role: .cancel) { sourcesPresented = false }
                    .buttonStyle(.bordered).frame(maxWidth: .infinity).padding(.vertical, 8).background(.bar)
            }
        }
        .confirmationDialog("Archive destination", isPresented: $destinationChoice, titleVisibility: .visible) {
            Button("ArchiveDesk on this device") { Task { @MainActor in model.createArchive() } }
            Button("Choose folder in Files…") { Task { @MainActor in destinationPresented = true } }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Write to any writable folder authorized in Files, including local storage, USB drives and cloud providers. A new folder is created; existing files are never replaced.")
        }
        .sheet(isPresented: $destinationPresented) {
            DestinationFolderPicker { folder in
                destinationPresented = false; model.createArchive(to: folder)
            } onCancel: { destinationPresented = false }
            .safeAreaInset(edge: .bottom) {
                Button("Cancel", role: .cancel) { destinationPresented = false }
                    .buttonStyle(.bordered).frame(maxWidth: .infinity).padding(.vertical, 8).background(.bar)
            }
        }
    }
}

struct PackingSourcePicker: UIViewControllerRepresentable {
    let onPick: ([URL]) -> Void
    let onCancel: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item, .folder], asCopy: false)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) { }
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: PackingSourcePicker
        init(_ parent: PackingSourcePicker) { self.parent = parent }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { parent.onPick(urls) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { parent.onCancel() }
    }
}
