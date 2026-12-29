import SwiftUI
import AVKit
import MediaPlayer

struct Cover: View {
    @EnvironmentObject private var look: Look
    @EnvironmentObject private var player: Player
    var body: some View {
        look.surface.aspectRatio(1, contentMode:.fit).overlay {
            if let art = player.cover { Image(uiImage:art).resizable().scaledToFill() }
            else { Image("MizzleMark").resizable().scaledToFit() }
        }.clipped()
    }
}

struct MiniPlayer: View {
    var open: () -> Void
    @EnvironmentObject private var look: Look
    @EnvironmentObject private var player: Player
    var body: some View {
        VStack(spacing:0) {
            Divider()
            HStack(spacing:10) {
                Button(action:open) {
                    HStack(spacing:12) {
                        Cover().frame(width:44,height:44).clipShape(RoundedRectangle(cornerRadius:7))
                        VStack(alignment:.leading,spacing:3) {
                            Text(player.title).font(.subheadline.bold()).lineLimit(1)
                            Text(player.artist.isEmpty ? player.album : player.artist)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength:0)
                    }.contentShape(Rectangle())
                }
                Button { player.toggle() } label: {
                    if player.loading { ProgressView().frame(width:40,height:44) }
                    else { Image(systemName:player.playing ? "pause.fill" : "play.fill").font(.title2).frame(width:40,height:44) }
                }.accessibilityLabel(player.playing ? "Pause" : "Play")
                Button { player.advance() } label: { Image(systemName:"forward.fill").font(.title2).frame(width:40,height:44) }
                    .accessibilityLabel("Next track")
            }.buttonStyle(.plain).padding(.horizontal,14).padding(.vertical,9)
        }
        .background {
            ZStack {
                Color.black
                look.accent.opacity(look.skin == .mizzle || look.skin == .black ? 0.1 : 0.17)
            }.ignoresSafeArea()
        }
    }
}

struct RoutePicker: UIViewRepresentable {
    let accent: Color
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = UIColor(accent)
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) { view.activeTintColor = UIColor(accent) }
}

struct Volume: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView()
        view.showsRouteButton = false
        return view
    }
    func updateUIView(_ view: MPVolumeView, context: Context) {}
}

private struct Scrub: View {
    @ObservedObject var clock: PlayClock
    let duration: Double
    let seek: (Double) -> Void
    @State private var preview: Double?
    @State private var pause: Task<Void,Never>?
    @State private var last: (place: Double, at: Date)?
    // Since iOS 26 the slider doesn't always say when it has been let go, or says so before its last move.
    // So the song also follows once the bar has been still for a moment.
    private func move(to target: Double, from shown: Double) {
        guard duration > 0, abs(target-shown) > 0.05 else { return }
        if let last, abs(last.place-target) < 0.5, Date().timeIntervalSince(last.at) < 1 { return }
        preview = target
        pause?.cancel()
        pause = Task { @MainActor in
            do { try await Task.sleep(nanoseconds:400_000_000) } catch { return }
            settle()
        }
    }
    private func settle() {
        pause?.cancel()
        pause = nil
        guard let target = preview else { return }
        preview = nil
        last = (target,Date())
        seek(target)
    }
    static func time(_ seconds: Double) -> String {
        let n = Int(max(0,seconds))
        if n >= 3600 { return String(format:"%d:%02d:%02d",n/3600,n/60%60,n%60) }
        return String(format:"%d:%02d",n/60,n%60)
    }
    var body: some View {
        let value = min(duration,preview ?? clock.seconds)
        VStack(spacing:0) {
            Slider(value:Binding(get:{ value },set:{ move(to:$0,from:value) }),in:0...max(1,duration),onEditingChanged:{ editing in
                if !editing { settle() }
            }).accessibilityLabel("Playback position").disabled(duration <= 0)
            HStack { Text(Self.time(value)); Spacer(); Text("−"+Self.time(duration-value)) }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

struct PlayingView: View {
    /// Over the library on a phone, or beside it or instead of it on an open iPhone Duo.
    enum Place { case sheet, beside, full }
    var place = Place.sheet
    @EnvironmentObject private var look: Look
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var stage: Stage
    @Environment(\.dismiss) private var dismiss
    @State private var queueVisible = false
    @State private var adding: Adding?
    var body: some View {
        GeometryReader { geo in
            if player.track == nil && place != .sheet { nothing }
            else if place == .full && geo.size.width > geo.size.height {
                // The cover on one side of the fold, everything else on the other.
                let left = stage.room.half(onLeft:true)
                HStack(spacing:0) {
                    cover(min(left-48,geo.size.height-48)).frame(width:left,height:geo.size.height)
                    ScrollView {
                        VStack(spacing:22) { header; details }
                            .padding(.horizontal,28).padding(.vertical,20)
                            .frame(minHeight:geo.size.height)
                    }
                }
            } else {
                ScrollView {
                    VStack(spacing:18) {
                        header
                        cover(min(geo.size.width-60,max(185,geo.size.height-432)))
                        details
                    }.padding(.horizontal,24).padding(.vertical,20)
                }
            }
        }
        .background {
            ZStack {
                Color(red:0.082,green:0.09,blue:0.11)
                look.backdrop
                if let image = player.cover {
                    Color.clear.overlay { Image(uiImage:image).resizable().scaledToFill().blur(radius:65).opacity(0.32) }.clipped()
                }
                LinearGradient(colors:[.clear,.black.opacity(0.85)],startPoint:.top,endPoint:.bottom)
            }.ignoresSafeArea()
        }
        .tint(look.accent)
        .sheet(isPresented:$queueVisible) { QueueView() }
        .sheet(item:$adding) { PlaylistPicker(adding:$0) }
        .onChange(of:player.error) { _, error in if error != nil && place == .sheet { dismiss() } }
    }
    private var nothing: some View {
        VStack(spacing:16) {
            header
            Spacer()
            Image("MizzleMark").resizable().frame(width:84,height:84).clipShape(RoundedRectangle(cornerRadius:20,style:.continuous))
            Text("Nothing playing").font(.title3.bold())
            Text("Choose an album or a song to start.").font(.callout).foregroundStyle(.secondary)
            Spacer()
        }.padding(.horizontal,24).padding(.vertical,20).frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    private func key(_ name: String, _ symbol: String, _ act: @escaping () -> Void) -> some View {
        Button(action:act) { Image(systemName:symbol).frame(width:40,height:44).contentShape(Rectangle()) }.accessibilityLabel(name)
    }
    private var header: some View {
        HStack(spacing:0) {
            switch place {
            case .sheet: key("Close player","chevron.down") { dismiss() }
            case .beside:
                key("Show all albums","square.grid.2x2") { stage.show(.albums) }
                key("Swap sides","arrow.left.arrow.right") { withAnimation(.easeInOut(duration:0.25)) { stage.playerOnLeft.toggle() } }
            case .full: key("Show all albums","square.grid.2x2") { stage.show(.albums) }
            }
            Spacer(minLength:4)
            Text("NOW PLAYING").font(.caption.bold()).tracking(2).lineLimit(1).minimumScaleFactor(0.6)
            Spacer(minLength:4)
            if place == .beside && player.track != nil {
                key("Fill the screen","arrow.up.left.and.arrow.down.right") { stage.show(.player) }
            }
            if place == .full { key("Show the library","rectangle.split.2x1") { stage.show(.split) } }
            key("Up next","list.bullet") { queueVisible = true }
        }.tint(.white)
    }
    @ViewBuilder private func cover(_ side: CGFloat) -> some View {
        let art = Cover().frame(width:max(0,side))
            .clipShape(RoundedRectangle(cornerRadius:19,style:.continuous)).shadow(radius:22,y:12)
        if place == .sheet { art }
        else {
            Button { stage.show(place == .full ? .split : .player) } label: { art }.buttonStyle(.plain)
                .accessibilityLabel(place == .full ? "Show the library" : "Fill the screen")
        }
    }
    @ViewBuilder private var details: some View {
        VStack(spacing:5) {
            Text(player.title).font(.title2.bold()).lineLimit(2)
            if !player.artist.isEmpty { Text(player.artist).font(.headline).foregroundStyle(look.accent) }
            Text(player.album).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            if let from = player.continued {
                Button { player.fromStart() } label: {
                    Label("Carried on from \(Scrub.time(from)). Start again?",systemImage:"arrow.counterclockwise").font(.caption.weight(.semibold))
                }.padding(.top,4)
            }
        }.multilineTextAlignment(.center)
        Scrub(clock:player.clock,duration:player.duration,seek:player.seek).id(player.track?.id)
        controls
        HStack {
            Image(systemName:"speaker.fill")
            Volume().frame(height:26).offset(y:4)
            Image(systemName:"speaker.wave.3.fill")
        }.foregroundStyle(.secondary).font(.caption)
        HStack {
            RoutePicker(accent:look.accent).frame(width:44,height:44)
            Spacer()
            Text(player.format).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
            Spacer()
            Button { player.midnight.toggle() } label: {
                Image(systemName:player.midnight ? "moon.stars.fill" : "moon.stars").font(.title2).frame(width:44,height:44)
                    .foregroundStyle(player.midnight ? look.accent : Color.secondary)
            }.accessibilityLabel(player.midnight ? "Midnight on" : "Midnight off")
            sleepMenu
            if let current = player.track {
                Button { adding = Adding(songs:[current],name:player.title) } label: {
                    Image(systemName:"text.badge.plus").font(.title2).frame(width:44,height:44).foregroundStyle(.secondary)
                }.accessibilityLabel("Add to playlist")
                Button { library.star(current) } label: {
                    Image(systemName:library.favourites.contains(current.path) ? "heart.fill" : "heart")
                        .font(.title2).frame(width:44,height:44)
                }.accessibilityLabel("Toggle favourite")
            }
        }
    }
    private var sleepMenu: some View {
        let on = player.sleepAt != nil || player.sleepAfterSong
        return Menu {
            if on {
                Section {
                    if let time = player.sleepAt { Text("Stops at \(time.formatted(date:.omitted,time:.shortened))") }
                    else { Text("Stops after this song") }
                    Button("Turn off",systemImage:"xmark") { player.stopSleep() }
                }
            }
            Section("Stop playing") {
                Button("At the end of this song") { player.sleepAtEnd() }
                ForEach([15,30,45,60,90],id:\.self) { minutes in
                    Button("In \(minutes) minutes") { player.sleep(minutes:minutes) }
                }
            }
        } label: {
            Image(systemName:"timer").font(.title2).frame(width:44,height:44)
                .foregroundStyle(on ? look.accent : Color.secondary)
        }.accessibilityLabel(on ? "Sleep timer on" : "Sleep timer")
    }
    /// Red on every skin, so it's plain to see when it's on.
    private func onOff(_ symbol: String, _ on: Bool) -> some View {
        let red = Color(red:1,green:0.27,blue:0.23)
        return Image(systemName:symbol).fontWeight(on ? .bold : .regular).frame(width:38,height:38)
            .foregroundStyle(on ? red : Color.secondary)
            .background(on ? red.opacity(0.2) : Color.clear,in:Circle())
            .frame(height:44).contentShape(Rectangle())
    }
    private var controls: some View {
        HStack {
            Button { player.shuffleQueue() } label: {
                onOff("shuffle",player.shuffled)
            }.accessibilityLabel(player.shuffled ? "Shuffle on" : "Shuffle off")
            Spacer()
            Button { player.previous() } label: { Image(systemName:"backward.fill").font(.title).frame(height:48) }
                .accessibilityLabel("Previous")
            Spacer()
            Button { player.toggle() } label: {
                ZStack {
                    Circle().fill(look.accent).frame(width:68,height:68)
                    if player.loading { ProgressView().tint(.black) }
                    else { Image(systemName:player.playing ? "pause.fill" : "play.fill").font(.title).foregroundStyle(.black) }
                }
            }.accessibilityLabel(player.playing ? "Pause" : "Play")
            Spacer()
            Button { player.advance() } label: { Image(systemName:"forward.fill").font(.title).frame(height:48) }
                .accessibilityLabel("Next")
            Spacer()
            Button { player.repeatMode = player.repeatMode.next } label: {
                onOff(player.repeatMode == .one ? "repeat.1" : "repeat",player.repeatMode != .off)
            }.accessibilityLabel("Repeat \(player.repeatMode.rawValue)")
        }.buttonStyle(.plain).font(.title3)
    }
}

struct QueueView: View {
    @EnvironmentObject private var look: Look
    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(player.queue.indices.dropFirst(player.index)),id:\.self) { index in
                    let item = player.queue[index]
                    Button {
                        player.select(index)
                        dismiss()
                    } label: {
                        Label(item.title,systemImage:index == player.index ? "waveform" : "music.note")
                            .foregroundStyle(index == player.index ? look.accent : Color.primary)
                    }
                    .listRowBackground(Color.clear)
                    .swipeActions {
                        if index > player.index { Button("Remove",role:.destructive) { player.remove(at:index) } }
                    }
                }
            }.listStyle(.plain).skinned().navigationTitle("Up Next")
                .toolbar { Button("Done") { dismiss() } }
        }
    }
}
