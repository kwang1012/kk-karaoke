import SwiftUI
import UniformTypeIdentifiers

/// Who you are to the people in a room: a nickname and a picture (one of the bundled ones, or your own photo).
struct ProfileView: View {
  @Environment(RoomModel.self) private var room
  @Environment(AppModel.self) private var app
  @State private var nickname = ""
  @State private var avatar = ""
  @State private var choosing = false
  @State private var uploading = false
  @State private var problem: String?
  var onClose: () -> Void

  private var isPhoto: Bool { avatar.hasPrefix("http") }
  /// A photo is kept on the account, so it needs one (unless this server doesn't use accounts).
  private var canUpload: Bool { !app.auth.isEnabled || app.auth.accessToken != nil }
  private var changed: Bool {
    nickname.trimmingCharacters(in: .whitespacesAndNewlines) != room.name || avatar != room.avatar
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 22) {
      SheetHeading(title: "Profile", subtitle: "How you show up to friends in a room.", onClose: onClose)
      VStack(spacing: 12) {
        // The picture is the button: it opens the file chooser (or, signed out, the sign-in that a photo needs).
        Button {
          if canUpload {
            choosing = true
          } else {
            onClose()
            app.auth.openAccount()
          }
        } label: {
          UserAvatar(avatar: avatar, name: nickname.isEmpty ? "?" : nickname, size: 96)
            .overlay { if uploading { Circle().fill(.black.opacity(0.4)); ProgressView().controlSize(.small) } }
            .overlay(alignment: .bottomTrailing) {
              Image(systemName: "camera.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 28, height: 28).background(AppTheme.accent, in: Circle())
                .overlay { Circle().stroke(AppTheme.card, lineWidth: 3) }
            }
        }
        .buttonStyle(.plain).stableCursor(.link).disabled(uploading).help("Change photo")
        .accessibilityLabel("Change photo")
        if isPhoto {
          Button("Remove") { removePhoto() }.buttonStyle(.plain).stableCursor(.link).font(.callout)
            .foregroundStyle(.secondary).disabled(uploading)
        }
        if let problem {
          Text(problem).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center)
        }
      }.frame(maxWidth: .infinity)
      VStack(alignment: .leading, spacing: 8) {
        Text("Nickname").font(.callout.weight(.medium))
        TextField("What should we call you?", text: $nickname).webInput(height: 44).onSubmit(save)
          .onChange(of: nickname) { _, value in nickname = String(value.prefix(24)) }
      }
      VStack(alignment: .leading, spacing: 12) {
        Text("Or pick an avatar").font(.callout.weight(.medium))
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 6), spacing: 10) {
          ForEach(RoomModel.avatars, id: \.self) { value in
            Button {
              if isPhoto { Task { await app.client?.removeAvatar() } }
              avatar = value
            } label: {
              UserAvatar(
                avatar: value,
                name: value.split(separator: "/").last?.replacingOccurrences(of: ".svg", with: "") ?? "Avatar", size: 48
              )
              .overlay { Circle().strokeBorder(avatar == value ? AppTheme.accent : .clear, lineWidth: 2) }
            }
            .buttonStyle(.plain).stableCursor(.link).accessibilityAddTraits(avatar == value ? .isSelected : [])
          }
        }
      }
      Button(action: save) { Text("Save").frame(maxWidth: .infinity) }
        .buttonStyle(WebButtonStyle(height: 44)).keyboardShortcut(.defaultAction)
        .disabled(nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !changed || uploading)
    }
    .padding(32).frame(width: 448).background(AppTheme.card).preferredColorScheme(.dark).tint(AppTheme.accent)
    .onAppear {
      nickname = room.name
      avatar = room.avatar
    }
    .fileImporter(isPresented: $choosing, allowedContentTypes: [.image]) { result in
      if case .success(let file) = result { upload(file) }
    }
  }

  private func upload(_ file: URL) {
    problem = nil
    uploading = true
    Task {
      defer { uploading = false }
      do {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let jpeg = try AvatarImage.jpeg(from: file)
        guard let client = app.client else { throw APIError.badURL }
        avatar = try await client.uploadAvatar(jpeg)
      } catch {
        problem = (error as? LocalizedError)?.errorDescription ?? tr("The photo couldn't be uploaded. Try again.")
      }
    }
  }

  private func removePhoto() {
    Task { await app.client?.removeAvatar() }
    avatar = RoomModel.avatars[0]
  }

  private func save() {
    let name = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, !uploading else { return }
    if name != room.name { room.name = name }
    if avatar != room.avatar { room.avatar = avatar }
    onClose()
  }
}
