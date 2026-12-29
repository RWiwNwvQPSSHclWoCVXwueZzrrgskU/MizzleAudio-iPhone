import SwiftUI

struct ToneControls: View {
    @EnvironmentObject private var look: Look
    @EnvironmentObject private var player: Player
    @State private var group = 0
    /// The band being typed in. -1 is the preamp.
    @State private var target = 0
    @State private var typing = false
    @State private var entry = ""
    private static let gainRange = -12.0...12.0
    private static let trimRange = -12.0...0.0
    var body: some View {
        ScrollView {
            VStack(spacing:18) {
                if player.perOutput && !player.outputName.isEmpty {
                    Label("Sound for \(player.outputName)",systemImage:"hifispeaker.fill")
                        .font(.footnote.weight(.semibold)).foregroundStyle(look.accent).frame(maxWidth:.infinity,alignment:.leading)
                }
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
                graph
                Picker("Frequencies",selection:$group) {
                    Text("Bass").tag(0)
                    Text("Midrange").tag(1)
                    Text("Treble").tag(2)
                }.pickerStyle(.segmented)
                Text("Slide, or use − and + for half a dB at a time. Tap a number to type it.")
                    .font(.footnote).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
                VStack(spacing:6) {
                    ForEach(group*8..<(group+1)*8,id:\.self) { i in
                        band(i)
                    }
                }
                Divider()
                Toggle("Auto headroom",isOn:$player.tone.autoHeadroom)
                row("Preamp",width:62,value:player.tone.trim,range:Self.trimRange,index:-1) { player.tone.trim = $0 }
                if player.tone.autoHeadroom && Double(player.tone.preamp) != player.tone.trim {
                    HStack {
                        Text("With auto headroom")
                        Spacer()
                        Text(Sound.text(Double(player.tone.preamp)) + " dB").monospacedDigit()
                    }.font(.footnote).foregroundStyle(.secondary)
                }
                Text("Auto headroom turns the music down just enough for the boosts, so loud parts don’t crackle. Start with a low listening volume.")
                    .font(.footnote).foregroundStyle(.secondary)
                Divider()
                Toggle("Separate sound for each output",isOn:$player.perOutput)
                Text("Your headphones, car and iPhone speaker each remember their own equaliser and Midnight. Something new starts with the sound you have at the time.")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding()
        }
        .navigationTitle("Equaliser")
        .skinned()
        .alert(target < 0 ? "Preamp" : "\(Sound.label(target)) Hz",isPresented:$typing) {
            TextField("0.0",text:$entry).keyboardType(.numbersAndPunctuation)
            Button("Set") { finish(entry) }
            Button("Set to 0") { finish("0") }
            Button("Cancel",role:.cancel) {}
        } message: { Text(target < 0 ? "From −12 to 0 dB" : "From −12 to +12 dB") }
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

    private var graph: some View {
        VStack(spacing:4) {
            HStack(alignment:.top,spacing:8) {
                VStack(alignment:.trailing,spacing:0) {
                    Text("+12")
                    Spacer(minLength:0)
                    Text("0")
                    Spacer(minLength:0)
                    Text("−12")
                }.frame(width:28,height:78,alignment:.trailing)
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
            }
            HStack {
                Text(Sound.label(0))
                Spacer()
                Text(Sound.label(8))
                Spacer()
                Text(Sound.label(16))
                Spacer()
                Text(Sound.label(23))
            }.padding(.leading,36)
        }
        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        .accessibilityHidden(true).padding(14).background(look.surface,in:RoundedRectangle(cornerRadius:16))
    }

    private func band(_ i: Int) -> some View {
        row(Sound.label(i),width:44,value:player.tone.gains[i],range:Self.gainRange,index:i) { player.tone.gains[i] = $0 }
    }

    /// A name, a button either side of the slider, and the number.
    private func row(_ name: String, width: CGFloat, value: Double, range: ClosedRange<Double>, index: Int,
                     set: @escaping (Double) -> Void) -> some View {
        let spoken = index < 0 ? name : "\(Int(Sound.frequencies[index])) Hz"
        return HStack(spacing:4) {
            Text(name).frame(width:width,alignment:.leading).lineLimit(1).minimumScaleFactor(0.7)
            step("minus",spoken + " down",value > range.lowerBound) { set(Sound.half(value-0.5,in:range)) }
            // Since iOS 26 the slider ignores the size of its steps, so the rounding is done here.
            Slider(value:Binding(get:{ value },set:{ set(Sound.half($0,in:range)) }),in:range).accessibilityLabel(spoken)
            step("plus",spoken + " up",value < range.upperBound) { set(Sound.half(value+0.5,in:range)) }
            Button { entry = value == 0 ? "" : Sound.text(value); target = index; typing = true } label: {
                Text(Sound.text(value)).lineLimit(1).frame(width:54,height:34)
                    .background(look.surface,in:RoundedRectangle(cornerRadius:8))
            }.accessibilityLabel("\(spoken), \(Sound.text(value)) dB. Type a number")
        }.font(.callout.monospacedDigit())
    }
    private func step(_ symbol: String, _ name: String, _ on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action:act) { Image(systemName:symbol).font(.callout.bold()).frame(width:34,height:40).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(on ? look.accent : Color.secondary.opacity(0.4)).disabled(!on)
            .buttonRepeatBehavior(.enabled)
            .accessibilityLabel(name)
    }
    private func finish(_ text: String) {
        if target < 0 { if let value = Sound.typed(text,in:Self.trimRange) { player.tone.trim = value } }
        else if let value = Sound.typed(text,in:Self.gainRange) { player.tone.gains[target] = value }
    }
}
