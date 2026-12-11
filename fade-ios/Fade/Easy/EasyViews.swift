import FadeCore
import PhotosUI
import SwiftUI
import UIKit

enum EasyRoute: Hashable {
    case person(UUID)
    case lesson(UUID, String)
}

/// The default (non-barber) experience.
struct EasyRootView: View {
    @EnvironmentObject var app: AppModel
    @State private var path: [EasyRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            EasyHomeView(path: $path)
                .navigationDestination(for: EasyRoute.self) { route in
                    switch route {
                    case .person(let id):
                        if let p = app.clients.first(where: { $0.id == id }) {
                            PersonView(person: p, path: $path)
                        }
                    case .lesson(let id, let styleID):
                        if let p = app.clients.first(where: { $0.id == id }), let s = app.easyGuide.style(styleID) {
                            LessonView(person: p, style: s)
                        }
                    }
                }
        }
    }
}

// MARK: - Home

struct EasyHomeView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var studio: VideoStudio
    @Binding var path: [EasyRoute]
    @State private var adding = false
    @State private var settings = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Wordmark()
                    Spacer()
                    Button { settings = true } label: {
                        Image(systemName: "gearshape.fill").font(.system(size: 20, weight: .semibold))
                            .frame(width: 48, height: 48)
                            .background(Color.white.opacity(0.08), in: Circle())
                    }
                    .foregroundStyle(.white)
                    .accessibilityLabel("Settings")
                }
                VStack(alignment: .leading, spacing: 10) {
                    Eyebrow(text: "Haircuts at home")
                    TwoToneTitle(bright: "Cut hair at home.\n", dim: "One easy step at a time.")
                    Text("No barber skills needed. Clippers, a guard, and a friendly voice in your ear.")
                        .font(FadeFont.body).foregroundStyle(Theme.textSecondary)
                }
                .padding(.top, 8)

                if app.clients.isEmpty {
                    howItWorks
                } else {
                    Eyebrow(text: "Who's getting a haircut?").padding(.top, 6)
                    ForEach(app.clients) { p in
                        Button { path.append(.person(p.id)) } label: { PersonCard(person: p) }
                            .buttonStyle(.plain)
                    }
                }
                Button { adding = true } label: { Label(app.clients.isEmpty ? "Add who you're cutting" : "Add someone", systemImage: "plus") }
                    .buttonStyle(app.clients.isEmpty ? FadeButtonStyle(kind: .primary) : FadeButtonStyle(kind: .glass))
                    .padding(.top, 4)
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.bottom, 30)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .fadeScreen()
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $adding) {
            AddPersonSheet { p in
                adding = false
                path.append(.person(p.id))
            }
        }
        .sheet(isPresented: $settings) { NavigationStack { EasySettingsView() } }
    }

    private var howItWorks: some View {
        VStack(spacing: 12) {
            HowRow(n: "1", title: "Snap 3–5 photos", text: "Their head from above and behind, and your clippers in your hand.")
            HowRow(n: "2", title: "Watch your own how-to", text: "We make short videos of your clippers on their head, seen from where you'll stand.")
            HowRow(n: "3", title: "Cut with a live guide", text: "Prop the phone up. A friendly voice walks you through it and warns you before a slip.")
        }
    }
}

struct HowRow: View {
    let n: String
    let title: String
    let text: String
    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 14) {
                Text(n).font(FadeFont.poppins(20, .bold)).foregroundStyle(.black)
                    .frame(width: 40, height: 40).background(Theme.accent, in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(FadeFont.bodyStrong).foregroundStyle(.white)
                    Text(text).font(FadeFont.caption).foregroundStyle(Theme.textSecondary)
                }
            }
        }
    }
}

struct PersonCard: View {
    @EnvironmentObject var studio: VideoStudio
    let person: ClientProfile
    var body: some View {
        let _ = studio.revision
        Card(padding: 14) {
            HStack(spacing: 14) {
                Avatar(image: studio.photo(person.id, .back) ?? studio.photo(person.id, .top), name: person.name, size: 60)
                VStack(alignment: .leading, spacing: 4) {
                    Text(person.name).font(FadeFont.poppins(20, .semibold)).foregroundStyle(.white)
                    Text(studio.photosReady(person.id) ? "Photos ready · pick a haircut" : "Add photos to make their videos")
                        .font(FadeFont.caption).foregroundStyle(studio.photosReady(person.id) ? Theme.textSecondary : Theme.warning)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(Theme.textTertiary)
            }
        }
        .contentShape(Rectangle())
    }
}

struct Avatar: View {
    let image: UIImage?
    let name: String
    var size: CGFloat = 56
    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Text(String(name.prefix(1)).uppercased())
                    .font(FadeFont.poppins(size * 0.42, .bold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.accentSoft)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(Theme.stroke, lineWidth: 1))
    }
}

// MARK: - Add someone

struct AddPersonSheet: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var studio: VideoStudio
    @Environment(\.dismiss) private var dismiss
    let onCreated: (ClientProfile) -> Void

    @State private var name = ""
    @State private var adult = false
    @State private var hair = "Straight"

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    TwoToneTitle(bright: "Who are\n", dim: "you cutting?", size: 34)
                    FadeTextField(title: "Their first name", text: $name, contentType: .givenName)
                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow(text: "They are")
                        HStack(spacing: 10) {
                            Chip(title: "A kid", selected: !adult) { adult = false }
                            Chip(title: "A grown-up", selected: adult) { adult = true }
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow(text: "Their hair")
                        FlowLayout(spacing: 10) {
                            ForEach(ClientProfile.hairTypes, id: \.self) { t in
                                Chip(title: t, selected: hair == t) { hair = t }
                            }
                        }
                    }
                }
                .padding(Theme.gutter)
            }
            .safeAreaInset(edge: .bottom) {
                Button("Next: photos") { create() }
                    .buttonStyle(.fadePrimary)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    .padding(Theme.gutter)
            }
            .fadeScreen()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.large])
    }

    private func create() {
        let now = Date()
        let p = ClientProfile(id: UUID(), name: name.trimmingCharacters(in: .whitespaces), hairType: hair,
                              notes: "", createdAt: now, updatedAt: now)
        app.saveClient(p)
        studio.setSubject(p.id, adult: adult)
        onCreated(p)
    }
}

// MARK: - Photos

/// Guided capture of the 3–5 likeness photos.
struct PhotoSetupView: View {
    @EnvironmentObject var studio: VideoStudio
    let person: ClientProfile
    var onDone: (() -> Void)?

    @State private var capturing: PhotoSlot?
    @State private var libraryFor: PhotoSlot?
    @State private var libraryItem: PhotosPickerItem?
    @State private var consent = false

    var body: some View {
        let _ = studio.revision
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                TwoToneTitle(bright: "\(person.name)'s\n", dim: "photos.", size: 34)
                Text("3 photos are enough, 5 is best. Top and back of the head work better than faces. These are only used to make your private videos.")
                    .font(FadeFont.body).foregroundStyle(Theme.textSecondary)
                ForEach(PhotoSlot.allCases) { slot in
                    PhotoSlotRow(slot: slot, image: studio.photo(person.id, slot),
                                 onCamera: { capturing = slot },
                                 onLibrary: { libraryFor = slot },
                                 onRemove: { studio.removePhoto(person.id, slot) })
                }
                Toggle(isOn: $consent) {
                    Text("I'm \(person.name)'s parent or guardian (or they agreed), and I'm OK with these photos being sent to our AI video service to make private videos. I can delete them any time.")
                        .font(FadeFont.caption).foregroundStyle(Theme.textSecondary)
                }
                .tint(Theme.accent)
                .padding(.top, 4)
            }
            .padding(Theme.gutter)
        }
        .safeAreaInset(edge: .bottom) {
            Button(studio.photosReady(person.id) ? "Done" : "Need top, back and clippers") {
                studio.setConsent(person.id, true)
                onDone?()
            }
            .buttonStyle(.fadePrimary)
            .disabled(!studio.photosReady(person.id) || !consent)
            .padding(Theme.gutter)
            .background(Theme.background.opacity(0.9))
        }
        .fadeScreen()
        .navigationTitle("Photos")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { consent = studio.meta(person.id).consentAt != nil }
        .fullScreenCover(item: $capturing) { slot in
            CameraPicker { img in
                if let img { studio.savePhoto(person.id, slot, img) }
                capturing = nil
            }
            .ignoresSafeArea()
        }
        .photosPicker(isPresented: Binding(get: { libraryFor != nil }, set: { if !$0 { libraryFor = nil } }),
                      selection: $libraryItem, matching: .images)
        .onChange(of: libraryItem) { _, item in
            guard let item, let slot = libraryFor else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) {
                    studio.savePhoto(person.id, slot, img)
                }
                libraryItem = nil
                libraryFor = nil
            }
        }
    }
}

struct PhotoSlotRow: View {
    let slot: PhotoSlot
    let image: UIImage?
    let onCamera: () -> Void
    let onLibrary: () -> Void
    let onRemove: () -> Void

    var body: some View {
        Card(padding: 14) {
            HStack(alignment: .top, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surfaceRaised)
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        Image(systemName: slot.symbol).font(.system(size: 28)).foregroundStyle(Theme.accent)
                    }
                }
                .frame(width: 84, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(slot.title).font(FadeFont.bodyStrong).foregroundStyle(.white)
                        if !slot.required { Text("optional").font(FadeFont.caption).foregroundStyle(Theme.textTertiary) }
                        Spacer()
                        if image != nil { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success) }
                    }
                    Text(slot.instruction).font(FadeFont.caption).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button(image == nil ? "Take photo" : "Retake", action: onCamera)
                            .buttonStyle(FadeButtonStyle(kind: .light, height: 44))
                        Menu {
                            Button("Choose from library", systemImage: "photo", action: onLibrary)
                            if image != nil { Button("Remove", systemImage: "trash", role: .destructive, action: onRemove) }
                        } label: {
                            Image(systemName: "ellipsis").font(.system(size: 18, weight: .bold))
                                .frame(width: 48, height: 44)
                                .background(Color.white.opacity(0.08), in: Capsule())
                        }
                        .foregroundStyle(.white)
                        .accessibilityLabel("More photo options")
                    }
                }
            }
        }
    }
}

/// System camera (falls back to the photo library on the simulator).
struct CameraPicker: UIViewControllerRepresentable {
    let onFinish: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let c = UIImagePickerController()
        c.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        if c.sourceType == .camera { c.cameraDevice = .rear }
        c.delegate = context.coordinator
        return c
    }

    func updateUIViewController(_ c: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onFinish) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onFinish: (UIImage?) -> Void
        init(_ f: @escaping (UIImage?) -> Void) { onFinish = f }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onFinish(info[.originalImage] as? UIImage)
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onFinish(nil) }
    }
}

// MARK: - Person

struct PersonView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var studio: VideoStudio
    let person: ClientProfile
    @Binding var path: [EasyRoute]
    @State private var photos = false
    @State private var confirmDelete = false

    var body: some View {
        let _ = studio.revision
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    Avatar(image: studio.photo(person.id, .back) ?? studio.photo(person.id, .top), name: person.name, size: 72)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(person.name).font(FadeFont.poppins(30, .bold)).foregroundStyle(.white)
                        Text(person.hairType + " hair").font(FadeFont.caption).foregroundStyle(Theme.textSecondary)
                    }
                }
                photoStrip
                Eyebrow(text: "Pick a haircut").padding(.top, 6)
                ForEach(app.easyGuide.styles) { s in
                    Button { path.append(.lesson(person.id, s.id)) } label: {
                        EasyStyleCard(style: s, ready: studio.readyCount(person.id, s), requested: studio.hasRequested(person.id, s.id))
                    }
                    .buttonStyle(.plain)
                }
                Button("Delete \(person.name) and their photos", role: .destructive) { confirmDelete = true }
                    .font(FadeFont.caption)
                    .foregroundStyle(Theme.danger)
                    .frame(minHeight: 48)
                    .padding(.top, 10)
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.bottom, 30)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .fadeScreen()
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $photos) {
            NavigationStack { PhotoSetupView(person: person, onDone: { photos = false }) }
        }
        .onAppear { if !studio.photosReady(person.id) { photos = true } }
        .confirmationDialog("Delete \(person.name)? Their photos and videos are removed from this phone and our servers.",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task {
                    await studio.deleteAll(person.id)
                    app.deleteClient(person)
                    path.removeAll()
                }
            }
        }
    }

    private var photoStrip: some View {
        Button { photos = true } label: {
            Card(padding: 12) {
                HStack(spacing: 8) {
                    ForEach(PhotoSlot.allCases) { slot in
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surfaceRaised)
                            if let img = studio.photo(person.id, slot) {
                                Image(uiImage: img).resizable().scaledToFill()
                            } else {
                                Image(systemName: slot.symbol).foregroundStyle(slot.required ? Theme.accent : Theme.textTertiary)
                            }
                        }
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    Spacer(minLength: 4)
                    Text(studio.photosReady(person.id) ? "Edit" : "Add photos")
                        .font(FadeFont.bodyStrong)
                        .foregroundStyle(studio.photosReady(person.id) ? .white : Theme.accent)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

struct EasyStyleCard: View {
    let style: EasyStyle
    let ready: Int
    let requested: Bool

    var body: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    Image(systemName: style.symbol).font(.system(size: 24, weight: .semibold)).foregroundStyle(Theme.accent)
                        .frame(width: 44, height: 44).background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(style.name).font(FadeFont.poppins(20, .semibold)).foregroundStyle(.white)
                        Text(style.tagline).font(FadeFont.caption).foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                }
                HStack(spacing: 8) {
                    Tag(text: style.difficulty)
                    Tag(text: "\(style.minutes) min")
                    Tag(text: style.guards.map { "#\($0)" }.joined(separator: " "))
                    Spacer()
                    if requested {
                        Text(ready == style.steps.count ? "Videos ready" : "\(ready)/\(style.steps.count) videos")
                            .font(FadeFont.caption).foregroundStyle(ready == style.steps.count ? Theme.success : Theme.warning)
                    }
                }
            }
        }
    }
}

// MARK: - Settings

struct EasySettingsView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var cues: CueLibrary
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                TwoToneTitle(bright: "Settings\n", dim: "& privacy.", size: 34)

                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Live guide", systemImage: "waveform").font(FadeFont.headline)
                        SettingToggle(title: "Talking guide", detail: "A friendly voice you can talk to, hands-free.", isOn: $app.settings.easyLiveGuide)
                        SettingToggle(title: "Guide watches the camera", detail: "Looks at one frame every few seconds to warn you early. Frames are never saved.", isOn: $app.settings.easyWatchCamera)
                        SettingToggle(title: "Quick spoken warnings", detail: "“Hold still”, “careful near the ear”, “nice and slow”.", isOn: $app.settings.easySpokenWarnings)
                        SliderRow(title: "Warning volume", value: $app.settings.cueVolume, range: 0.2...1, format: { "\(Int($0 * 100))%" })
                        Text(cues.status).font(FadeFont.caption).foregroundStyle(Theme.textTertiary)
                    }
                }

                Card {
                    SettingToggle(title: "Pro mode", detail: "For barbers: headband markers, clipper tag, zone coverage and session logs.", isOn: $app.settings.proMode)
                }

                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Privacy", systemImage: "lock.fill").font(FadeFont.headline)
                        Text("Your photos are stored privately and only used to make your videos. The camera feed during a haircut is never recorded; the guide sees single frames that aren't saved. Delete someone to remove their photos and videos everywhere.")
                            .font(FadeFont.caption).foregroundStyle(Theme.textSecondary)
                    }
                }
                Text("FADE \(AppConfig.appVersion)").font(FadeFont.caption).foregroundStyle(Theme.textTertiary)
                    .frame(maxWidth: .infinity)
            }
            .padding(Theme.gutter)
        }
        .fadeScreen()
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }
}

struct SettingToggle: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool
    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 17, weight: .semibold))
                Text(detail).font(FadeFont.caption).foregroundStyle(Theme.textSecondary)
            }
        }
        .tint(Theme.accent)
        .frame(minHeight: 48)
    }
}
