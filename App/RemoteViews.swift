import SwiftUI

/// This iPhone or the Mac. Shown once they have been paired.
struct TransferButtons: View {
    @EnvironmentObject private var link: MacLink
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library

    var body: some View {
        Group {
            Button("Bring it to this iPhone") { link.transfer(fromMac: true, player: player, library: library) }
            Button("Send it to the Mac") { link.transfer(fromMac: false, player: player, library: library) }
                .disabled(player.track == nil || player.loading)
        }.disabled(link.transferring)
    }
}

/// The same switch for the line with the back button. iOS makes its own one bigger there, so this is drawn to match
/// the one on the player: as thin, with the same size of text.
struct ThinSwitch: View {
    @Binding var onMac: Bool
    @Environment(\.colorScheme) private var scheme
    private let half: CGFloat = 116, tall: CGFloat = 31
    var body: some View {
        HStack(spacing:0) {
            side("This iPhone",false)
            side("Mac",true)
        }
        .background(alignment:onMac ? .trailing : .leading) {
            Capsule().fill(Color.white.opacity(scheme == .dark ? 0.3 : 0.9)).frame(width:half - 4,height:tall - 4).padding(2)
        }
        .background(Color.primary.opacity(0.1),in:Capsule())
        .background(.ultraThinMaterial,in:Capsule())
        .fixedSize()
        .animation(.easeInOut(duration:0.2),value:onMac)
    }
    private func side(_ name: String, _ mac: Bool) -> some View {
        Text(name).font(.system(size:13,weight:.medium)).foregroundStyle(Color.primary).lineLimit(1)
            .frame(width:half,height:tall).contentShape(Rectangle())
            .onTapGesture { onMac = mac }
            .accessibilityAddTraits(onMac == mac ? [.isButton,.isSelected] : .isButton)
    }
}

struct PlayingOn: View {
    @EnvironmentObject private var link: MacLink
    var body: some View {
        HStack(spacing: 8) {
        Picker("Playing on", selection:$link.onMac) {
            Text("This iPhone").tag(false)
            Text(link.mac?.name ?? "Mac").tag(true)
        }.pickerStyle(.segmented)
        Menu { TransferButtons() } label: {
            if link.transferring { ProgressView() }
            else { Image(systemName: "arrow.left.arrow.right.circle").font(.title2).frame(width: 38, height: 38) }
        }.accessibilityLabel("Continue on another device")
        }.disabled(link.transferring)
    }
}

/// The player while it is showing the Mac.
struct MacPanel: View {
    let side: CGFloat
    @EnvironmentObject private var look: Look
    @EnvironmentObject private var link: MacLink
    private var state: RemoteState { link.state }
    var body: some View {
        Picture(art:link.ready ? link.cover : nil).frame(width:max(0,side))
            .clipShape(RoundedRectangle(cornerRadius:19,style:.continuous)).shadow(radius:22,y:12)
            .opacity(link.ready ? 1 : 0.35)
        if link.ready { playing } else { LinkStatus() }
    }
    @ViewBuilder private var playing: some View {
        VStack(spacing:5) {
            Text(state.hasSong ? state.title : "Nothing playing").font(.title2.bold()).lineLimit(2)
            if !state.artist.isEmpty { Text(state.artist).font(.headline).foregroundStyle(look.accent).lineLimit(1) }
            if !state.album.isEmpty { Text(state.album).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            if !state.hasSong { Text("Choose something in your Library and it plays on the Mac.").font(.callout).foregroundStyle(.secondary) }
        }.multilineTextAlignment(.center)
        Scrub(clock:link.clock,duration:state.duration,seek:link.seek).id(state.song)
        HStack {
            Button(action:link.shuffle) { OnOff(symbol:"shuffle",on:state.shuffle) }
                .accessibilityLabel(state.shuffle ? "Shuffle on" : "Shuffle off")
            Spacer()
            Button(action:link.previous) { Image(systemName:"backward.fill").font(.title).frame(height:48) }.accessibilityLabel("Previous")
            Spacer()
            Button(action:link.toggle) {
                ZStack {
                    Circle().fill(look.accent).frame(width:68,height:68)
                    Image(systemName:state.playing ? "pause.fill" : "play.fill").font(.title).foregroundStyle(.black)
                }
            }.accessibilityLabel(state.playing ? "Pause" : "Play")
            Spacer()
            Button(action:link.next) { Image(systemName:"forward.fill").font(.title).frame(height:48) }.accessibilityLabel("Next")
            Spacer()
            Button(action:link.repeats) { OnOff(symbol:"repeat",on:state.repeats) }
                .accessibilityLabel(state.repeats ? "Repeat on" : "Repeat off")
        }.buttonStyle(.plain).font(.title3)
        HStack {
            Image(systemName:"speaker.fill")
            Slider(value:Binding(get:{ link.volume },set:{ link.setVolume($0) }),in:0...1).accessibilityLabel("Volume on the Mac")
            Image(systemName:"speaker.wave.3.fill")
        }.foregroundStyle(.secondary).font(.caption)
        if !state.format.isEmpty { Text(state.format).font(.caption.monospaced()).foregroundStyle(.secondary) }
    }
}

/// Red on every skin, so it's plain to see when it's on.
struct OnOff: View {
    let symbol: String
    let on: Bool
    var body: some View {
        let red = Look.pressed
        Image(systemName:symbol).fontWeight(on ? .bold : .regular).frame(width:38,height:38)
            .foregroundStyle(on ? red : Color.secondary)
            .background(on ? red.opacity(0.2) : Color.clear,in:Circle())
            .frame(height:44).contentShape(Rectangle())
    }
}

/// What to do when the Mac isn't there.
struct LinkStatus: View {
    @EnvironmentObject private var link: MacLink
    private var name: String { link.mac?.name ?? "your Mac" }
    var body: some View {
        VStack(spacing:12) {
            switch link.phase {
            case .stranger:
                Text("\(name) no longer knows this iPhone").font(.title3.bold())
                Text("It may have been removed in Options on the Mac. Go to Settings and tap Pair again. Your playlists and kept albums stay.").foregroundStyle(.secondary)
                Button("Try again") { link.tryAgain() }
            case .blocked:
                Text("Local Network is off").font(.title3.bold())
                Text(MacLink.permission).foregroundStyle(.secondary)
            case .old:
                Text("The two versions don’t match").font(.title3.bold())
                Text("Update Mizzle Audio on both the Mac and this iPhone.").foregroundStyle(.secondary)
                Button("Try again") { link.tryAgain() }
            default:
                HStack(spacing:10) { ProgressView(); Text("Looking for \(name)…").font(.title3.bold()) }
                Text("Check that Mizzle Audio is open on the Mac, the iPhone remote is on in Options, and both are on the same Wi-Fi.")
                    .foregroundStyle(.secondary)
            }
        }.font(.callout).multilineTextAlignment(.center).padding(.vertical,12)
    }
}

/// The small player at the bottom while the Mac is chosen.
struct MacBar: View {
    var open: () -> Void
    @EnvironmentObject private var link: MacLink
    var body: some View {
        VStack(spacing:0) {
            Divider()
            HStack(spacing:10) {
                Button(action:open) {
                    HStack(spacing:12) {
                        Picture(art:link.ready ? link.cover : nil).frame(width:44,height:44).clipShape(RoundedRectangle(cornerRadius:7))
                        VStack(alignment:.leading,spacing:3) {
                            Text(!link.ready ? "Looking for your Mac…" : link.state.hasSong ? link.state.title : "Nothing playing")
                                .font(.subheadline.bold()).lineLimit(1)
                            Label(link.mac?.name ?? "Mac",systemImage:"desktopcomputer").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength:0)
                    }.contentShape(Rectangle())
                }
                Button(action:link.toggle) {
                    Image(systemName:link.state.playing ? "pause.fill" : "play.fill").font(.title2).frame(width:40,height:44)
                }.accessibilityLabel(link.state.playing ? "Pause the Mac" : "Play on the Mac").disabled(!link.ready)
                Button(action:link.next) { Image(systemName:"forward.fill").font(.title2).frame(width:40,height:44) }
                    .accessibilityLabel("Next track on the Mac").disabled(!link.ready)
            }.buttonStyle(.plain).padding(.horizontal,14).padding(.vertical,9)
        }.barBackground()
    }
}

/// In Settings.
struct MacSection: View {
    @EnvironmentObject private var link: MacLink
    @EnvironmentObject private var stage: Stage
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var keeper: Keeper
    @State private var confirm = false
    /// Pairing changes what the Mac is doing, and the way in mustn't vanish while it's in use.
    @State private var again = false
    var body: some View {
        Section {
            if let mac = link.mac {
                LabeledContent("Paired with",value:mac.name)
                if link.phase == .stranger || again {
                    NavigationLink { PairView().onAppear { again = true }.onDisappear { again = false } } label: { Label("Pair again",systemImage:"exclamationmark.arrow.circlepath") }
                }
                Picker("Show music from",selection:Binding(get:{ link.wantsShelf },set:{ link.show(mac:$0,in:library) })) {
                    Text("This iPhone").tag(false)
                    Text(mac.name).tag(true)
                }
                if link.wantsShelf && (!library.showsMac || link.shelfProgress != nil) { ShelfStatus() }
                Button("Open the remote") { link.onMac = true; stage.wantsPlayer = true }
                TransferButtons()
                if link.transferring { ProgressView("Preparing playback…") }
                NavigationLink { LinkHistory() } label: { Text("Connection history") }
                Button("Forget this Mac",role:.destructive) { confirm = true }
                    .confirmationDialog("Forget \(mac.name)?",isPresented:$confirm,titleVisibility:.visible) {
                        Button("Forget this Mac",role:.destructive) { link.forget(); keeper.removeAll(); library.forgetMacList() }
                        Button("Cancel",role:.cancel) {}
                    } message: { Text("This iPhone won’t control it any more, and albums kept from it are taken off. The Mac’s own files aren’t touched. You can pair them again.") }
            } else {
                NavigationLink { PairView() } label: { Label("Pair with your Mac",systemImage:"desktopcomputer") }
            }
        } header: { Text("Mac remote") } footer: {
            Text(link.mac == nil ? "Control Mizzle Audio on your Mac, and play your music there from this iPhone, over your own Wi-Fi. Nothing goes over the internet."
                 : "This iPhone shows the music you have here. Choose the Mac to look through its library instead. The switch in the player sets where it plays. The button beside the search box does the same.")
        }
    }
}

extension MacLink {
    /// Changes whose music is shown.
    func show(mac: Bool, in library: Library) {
        if mac {
            // The list from last time opens at once. Anything new follows.
            if FileManager.default.fileExists(atPath:MacShelf.file.path) { library.showMac(nil) }
            getShelf()
        } else {
            leaveShelf()
            if library.showsMac { library.usePhone() }
        }
    }
}

/// On the Library screen: changes between this iPhone's music and the Mac's.
struct WhichMusic: View {
    @EnvironmentObject private var look: Look
    @EnvironmentObject private var link: MacLink
    @EnvironmentObject private var library: Library
    var body: some View {
        Button { link.show(mac:!link.wantsShelf,in:library) } label: {
            Image(systemName:link.wantsShelf ? "desktopcomputer" : "iphone").font(.title3).foregroundStyle(look.accent)
                .frame(width:44,height:44).background(look.surface,in:Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain).disabled(library.scanning)
        .accessibilityLabel(link.wantsShelf ? "Showing the Mac’s music" : "Showing this iPhone’s music")
        .accessibilityHint("Changes whose music is shown")
    }
}

/// When the Mac came and went, for finding out why.
struct LinkHistory: View {
    @EnvironmentObject private var look: Look
    @EnvironmentObject private var link: MacLink
    var body: some View {
        List {
            if link.events.isEmpty { Text("Nothing yet").foregroundStyle(.secondary) }
            ForEach(link.events.reversed()) { event in
                VStack(alignment:.leading,spacing:3) {
                    Text(event.text)
                    Text(event.date.formatted(date:.omitted,time:.standard)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }.listRowBackground(look.surface)
            }
        }
        .navigationTitle("Connection history")
        .navigationBarTitleDisplayMode(.inline)
        .skinned()
    }
}

/// A song on its way from the Mac.
struct Fetching: View {
    let song: MacSong
    @State private var part = 0.0
    var body: some View {
        HStack(spacing:8) {
            Image(systemName:"desktopcomputer")
            Text(part > 0 ? "Getting it from your Mac · \(Int(part * 100))%" : "Getting it from your Mac…").monospacedDigit()
        }
        .font(.caption).foregroundStyle(.secondary)
        .task(id:song.name) {
            part = 0
            while !Task.isCancelled {
                part = await MacSongs.shared.progress(song) ?? 0
                try? await Task.sleep(nanoseconds:250_000_000)
            }
        }
    }
}

/// The Mac's list on its way, or why it isn't.
struct ShelfStatus: View {
    @EnvironmentObject private var link: MacLink
    var body: some View {
        if let part = link.shelfProgress {
            ProgressView(value:part,total:1) { Text("Getting the list from \(link.mac?.name ?? "your Mac")…").font(.caption) }
        } else if link.phase == .ready { HStack(spacing:12) { ProgressView(); Text("Opening the Mac’s library…") } }
        else { LinkStatus() }
    }
}

/// In Settings, in place of the music folders while the Mac's library is showing.
struct MacShelfSection: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var keeper: Keeper
    @State private var confirm = false
    @State private var kept: Int64 = 0
    @EnvironmentObject private var link: MacLink
    @EnvironmentObject private var library: Library
    var body: some View {
        Section {
            Button("Update the list") { link.getShelf() }.disabled(link.phase != .ready || link.shelfProgress != nil)
            if let covers = link.coversDone {
                ProgressView(value:Double(covers.done),total:Double(max(covers.of,1))) {
                    Text("Downloading covers · \(covers.done.formatted()) of \(covers.of.formatted())").font(.caption.monospacedDigit())
                }
                Button("Stop") { link.stopCovers() }
            } else {
                Button("Download the full list and all covers") {
                    guard let root = library.root, let date = library.date else { return }
                    link.getShelf()
                    link.getCovers(library.shelf.albums,root:root,stamp:date) { [weak library] in library?.morePictures() }
                }.disabled(link.phase != .ready)
            }
            if !keeper.isEmpty {
                NavigationLink { KeptView() } label: { LabeledContent("Kept on this iPhone",value:ByteCountFormatter.string(fromByteCount:keeper.size,countStyle:.file)) }
                Button("Take them all off",role:.destructive) { confirm = true }
                    .confirmationDialog("Take every kept album off this iPhone?",isPresented:$confirm,titleVisibility:.visible) {
                        Button("Take them all off",role:.destructive) { keeper.removeAll() }
                        Button("Cancel",role:.cancel) {}
                    } message: { Text("The files on your Mac aren’t touched.") }
            }
            if kept > 0 {
                LabeledContent("Played lately",value:ByteCountFormatter.string(fromByteCount:kept,countStyle:.file))
                Button("Clear them") { Task { await MacSongs.shared.clear(); kept = 0 } }.disabled(player.playing || player.loading)
            }
        } header: { Text("Library from the Mac") } footer: {
            Text("The list updates each time this iPhone finds your Mac. Covers arrive as you scroll, or all at once with the button. Keep Mizzle open while they download. Songs you’ve played lately stay for a while, up to 3 GB, and the oldest make way for new ones. Albums you keep go in From the Mac, in Mizzle’s own folder in the Files app, and stay until you take them off.")
        }
        .task { kept = await MacSongs.shared.size() }
    }
}

struct PairView: View {
    /// From the welcome screen, where the Mac's library is what's wanted.
    var first = false
    @EnvironmentObject private var look: Look
    @EnvironmentObject private var link: MacLink
    @EnvironmentObject private var stage: Stage
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Form { Group { content }.listRowBackground(look.surface) }
            .navigationTitle("Pair with your Mac")
            .navigationBarTitleDisplayMode(.inline)
            .skinned()
            .toolbar { ToolbarItem(placement:.topBarLeading) { if first { Button("Cancel") { dismiss() } } } }
            .onAppear { if link.pairing == .off { link.startPairing() } }
            .onDisappear { link.stopPairing() }
    }
    @ViewBuilder private var content: some View {
        switch link.pairing {
        case .off, .looking:
            Section("On your Mac") {
                Text("1. Open Mizzle Audio, then Options.")
                Text("2. Under iPhone remote, turn on Let an iPhone control Mizzle Audio.")
                Text("3. Click Pair an iPhone.")
            }
            Section {
                ForEach(link.found) { mac in
                    Button { link.pair(with:mac) } label: { Label(mac.name,systemImage:"desktopcomputer") }
                }
                if link.found.isEmpty { HStack(spacing:12) { ProgressView(); Text("Looking for your Mac…").foregroundStyle(.secondary) } }
            } header: { Text("Then choose it here") } footer: { Text("Both need to be on the same Wi-Fi.") }
        case .connecting(let name):
            Section { HStack(spacing:12) { ProgressView(); Text("Connecting to \(name)…") } }
        case .number(let number):
            Section {
                VStack(spacing:14) {
                    Text(number).font(.system(size:46,weight:.bold,design:.rounded).monospacedDigit()).accessibilityLabel(number)
                    Text("Does your Mac show the same number? If it does, click Allow on the Mac.").multilineTextAlignment(.center)
                    Text("If it’s different, click Don’t Allow.").font(.footnote).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity).padding(.vertical,16)
            }
        case .done(let name):
            Section {
                Label("Paired with \(name)",systemImage:"checkmark.circle.fill").foregroundStyle(Color.green)
                Button(first ? "Get my Mac’s library" : "Show the Mac’s library here") {
                    dismiss()
                    link.stopPairing()
                    link.getShelf()
                }
                if !first { Button("Open the remote") { dismiss(); link.stopPairing(); link.onMac = true; stage.wantsPlayer = true } }
            }
        case .failed(let why):
            Section {
                Text(why)
                Button("Try again") { link.startPairing() }
            }
        }
    }
}
