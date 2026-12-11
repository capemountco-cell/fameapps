import FadeCore
import SwiftUI

struct SummaryView: View {
    @ObservedObject var session: LiveSession
    let onDone: () -> Void
    @State private var cutter: Int?
    @State private var clientRating: Int?
    @State private var notes = ""

    var body: some View {
        ZStack(alignment: .bottom) {
            ScreenBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow(text: "\(session.record.templateName) · \(session.record.clientName)")
                        TwoToneTitle(bright: session.record.status == .abandoned ? "Session\n" : "Cut\n",
                                     dim: session.record.status == .abandoned ? "saved." : "complete.")
                        Text("\(formatDuration(session.snapshot.elapsedSeconds)) active · \(session.record.cueCount) cues · \(session.record.motionAlertCount) hold-still alerts")
                            .font(FadeFont.body).foregroundStyle(Theme.textSecondary)
                    }
                    SessionCoverageCard(record: session.record)

                    RatingPicker(title: "Your rating (cutter)", value: $cutter)
                    RatingPicker(title: "Client's rating", value: $clientRating)
                    FadeTextField(title: "Notes", text: $notes, axis: .vertical)
                        .lineLimit(3...8)
                    Color.clear.frame(height: 100)
                }
                .padding(.horizontal, Theme.gutter)
                .padding(.top, 12)
                .frame(maxWidth: 700)
                .frame(maxWidth: .infinity)
            }
            Button("Save session") {
                session.saveFeedback(SessionFeedback(cutterRating: cutter, clientRating: clientRating, notes: notes))
                onDone()
            }
            .buttonStyle(.fadePrimary)
            .padding(.horizontal, Theme.gutter)
            .padding(.bottom, 10)
            .padding(.top, 14)
            .frame(maxWidth: 700)
            .background(LinearGradient(colors: [Theme.background.opacity(0), Theme.background], startPoint: .top, endPoint: .center).ignoresSafeArea())
            .accessibilityIdentifier("save-session")
        }
    }
}

struct SessionCoverageCard: View {
    let record: SessionRecord

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HeadMapView(coverage: record.coverage)
                    .frame(maxWidth: 320)
                    .frame(maxWidth: .infinity)
                ZoneLegend()
                ForEach(HeadZone.allCases) { z in
                    let c = record.coverage[z.rawValue] ?? ZoneCoverage()
                    HStack {
                        Text(z.title).font(.system(size: 17, weight: .semibold))
                        Spacer()
                        Text("\(Int(c.fraction * 100))%").font(.system(size: 17, weight: .semibold)).monospacedDigit()
                        Text(c.state.rawValue.replacingOccurrences(of: "_", with: " "))
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(c.state == .done ? Color.black : .white)
                            .padding(.horizontal, 10).frame(minHeight: 28)
                            .background(c.state == .notStarted ? Color.white.opacity(0.08) : Theme.zoneColor(c.state), in: Capsule())
                    }
                    .frame(minHeight: 36)
                }
                if !record.steps.isEmpty {
                    Divider().overlay(Theme.stroke)
                    Eyebrow(text: "Step times")
                    ForEach(Array(record.steps.enumerated()), id: \.offset) { i, s in
                        HStack {
                            Text("\(i + 1). \(s.stepID.replacingOccurrences(of: "_", with: " "))").font(.system(size: 16))
                            Spacer()
                            Text(s.outcome.rawValue).font(.system(size: 14)).foregroundStyle(Theme.textSecondary)
                            Text(formatDuration(s.seconds)).font(.system(size: 16, weight: .semibold)).monospacedDigit()
                        }
                    }
                }
            }
        }
    }
}

struct RatingPicker: View {
    let title: String
    @Binding var value: Int?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow(text: title)
            HStack(spacing: 8) {
                ForEach(1...5, id: \.self) { n in
                    Button { value = (value == n ? nil : n) } label: {
                        VStack(spacing: 2) {
                            Image(systemName: (value ?? 0) >= n ? "star.fill" : "star")
                                .font(.system(size: 26, weight: .semibold))
                            Text("\(n)").font(.system(size: 14, weight: .bold))
                        }
                        .foregroundStyle((value ?? 0) >= n ? Theme.accent : Theme.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 64)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke((value ?? 0) >= n ? Theme.accent : Theme.stroke))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(title) \(n) of 5")
                }
            }
        }
    }
}

// MARK: - History + CSV export

struct HistoryView: View {
    @EnvironmentObject var app: AppModel
    @State private var csvURL: URL?
    @State private var error: String?
    @State private var selected: SessionRecord?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack { Wordmark(); Spacer(); SyncPill() }
                VStack(alignment: .leading, spacing: 10) {
                    Eyebrow(text: "\(app.sessions.count) sessions")
                    TwoToneTitle(bright: "Session\n", dim: "log.")
                }
                .padding(.top, 10)

                if let csvURL {
                    ShareLink(item: csvURL, preview: SharePreview("FADE sessions CSV", image: Image(systemName: "tablecells"))) {
                        Label("Share CSV of all sessions", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.fadePrimary)
                    .accessibilityIdentifier("share-csv")
                }
                if let error { Text(error).foregroundStyle(Theme.danger).font(FadeFont.caption) }
                if app.pendingUploads > 0 {
                    Button { Task { await app.sync() } } label: { Label("Upload \(app.pendingUploads) pending now", systemImage: "icloud.and.arrow.up") }
                        .buttonStyle(FadeButtonStyle(kind: .glass, height: 54))
                }

                if app.sessions.isEmpty {
                    Card {
                        Text("No sessions yet. Every cut you run is saved here and synced to your account.")
                            .font(FadeFont.body).foregroundStyle(Theme.textSecondary)
                    }
                }
                ForEach(app.sessions) { s in
                    Button { selected = s } label: { SessionListRow(session: s) }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.bottom, 30)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .refreshable { await app.refreshFromServer() }
        .fadeScreen()
        .toolbar(.hidden, for: .navigationBar)
        .task(id: app.sessions.count) { makeCSV() }
        .onChange(of: app.sessions) { _, _ in makeCSV() }
        .sheet(item: $selected) { s in SessionDetailView(session: s) }
    }

    private func makeCSV() {
        do { csvURL = try app.exportCSV(); error = nil }
        catch { self.error = "Couldn't build CSV: \(error.localizedDescription)" }
    }
}

struct SessionListRow: View {
    let session: SessionRecord
    var body: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(session.clientName.isEmpty ? "Walk-in" : session.clientName).font(.system(size: 19, weight: .semibold))
                    Spacer()
                    Text(session.startedAt.formatted(date: .abbreviated, time: .shortened)).font(FadeFont.caption).foregroundStyle(Theme.textSecondary)
                }
                HStack(spacing: 8) {
                    Tag(text: session.templateName)
                    Tag(text: formatDuration(session.durationSeconds))
                    Tag(text: session.status.rawValue.replacingOccurrences(of: "_", with: " "))
                    if let r = session.feedback?.cutterRating { Tag(text: "★\(r)") }
                    if let r = session.feedback?.clientRating { Tag(text: "client ★\(r)") }
                }
            }
        }
    }
}

struct SessionDetailView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var session: SessionRecord
    @State private var cutter: Int?
    @State private var clientRating: Int?
    @State private var notes = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(session.templateName).font(FadeFont.title)
                    Text("\(session.clientName) · \(session.startedAt.formatted(date: .abbreviated, time: .shortened)) · \(formatDuration(session.durationSeconds))")
                        .font(FadeFont.body).foregroundStyle(Theme.textSecondary)
                    SessionCoverageCard(record: session)
                    Card {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Cues \(session.cueCount) · hold still \(session.motionAlertCount) · slow down \(session.speedAlertCount) · ear \(session.earAlertCount) · issues \(session.issueCount)")
                            Text("Tracking: \(session.trackingMode) · \(session.deviceModel) · \(session.appVersion)")
                        }
                        .font(FadeFont.caption).foregroundStyle(Theme.textSecondary)
                    }
                    RatingPicker(title: "Your rating (cutter)", value: $cutter)
                    RatingPicker(title: "Client's rating", value: $clientRating)
                    FadeTextField(title: "Notes", text: $notes, axis: .vertical).lineLimit(3...8)
                    Button("Save changes") {
                        session.feedback = SessionFeedback(cutterRating: cutter, clientRating: clientRating, notes: notes)
                        app.saveSession(session)
                        dismiss()
                    }
                    .buttonStyle(.fadePrimary)
                }
                .padding(Theme.gutter)
            }
            .background(Theme.background.ignoresSafeArea())
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.frame(minWidth: 44, minHeight: 44) } }
        }
        .onAppear {
            cutter = session.feedback?.cutterRating
            clientRating = session.feedback?.clientRating
            notes = session.feedback?.notes ?? ""
        }
    }
}
