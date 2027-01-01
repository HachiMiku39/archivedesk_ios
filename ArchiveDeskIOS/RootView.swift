import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Separate template assets retain closed/open silhouettes in native selected
// tabs; tint and dark-mode colors remain under the system's control.
enum ArchiveActionIcon {
    static let extract = "ArchiveBoxOpen"
    static let create = "ArchiveBoxClosed"
}

enum ArchivePalette {
    static let ink = Color(red: 0.035, green: 0.16, blue: 0.38)
    static let teal = Color(red: 0.00, green: 0.43, blue: 0.92)
    static let cyan = Color(red: 0.08, green: 0.72, blue: 0.92)
    static let accent = adaptive(
        light: UIColor(red: 0.00, green: 0.31, blue: 0.66, alpha: 1),
        dark: UIColor(red: 0.44, green: 0.73, blue: 1.00, alpha: 1))
    static let primaryFill = adaptive(
        light: UIColor(red: 0.00, green: 0.32, blue: 0.70, alpha: 1),
        dark: UIColor(red: 0.04, green: 0.34, blue: 0.69, alpha: 1))
    static let supportingText = adaptive(light: UIColor(white: 0.32, alpha: 1),
                                         dark: UIColor(white: 0.80, alpha: 1))

    private static func adaptive(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
}

struct ArchivePrimaryActionLabelStyle: LabelStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let foreground = isEnabled ? Color.white : ArchivePalette.supportingText
        HStack(spacing: 8) {
            configuration.icon
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(foreground)
                .accessibilityHidden(true)
            configuration.title
                .foregroundStyle(foreground)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ArchiveBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Color(uiColor: .systemGroupedBackground)
            .overlay {
                if !reduceTransparency {
                    GeometryReader { geometry in
                        let radius = min(geometry.size.width, geometry.size.height)
                        RadialGradient(colors: [ArchivePalette.accent.opacity(scheme == .dark ? 0.20 : 0.105), .clear],
                                       center: .topTrailing, startRadius: 0, endRadius: radius)
                        RadialGradient(colors: [ArchivePalette.cyan.opacity(scheme == .dark ? 0.10 : 0.07), .clear],
                                       center: .bottomLeading, startRadius: 0, endRadius: radius * 0.8)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .ignoresSafeArea()
    }
}

private struct ArchiveGlassCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: cornerRadius, style: .continuous))
        } else {
            content.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius, style: .continuous))
        }
    }
}

extension View {
    func archiveGlassCard(cornerRadius: CGFloat = 28) -> some View {
        modifier(ArchiveGlassCardModifier(cornerRadius: cornerRadius))
    }
}

struct ArchiveBrandMark: View {
    var size: CGFloat = 88

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(LinearGradient(colors: [ArchivePalette.cyan, ArchivePalette.teal, ArchivePalette.ink],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(LinearGradient(colors: [.white.opacity(0.34), .clear], startPoint: .top, endPoint: .center))
            Image(ArchiveActionIcon.extract)
                .resizable()
                .scaledToFit()
                .frame(width: size * 0.57, height: size * 0.57)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.18), radius: size * 0.035, y: size * 0.02)
        }
        .frame(width: size, height: size)
        .overlay {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .strokeBorder(.white.opacity(0.34), lineWidth: 0.7)
        }
        .shadow(color: ArchivePalette.teal.opacity(0.24), radius: size * 0.20, y: size * 0.10)
        .accessibilityHidden(true)
    }
}

struct RootView: View {
    @StateObject private var model = WorkspaceModel()
    @State private var isDestinationChoicePresented = false
    @State private var isDestinationPickerPresented = false
    @State private var openPickerAfterDismissal = false
    @State private var hasPendingExtraction = false
    @State private var pendingExtractionFolder: URL?
    @State private var extractionScope = ArchiveExtractionScope.all
    @State private var isSelectingEntries = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        tabs
            .modifier(DuoObservation(model: model))
            .fileImporter(isPresented: $model.isImporterPresented, allowedContentTypes: [.zip, .archive, .data], allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls): if let url = urls.first { model.importArchive(url) }
                case .failure(let error): model.errorMessage = error.localizedDescription
                }
            }
            .sheet(isPresented: $isDestinationChoicePresented, onDismiss: {
                if openPickerAfterDismissal { openPickerAfterDismissal = false; isDestinationPickerPresented = true }
                else { performPendingExtraction() }
            }) {
                NavigationStack {
                    List {
                        Section {
                            Button {
                                pendingExtractionFolder = nil; hasPendingExtraction = true; isDestinationChoicePresented = false
                            } label: {
                                Label("ArchiveDesk on this device", systemImage: "internaldrive")
                            }
                            Button {
                                openPickerAfterDismissal = true; isDestinationChoicePresented = false
                            } label: {
                                Label("Choose folder in Files…", systemImage: "folder")
                            }
                        } footer: {
                            Text(model.mergeExtractedFiles ? "Extract into the destination folder. You decide whether to replace existing files; originals are kept as backups." : "Write to any writable folder authorized in Files, including local storage, USB drives and cloud providers. A new folder is created; existing files are never replaced.")
                        }
                    }
                    .navigationTitle("Extraction destination")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel", role: .cancel) { isDestinationChoicePresented = false }
                        }
                    }
                }
                .tint(ArchivePalette.accent)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $isDestinationPickerPresented, onDismiss: { performPendingExtraction() }) {
                // Keep the system controller intact: its adaptive bars handle
                // Duo's camera, hinge and provider-specific folder actions.
                DestinationFolderPicker { folder in
                    pendingExtractionFolder = folder; hasPendingExtraction = true
                    isDestinationPickerPresented = false
                } onCancel: { isDestinationPickerPresented = false }
                .safeAreaInset(edge: .bottom) {
                    // Some compact folder-picker presentations omit a native
                    // close action. Keep an accessible exit away from cameras.
                    Button("Cancel", role: .cancel) { isDestinationPickerPresented = false }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(.bar)
                }
                .presentationDetents([.large])
            }
            .alert("ArchiveDesk", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
                Button("OK", role: .cancel) { model.errorMessage = nil }
            } message: { Text(model.errorMessage ?? "") }
            .sheet(item: $model.extractionConflict, onDismiss: { model.finishConflictDismissal() }) { prompt in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.title2)
                                .foregroundStyle(.orange)
                                .frame(width: 42, height: 42)
                                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("File already exists").font(.title3.weight(.semibold))
                                Text("Replaced originals are kept as backups beside the output files.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Text(verbatim: prompt.path)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                        VStack(spacing: 10) {
                            Button(role: .destructive) { model.resolveExtractionConflict(prompt, .replace) } label: {
                                Text("Replace this file").font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 28)
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.roundedRectangle(radius: 12))
                            .accessibilityIdentifier("conflictReplace")
                            Button(role: .destructive) { model.resolveExtractionConflict(prompt, .replaceAll) } label: {
                                Text("Replace all").font(.body.weight(.medium)).frame(maxWidth: .infinity, minHeight: 28)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.roundedRectangle(radius: 12))
                            .accessibilityIdentifier("conflictReplaceAll")
                            Button { model.resolveExtractionConflict(prompt, .skip) } label: {
                                Text("Do not replace").font(.body.weight(.medium)).frame(maxWidth: .infinity, minHeight: 28)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.roundedRectangle(radius: 12))
                            .accessibilityIdentifier("conflictSkip")
                            Button(role: .cancel) { model.resolveExtractionConflict(prompt, .cancel) } label: {
                                Text("Cancel task").frame(maxWidth: .infinity, minHeight: 28)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.roundedRectangle(radius: 12))
                        }
                    }
                    .padding(24).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .contain).accessibilityIdentifier("extractionConflictSheet")
                }
                .background(ArchiveBackground())
                .presentationDetents([.medium, .large])
                .interactiveDismissDisabled()
            }
            .sheet(isPresented: $model.isPasswordPresented, onDismiss: model.finishPasswordDismissal) {
                ArchivePasswordView(model: model)
            }
            .onChange(of: model.archive?.url) { _, _ in
                isSelectingEntries = false
            }
            .onChange(of: scenePhase) { _, phase in
                // Foreground-only MVP. Folding itself never cancels or resets state.
                if phase == .background { model.setForeground(false) }
                else if phase == .active { model.setForeground(true) }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                model.handleMemoryPressure()
            }
            .onAppear {
                model.setForeground(scenePhase == .active)
                #if DEBUG
                model.loadDebugArchiveIfRequested()
                #endif
            }
    }

    private func performPendingExtraction() {
        guard hasPendingExtraction else { return }
        hasPendingExtraction = false
        model.extract(scope: extractionScope, to: pendingExtractionFolder)
        pendingExtractionFolder = nil
    }

    private var tabs: some View {
        TabView(selection: $model.section) {
            Tab("Files", image: ArchiveActionIcon.extract, value: WorkspaceSection.files) {
                // Rebuild native navigation chrome when crossing compact/regular
                // displays. Workspace state lives above this identity boundary.
                tabContent { browser.id(horizontalSizeClass) }
            }
            Tab("Create archive", image: ArchiveActionIcon.create, value: WorkspaceSection.packing) {
                tabContent { NavigationStack { PackingView(model: model) } }
            }
            Tab("Tasks", systemImage: "list.bullet.rectangle", value: WorkspaceSection.tasks) {
                tabContent { NavigationStack { TaskView(model: model) } }
            }
            Tab("Information", systemImage: "info.circle", value: WorkspaceSection.information) {
                tabContent { NavigationStack { InformationView(model: model) } }
            }
        }
        // Let native tabs adapt to each display. Forcing a sidebar on the
        // current Duo beta can hide section navigation beside a split view.
        .tabViewStyle(.sidebarAdaptable)
        .tint(ArchivePalette.accent)
    }

    private func tabContent<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content().frame(maxWidth: .infinity, maxHeight: .infinity)
            if model.isBusy { LiveOperationView(model: model) }
        }
    }

    @ViewBuilder private var browser: some View {
        if let archive = model.archive {
            NavigationSplitView(columnVisibility: $model.columnVisibility, preferredCompactColumn: $model.compactColumn) {
                List(selection: Binding(get: { model.navigation.selection }, set: { model.select($0) })) {
                    archiveActions
                    Section {
                        if !model.navigation.folder.isEmpty {
                            Button(action: model.goUp) {
                                Label("Parent folder", systemImage: "arrow.turn.up.left")
                            }
                            .accessibilityIdentifier("parentFolder")
                        }
                        ForEach(model.browserItems) { item in
                            browserRow(item)
                        }
                        if model.browserItems.isEmpty {
                            if model.isListing {
                                ProgressView("Loading folder…")
                            } else if !model.navigation.search.isEmpty {
                                ContentUnavailableView.search(text: model.navigation.search)
                            }
                        }
                    } header: {
                        HStack {
                            Text("Files")
                            Spacer()
                            if !model.isListing {
                                Text(model.browserItems.count, format: .number).monospacedDigit()
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .listStyle(.insetGrouped)
                .listSectionSpacing(.compact)
                .scrollContentBackground(.hidden)
                .background(ArchiveBackground())
                .searchable(text: $model.navigation.search, prompt: "Search files")
                .navigationTitle(model.navigation.folder.isEmpty ? archive.url.lastPathComponent : (model.navigation.folder as NSString).lastPathComponent)
                .navigationSplitViewColumnWidth(min: 240, ideal: 320, max: 420)
                .toolbar { ToolbarItem(placement: .primaryAction) { openButton } }
            } detail: {
                EntryDetailView(model: model)
                    .toolbar { ArchiveToolbar(model: model) {
                        if let entry = model.selectedEntry { requestExtraction(.entry(entry.path)) }
                    } }
            }
            .navigationSplitViewStyle(.balanced)
        } else {
            NavigationStack {
                ArchiveLanding(
                    isBusy: model.isBusy,
                    open: { model.isImporterPresented = true },
                    create: { model.section = .packing },
                    showTask: { model.section = .tasks }
                )
                .navigationTitle("ArchiveDesk")
            }
        }
    }

    private var archiveActions: some View {
        Section {
            let scope: ArchiveExtractionScope = model.navigation.folder.isEmpty ? .all : .folder(model.navigation.folder)
            Button { requestExtraction(scope) } label: {
                Label(model.navigation.folder.isEmpty ? String(localized: "Extract all contents") : String(localized: "Extract entire folder"), image: ArchiveActionIcon.extract)
                    .font(.headline)
            }
            .disabled(!model.canExtract(scope))
            .accessibilityIdentifier("extractFolderOrAll")
            .listRowBackground(ArchivePalette.accent.opacity(0.09))

            if let encoding = model.zipFilenameEncoding {
                Menu {
                    ForEach(ArchiveEncoding.filenameOptions) { option in
                        Button(option.title) { model.changeZIPEncoding(option) }
                            .accessibilityIdentifier("zipEncoding.\(option.rawValue)")
                    }
                } label: {
                    AdaptiveValueRow("ZIP filename encoding", value: encoding.title)
                }
                .disabled(model.isBusy)
                .accessibilityIdentifier("zipEncoding")
            }

            Button { isSelectingEntries.toggle() } label: {
                Label(isSelectingEntries ? String(localized: "Done selecting") : String(localized: "Select items"),
                      systemImage: isSelectingEntries ? "checkmark.circle.fill" : "checklist")
            }
            .disabled(model.isBusy)
            .accessibilityIdentifier("toggleExtractionSelection")

            if !model.extractionSelection.isEmpty {
                Button { requestExtraction(.items(model.extractionSelection)) } label: {
                    Label(String(localized: "Extract selected items") + " (\(model.extractionSelection.count))", image: ArchiveActionIcon.extract)
                }
                .disabled(!model.canExtract(.items(model.extractionSelection)))
                .accessibilityIdentifier("extractSelectedItems")
                Button("Clear selection") { model.extractionSelection = [] }.disabled(model.isBusy)
            }
            if let receipt = model.extractionReceipt, receipt.entryPath == nil {
                Text(verbatim: receipt.summary + (receipt.folder.map { " · " + $0 } ?? "")).font(.caption)
                    .accessibilityIdentifier("folderExtractionReceipt")
            }
        } footer: {
            if !model.useExtractionStaging {
                Text("Direct extraction may leave incomplete files. Replaced originals remain as backups.")
            }
        }
    }

    private func browserRow(_ item: BrowserItem) -> some View {
        HStack(spacing: 8) {
            if isSelectingEntries {
                let selected = model.extractionSelection.contains(item.path)
                Button {
                    if selected { model.extractionSelection.remove(item.path) }
                    else { model.extractionSelection.insert(item.path) }
                } label: {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless).disabled(model.isBusy)
                .accessibilityLabel(String(localized: "Select item:") + " " + item.name)
                .accessibilityValue(selected ? String(localized: "Selected") : String(localized: "Not selected"))
                .accessibilityIdentifier("select.\(item.path)")
            }
            if item.isDirectory {
                Button { model.enterFolder(item.path) } label: {
                    HStack {
                        ArchiveItemLabel(item: item)
                        Image(systemName: "chevron.forward")
                            .font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(UTType.folder.localizedDescription ?? "")
                .accessibilityIdentifier("folder.\(item.path)")
                .contextMenu {
                    Button { requestExtraction(.folder(item.path)) } label: {
                        Label("Extract entire folder", image: ArchiveActionIcon.extract)
                    }.disabled(model.isBusy)
                }
            } else {
                NavigationLink(value: item.path) {
                    ArchiveItemLabel(item: item)
                }
                .accessibilityIdentifier("entry.\(item.path)")
            }
        }
    }

    private var openButton: some View {
        Button { model.isImporterPresented = true } label: { Label("Open", systemImage: "folder.badge.plus") }
            .disabled(model.isBusy).accessibilityIdentifier("openArchive")
    }
    private func requestExtraction(_ scope: ArchiveExtractionScope) {
        extractionScope = scope
        isDestinationChoicePresented = true
    }
}

private struct ArchiveLanding: View {
    let isBusy: Bool
    let open: () -> Void
    let create: () -> Void
    let showTask: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 24) {
                    if !isBusy {
                        ArchiveBrandMark(size: textSize.isAccessibilitySize ? 72 : 94)
                        VStack(spacing: 10) {
                            Text("Open an archive")
                                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                                .tracking(-0.7)
                                .multilineTextAlignment(.center)
                                .accessibilityAddTraits(.isHeader)
                            Text("Choose an archive from Files or a cloud provider.")
                                .font(.body)
                                .foregroundStyle(ArchivePalette.supportingText)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { landingActions }
                        VStack(spacing: 12) { landingActions }
                    }
                }
                .padding(textSize.isAccessibilitySize ? 22 : 30)
                .frame(maxWidth: .infinity)
                .archiveGlassCard(cornerRadius: 32)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 9) {
                        ArchiveFormatPill("ZIP")
                        ArchiveFormatPill("RAR")
                        ArchiveFormatPill("7z")
                        ArchiveFormatPill("TAR")
                        ArchiveFormatPill("ISO")
                    }
                    VStack(spacing: 9) {
                        HStack(spacing: 9) {
                            ArchiveFormatPill("ZIP")
                            ArchiveFormatPill("RAR")
                            ArchiveFormatPill("7z")
                        }
                        HStack(spacing: 9) {
                            ArchiveFormatPill("TAR")
                            ArchiveFormatPill("ISO")
                        }
                    }
                }
                .accessibilityElement(children: .combine)

                Label("Read archives from any provider available in Files, including external storage.", systemImage: "externaldrive.connected.to.line.below")
                    .font(.footnote)
                    .foregroundStyle(ArchivePalette.supportingText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
            }
            .frame(maxWidth: 590)
            .padding(.horizontal, 22)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(UnitPoint(x: 0.5, y: 0.28), for: .alignment)
        .background(ArchiveBackground())
    }

    @ViewBuilder private var landingActions: some View {
        if isBusy {
            secondaryButton
            openButton
        } else {
            openButton
            secondaryButton
        }
    }

    private var openButton: some View {
        Button(action: open) {
            Label("Open an archive", systemImage: "folder.badge.plus")
                .labelStyle(ArchivePrimaryActionLabelStyle())
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 28)
        }
        .controlSize(.large)
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(textSize.isAccessibilitySize ? .roundedRectangle(radius: 18) : .capsule)
        .tint(ArchivePalette.primaryFill)
        .keyboardShortcut("o", modifiers: .command)
        .disabled(isBusy)
        .accessibilityIdentifier("openArchive")
    }

    private var secondaryButton: some View {
        Button(action: isBusy ? showTask : create) {
            Group {
                if isBusy {
                    Label("View current task", systemImage: "list.bullet.rectangle")
                } else {
                    Label("Create archive", image: ArchiveActionIcon.create)
                }
            }
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 28)
        }
        .controlSize(.large)
        .buttonStyle(.bordered)
        .buttonBorderShape(textSize.isAccessibilitySize ? .roundedRectangle(radius: 18) : .capsule)
        .accessibilityIdentifier(isBusy ? "currentTaskLanding" : "createArchiveLanding")
    }
}

private struct ArchiveFormatPill: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(verbatim: title)
            .font(.caption.weight(.semibold).monospaced())
            .foregroundStyle(ArchivePalette.supportingText)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.78), in: Capsule())
    }
}

private struct ArchiveItemLabel: View {
    let item: BrowserItem
    @Environment(\.dynamicTypeSize) private var textSize

    private var icon: (name: String, color: Color) {
        if item.isDirectory { return ("folder.fill", ArchivePalette.accent) }
        if item.entry?.isEncrypted == true { return ("lock.doc.fill", .purple) }
        if item.entry?.isLink == true { return ("link", .secondary) }
        switch ArchivePreviewKind.forPath(item.path) {
        case .text: return ("doc.text.fill", .blue)
        case .image: return ("photo.fill", .green)
        case .audio: return ("waveform", .purple)
        case .video: return ("film.fill", .indigo)
        case nil: return ("doc.fill", .secondary)
        }
    }

    var body: some View {
        let symbol = icon
        HStack(spacing: 10) {
            Image(systemName: symbol.name)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(symbol.color)
                .frame(width: 34, height: 34)
                .background(symbol.color.opacity(0.12), in: .rect(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: item.name)
                    .fontWeight(item.isDirectory ? .semibold : .regular)
                    .lineLimit(textSize.isAccessibilitySize ? nil : 2)
                    .truncationMode(.middle)
                if let entry = item.entry {
                    let size = entry.uncompressedSize.formatted(.byteCount(style: .file))
                    Text(verbatim: entry.isEncrypted ? String(localized: "Encrypted") + " · " + size : size)
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct ArchiveToolbar: ToolbarContent {
    @ObservedObject var model: WorkspaceModel
    let requestExtraction: () -> Void
    var body: some ToolbarContent {
        if #available(iOS 27.1, *) {
            ToolbarItem(placement: .primaryAction) { open }.axisBehavior(.verticalPreferred)
            ToolbarItem(placement: .primaryAction) { extract }.axisBehavior(.verticalPreferred)
        } else {
            ToolbarItem(placement: .primaryAction) { open }
            ToolbarItem(placement: .primaryAction) { extract }
        }
    }
    private var open: some View {
        Button { model.isImporterPresented = true } label: { Label("Open", systemImage: "folder.badge.plus") }
            .keyboardShortcut("o", modifiers: .command).disabled(model.isBusy)
            .accessibilityIdentifier("openArchiveToolbar")
    }
    private var extract: some View {
        Button(action: requestExtraction) { Label("Extract", image: ArchiveActionIcon.extract) }
            .keyboardShortcut("e", modifiers: .command)
            .disabled(model.isBusy || model.selectedEntry?.isExtractable != true)
            .accessibilityIdentifier("extractSelected")
    }
}

struct EntryDetailView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        GeometryReader { geometry in
            if let entry = model.selectedEntry {
                if sizeClass == .regular && geometry.size.width >= 720 && !textSize.isAccessibilitySize {
                    #if DUO_SDK
                    if #available(iOS 27.1, *) {
                        ArrangementView {
                            EntryPreview(entry: entry, model: model, media: model.mediaPreview, unlock: { model.select(entry.path) })
                        } secondary: { metadata(entry) }
                        .arrangementViewStyle(.split)
                    } else { wideDetail(entry) }
                    #else
                    wideDetail(entry)
                    #endif
                } else {
                    // Both preview and actions stay reachable at compact widths.
                    Form {
                        Section("Preview") { EntryPreview(entry: entry, model: model, media: model.mediaPreview, unlock: { model.select(entry.path) }).frame(minHeight: 180) }
                        fields(entry)
                    }
                }
            } else { ContentUnavailableView("Select an item", systemImage: "doc.text.magnifyingglass") }
        }
        .navigationTitle(model.selectedEntry.map { ($0.path as NSString).lastPathComponent } ?? String(localized: "Preview"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func metadata(_ entry: ArchiveEntry) -> some View { Form { fields(entry) } }
    private func wideDetail(_ entry: ArchiveEntry) -> some View {
        HStack(spacing: 0) {
            EntryPreview(entry: entry, model: model, media: model.mediaPreview, unlock: { model.select(entry.path) }).frame(maxWidth: .infinity)
            metadata(entry).frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private func fields(_ entry: ArchiveEntry) -> some View {
        PerformanceSection(model: model)
        Section("Entry") {
            AdaptiveValueRow("Path", value: entry.path).textSelection(.enabled)
            AdaptiveValueRow("Size", value: entry.uncompressedSize.formatted(.byteCount(style: .file)))
            AdaptiveValueRow("Format", value: model.archive?.formatName ?? "ZIP")
            AdaptiveValueRow("Method", value: entry.methodName)
            AdaptiveValueRow("Encrypted", value: entry.isEncrypted ? String(localized: "Yes") : String(localized: "No"))
            if entry.hasCRC { AdaptiveValueRow("CRC-32", value: String(format: "%08X", entry.crc32)) }
            else { Text("Format integrity checks run during extraction.").foregroundStyle(.secondary) }
        }
        if let receipt = model.extractionReceipt, receipt.entryPath == entry.path {
            Section("Export") {
                if let location = receipt.folder {
                    Label {
                        Text(verbatim: receipt.summary).font(.headline)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    .accessibilityIdentifier("extractionReceipt")
                    AdaptiveValueRow("Saved folder", value: location).textSelection(.enabled)
                    Text("Open the destination in Files to view the extracted file.").foregroundStyle(.secondary)
                } else {
                    Label(receipt.summary, systemImage: "arrow.right.to.line.circle")
                        .accessibilityIdentifier("extractionSkipped")
                }
            }
        }
        if !entry.isExtractable {
            Section { Text("This entry can be browsed. Its compression or encryption method is not available for extraction yet.").foregroundStyle(.secondary) }
        }
    }
}

struct EntryPreview: View {
    let entry: ArchiveEntry
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var media: MediaPreviewModel
    let unlock: () -> Void
    @State private var scrubPosition = 0.0
    @State private var scrubbing = false
    @State private var didDrag = false
    var body: some View {
        if media.phase == .locked {
            VStack(spacing: 14) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(ArchivePalette.accent)
                    .frame(width: 60, height: 60)
                    .background(ArchivePalette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityHidden(true)
                Label("Password required", systemImage: "lock.fill")
                    .font(.headline)
                    .accessibilityIdentifier("previewLocked")
                if let message = media.message {
                    Text(message).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                } else {
                    Button(action: unlock) {
                        Label("Unlock preview", systemImage: "key.fill")
                            .font(.body.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(ArchivePalette.primaryFill)
                    .accessibilityIdentifier("unlockPreview")
                }
            }.padding(20).frame(maxWidth: .infinity)
        } else if media.phase == .preparing {
            ProgressView("Preparing preview…").accessibilityIdentifier("mediaPreparation").padding(24)
        } else if media.phase == .failed {
            ContentUnavailableView("Preview unavailable", systemImage: "doc", description: Text(media.message ?? ""))
        } else if media.phase == .ready {
            VStack(spacing: 14) {
                if let image = media.image {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                        .frame(maxHeight: media.kind == .audio ? 280 : 360).accessibilityHidden(false)
                        .accessibilityLabel(media.kind == .audio ? "Album artwork" : "Decoded media image")
                        .accessibilityValue("\(image.width) × \(image.height)")
                        .accessibilityIdentifier(media.kind == .audio ? "musicArtwork" : "mediaImage")
                } else if media.kind == .audio {
                    ZStack {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(LinearGradient(colors: [ArchivePalette.accent.opacity(0.20), ArchivePalette.teal.opacity(0.10)], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 112, height: 112)
                        Image(systemName: "waveform")
                            .font(.system(size: 40, weight: .light))
                            .foregroundStyle(ArchivePalette.accent)
                    }
                    .padding(.vertical, 6)
                }
                if media.kind != .image {
                    Button(action: media.togglePlaying) {
                        Label(media.isPlaying ? "Pause" : "Play", systemImage: media.isPlaying ? "pause.fill" : "play.fill")
                            .font(.headline)
                            .padding(.horizontal, 18)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(ArchivePalette.primaryFill)
                    .controlSize(.regular)
                    .accessibilityIdentifier("mediaPlayPause")
                    if let duration = media.info?.duration, duration > 0 {
                        Slider(
                            value: Binding(
                                get: { scrubbing ? scrubPosition : min(media.position, duration) },
                                set: { value in
                                    scrubPosition = value
                                    didDrag = true
                                    if !scrubbing { media.seek(to: value) }
                                }
                            ),
                            in: 0...duration,
                            onEditingChanged: { editing in
                                if editing {
                                    if !didDrag { scrubPosition = media.position }
                                    scrubbing = true
                                } else {
                                    scrubbing = false
                                    didDrag = false
                                    media.seek(to: scrubPosition)
                                }
                            }
                        )
                        .tint(ArchivePalette.accent)
                        .accessibilityLabel("Playback position").accessibilityIdentifier("mediaSeek")
                    }
                    Text("\(time(scrubbing ? scrubPosition : media.position)) / \(time(media.info?.duration ?? 0))")
                        .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityIdentifier("mediaPosition")
                }
                if let info = media.info {
                    Text([info.videoCodec, info.audioCodec].filter { !$0.isEmpty }.joined(separator: " / "))
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                        .accessibilityIdentifier("mediaCodec")
                    if media.kind == .audio {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Music tags").font(.headline)
                            if media.artworkUnavailable {
                                Text("Embedded artwork could not be previewed. Audio playback is still available.")
                                    .font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("musicArtworkUnavailable")
                            }
                            if info.tags.isEmpty {
                                Text("No music tags found.").foregroundStyle(.secondary).accessibilityIdentifier("musicTagsEmpty")
                            }
                            ForEach(info.tags) { tag in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: tag.title).font(.caption).foregroundStyle(.secondary)
                                    Text(verbatim: tag.value).textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("musicTag.\(tag.key)")
                                }
                            }
                            if info.tagsLimited {
                                Text("Some music tags were shortened for preview safety.").font(.caption).foregroundStyle(.secondary)
                                    .accessibilityIdentifier("musicTagsLimited")
                            }
                            Divider()
                            Text("Audio details").font(.headline)
                            AdaptiveValueRow("Sample rate", value: "\(info.sampleRate) Hz")
                            AdaptiveValueRow("Channels", value: String(info.channels))
                            if info.bitRate > 0 { AdaptiveValueRow("Bit rate", value: "\(info.bitRate / 1000) kb/s") }
                            Text("Tags are read-only. Embedded JPEG/PNG artwork only; no online lookup.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.7), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
            }.padding()
        } else if model.previewNeedsReload {
            Button(action: unlock) {
                Label("Reload preview", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.isBusy)
            .accessibilityIdentifier("reloadPreview")
            .padding()
        } else if model.hasTextPreviewBytes {
            VStack(spacing: 10) {
                Menu {
                    ForEach(ArchiveEncoding.allCases) { option in
                        Button(option.title) { model.changeTextEncoding(option) }
                            .accessibilityIdentifier("textEncoding.\(option.rawValue)")
                    }
                } label: {
                    LabeledContent("Text encoding", value: model.textEncoding.title)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                }.disabled(model.isBusy).accessibilityIdentifier("textEncoding").padding(.horizontal)
                if let text = model.previewText {
                    ScrollView {
                        Text(verbatim: text).font(.body.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding()
                    }
                    .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityIdentifier("textPreview")
                } else {
                    ContentUnavailableView("Preview unavailable", systemImage: "doc", description: Text("Cannot decode this text safely. Try another text encoding. Binary data is not displayed."))
                        .accessibilityIdentifier("textDecodingUnavailable")
                }
            }
        } else {
            if ArchivePreviewKind.forPath(entry.path) == .text, entry.uncompressedSize > 256 * 1024 {
                ContentUnavailableView("Preview unavailable", systemImage: "doc.text", description: Text("Text preview is limited to 256 KiB. Extract the file to read it in full."))
            } else {
                ContentUnavailableView("Preview unavailable", systemImage: "doc", description: Text("Preview supports bounded text, images, audio and video using open-source decoders. Extract unsupported files to view them elsewhere."))
            }
        }
    }
    private func time(_ seconds: Double) -> String {
        let value = max(0, Int(seconds.isFinite ? min(seconds, 86400) : 0))
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}

struct TaskView: View {
    @ObservedObject var model: WorkspaceModel
    var body: some View {
        Form {
            if !model.isBusy {
                Section("Status") { Text(model.status) }
            }
            PerformanceSection(model: model)
            if let location = model.taskSavedFolder {
                Section("Export") {
                    AdaptiveValueRow("Saved folder", value: location).textSelection(.enabled)
                        .accessibilityLabel(Text("Saved folder"))
                        .accessibilityValue(Text(verbatim: location))
                        .accessibilityIdentifier("taskSavedFolder")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(ArchiveBackground())
        .navigationTitle("Tasks")
    }
}

struct InformationView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    var body: some View {
        List {
            Section {
                NavigationLink {
                    Form {
                        Section("Extraction settings") {
                            Toggle("Create a new subfolder (random name)", isOn: Binding(get: { !model.mergeExtractedFiles }, set: { model.mergeExtractedFiles = !$0 }))
                                .accessibilityIdentifier("randomExtractionFolder")
                            Toggle("Use extraction staging", isOn: $model.useExtractionStaging)
                                .accessibilityIdentifier("useExtractionStaging")
                            Text("Both options are off by default. Direct extraction asks before replacing files; replaced originals are kept as backups.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .background(ArchiveBackground())
                    .navigationTitle("Settings")
                    .disabled(model.isBusy)
                } label: {
                    Label("Settings", systemImage: "gearshape.fill")
                }.accessibilityIdentifier("settingsLink")
            }
            Section("Formats") {
                LabeledContent("ZIP browsing", value: String(localized: "Available"))
                LabeledContent("ZIP stored / Deflate", value: String(localized: "Available"))
                LabeledContent("7z, RAR, TAR, ISO", value: String(localized: "Native format decoder"))
                LabeledContent("gzip, bzip2, XZ / LZMA", value: String(localized: "Native format decoder"))
                LabeledContent("Password-protected RAR4 / RAR5", value: String(localized: "Available"))
                LabeledContent("ZIP / TAR creation", value: String(localized: "Available"))
                Text("RAR supports password extraction, including tested solid and encrypted-header archives. Multi-volume archives, encrypted ZIP / 7z and encrypted creation are not available. RAR creation is never offered.")
                NavigationLink("Open-source notices") { CodecNoticesView() }
            }
            Section("Storage access") {
                Text("Read archives from any provider available in Files, including external storage.")
                Text("Extract into the destination folder. You decide whether to replace existing files; originals are kept as backups.")
                Text("If access is revoked or a drive is disconnected, choose the folder again. A cloud provider may finish uploading after the local write completes.")
            }
            #if DEBUG
            Section("Layout diagnostics") {
                LabeledContent("Interface environment", value: isRegularPhoneEnvironment ? "Phone, regular × regular" : "Standard")
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Interface environment")
                    .accessibilityValue(isRegularPhoneEnvironment ? "regularPhone" : "standard")
                    .accessibilityIdentifier("interfaceEnvironmentDiagnostic")
                LabeledContent("Window", value: "\(Int(model.diagnostics.width)) × \(Int(model.diagnostics.height))")
                LabeledContent("Active divisions", value: String(model.diagnostics.divisionCount))
                    .accessibilityIdentifier("divisionCountDiagnostic")
                    .accessibilityValue(String(model.diagnostics.divisionCount))
                LabeledContent("Hinge", value: model.hingeStatus)
                LabeledContent("Side insets", value: "\(Int(model.diagnostics.leadingInset)) / \(Int(model.diagnostics.trailingInset))")
                LabeledContent("Folder", value: model.navigation.folder)
                LabeledContent("Selection", value: model.navigation.selection ?? "—")
            }
            #endif
        }
        .scrollContentBackground(.hidden)
        .background(ArchiveBackground())
        .navigationTitle("Information")
    }

    private var isRegularPhoneEnvironment: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && horizontalSizeClass == .regular && verticalSizeClass == .regular
    }
}

private struct CodecNoticesView: View {
    @State private var paragraphs: [String] = []
    var body: some View {
        ScrollView {
            // A single 225 KiB Text exceeds practical rendering bounds on the
            // Duo beta. Keep the complete notices, but lay out lazy paragraphs.
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                    Text(verbatim: paragraph).font(.footnote).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding()
        }.navigationTitle("Open-source notices")
        .overlay { if paragraphs.isEmpty { ProgressView() } }
        .task {
            guard paragraphs.isEmpty else { return }
            let url = Bundle.main.url(forResource: "CodecNotices", withExtension: "txt")
            let worker = Task.detached {
                let text = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
                    ?? "Open-source notices are unavailable."
                return text.components(separatedBy: "\n\n")
            }
            let loaded = await worker.value
            if !Task.isCancelled { paragraphs = loaded }
        }
    }
}

private struct DuoObservation: ViewModifier {
    @ObservedObject var model: WorkspaceModel
    @ViewBuilder func body(content: Content) -> some View {
        #if DEBUG && DUO_SDK
        if #available(iOS 27.1, *) {
            content.onHingeChange { _, context in
                // Observation is for debugging only; layout is driven by regions.
                if let hinge = context.hinge {
                    let status = hinge.status == .closed ? "Closed" : hinge.status == .fullyOpen ? "Fully open" : "Partially open"
                    if model.hingeStatus != status { model.hingeStatus = status }
                } else { model.hingeStatus = "Unavailable" }
            }
            .onGeometryChange(for: LayoutDiagnostics.self) { proxy in
                LayoutDiagnostics(width: proxy.size.width, height: proxy.size.height,
                    divisionCount: proxy.reservedRegions(kind: .division).count,
                    leadingInset: proxy.safeAreaInsets.leading, trailingInset: proxy.safeAreaInsets.trailing)
            } action: { model.diagnostics = $0 }
        } else {
            content.onGeometryChange(for: LayoutDiagnostics.self) { proxy in
                LayoutDiagnostics(width: proxy.size.width, height: proxy.size.height,
                    leadingInset: proxy.safeAreaInsets.leading, trailingInset: proxy.safeAreaInsets.trailing)
            } action: { model.diagnostics = $0 }
        }
        #else
        content
        #endif
    }
}
