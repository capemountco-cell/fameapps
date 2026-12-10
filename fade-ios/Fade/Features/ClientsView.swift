import FadeCore
import SwiftUI

struct ClientsHomeView: View {
    @EnvironmentObject var app: AppModel
    @State private var editing: ClientProfile?
    @State private var creating = false
    @State private var path: [Route] = []

    enum Route: Hashable {
        case templates(ClientProfile?)
        case setup(ClientProfile?, String)
    }

    var body: some View {
        NavigationStack(path: $path) { content }
    }

    private var content: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Wordmark()
                        Spacer()
                        SyncPill()
                    }
                    .padding(.top, 4)
                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow(text: "Step 1 of 3 · client")
                        TwoToneTitle(bright: "Who's in\n", dim: "the chair?")
                    }
                    .padding(.top, 18)

                    if app.clients.isEmpty {
                        Card {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("No clients yet").font(FadeFont.headline)
                                Text("Add the person you're cutting so every session is logged against them.")
                                    .font(FadeFont.body).foregroundStyle(Theme.textSecondary)
                            }
                        }
                    } else {
                        VStack(spacing: 10) {
                            ForEach(app.clients) { c in
                                ClientRow(client: c, lastCut: app.sessions.first { $0.clientID == c.id }?.startedAt,
                                          onOpen: { path.append(.templates(c)) },
                                          onEdit: { editing = c })
                            }
                        }
                    }
                    Color.clear.frame(height: 150)
                }
                .padding(.horizontal, Theme.gutter)
                .frame(maxWidth: 700)
                .frame(maxWidth: .infinity)
            }
            .refreshable { await app.refreshFromServer() }

            VStack(spacing: 10) {
                Button { creating = true } label: { Label("New client", systemImage: "plus") }
                    .buttonStyle(.fadePrimary)
                    .accessibilityIdentifier("new-client")
                Button { path.append(.templates(nil)) } label: { Text("Quick cut · walk-in") }
                    .buttonStyle(FadeButtonStyle(kind: .glass, height: 54))
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.bottom, 10)
            .padding(.top, 14)
            .frame(maxWidth: 700)
            .background(LinearGradient(colors: [Theme.background.opacity(0), Theme.background], startPoint: .top, endPoint: .center).ignoresSafeArea())
        }
        .fadeScreen()
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $creating) {
            ClientFormView(client: nil) { c in
                app.saveClient(c)
                creating = false
                path.append(.templates(c))
            }
        }
        .sheet(item: $editing) { c in
            ClientFormView(client: c) { app.saveClient($0); editing = nil }
        }
        .navigationDestination(for: Route.self) { r in
            switch r {
            case .templates(let c): TemplatePickerView(client: c, path: $path)
            case .setup(let c, let tid):
                if let t = app.templates.first(where: { $0.id == tid }) { SetupView(client: c, template: t) }
            }
        }
    }
}

struct SyncPill: View {
    @EnvironmentObject var app: AppModel
    var body: some View {
        if app.pendingUploads > 0 {
            StatusPill(text: "\(app.pendingUploads) to upload", color: Theme.warning)
        } else if app.syncError != nil {
            StatusPill(text: "Offline", color: Theme.warning)
        } else {
            StatusPill(text: "Synced", color: Theme.success)
        }
    }
}

struct ClientRow: View {
    let client: ClientProfile
    let lastCut: Date?
    let onOpen: () -> Void
    let onEdit: () -> Void

    var initials: String {
        client.name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onOpen) {
                HStack(spacing: 14) {
                    Text(initials.isEmpty ? "?" : initials)
                        .font(FadeFont.poppins(18, .semibold))
                        .foregroundStyle(.black)
                        .frame(width: 52, height: 52)
                        .background(Color.white, in: Circle())
                    VStack(alignment: .leading, spacing: 3) {
                        Text(client.name).font(.system(size: 20, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                        Text([client.hairType, lastCut.map { "last cut \($0.formatted(.relative(presentation: .named)))" }]
                            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(FadeFont.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.textTertiary)
                }
                .padding(.vertical, 12)
                .padding(.leading, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cut for \(client.name)")

            Button(action: onEdit) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 56, height: 76)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit \(client.name)")
        }
        .frame(minHeight: 76)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
    }
}

struct ClientFormView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    let client: ClientProfile?
    let onSave: (ClientProfile) -> Void

    @State private var name = ""
    @State private var hairType = "Straight"
    @State private var notes = ""
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    TwoToneTitle(bright: client == nil ? "New\n" : "Edit\n", dim: "client.", size: 34)
                    FadeTextField(title: "Name", text: $name, contentType: .name)
                        .textInputAutocapitalization(.words)
                        .accessibilityIdentifier("client-name")
                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow(text: "Hair type")
                        FlowLayout(spacing: 10) {
                            ForEach(ClientProfile.hairTypes, id: \.self) { t in
                                Chip(title: t, selected: hairType == t) { hairType = t }
                            }
                        }
                    }
                    FadeTextField(title: "Notes", text: $notes, axis: .vertical)
                        .lineLimit(3...8)
                    Button("Save client") { save() }
                        .buttonStyle(.fadePrimary)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("save-client")
                    if let client {
                        Button("Delete client") { confirmDelete = true }
                            .buttonStyle(FadeButtonStyle(kind: .glass, height: 54))
                            .foregroundStyle(Theme.danger)
                            .confirmationDialog("Delete \(client.name)? Past sessions stay in your log.", isPresented: $confirmDelete, titleVisibility: .visible) {
                                Button("Delete", role: .destructive) {
                                    app.deleteClient(client)
                                    dismiss()
                                }
                            }
                    }
                }
                .padding(Theme.gutter)
            }
            .background(Theme.background.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.frame(minWidth: 44, minHeight: 44)
                }
            }
        }
        .onAppear {
            if let client {
                name = client.name
                hairType = client.hairType.isEmpty ? "Straight" : client.hairType
                notes = client.notes
            }
        }
        .presentationDetents([.large])
    }

    private func save() {
        let now = Date()
        var c = client ?? ClientProfile(id: UUID(), name: "", hairType: hairType, notes: "", createdAt: now, updatedAt: now)
        c.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        c.hairType = hairType
        c.notes = notes
        onSave(c)
        dismiss()
    }
}

/// Wrapping row layout for chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > maxW { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, maxW), height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
    }
}
