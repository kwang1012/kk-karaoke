import SwiftUI

struct LoginView: View {
  @Environment(AppModel.self) private var app
  var onClose: () -> Void

  var body: some View {
    VStack(spacing: 20) {
      HStack {
        Spacer()
        Button(action: onClose) { LucideIcon("x", size: 16) }
          .buttonStyle(WebIconButtonStyle()).keyboardShortcut(.cancelAction).accessibilityLabel(
            "Close")
      }.padding(.bottom, -20)
      VStack(spacing: 12) {
        Image("AppLogo").resizable().frame(width: 56, height: 56)
        Text("Sign in").font(.system(size: 20, weight: .semibold))
        Text(
          app.auth.reason == .addSong
            ? "This song hasn't been processed yet. Sign in to add it, or join a room to add songs there."
            : "Sign in to start a room and add new songs. Joining a room only needs its code."
        )
        .font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
      }
      if let session = app.auth.session, app.auth.accessToken != nil {
        Text("Signed in as \(session.user.email ?? "host")").font(.callout)
        Button(action: onClose) { Text("Done").frame(maxWidth: .infinity) }.buttonStyle(
          WebButtonStyle(height: 44))
        Button("Sign out") { app.auth.signOut() }.buttonStyle(.plain).stableCursor(.link).foregroundStyle(.secondary)
      } else if let pairing = app.auth.pairing {
        VStack(spacing: 12) {
          Text("Finish signing in in your browser").font(.system(size: 15, weight: .semibold))
          Text(pairing.display).font(.system(size: 28, weight: .semibold, design: .monospaced))
            .tracking(2).textSelection(.enabled)
          Text("Check that this code matches the one on the page, then approve this Mac.")
            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
          HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Waiting for you…").font(.callout).foregroundStyle(.secondary)
          }
          Button(action: app.auth.openApprovalPage) { Text("Open browser again").frame(maxWidth: .infinity) }
            .buttonStyle(WebButtonStyle(height: 44))
          Button("Cancel") { app.auth.cancelLogin(); onClose() }.buttonStyle(.plain).stableCursor(.link)
            .foregroundStyle(.secondary)
        }
      } else {
        VStack(spacing: 12) {
          Button(action: app.auth.signIn) { Text("Continue in browser").frame(maxWidth: .infinity) }
            .buttonStyle(WebButtonStyle(height: 44)).keyboardShortcut(.defaultAction)
          if let message = app.auth.error {
            Text(message).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
    }
    .padding(32).frame(width: 448).background(AppTheme.card).preferredColorScheme(.dark).tint(
      AppTheme.accent
    )
    .onDisappear { if app.auth.showLogin { app.auth.cancelLogin() } }
  }
}
