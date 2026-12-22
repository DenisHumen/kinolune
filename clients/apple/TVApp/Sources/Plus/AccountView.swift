// SPDX-License-Identifier: MPL-2.0
// SYNC-023: Settings → Kinolune+ → Account. Signed out: whom to sign in with.
// Then a QR code and a short code for a phone: nothing is typed with the
// remote. Signed in: the subscription, sync through the cloud, signing out
// and deleting the account.
import PACore
import SwiftUI

struct AccountView: View {
    @EnvironmentObject private var account: AccountModel
    @EnvironmentObject private var cloud: CloudSync
    @State private var deleting = false
    @FocusState private var exitFocus: Exit?
    private enum Exit { case signOut, delete }
    private var p: RedesignPalette { V2.palette }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 44) {
                Text("Kinolune+ account")
                    .font(.system(size: 52, weight: .bold))
                    .foregroundStyle(p.text)
                    .accessibilityIdentifier("screen-account")
                if let error = account.error {
                    Text(Self.text(of: error)).font(.system(size: 29)).foregroundStyle(p.text)
                        .accessibilityIdentifier("account-error")
                }
                switch account.phase {
                case .unavailable:
                    note("Cloud accounts are not available in this build.")
                case .signedOut: signedOut
                case let .waiting(page): waiting(page)
                case .signedIn: signedIn
                }
            }
            .padding(.horizontal, Theme.safeHorizontal)
            .padding(.vertical, Theme.safeVertical)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .v2Background()
        .task { await account.refreshIfOlder(than: 60) }
        .onDisappear { account.cancelSignIn() }
        .alert("Delete the account?", isPresented: $deleting) {
            Button("Delete account", role: .destructive) { Task { await account.deleteAccount() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The account is deleted for good. Libraries and progress on your devices stay.")
        }
    }

    // MARK: States

    private var signedOut: some View {
        VStack(alignment: .leading, spacing: 30) {
            if account.storeSubscriptionMayContinue {
                note("Account deleted. Cancel the Kinolune+ subscription in the store where you bought it.")
            }
            note("Your progress on every device, also away from home")
            HStack(spacing: 28) {
                Button("Sign in with Apple") { account.signIn(.apple) }
                    .buttonStyle(PillButtonStyle(kind: .primary))
                    .accessibilityIdentifier("account-apple")
                Button("Sign in with Google") { account.signIn(.google) }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("account-google")
                if account.busy { ProgressView() }
            }
            .focusSection()
        }
    }

    private func waiting(_ page: SignInPage) -> some View {
        VStack(alignment: .leading, spacing: 36) {
            HStack(spacing: 70) {
                QRCode(text: page.url.absoluteString).frame(width: 360, height: 360).accessibilityIdentifier("account-qr")
                VStack(alignment: .leading, spacing: 22) {
                    Text("Finish signing in on your phone")
                        .font(.system(size: 40, weight: .bold)).foregroundStyle(p.text)
                    if let code = page.userCode {
                        Text(code)
                            .font(.system(size: 64, weight: .semibold).monospacedDigit()).foregroundStyle(p.text)
                            .accessibilityIdentifier("account-code")
                        Text("Only enter the code from this screen")
                            .font(.system(size: 23)).foregroundStyle(p.textMuted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(width: 860, alignment: .leading)
            }
            .padding(44)
            .glass(.regular, cornerRadius: V2.panelRadius)
            Button("Cancel") { account.cancelSignIn() }
                .buttonStyle(PillButtonStyle(kind: .secondary))
                .accessibilityIdentifier("account-cancel")
        }
    }

    private var signedIn: some View {
        VStack(alignment: .leading, spacing: 36) {
            VStack(alignment: .leading, spacing: 12) {
                Text(account.account?.email ?? String(localized: "Signed in"))
                    .font(.system(size: 36, weight: .semibold)).foregroundStyle(p.text)
                    .accessibilityIdentifier("account-name")
                Text(planText).font(.system(size: 28)).foregroundStyle(p.accent2)
                    .accessibilityIdentifier("account-plan")
                if let reason = account.account?.banReason {
                    note("Cloud features are off: \(reason)")
                }
            }
            VStack(alignment: .leading, spacing: 16) {
                Toggle("Sync through the cloud", isOn: Binding(
                    get: { cloud.status.enabled },
                    set: { on in Task { await cloud.setEnabled(on) } }
                ))
                .frame(maxWidth: 1000)
                .accessibilityIdentifier("account-cloud")
                if cloud.status.enabled {
                    Text(Self.text(of: cloud.status, blocked: cloud.blocked, busy: cloud.busy))
                        .font(.system(size: 26)).foregroundStyle(p.text.opacity(0.85))
                        .accessibilityIdentifier("account-cloud-status")
                }
            }
            .focusSection()
            HStack(spacing: 28) {
                Button("Sign out") { Task { await account.signOut() } }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .focused($exitFocus, equals: .signOut)
                    .accessibilityIdentifier("account-sign-out")
                Button("Delete account") { deleting = true }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .focused($exitFocus, equals: .delete)
                    .accessibilityIdentifier("account-delete")
            }
            .focusSection()
            // Down from the switch lands on «Sign out», not on the nearer «Delete».
            .defaultFocus($exitFocus, .signOut, priority: .userInitiated)
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.system(size: 27)).foregroundStyle(p.textMuted)
            .frame(maxWidth: 1200, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Texts

    private var planText: String {
        guard account.entitlements.allows(.cloudSync) else {
            return account.plus.cloudReadOnly
                ? String(localized: "The subscription ended: the cloud copy is read-only")
                : String(localized: "No Kinolune+ subscription")
        }
        guard let until = account.plus.until else { return String(localized: "Kinolune+ is active") }
        return String(localized: "Kinolune+ is active until \(until.formatted(date: .long, time: .omitted))")
    }

    static func text(of cloud: FamilyCloud, blocked: String?, busy: Bool) -> String {
        if blocked == "plus_required" { return String(localized: "Needs Kinolune+") }
        if cloud.lastError == "unpaired" {
            return String(localized: "Set up this Apple TV from your phone first")
        }
        if blocked != nil || cloud.lastError != nil {
            return String(localized: "Could not reach the cloud; we will try again")
        }
        if cloud.readOnly { return String(localized: "The subscription ended: the cloud copy is read-only") }
        if busy, cloud.lastSyncMs == nil { return String(localized: "Syncing…") }
        return String(localized: "Synced")
    }

    static func text(of error: String) -> String {
        switch error {
        case "denied": String(localized: "Sign-in was cancelled")
        case "expired": String(localized: "The sign-in page has expired. Try again.")
        case "network": String(localized: "No connection to the account service")
        case "unauthorized": String(localized: "The session has ended. Sign in again.")
        case "not_configured": String(localized: "This way to sign in is not available now.")
        default: String(localized: "The account service answered with an error. Try later.")
        }
    }
}
