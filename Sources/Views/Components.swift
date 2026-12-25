import SwiftUI

/// A coloured dot identifying a source, used everywhere a value is attributed.
///
/// Purely decorative for assistive technology: the colour repeats information the
/// surrounding row already states in words, so it is hidden rather than announced.
struct SourceDot: View {
    var color: Color
    var size: CGFloat = 10

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(.white.opacity(0.55), lineWidth: 1))
            .shadow(color: color.opacity(0.45), radius: size * 0.35, y: 0)
            .accessibilityHidden(true)
    }
}

/// One source's reading of one metric, in a row: dot, name, value, freshness.
struct SourceValueRow: View {
    @Environment(AppModel.self) private var model
    private var sourceName: String { SourceLabels.name(for: source.id, in: model.store.enabledSources) }
    var source: DataSource
    var kind: MetricKind
    var value: Double
    var provenance: Provenance
    var timestamp: Date?
    /// Offset from the consensus of one epoch-aligned comparison window.
    ///
    /// Pass a value **only** when this reading actually falls inside a
    /// `kind.comparisonWindow` bucket that two or more sources shared. A difference taken
    /// between readings minutes apart measures the devices' sampling schedules rather than
    /// the devices, and rendering it in a severity colour would present that artefact as a
    /// disagreement verdict. When the reading was not compared, pass `nil` and say so
    /// elsewhere in the row's container.
    var deltaFromWindowConsensus: Double?

    var body: some View {
        HStack(spacing: 10) {
            SourceDot(color: source.color)

            VStack(alignment: .leading, spacing: 1) {
                Text(sourceName)
                    .font(.subheadline.weight(.medium))
                    #if os(iOS)
                    // The suffix distinguishes sensors that share a display name.
                    .lineLimit(2)
                    .truncationMode(.middle)
                    #else
                    .lineLimit(1)
                    #endif
                HStack(spacing: 4) {
                    if provenance != .measured {
                        Image(systemName: provenance.systemImage)
                            .font(.caption2)
                        Text(provenance.title)
                            .font(.caption2)
                    }
                    if let timestamp {
                        Text(timestamp, format: .relative(presentation: .numeric))
                            .font(.caption2)
                    }
                }
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 1) {
                Text(kind.format(value))
                    .font(.title3.weight(.semibold).monospacedDigit())
                    .fixedSize(horizontal: true, vertical: false)
                if let delta = deltaFromWindowConsensus, abs(delta) >= 0.05 {
                    Text(delta > 0 ? "+\(kind.format(delta))" : kind.format(delta))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(kind.agreement.severity(forDelta: delta).tint)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityDescription)
    }

    /// VoiceOver reads the row as one sentence; the visual layout splits the same facts
    /// across three columns, which otherwise arrive as disconnected fragments.
    private var accessibilityDescription: String {
        var parts: [String] = [sourceName, kind.formatWithUnit(value)]
        if provenance != .measured { parts.append(provenance.title) }
        if let timestamp { parts.append(timestamp.formatted(.relative(presentation: .named))) }
        if let delta = deltaFromWindowConsensus, abs(delta) >= 0.05 {
            let direction = delta > 0 ? "above" : "below"
            parts.append("\(kind.formatWithUnit(abs(delta))) \(direction) the window consensus")
        }
        return parts.joined(separator: ", ")
    }
}

/// Badge summarising how well the sources in one epoch-aligned window agree.
///
/// Only build this from sources that shared a `kind.comparisonWindow` bucket. It is the
/// app's agreement verdict, and a verdict drawn from readings taken minutes apart would be
/// measuring the timing offset. Use `ComparisonUnavailableNote` for everything else.
struct AgreementBadge: View {
    var severity: DiscrepancySeverity
    var spread: Double
    var kind: MetricKind
    var sourceCount: Int

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: severity.systemImage)
                .font(.caption2)
            Text(label)
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(severity.tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(severity.tint.opacity(0.14), in: Capsule())
        .overlay(Capsule().strokeBorder(severity.tint.opacity(0.22), lineWidth: 0.8))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(severity.title). \(label).")
    }

    private var label: String {
        guard sourceCount >= 2 else { return "Single source" }
        switch severity {
        case .agreeing: return "Agree within \(kind.format(spread)) \(kind.unit)"
        case .notable:  return "\(kind.format(spread)) \(kind.unit) apart"
        case .major:    return "\(kind.format(spread)) \(kind.unit) apart"
        }
    }
}

/// Stands in for `AgreementBadge` when devices reported the same metric but never inside
/// the same aligned window.
///
/// Deliberately neutral in colour and wording: insufficient evidence is not agreement, and
/// this note must never be mistaken for a green result.
struct ComparisonUnavailableNote: View {
    /// Plain-language reason, e.g. "readings 12 min apart \u{00b7} no shared 1-minute window".
    var detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "clock.badge.questionmark")
                .font(.caption2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Not compared")
                    .font(.caption.weight(.medium))
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: HeartSyncTheme.compactCornerRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Not compared. \(detail).")
    }
}

/// Empty-state panel with an optional call to action.
struct EmptyStateView: View {
    var systemImage: String
    var title: String
    var message: String
    var actionTitle: String?
    var action: (() -> Void)?

    /// The glyph is sized in points rather than by text style, so it is scaled explicitly
    /// against `.largeTitle` instead of staying fixed while the rest of the panel grows.
    @ScaledMetric(relativeTo: .largeTitle) private var glyphSize: CGFloat = 42

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [
                                HeartSyncTheme.accent.opacity(0.22),
                                HeartSyncTheme.accentSecondary.opacity(0.10),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: glyphSize + 36, height: glyphSize + 36)
                Image(systemName: systemImage)
                    .font(.system(size: glyphSize))
                    .foregroundStyle(HeartSyncTheme.accent)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.title3.weight(.semibold))
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .heartSyncButtonStyle(prominent: true)
                    .tint(HeartSyncTheme.accent)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 24)
    }
}

/// Prominent, unmissable note attached to anything the app modelled rather than measured.
struct EstimateDisclaimer: View {
    var text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.caption)
                .accessibilityHidden(true)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: HeartSyncTheme.compactCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: HeartSyncTheme.compactCornerRadius, style: .continuous)
                .strokeBorder(.orange.opacity(0.22))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Estimate. \(text)")
    }
}

/// A drawn battery gauge: the fill is the charge, green while charging, red at 20% or
/// below, the primary ink otherwise. Decorative for VoiceOver; its container speaks.
struct BatteryMeter: View {
    var percent: Int
    var isCharging: Bool = false
    /// Body width in points; the height and terminal follow from it.
    var width: CGFloat = 24

    var body: some View {
        let height = width * 0.5
        let fraction = CGFloat(min(max(percent, 0), 100)) / 100
        HStack(spacing: width * 0.05) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: height * 0.3, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.45), lineWidth: 1)
                RoundedRectangle(cornerRadius: height * 0.18, style: .continuous)
                    .fill(fill)
                    .padding(2)
                    .frame(width: max(height * 0.3, width * fraction))
                if isCharging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: height * 0.72, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.35), radius: 1)
                        .frame(width: width)
                }
            }
            .frame(width: width, height: height)
            Capsule()
                .fill(Color.primary.opacity(0.45))
                .frame(width: width * 0.07, height: height * 0.4)
        }
        .accessibilityHidden(true)
    }

    private var fill: Color {
        if isCharging { return .green }
        return percent <= 20 ? .red : .primary
    }
}

/// Battery pill for a device that reports its charge: a meter and the percentage.
struct BatteryBadge: View {
    var percent: Int
    var isCharging: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            BatteryMeter(percent: percent, isCharging: isCharging, width: 20)
            Text("\(percent)%")
        }
        .font(.caption2.monospacedDigit().weight(.semibold))
        .foregroundStyle(isLow ? .red : .secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .heartSyncGlassCapsule(tint: isLow ? .red : .secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(BatteryBadge.spoken(percent: percent, isCharging: isCharging))
    }

    private var isLow: Bool { percent <= 15 && !isCharging }

    static func spoken(percent: Int, isCharging: Bool) -> String {
        if isCharging { return "Battery \(percent) percent, charging" }
        return percent <= 15 ? "Battery low, \(percent) percent" : "Battery \(percent) percent"
    }
}

/// Signal-strength bars for a scan result.
struct SignalBars: View {
    var bars: Int

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...3, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1)
                    .fill(index <= bars ? HeartSyncTheme.accent : Color.secondary.opacity(0.25))
                    .frame(width: 3, height: CGFloat(index) * 4 + 3)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Signal strength \(bars) of 3")
    }
}

/// Says how old a history result is while newer readings wait for the next refresh.
///
/// History screens coalesce reloads caused only by new data (`LiveReloadPolicy`), so during
/// live ingest a chart can trail the newest reading by some seconds. Stating that keeps the
/// screen from implying it shows everything stored right now.
struct SnapshotLagNote: View {
    var resolvedAt: Date

    var body: some View {
        Label {
            Text("Updated \(resolvedAt, style: .relative) ago. Newer readings appear at the next refresh.")
        } icon: {
            Image(systemName: "clock.arrow.circlepath")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("history.lag")
    }
}

/// A history query failed after startup succeeded.
///
/// This is deliberately not an empty state. An empty state says "there is nothing here",
/// which is a claim about the user's data; a failed read knows nothing about the data and
/// must not imply it is gone. Retrying re-runs the query only — nothing here deletes,
/// resets, or reimports, because a read error is not evidence of corruption.
struct HistoryUnavailableView: View {
    var error: HealthStoreQueryError
    var retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text("History temporarily unavailable")
                    .font(.subheadline.weight(.semibold))
            } icon: {
                Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                    .foregroundStyle(.orange)
            }
            Text(error.errorDescription ?? "The measurement database could not be read.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Your stored measurements have not been changed.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Try again", action: retry)
                .heartSyncButtonStyle()
                .accessibilityIdentifier("history.retry")
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }
}

/// Places children left to right and wraps to a new line when the next one does not fit.
///
/// For short chips whose count varies (a device's metrics). Each child keeps its ideal
/// size; a child wider than the whole row is given the row's width.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width.map { min($0, width) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for item in row.items {
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y + (row.height - item.size.height) / 2),
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width available: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            var size = subviews[index].sizeThatFits(.unspecified)
            size.width = min(size.width, available)
            let needed = current.items.isEmpty ? size.width : current.width + spacing + size.width
            if needed > available, !current.items.isEmpty {
                rows.append(current)
                current = Row()
            }
            current.width = current.items.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.items.append((index, size))
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}
