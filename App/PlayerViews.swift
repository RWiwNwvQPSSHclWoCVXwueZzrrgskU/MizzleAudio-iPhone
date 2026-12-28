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
    private func time(_ seconds: Double) -> String {
        let n = Int(max(0,seconds))
        if n >= 3600 { return String(format:"%d:%02d:%02d",n/3600,n/60%60,n%60) }
        return String(format:"%d:%02d",n/60,n%60)
    }
    var body: some View {
        let value = min(duration,preview ?? clock.seconds)
        VStack(spacing:0) {
            Slider(value:Binding(get:{ value },set:{ preview = $0 }),in:0...max(1,duration),onEditingChanged:{ editing in
                if !editing, let target = preview { seek(target); preview = nil }
            }).accessibilityLabel("Playback position").disabled(duration <= 0)
            HStack { Text(time(value)); Spacer(); Text("−"+time(duration-value)) }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

struct PlayingView: View {
    @EnvironmentObject private var look: Look
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var queueVisible = false
    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let image = player.cover {
                    Image(uiImage:image).resizable().scaledToFill()
                        .frame(width:geo.size.width,height:geo.size.height).clipped().blur(radius:65).opacity(0.32)
                }
                LinearGradient(colors:[.clear,.black.opacity(0.85)],startPoint:.top,endPoint:.bottom)
                ScrollView {
                    VStack(spacing:18) {
                        HStack {
                            Button { dismiss() } label: { Image(systemName:"chevron.down").frame(width:44,height:44) }
                                .accessibilityLabel("Close player")
                            Spacer()
                            Text("NOW PLAYING").font(.caption.bold()).tracking(2)
                            Spacer()
                            Button { queueVisible = true } label: { Image(systemName:"list.bullet").frame(width:44,height:44) }
                                .accessibilityLabel("Up next")
                        }.tint(.white)
                        Cover().frame(width:min(geo.size.width-60,max(185,geo.size.height-432)))
                            .clipShape(RoundedRectangle(cornerRadius:19,style:.continuous)).shadow(radius:22,y:12)
                        VStack(spacing:5) {
                            Text(player.title).font(.title2.bold()).lineLimit(2)
                            if !player.artist.isEmpty { Text(player.artist).font(.headline).foregroundStyle(look.accent) }
                            Text(player.album).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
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
                            Text(player.format).font(.caption.monospaced()).foregroundStyle(.secondary)
                            Spacer()
                            sleepMenu
                            if let current = player.track {
                                Button { library.star(current) } label: {
                                    Image(systemName:library.favourites.contains(current.path) ? "heart.fill" : "heart")
                                        .font(.title2).frame(width:44,height:44)
                                }.accessibilityLabel("Toggle favourite")
                            }
                        }
                    }.padding(.horizontal,24).padding(.vertical,20)
                }
            }
        }
        .background { look.backdrop.ignoresSafeArea() }
        .background(Color(red:0.082,green:0.09,blue:0.11))
        .tint(look.accent)
        .sheet(isPresented:$queueVisible) { QueueView() }
        .onChange(of:player.error) { _, error in if error != nil { dismiss() } }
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
            Image(systemName:on ? "moon.fill" : "moon").font(.title2).frame(width:44,height:44)
                .foregroundStyle(on ? look.accent : Color.secondary)
        }.accessibilityLabel(on ? "Sleep timer on" : "Sleep timer")
    }
    private var controls: some View {
        HStack {
            Button { player.shuffleQueue() } label: { Image(systemName:"shuffle").frame(width:36,height:44) }
                .foregroundStyle(player.shuffled ? look.accent : Color.secondary).accessibilityLabel("Shuffle")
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
                Image(systemName:player.repeatMode == .one ? "repeat.1" : "repeat").frame(width:36,height:44)
            }.foregroundStyle(player.repeatMode == .off ? Color.secondary : look.accent)
                .accessibilityLabel("Repeat \(player.repeatMode.rawValue)")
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
