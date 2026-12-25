import Charts
import Combine
import SwiftUI

/// The live side-by-side view: every metric, every device that reports it, grouped by metric.
///
/// This is the app's primary screen. The agreement badge on each card is the secondary
/// read \u{2014} it annotates the same numbers rather than living on a separate screen \u{2014} and it
/// is built with the same epoch-aligned windowing the Compare tab uses, so the two screens
/// cannot contradict each other about the same devices at the same moment.
struct DashboardView: View {
    @Environment(AppModel.self) private var model
    var openSetup: () -> Void = {}
    var openHistory: () -> Void = {}
    @State private var now = Date.now
    @State private var visibleMetric: MetricKind?
    /// Resolved off the render path. It used to be rebuilt inside `body`, and `body` re-ran
    /// on every Bluetooth reading, so one 1 Hz strap re-read the store once a second on the
    /// main actor from inside a view update.
    @State private var snapshot: DashboardSnapshot?
    @State private var lastLoadedAt: Date?
    @State private var lastRetryToken = 0
    /// Bumped by the retry button so the load key changes and the query runs again.
    @State private var retryToken = 0
    /// The on-device summary above the cards: when to ask for it, and what it chose.
    @State private var brief = NowBriefController()

    /// Clock for the freshness cutoff, not for the timestamps.
    ///
    /// `Text(_:format: .relative)` re-renders itself, so the old 1 Hz tick was not what
    /// kept "3 minutes ago" honest. What genuinely needs a clock is the 15-minute
    /// staleness cutoff and the roll-over into a new comparison bucket: without a tick, a
    /// device that stops reporting keeps its row until some other observed change
    /// invalidates the view. Thirty seconds bounds both errors well inside the shortest
    /// comparison window (60 s) at a thirtieth of the previous cost.
    private let tick = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    /// What a reload depends on: new data, the freshness clock, and an explicit retry.
    private struct LoadKey: Hashable {
        var generation: Int
        var tick: Date
        var retryToken: Int
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.store.sources.isEmpty {
                    ContentUnavailableView {
                        Label("No devices yet", systemImage: "sensor.tag.radiowaves.forward")
                    } description: {
                        Text("Start with Apple Health for your Watch, or add a Bluetooth sensor. Oura setup is optional.")
                    } actions: {
                        Button("Set up Apple Health or Bluetooth", action: openSetup)
                            .accessibilityIdentifier("now.setup")
                    }
                } else if let snapshot {
                    if let failure = snapshot.queryFailure, snapshot.metrics.isEmpty {
                        // A failed read is not "waiting for data": that would be a claim
                        // about the user's devices this screen cannot support.
                        List {
                            HistoryUnavailableView(error: failure) { retryToken &+= 1 }
                                .accessibilityIdentifier("now.unavailable")
                        }
                    } else if snapshot.metrics.isEmpty {
                        ContentUnavailableView {
                            Label(emptyTitle, systemImage: "hourglass")
                        } description: {
                            Text(emptyMessage)
                        } actions: {
                            Button("Manage sources", action: openSetup)
                            Button("View history", action: openHistory)
                            if model.store.enabledSources.isEmpty {
                                Button("Resume sources") {
                                    for source in model.store.sources { _ = model.store.setEnabled(true, forSource: source.id) }
                                    model.bluetooth.reconnectKnownDevices()
                                    Task { await model.refresh() }
                                }
                            } else if model.store.enabledSources.contains(where: { $0.transport == .bluetooth }) {
                                Button("Reconnect sensors") { model.bluetooth.reconnectKnownDevices() }
                            }
                        }
                    } else {
                        let facts = NowBriefFacts.build(metrics: snapshot.metrics, stressBand: stressBand, now: now)
                        let unavailability = NowBriefGenerator.unavailability
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                NowBriefSection(controller: brief, facts: facts, now: now, unavailability: unavailability)
                                if let issue = model.derivedHistoryIssue {
                                    Label(issue, systemImage: "exclamationmark.triangle")
                                        .font(.caption).foregroundStyle(.orange)
                                    Button("Retry estimates") { Task { await model.recomputeDerivedMetrics() } }
                                }
                                sourcesHeader
                                DashboardGrid {
                                    ForEach(snapshot.metrics) { summary in
                                        MetricCard(
                                            summary: summary,
                                            isBluetoothStreaming: summary.rows.contains {
                                                streamingSourceIDs.contains($0.source.id)
                                            },
                                            stressDrivers: summary.kind == .stress ? stressDrivers : nil
                                        )
                                    }
                                }
                                .scrollTargetLayout()
                            }
                            .padding(.horizontal)
                            .padding(.bottom, 24)
                        }
                        .scrollPosition(id: $visibleMetric)
                        // Keyed by what the brief would say, not by every reading.
                        .task(id: brief.request(facts: facts, unavailability: unavailability, now: now)) {
                            await brief.refresh(facts, unavailability: unavailability)
                        }
                    }
                } else {
                    ProgressView()
                        .accessibilityIdentifier("now.loading")
                }
            }
            // One read per reload, at most once a second while readings stream in. Every
            // card is built from the same snapshot, so they all describe the same instant.
            .task(id: LoadKey(generation: model.store.changeToken, tick: now, retryToken: retryToken)) {
                let retried = retryToken != lastRetryToken
                let wait = LiveReloadPolicy.delay(
                    dataOnly: !retried,
                    elapsed: lastLoadedAt.map { Date.now.timeIntervalSince($0) },
                    minimumInterval: LiveReloadPolicy.liveScreenInterval
                )
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                let history = model.store.history
                let cache = snapshot?.sparklineCache ?? [:]
                let resolved = await HealthHistory.offMain {
                    DashboardSnapshot(history: history, now: .now, sparklineCache: cache)
                }
                guard !Task.isCancelled else { return }
                snapshot = resolved
                lastLoadedAt = .now
                lastRetryToken = retryToken
            }
            .background { HeartSyncAmbientBackground() }
            .navigationTitle("Now")
            // The large title shares the toolbar's row with Refresh instead of taking a
            // second band of its own above the content.
            .toolbarTitleDisplayMode(.inlineLarge)
            .heartSyncChrome()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if model.healthKit.isSyncing || model.oura.isSyncing {
                        ProgressView()
                    } else {
                        Button {
                            Task {
                                await model.refresh()
                                brief.requestRefresh()
                            }
                        } label: {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    }
                }
            }
            .refreshable {
                await model.refresh()
                // A pull asks for a new brief too, from the refreshed readings and without
                // waiting out the throttle.
                brief.requestRefresh()
            }
            .onReceive(tick) { now = $0 }
        }
    }

    private var emptyTitle: String {
        model.store.enabledSources.isEmpty ? "Sources are paused" : "No recent readings"
    }

    private var emptyMessage: String {
        if model.store.enabledSources.isEmpty { return "Resume collection when you are ready. Your saved history is still available." }
        let sensors = model.store.enabledSources.filter { $0.transport == .bluetooth }
        if sensors.contains(where: { !model.bluetooth.connectionState(forSource: $0.id).isActive }) {
            return "A Bluetooth sensor is disconnected. Bring it nearby and reconnect, or open your saved history."
        }
        if (model.store.readingCountOutcome.value ?? 0) > 0 { return "Your recent cards are empty. Open Compare to browse older history, or manage your sources." }
        return "Waiting for the first reading. Check source status and import progress in Devices."
    }

    private var stressBand: StressModel.Band? {
        guard case .success(let assessment) = model.stress else { return nil }
        return assessment.band
    }

    /// What moved the current stress level most, when the latest assessment scored.
    private var stressDrivers: String? {
        guard case .success(let assessment) = model.stress else { return nil }
        return assessment.driverSummary
    }

    /// Bluetooth sources whose connection is currently streaming.
    private var streamingSourceIDs: Set<String> {
        Set(model.store.enabledSources.compactMap { source in
            guard source.transport == .bluetooth,
                  case .streaming = model.bluetooth.connectionState(forSource: source.id)
            else { return nil }
            return source.id
        })
    }

    /// Enabled sources with an active connection or authorization, each with what it may
    /// honestly claim. Only a streaming Bluetooth source is Live.
    private var sourceChips: [(source: DataSource, status: SourceChipStatus)] {
        let streaming = streamingSourceIDs
        return model.store.enabledSources.compactMap { source in
            let lastSyncedAt: Date?
            switch source.transport {
            case .bluetooth:
                guard model.bluetooth.connectionState(forSource: source.id).isActive else { return nil }
                lastSyncedAt = nil
            case .healthKit:
                guard model.healthKit.availability == .authorized else { return nil }
                lastSyncedAt = model.healthKit.lastSyncedAt
            case .oura:
                guard model.oura.status.isConnected else { return nil }
                lastSyncedAt = model.oura.lastSyncedAt
            case .manual:
                return nil
            }
            let status = SourceChipStatus.resolve(
                transport: source.transport,
                isStreaming: streaming.contains(source.id),
                lastSyncedAt: lastSyncedAt
            )
            return (source, status)
        }
    }

    /// Hidden entirely when nothing qualifies: an empty row under a title says nothing.
    ///
    /// No separate "Sources" heading: the chips sit directly under the title, where they
    /// read as the screen's subtitle, and the vertical room goes to the cards.
    @ViewBuilder
    private var sourcesHeader: some View {
        let chips = sourceChips
        if !chips.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                GlassChipRow {
                    ForEach(chips, id: \.source.id) { chip in
                        SourceChip(source: chip.source, status: chip.status, now: now)
                    }
                }
                .padding(.vertical, 4)
            }
            // Chips scroll edge to edge; the first and last still line up with the cards.
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .padding(.horizontal, -16)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Sources")
            .accessibilityIdentifier("now.sources")
        }
    }
}

/// Keep the same children and scroll targets as the available width changes.
/// Only the location of a vertical fold needs observing. The layout gets its
/// width directly from the content proposal, after bar and safe-area insets.
struct DashboardGrid<Content: View>: View {
    var maximumColumns = 4
    var compactTiles = false
    @ViewBuilder var content: () -> Content

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @State private var division: ClosedRange<CGFloat>?

    var body: some View {
        DashboardLayout(
            minimumWidth: (compactTiles ? 150 : 296) * scale,
            maximumColumns: maximumColumns,
            spacing: compactTiles ? 12 : 16,
            alignRows: compactTiles,
            division: division
        ) {
            content()
        }
        .onGeometryChange(for: ClosedRange<CGFloat>?.self) { $0.verticalDivision } action: {
            division = $0
        }
    }
}

private extension GeometryProxy {
    var verticalDivision: ClosedRange<CGFloat>? {
        #if compiler(>=6.4.1)
        if #available(iOS 27.1, *) {
            // Region frames already include the system margins. Horizontal folds
            // move through the cards as the user scrolls vertically.
            for region in reservedRegions(kind: .division) {
                let frame = region.frame
                if frame.height > frame.width, frame.minX > 0, frame.maxX < size.width {
                    return frame.minX...frame.maxX
                }
            }
        }
        #endif
        return nil
    }
}

/// Variable-height cards fill the shortest column first. Small, comparable
/// values (scores and biomarkers) instead line up across each row.
private struct DashboardLayout: Layout {
    let minimumWidth: CGFloat
    let maximumColumns: Int
    let spacing: CGFloat
    let alignRows: Bool
    let division: ClosedRange<CGFloat>?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? minimumWidth
        return CGSize(width: width, height: arrange(width: width, subviews: subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrange(width: bounds.width, subviews: subviews)
        for (view, frame) in zip(subviews, frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [CGRect] {
        let columns = columns(in: width)
        var bottoms = Array(repeating: CGFloat.zero, count: columns.count)
        return subviews.enumerated().map { index, view in
            let column = alignRows
                ? index % columns.count
                : bottoms.indices.min { bottoms[$0] < bottoms[$1] } ?? 0
            if alignRows && column == 0 {
                bottoms = Array(repeating: bottoms.max() ?? 0, count: columns.count)
            }
            let span = columns[column]
            let height = view.sizeThatFits(ProposedViewSize(width: span.width, height: nil)).height
            let frame = CGRect(x: span.minX, y: bottoms[column], width: span.width, height: height)
            bottoms[column] = frame.maxY + spacing
            return frame
        }
    }

    private func columns(in width: CGFloat) -> [CGRect] {
        func count(in available: CGFloat, limit: Int) -> Int {
            max(1, min(limit, Int((available + spacing) / (minimumWidth + spacing))))
        }
        func spans(start: CGFloat, available: CGFloat, count: Int) -> [CGRect] {
            let step = (available + spacing) / CGFloat(count)
            return (0..<count).map { index in
                CGRect(x: start + CGFloat(index) * step, y: 0, width: step - spacing, height: 0)
            }
        }
        if let gap = division, gap.upperBound < width {
            // A vertical toolbar can leave different amounts of room on each side.
            let trailing = width - gap.upperBound
            let perSide = count(in: min(gap.lowerBound, trailing), limit: maximumColumns / 2)
            return spans(start: 0, available: gap.lowerBound, count: perSide)
                + spans(start: gap.upperBound, available: trailing, count: perSide)
        }
        return spans(start: 0, available: width, count: count(in: width, limit: maximumColumns))
    }
}
