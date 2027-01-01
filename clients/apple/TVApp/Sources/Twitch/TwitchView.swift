// SPDX-License-Identifier: MPL-2.0
// TV-012: the Twitch tab. Who is live now in large cards, then every
// favourite and followed channel; signed out, the favourites and the way to
// sign in with a phone. A channel can be found by its name.
import CoreImage.CIFilterBuiltins
import PACore
import SwiftUI

struct TwitchView: View {
    @EnvironmentObject private var twitch: TwitchModel
    @EnvironmentObject private var router: AppRouter
    @State private var signsIn = false

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 40) {
                header
                if twitch.allowed { content } else { note(String(localized: "Twitch is not available in this profile."), "twitch-restricted") }
            }
            .padding(.vertical, Theme.safeVertical)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollClipDisabled()
        .lampPage()
        .v2Background()
        .task { await twitch.follow() }
        .fullScreenCover(isPresented: $signsIn) { TwitchLoginView().environmentObject(twitch) }
        // A Top Shelf card opens elsewhere: not under the sign-in (BUG-261).
        .onChange(of: router.selection) { _, tab in if tab != .twitch { signsIn = false } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 30) {
            Text(verbatim: "Twitch")
                .font(.system(size: 52, weight: .bold))
                .foregroundStyle(V2.palette.text)
                .accessibilityIdentifier(AppTab.twitch.screenID)
            if twitch.loaded, twitch.allowed {
                HStack(spacing: 24) {
                    Button { router.open(.twitchSearch) } label: {
                        Label("Find a channel", systemImage: "magnifyingglass").lineLimit(1)
                    }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("twitch-search")
                    if let account = twitch.account {
                        Menu {
                            Button("Sign out", role: .destructive) { Task { await twitch.signOut() } }
                        } label: {
                            Label(account, systemImage: "person.crop.circle").lineLimit(1)
                        }
                        .accessibilityIdentifier("twitch-account")
                    } else if twitch.canSignIn {
                        Button { signsIn = true } label: { Label("Sign in with Twitch", systemImage: "qrcode").lineLimit(1) }
                            .buttonStyle(PillButtonStyle(kind: .primary))
                            .accessibilityIdentifier("twitch-sign-in")
                    }
                }
                // The whole width: Down from the tab bar comes here.
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if !twitch.loaded {
            ProgressView().frame(maxWidth: .infinity, minHeight: 300)
        } else {
            if let error = twitch.errorText { note(error, "twitch-error") }
            if twitch.channels.isEmpty {
                if twitch.errorText == nil {
                    note(
                        String(localized: "No favorite channels yet") + "\n"
                            + String(localized: "Find a channel by name and add it to favorites."),
                        "twitch-empty"
                    )
                }
            } else {
                if !twitch.live.isEmpty {
                    MusicRow(title: String(localized: "Live now"), id: "row-twitch-live", items: twitch.live) { channel in
                        LiveCard(channel: channel, fetchedAt: twitch.fetchedAt) { router.open(.twitchChannel(channel)) }
                    }
                } else if twitch.liveKnown {
                    note(String(localized: "Nobody is live now"), "twitch-nobody")
                } else if twitch.canSignIn, twitch.account == nil {
                    note(String(localized: "Sign in to see who is live."), "twitch-signed-out")
                }
                MusicRow(title: String(localized: "Channels"), id: "row-twitch-channels", items: twitch.channels) { channel in
                    ChannelCard(channel: channel) { router.open(.twitchChannel(channel)) }
                }
            }
        }
    }

    private func note(_ text: String, _ id: String) -> some View {
        Text(text)
            .font(.system(size: 29))
            .foregroundStyle(V2.palette.textMuted)
            .accessibilityIdentifier(id)
    }
}

struct LiveBadge: View {
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(V2.palette.text).frame(width: 10, height: 10)
            Text("LIVE").font(.system(size: 23, weight: .semibold))
        }
        .foregroundStyle(V2.palette.text)
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .background(Capsule().fill(V2.palette.bg.opacity(0.8)))
    }
}

/// "12 840": as the region writes it.
func viewersText(_ count: UInt64) -> String { String(localized: "\(count.formatted()) watching") }

/// A live stream: a frame of it, the channel, the category.
struct LiveCard: View {
    static let width: CGFloat = 410

    let channel: TwitchChannel
    /// When it was read (``LivePreview``).
    let fetchedAt: Date?
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Button(action: action) {
                ArtworkImage(
                    url: LivePreview.url(channel.stream?.previewUrl, fetchedAt: fetchedAt), placeholderIcon: .live,
                    title: channel.stream?.title
                )
                .frame(width: Self.width, height: Self.width * 9 / 16)
                .overlay(alignment: .topLeading) { LiveBadge().padding(16) }
                .overlay(alignment: .topTrailing) {
                    if let viewers = channel.stream?.viewers {
                        Text(viewersText(viewers))
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(V2.palette.text)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(.black.opacity(0.6)))
                            .padding(16)
                    }
                }
                .lampNeighbour(focused: focused)
            }
            .buttonStyle(LampCardStyle())
            .focused($focused)
            .accessibilityIdentifier("live-card-" + channel.login)
            .accessibilityLabel([channel.name, channel.stream?.title].compactMap { $0 }.joined(separator: ", "))
            CardCaption(title: channel.name, subtitle: channel.stream?.category ?? channel.stream?.title, focused: focused)
        }
        .frame(width: Self.width)
    }
}

struct ChannelCard: View {
    let channel: TwitchChannel
    let action: () -> Void

    var body: some View {
        MusicCard(
            id: "channel-card-" + channel.login, title: channel.name,
            subtitle: channel.stream != nil ? String(localized: "Live") : nil,
            artwork: channel.avatarUrl, round: true, icon: .profile, action: action
        )
    }
}

// MARK: - Search

struct TwitchSearchPage: View {
    @EnvironmentObject private var twitch: TwitchModel
    @EnvironmentObject private var router: AppRouter
    @State private var query = ""
    @State private var found: [TwitchChannel] = []
    @State private var text: String?

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 50) {
                // A field, not `.searchable`: names on Twitch are Latin
                // letters, and the search keyboard of tvOS opens in the
                // language of the TV whatever it is asked.
                TextField("Channel name", text: $query)
                    .keyboardType(.asciiCapable)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .frame(width: 900)
                    .accessibilityIdentifier("twitch-search-field")
                if let text {
                    Text(text)
                        .font(.system(size: 29))
                        .foregroundStyle(V2.palette.textMuted)
                        .accessibilityIdentifier("twitch-search-note")
                }
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: MusicCard.width), spacing: Theme.rowSpacing, alignment: .top)],
                    alignment: .leading, spacing: 60
                ) {
                    ForEach(found) { channel in ChannelCard(channel: channel) { router.open(.twitchChannel(channel)) } }
                }
                .focusSection()
            }
            .padding(.vertical, Theme.safeVertical)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollClipDisabled()
        .lampPage()
        .v2Background()
        .task(id: query) {
            let asked = query.trimmingCharacters(in: .whitespaces)
            guard !asked.isEmpty else { return found = [] }
            // While the user types.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            do {
                let result = try await twitch.call { try $0.search(asked) }
                guard !Task.isCancelled else { return }
                found = result
                text = result.isEmpty ? String(localized: "Nothing found") : nil
            } catch {
                found = []
                text = TwitchError.message(error)
            }
        }
    }
}

// MARK: - Channel

struct TwitchChannelPage: View {
    @EnvironmentObject private var twitch: TwitchModel
    @State private var channel: TwitchChannel
    @State private var videos: [TwitchVideo] = []
    @State private var text: String?
    @FocusState private var watchFocused: Bool

    init(channel: TwitchChannel) { _channel = State(initialValue: channel) }

    private var p: RedesignPalette { V2.palette }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 50) {
                header
                if let text {
                    Text(text).font(.system(size: 27)).foregroundStyle(p.textMuted).accessibilityIdentifier("twitch-channel-note")
                }
                if !videos.isEmpty {
                    MusicRow(title: String(localized: "Recordings"), id: "row-twitch-videos", items: videos) { video in
                        VideoCard(video: video) { twitch.playing = .video(video, channel: channel) }
                    }
                }
            }
            .padding(.vertical, Theme.safeVertical)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollClipDisabled()
        .lampPage()
        .v2Background()
        .defaultFocus($watchFocused, true)
        .task { await load() }
        .fullScreenCover(item: $twitch.playing, onDismiss: { Task { await load() } }) { target in
            if let service = twitch.service { TwitchPlayerView(target: target, twitch: service) }
        }
    }

    private func load() async {
        let login = channel.login
        do {
            if let fresh = try await twitch.call({ try $0.channel(name: login) }) { channel = fresh }
            let id = channel.userId
            if !id.isEmpty { videos = try await twitch.call { try $0.videos(userID: id) } }
            text = nil
        } catch {
            text = TwitchError.message(error)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 50) {
            ArtworkImage(url: TVItem.imageURL(channel.avatarUrl), placeholderIcon: .profile)
                .frame(width: 240, height: 240)
                .clipShape(Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 18) {
                Text(channel.name)
                    .font(.system(size: 60, weight: .bold))
                    .foregroundStyle(p.text)
                    .lineLimit(1)
                    .accessibilityIdentifier("twitch-channel-title")
                if let stream = channel.stream {
                    HStack(spacing: 18) {
                        LiveBadge()
                        Text([stream.category, viewersText(stream.viewers)].compactMap { $0 }.joined(separator: " · "))
                            .foregroundStyle(p.accent2)
                    }
                    .font(.system(size: 27, weight: .medium))
                    Text(stream.title).font(.system(size: 30)).foregroundStyle(p.text.opacity(0.85)).lineLimit(2)
                } else {
                    // Signed out it is not known whether the channel is live.
                    if twitch.liveKnown {
                        Text("Offline").font(.system(size: 27, weight: .medium)).foregroundStyle(p.textMuted)
                    }
                    if let about = channel.about, !about.isEmpty {
                        Text(about).font(.system(size: 28)).foregroundStyle(p.text.opacity(0.8)).lineLimit(3)
                    }
                }
                HStack(spacing: 22) {
                    if channel.stream != nil || !twitch.liveKnown {
                        Button { twitch.playing = .live(channel) } label: { Label("Watch live", systemImage: "play.fill") }
                            .buttonStyle(PillButtonStyle(kind: .primary))
                            .focused($watchFocused)
                            .accessibilityIdentifier("twitch-watch")
                    }
                    Button { Task { await toggleFavorite() } } label: {
                        Label(
                            channel.favorite ? "In favorites" : "Add to favorites",
                            systemImage: channel.favorite ? "heart.fill" : "heart"
                        )
                    }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("twitch-favorite")
                }
                .padding(.top, 10)
            }
            Spacer(minLength: 0)
        }
        .focusSection()
    }

    private func toggleFavorite() async {
        do {
            let on = !channel.favorite
            try await twitch.setFavorite(channel, on)
            channel.favorite = on
            text = nil
        } catch {
            text = TwitchError.message(error)
        }
    }
}

private struct VideoCard: View {
    let video: TwitchVideo
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Button(action: action) {
                ArtworkImage(
                    url: TVItem.imageURL(video.thumbnailUrl), placeholderIcon: .live, title: video.title
                )
                .frame(width: WideCard.width, height: WideCard.width * 9 / 16)
                .watchedArtwork(video.watched, focused: focused)
                .lampNeighbour(focused: focused)
                .overlay(alignment: .bottom) {
                    ProgressBar(progress: video.durationMs > 0 ? Double(video.positionMs) / Double(video.durationMs) : nil)
                }
                .overlay(alignment: .topTrailing) {
                    Text(TimeText.clock(video.durationMs))
                        .font(.system(size: 20, weight: .semibold).monospacedDigit())
                        .foregroundStyle(V2.palette.text)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(.black.opacity(0.6)))
                        .padding(14)
                }
            }
            .buttonStyle(LampCardStyle())
            .focused($focused)
            .accessibilityIdentifier("twitch-video-" + video.id)
            .accessibilityLabel(video.title)
            CardCaption(
                title: video.title,
                subtitle: Date(ms: video.publishedAtMs)?.formatted(date: .abbreviated, time: .omitted), focused: focused
            )
        }
        .frame(width: WideCard.width)
    }
}

// MARK: - Sign-in

/// The code for the phone: scan, confirm, and the TV goes on by itself.
struct TwitchLoginView: View {
    @EnvironmentObject private var twitch: TwitchModel
    @Environment(\.dismiss) private var dismiss
    private var p: RedesignPalette { V2.palette }

    var body: some View {
        VStack(spacing: 44) {
            switch twitch.login {
            case .idle, .starting:
                ProgressView()
            case let .waiting(code):
                waiting(code)
            case let .failed(text):
                Text(text)
                    .font(.system(size: 32))
                    .foregroundStyle(p.text)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("twitch-login-error")
                Button("Get a new code") { twitch.startLogin() }
                    .buttonStyle(PillButtonStyle(kind: .primary))
                    .accessibilityIdentifier("twitch-login-retry")
            }
            Button("Cancel", role: .cancel) { dismiss() }
                .buttonStyle(PillButtonStyle(kind: .secondary))
                .accessibilityIdentifier("twitch-login-cancel")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .lampPage()
        .v2Background()
        .onAppear { twitch.startLogin() }
        .onDisappear { if twitch.login != .idle { twitch.cancelLogin() } }
        .onChange(of: twitch.account) { _, account in if account != nil { dismiss() } }
    }

    private func waiting(_ code: TwitchLogin) -> some View {
        HStack(spacing: 90) {
            QRCode(text: code.verificationUri)
                .frame(width: 420, height: 420)
                .accessibilityIdentifier("twitch-login-qr")
            VStack(alignment: .leading, spacing: 26) {
                Text("Sign in with Twitch")
                    .font(.system(size: 52, weight: .bold))
                    .foregroundStyle(p.text)
                Text("Scan the code with your phone and confirm the sign-in there. The password stays on the phone.")
                    .font(.system(size: 30))
                    .foregroundStyle(p.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Code")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(p.textMuted)
                    .padding(.top, 16)
                Text(code.userCode)
                    .font(.system(size: 72, weight: .bold, design: .monospaced))
                    .foregroundStyle(p.accent2)
                    .accessibilityIdentifier("twitch-login-code")
            }
            .frame(width: 720, alignment: .leading)
        }
    }
}

/// A QR code, dark on light with a quiet edge, as cameras want it.
struct QRCode: View {
    let text: String

    var body: some View {
        Group {
            if let image = Self.image(text) {
                Image(uiImage: image).resizable().interpolation(.none).scaledToFit()
            }
        }
        .padding(22)
        .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(.white))
        .accessibilityElement()
        .accessibilityLabel(text)
    }

    static func image(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent)
        else { return nil }
        return UIImage(cgImage: image)
    }
}
