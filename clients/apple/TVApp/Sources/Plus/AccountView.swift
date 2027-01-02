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
    @EnvironmentObject private var router: AppRouter
    @State private var deleting = false
    @FocusState private var exitFocus: Exit?
    private enum Exit { case signOut, delete }
    @FocusState private var cloudFocused: Bool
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
            .padding(.vertical, Theme.safeVertical)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .v2Background()
        .task {
            await account.refreshIfOlder(than: 60)
            // BUG-801: bought on the phone while this page is open.
            while (try? await Task.sleep(for: .seconds(30))) != nil {
                guard account.phase == .signedIn, !account.cloudAllowed else { continue }
                await account.refreshIfOlder(than: 25)
            }
        }
        .onDisappear { account.cancelSignIn() }
        .onChange(of: account.phase == .signedIn) { _, signedIn in
            // BUG-723: the button that had the focus is gone. Without this it
            // lands on «Sign out», and one more press undoes the sign-in.
            if signedIn { cloudFocused = true }
        }
        .onChange(of: cloud.step) { _, step in
            if Self.leadsHome(step) { router.close(.account, in: .home, visit: router.visit(of: .account)) }
        }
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
            .matte()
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
            if !cloud.later, let ask = Self.question(cloud.step) {
                VStack(alignment: .leading, spacing: 22) {
                    Text(ask.title).font(.system(size: 34, weight: .semibold)).foregroundStyle(p.text)
                    Text(ask.body).font(.system(size: 27)).foregroundStyle(p.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 28) {
                        Button(ask.yes) { Task { await cloud.join(agreed: true, moves: cloud.step == .separate) } }
                            .buttonStyle(PillButtonStyle(kind: .primary))
                            .accessibilityIdentifier("account-step-yes")
                        Button("Not now") { cloud.notNow() }
                            .buttonStyle(PillButtonStyle(kind: .secondary))
                            .accessibilityIdentifier("account-step-later")
                    }
                }
                .frame(maxWidth: 1200, alignment: .leading)
                .focusSection()
            } else if cloud.step == .waiting {
                note("Open Kinolune once on another device of yours, with the latest version. Then everything comes by itself.")
            } else if let why = Self.held(cloud.step, synced: cloud.status.enabled) {
                VStack(alignment: .leading, spacing: 22) {
                    line(Text(why)).accessibilityIdentifier("account-step-note")
                    if cloud.step == .removed {
                        Button("Join again") { Task { await cloud.signedIn() } }
                            .buttonStyle(PillButtonStyle(kind: .primary))
                            .accessibilityIdentifier("account-step-again")
                    }
                }
                .focusSection()
            } else if !cloud.status.enabled, let joining {
                line(Text(joining)).accessibilityIdentifier("account-step-note")
            }
            VStack(alignment: .leading, spacing: 16) {
                Toggle("Sync through the cloud", isOn: Binding(
                    get: { cloud.status.enabled },
                    set: { on in Task { await cloud.setEnabled(on) } }
                ))
                .frame(maxWidth: 1000)
                .focused($cloudFocused)
                .accessibilityIdentifier("account-cloud")
                if cloud.status.enabled {
                    Text(Self.text(of: cloud.status, blocked: cloud.blocked, busy: cloud.busy, joining: joining))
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

    private var joining: String? {
        Self.joinLine(cloud.step, joining: cloud.joining, failed: cloud.joinFailed)
    }

    /// BUG-798: how joining by the account goes while its first answer is
    /// missing; nil: it is known, or nobody asks.
    static func joinLine(_ step: FamilyAccount?, joining: Bool, failed: Bool) -> String? {
        guard step == nil else { return nil }
        if failed { return String(localized: "Could not reach the cloud; we will try again") }
        return joining ? String(localized: "Syncing…") : nil
    }

    /// BUG-712: a sign-in begun on Home goes back there by itself once nothing
    /// is asked any more; the library comes there.
    static func leadsHome(_ step: FamilyAccount?) -> Bool {
        switch step {
        case .ready, .joined, .created, .waiting: true
        default: false
        }
    }

    /// BUG-727: why nothing comes from the person's other devices, when it
    /// is no question. `synced`: the switch of the cloud sync is on here;
    /// switched off, it is a reason for ``FamilyAccount/off``, too.
    static func held(_ step: FamilyAccount?, synced: Bool) -> String? {
        switch step {
        case .off where !synced:
            String(localized: "Joining by sign-in is off. Turn on “Sync through the cloud” or set up this Apple TV from your phone.")
        case .off: String(localized: "Joining by sign-in is off. Set up this Apple TV from your phone.")
        case .removed: String(localized: "This Apple TV was removed from your devices.")
        case .unsupported: String(localized: "Joining by sign-in is not available now.")
        default: nil
        }
    }

    /// Whether this page has something to answer or to press about `step`.
    static func isAsked(_ step: FamilyAccount?, later: Bool, synced: Bool) -> Bool {
        switch step {
        case .off: !synced
        case .ask, .separate: !later
        case .removed: true
        default: false
        }
    }

    /// The same for an empty Home.
    static func homeLine(_ step: FamilyAccount?, later: Bool, synced: Bool) -> String? {
        if let why = held(step, synced: synced) { return why }
        return isAsked(step, later: later, synced: synced) ? String(localized: "Your account needs an answer.") : nil
    }

    private struct Question {
        let title: LocalizedStringKey
        let body: LocalizedStringKey
        let yes: LocalizedStringKey
    }

    /// SUB-051: what only the person can say.
    private static func question(_ step: FamilyAccount?) -> Question? {
        switch step {
        case .ask:
            Question(
                title: "Let new devices join by themselves?",
                body: "Sign in on a new device and your library, history and folder passwords are there. We will keep a key to them, too.",
                yes: "Turn on"
            )
        case .separate:
            Question(
                title: "Your other devices are apart from this one",
                body: "Join them? The library and the history will come from there.", yes: "Join"
            )
        default: nil
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View { line(Text(text)) }

    private func line(_ text: Text) -> some View {
        text.font(.system(size: 27)).foregroundStyle(p.textMuted)
            .frame(maxWidth: 1200, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Texts

    private var planText: String {
        guard account.entitlements.allows(.cloudSync) else {
            // BUG-727: no answer yet is not "no subscription".
            if !account.checked, !account.plus.cloudReadOnly { return String(localized: "Checking the subscription…") }
            return account.plus.cloudReadOnly
                ? String(localized: "The subscription ended: the cloud copy is read-only")
                : String(localized: "No Kinolune+ subscription")
        }
        guard let until = account.plus.until else { return String(localized: "Kinolune+ is active") }
        return String(localized: "Kinolune+ is active until \(until.formatted(date: .long, time: .omitted))")
    }

    /// `joining`: ``joinLine(_:joining:failed:)``.
    static func text(of cloud: FamilyCloud, blocked: String?, busy: Bool, joining: String? = nil) -> String {
        if blocked == "plus_required" { return String(localized: "Needs Kinolune+") }
        if cloud.lastError == "unpaired" {
            // BUG-798: nothing to do on the phone while it joins by itself.
            if let joining { return joining }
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
