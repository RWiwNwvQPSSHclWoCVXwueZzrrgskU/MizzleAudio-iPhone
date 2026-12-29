import SwiftUI

struct ToneControls: View {
    @EnvironmentObject private var look: Look
    @EnvironmentObject private var player: Player
    @State private var group = 0
    var body: some View {
        ScrollView {
            VStack(spacing:18) {
                VStack(alignment:.leading,spacing:6) {
                    Toggle(isOn:$player.midnight) { Label("Midnight",systemImage:"moon.stars.fill") }.font(.headline)
                    Text(player.midnight ? "Deep bass and bright treble, with quiet parts brought up and loud parts held back. Changes here belong to Midnight. Switch it off for your usual sound."
                                         : "For late listening. Deep bass and bright treble, with quiet parts brought up and loud parts held back. Your usual sound comes back when you switch it off.")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(14).background(look.surface,in:RoundedRectangle(cornerRadius:16))
                if !player.midnight {
                    Toggle("Equaliser", isOn:$player.tone.enabled).font(.headline)
                    presetMenu
                }
                HStack(alignment:.bottom,spacing:3) {
                    ForEach(0..<24,id:\.self) { i in
                        GeometryReader { geo in
                            let gain = player.tone.gains[i]
                            let height = abs(gain)*3+2
                            Capsule().fill(i/8 == group ? look.accent : Color.secondary.opacity(0.45))
                                .frame(height:CGFloat(height)).offset(y:CGFloat(gain > 0 ? 39-height : 38))
                        }.frame(height:78)
                    }
                }.background { Rectangle().fill(.white.opacity(0.2)).frame(height:1) }
                    .accessibilityHidden(true).padding(14).background(look.surface,in:RoundedRectangle(cornerRadius:16))
                Picker("Frequencies",selection:$group) {
                    Text("Bass").tag(0)
                    Text("Midrange").tag(1)
                    Text("Treble").tag(2)
                }.pickerStyle(.segmented)
                VStack(spacing:6) {
                    ForEach(group*8..<(group+1)*8,id:\.self) { i in
                        band(i)
                    }
                }
                Divider()
                Toggle("Auto headroom",isOn:$player.tone.autoHeadroom)
                HStack {
                    Text("Preamp").font(.subheadline)
                    Slider(value:$player.tone.trim,in: -12...0,step:0.5)
                    Text(String(format:"%.1f dB",Double(player.tone.preamp))).font(.caption.monospacedDigit())
                }
                Text("Auto headroom turns the music down just enough for the boosts, so loud parts don’t crackle. Start with a low listening volume.")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding()
        }
        .navigationTitle("Equaliser")
        .skinned()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Reset") {
                    player.tone = player.midnight ? .midnight : Sound()
                    group = 0
                }
                .accessibilityHint(player.midnight ? "Puts Midnight back to how it came." : "Turns the equaliser off, flattens all bands and restores the preamp and auto headroom.")
            }
        }
    }

    private var presetMenu: some View {
        let current = player.tone.preset
        return Menu {
            Section("Party mixes") {
                presetButtons([.party, .techno, .dance], current: current)
            }
            Section("More presets") {
                presetButtons(EQPreset.allCases.filter { ![EQPreset.party, .techno, .dance].contains($0) },
                              current: current)
            }
        } label: {
            HStack(spacing: 10) {
                Text("Preset").foregroundStyle(.primary)
                Spacer(minLength: 4)
                Text(current?.rawValue ?? "Custom").fontWeight(.medium)
                Image(systemName: "chevron.up.chevron.down").font(.caption.bold())
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(look.surface, in: RoundedRectangle(cornerRadius: 14))
        }
        .accessibilityLabel("Equaliser preset")
        .accessibilityValue(current?.rawValue ?? "Custom")
        .accessibilityHint("Selecting a preset turns on the equaliser and auto headroom.")
    }

    private func presetButtons(_ presets: [EQPreset], current: EQPreset?) -> some View {
        ForEach(presets) { preset in
            Button {
                player.tone = player.tone.applying(preset)
            } label: {
                if current == preset {
                    Label(preset.rawValue, systemImage: "checkmark")
                } else {
                    Text(preset.rawValue)
                }
            }
        }
    }

    private func band(_ i: Int) -> some View {
        HStack(spacing:10) {
            Text(Sound.label(i)).frame(width:46,alignment:.trailing)
            Slider(value:Binding(get:{ player.tone.gains[i] },set:{ player.tone.gains[i] = $0 }),
                   in: -12...12,step:0.5).accessibilityLabel("\(Int(Sound.frequencies[i])) Hz")
            Button { player.tone.gains[i] = 0 } label: {
                Text(String(format:"%+.1f",player.tone.gains[i])).frame(width:48,height:40)
            }.accessibilityLabel("Reset \(Sound.label(i)) Hz")
        }.font(.callout.monospacedDigit())
    }
}
