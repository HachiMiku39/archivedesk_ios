import SwiftUI

private extension ProcessMetrics {
    var cpuText: String {
        cpuPercent.map { ($0 / 100).formatted(.percent.precision(.fractionLength(1))) } ?? "—"
    }

    var ramText: String {
        memoryBytes.map { $0.formatted(.byteCount(style: .memory)) } ?? "—"
    }
}

private extension OperationMetrics {
    var speedText: String {
        let bytes = Int64(min(Double(Int64.max / 2), max(0, bytesPerSecond)))
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) + "/s"
    }

    var processedText: String {
        let amount = bytes.formatted(.byteCount(style: .file))
        return total > 0 ? amount + " / " + total.formatted(.byteCount(style: .file)) : amount
    }

    var speedLabel: LocalizedStringKey { finished ? "Average speed" : "Speed" }
}

struct PerformanceSection: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject private var metricsModel: PerformanceModel

    init(model: WorkspaceModel) {
        self.model = model
        self.metricsModel = model.performance
    }

    var body: some View {
        Section {
            if let metrics = metricsModel.transfer {
                let processed = MetricReadout(title: "Processed", symbol: "externaldrive",
                                             value: metrics.processedText, identifier: "processedBytes")
                if model.isBusy && model.section == .tasks {
                    // The pinned controls already show progress and speed on this tab.
                    processed
                } else {
                    if let fraction = metrics.fraction {
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("Progress").font(.subheadline)
                                Spacer()
                                Text(fraction, format: .percent.precision(.fractionLength(1)))
                                    .font(.headline)
                            }
                            .accessibilityHidden(true)
                            ProgressView(value: fraction)
                                .accessibilityLabel("Progress")
                                .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(1))))
                                .accessibilityIdentifier("operationProgress")
                        }
                        .tint(ArchivePalette.accent)
                        .padding(.vertical, 4)
                    }
                    MetricPair(
                        first: MetricReadout(title: metrics.speedLabel, symbol: "speedometer",
                                             value: metrics.speedText, identifier: "operationSpeed"),
                        second: processed
                    )
                }
                AdaptiveValueRow("Elapsed", value: metrics.seconds.formatted(.number.precision(.fractionLength(1))) + " s")
            }
            MetricPair(
                first: MetricReadout(title: "App CPU", symbol: "cpu", value: metricsModel.process.cpuText, identifier: "cpuUsage"),
                second: MetricReadout(title: "App RAM", symbol: "memorychip", value: metricsModel.process.ramText, identifier: "ramUsage")
            )
            if let headroom = metricsModel.process.headroomBytes {
                AdaptiveValueRow("App memory headroom", value: headroom.formatted(.byteCount(style: .memory)))
            }
        } header: {
            Text("Performance")
        } footer: {
            Text("CPU: 100% is one core. RAM is this app's footprint, not device-wide usage. Speed counts uncompressed input when creating and output when extracting. Verification and solid decoding may pause progress.")
        }
        .monospacedDigit()
    }
}

private struct MetricReadout: View {
    let title: LocalizedStringKey
    let symbol: String
    let value: String
    let identifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: symbol).accessibilityHidden(true)
                Text(title)
            }
            .font(.caption).foregroundStyle(.secondary)
            Text(verbatim: value).font(.headline).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(verbatim: value))
        .accessibilityIdentifier(identifier)
    }
}

private struct MetricPair: View {
    let first: MetricReadout
    let second: MetricReadout
    @ScaledMetric(relativeTo: .body) private var columnWidth: CGFloat = 134

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 18) {
                first.frame(minWidth: columnWidth, maxWidth: .infinity, alignment: .leading)
                second.frame(minWidth: columnWidth, maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 12) {
                first
                second
            }
        }
        .padding(.vertical, 4)
    }
}

/// A sibling of the tab's navigation content so the form keeps its own scrollable viewport.
struct LiveOperationView: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject private var metricsModel: PerformanceModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    init(model: WorkspaceModel) {
        self.model = model
        metricsModel = model.performance
    }

    private var showsTaskDetail: Bool { model.section == .tasks }
    private var progressID: String { showsTaskDetail ? "operationProgress" : "liveOperationProgress" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    if showsTaskDetail {
                        status.accessibilityIdentifier("liveOperationStatus")
                    } else {
                        Button { model.section = .tasks } label: {
                            HStack(spacing: 5) {
                                status
                                Image(systemName: "chevron.forward")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Tasks"))
                        .accessibilityValue(Text(verbatim: model.status))
                        .accessibilityIdentifier("liveOperationStatus")
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { primaryReadings }
                            .fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 2) { primaryReadings }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(role: .cancel, action: model.cancel) {
                    Text("Cancel")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minWidth: 44, minHeight: 44)
                        .background(ArchivePalette.accent.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(ArchivePalette.accent)
                .fixedSize(horizontal: true, vertical: true)
                .accessibilityIdentifier("liveCancelTask")
            }
            if let fraction = metricsModel.transfer?.fraction {
                ProgressView(value: fraction)
                    .accessibilityLabel("Progress")
                    .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(1))))
                    .accessibilityIdentifier(progressID)
            }
            if !showsTaskDetail && !typeSize.isAccessibilitySize && verticalSizeClass != .compact {
                // The status button opens Tasks when the secondary readings cannot fit in full.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        if let metrics = metricsModel.transfer {
                            reading("Processed", value: metrics.processedText, identifier: "liveProcessedBytes")
                        }
                        reading("App CPU", value: metricsModel.process.cpuText, identifier: "liveCPUUsage")
                        reading("App RAM", value: metricsModel.process.ramText, identifier: "liveRAMUsage")
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
                }
            }
        }
        .font(.caption).monospacedDigit().tint(ArchivePalette.accent)
        .frame(maxWidth: 740, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .archiveGlassCard(cornerRadius: 20)
        .padding(.horizontal, 12).padding(.vertical, 4)
        .frame(maxWidth: .infinity)
    }

    private var status: some View {
        Text(verbatim: model.status)
            .font(.subheadline.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var primaryReadings: some View {
        if let fraction = metricsModel.transfer?.fraction {
            Text(fraction, format: .percent.precision(.fractionLength(1)))
                .font(.caption.bold()).foregroundStyle(ArchivePalette.accent)
                .accessibilityIdentifier("liveOperationPercent")
        } else {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Progress")
                .accessibilityIdentifier(progressID)
        }
        if let metrics = metricsModel.transfer {
            Text(verbatim: metrics.speedText)
                .font(.caption.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(Text(metrics.speedLabel))
                .accessibilityValue(Text(verbatim: metrics.speedText))
                .accessibilityIdentifier(showsTaskDetail ? "operationSpeed" : "liveOperationSpeed")
        }
    }

    private func reading(_ title: LocalizedStringKey, value: String, identifier: String) -> some View {
        Text("\(Text(title).foregroundStyle(.secondary)) \(Text(verbatim: value).fontWeight(.semibold))")
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(verbatim: value))
            .accessibilityIdentifier(identifier)
    }
}
