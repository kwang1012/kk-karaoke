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
      VStack(spacing: 14) {
        Image("AppLogo").resizable().frame(width: 56, height: 56)
        Text("Sign in to KKaraoke").font(.system(size: 20, weight: .semibold))
      }
      if let session = app.auth.session, app.auth.accessToken != nil {
        Text("Signed in as \(session.user.email ?? "host")").font(.callout)
        Button(action: onClose) { Text("Done").frame(maxWidth: .infinity) }.buttonStyle(
          WebButtonStyle(height: 44))
        Button("Sign out") { app.auth.signOut() }.buttonStyle(.plain).stableCursor(.link).foregroundStyle(.secondary)
      } else if let pairing = app.auth.pairing {
        VStack(spacing: 12) {
          Text("Confirm this code in your browser").font(.callout).foregroundStyle(.secondary)
          Text(pairing.display).font(.system(size: 28, weight: .semibold, design: .monospaced))
            .tracking(2).textSelection(.enabled)
          HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Waiting for you…").font(.callout).foregroundStyle(.secondary)
          }
          Button(action: app.auth.openApprovalPage) { Text("Open browser again").frame(maxWidth: .infinity) }
            .buttonStyle(WebButtonStyle(background: .primary.opacity(0.08), foreground: .primary, height: 44))
          Button("Cancel") { app.auth.cancelLogin(); onClose() }.buttonStyle(.plain).stableCursor(.link)
            .foregroundStyle(.secondary)
        }
      } else {
        VStack(spacing: 10) {
          providerButton("Continue with Google", provider: "google") { Image("brand-google").resizable().scaledToFit() }
          providerButton("Continue with Spotify", provider: "spotify") {
            Image("brand-spotify").renderingMode(.template).resizable().scaledToFit().foregroundStyle(Color(red: 0.11, green: 0.73, blue: 0.33))
          }
          HStack(spacing: 10) {
            Rectangle().fill(.quaternary).frame(height: 1)
            Text("or").font(.caption).foregroundStyle(.secondary)
            Rectangle().fill(.quaternary).frame(height: 1)
          }.padding(.vertical, 2)
          Button { app.auth.signIn() } label: {
            Text("Continue with KKaraoke").frame(maxWidth: .infinity)
          }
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

  private func providerButton<Icon: View>(
    _ title: LocalizedStringKey, provider: String, @ViewBuilder icon: () -> Icon
  ) -> some View {
    Button { app.auth.signIn(provider: provider) } label: {
      HStack(spacing: 10) {
        icon().frame(width: 18, height: 18)
        Text(title)
      }.frame(maxWidth: .infinity)
    }
    .buttonStyle(WebButtonStyle(background: .primary.opacity(0.08), foreground: .primary, height: 44))
    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.14)) }
  }
}
