import SwiftUI

struct InspectorView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let item = model.selectedItem {
            ItemInspector(item: item)
                .id(item.id)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(.tertiary)
                Text(model.items.isEmpty ? L("Adj hozzá fájlokat a kezdéshez") : L("Válassz ki egy fájlt a beállításokhoz"))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Időkód-mező ("1:23.5"), amely Enterre vagy a fókusz elvesztésekor érvényesíti az értéket.
struct TimeField: View {
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $text)
            .focused($focused)
            .multilineTextAlignment(.trailing)
            .onSubmit(commit)
            .onChange(of: focused) { if !focused { commit() } }
            .onChange(of: value) { if !focused { text = Fmt.timecode(value) } }
            .onAppear { text = Fmt.timecode(value) }
    }

    private func commit() {
        if let parsed = Fmt.parseTime(text) { value = clamp(parsed, range.lowerBound, range.upperBound) }
        text = Fmt.timecode(value)
    }
}

struct ItemInspector: View {
    @ObservedObject var item: QueueItem
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let info = item.info {
            VStack(spacing: 0) {
                Form {
                    outputSection(info)
                    if item.format.kind == .video { videoSection(info) }
                    if item.format.kind != .image, hasAudioOptions(info) { audioSection(info) }
                    if item.format.kind == .image { imageSection(info) }
                    if item.format.kind != .image, info.duration > 0 { trimSection(info) }
                    otherSection(info)
                }
                .formStyle(.grouped)
                .disabled(item.isBusy)
                Divider()
                SummaryCard(item: item, info: info)
            }
        } else {
            VStack(spacing: 10) {
                if case .unsupported(let message) = item.status {
                    Image(systemName: "questionmark.folder").font(.system(size: 34, weight: .light)).foregroundStyle(.tertiary)
                    Text(L("Ez a fájl nem alakítható át")).font(.headline)
                    Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                } else {
                    ProgressView()
                    Text(L("Fájl elemzése…")).foregroundStyle(.secondary)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Kerekítő kötés csúszkákhoz (a `step:` paraméter osztásjeleket rajzolna).
    private func rounded(_ binding: Binding<Double>, to step: Double = 1) -> Binding<Double> {
        Binding(get: { binding.wrappedValue }, set: { binding.wrappedValue = ($0 / step).rounded() * step })
    }

    // MARK: Kimenet

    @ViewBuilder
    private func outputSection(_ info: MediaInfo) -> some View {
        let kinds = Formats.targetKinds(for: info)
        Section {
            if kinds.count > 1 {
                Picker(L("Típus"), selection: Binding(get: { item.format.kind }, set: { item.setKind($0) })) {
                    ForEach(kinds) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Picker(L("Formátum"), selection: Binding(get: { item.settings.formatID }, set: { item.setFormat($0) })) {
                ForEach(Formats.available(item.format.kind)) { f in
                    Text(f.name).tag(f.id)
                }
            }
            LabeledContent(L("Gyors beállítás")) {
                Menu(L("Válassz…")) {
                    ForEach(QuickPreset.allCases) { preset in
                        Button(preset.title) {
                            var s = item.settings
                            preset.apply(to: &s, info: info)
                            item.settings = s
                        }
                    }
                }
                .fixedSize()
            }
        } header: {
            Text(L("Kimenet"))
        } footer: {
            Text(L(item.format.detail))
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Videó

    private func autoCodec(_ info: MediaInfo) -> VCodec? {
        guard let src = info.video.first else { return nil }
        var s = item.settings
        s.videoCodec = nil
        return Planner.chooseVideoCodec(src: src, format: item.format, settings: s, tools: .shared)
    }

    private func resolvedCodec(_ info: MediaInfo) -> VCodec? {
        guard let src = info.video.first else { return nil }
        return Planner.chooseVideoCodec(src: src, format: item.format, settings: item.settings, tools: .shared)
    }

    private var qualityModeBinding: Binding<QualityMode> {
        Binding(
            get: { item.settings.qualityMode },
            set: { mode in
                var s = item.settings
                // Értelmes kiinduló értékek a forrás alapján.
                if mode == .targetSize, s.qualityMode != .targetSize, let info = item.info {
                    let half = Double(info.fileSize) / 1_000_000 / 2
                    s.targetSizeMB = half >= 10 ? half.rounded() : max((half * 10).rounded() / 10, 0.1)
                }
                if mode == .bitrate, s.qualityMode != .bitrate, let b = item.info?.video.first?.bitrate {
                    s.videoBitrateKbps = max((b / 1000 / 2 / 50).rounded() * 50, 100)
                }
                s.qualityMode = mode
                item.settings = s
            }
        )
    }

    private func qualityHint(_ q: Double) -> String {
        if q >= 85 { return L("vizuálisan veszteségmentes") }
        if q >= 68 { return L("kiváló") }
        if q >= 52 { return L("jó") }
        if q >= 38 { return L("közepes") }
        return L("gyenge")
    }

    @ViewBuilder
    private func qualitySlider(hint: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(L("Kisebb fájl")).font(.caption).foregroundStyle(.secondary)
                Slider(value: rounded($item.settings.qualityPercent), in: 10...100)
                Text(L("Jobb minőség")).font(.caption).foregroundStyle(.secondary)
            }
            Text("\(Int(item.settings.qualityPercent))%" + (hint ? " – " + qualityHint(item.settings.qualityPercent) : ""))
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    @ViewBuilder
    private func videoSection(_ info: MediaInfo) -> some View {
        if let src = info.video.first {
            let format = item.format
            let codec = resolvedCodec(info)
            let short = min(src.width, src.height)
            Section(L("Videó")) {
                if !format.isGIF {
                    let codecs = Formats.availableVideoCodecs(format)
                    Picker(L("Kodek"), selection: $item.settings.videoCodec) {
                        Text(L("Automatikus ({1})", autoCodec(info)?.shortTitle ?? "–")).tag(VCodec?.none)
                        ForEach(codecs) { c in Text(c.title).tag(VCodec?.some(c)) }
                    }
                }
                Picker(L("Minőség"), selection: qualityModeBinding) {
                    if format.isGIF {
                        Text(L("Legjobb")).tag(QualityMode.source)
                        Text(L("Egyéni")).tag(QualityMode.constant)
                    } else {
                        Text(QualityMode.source.title).tag(QualityMode.source)
                        Text(QualityMode.constant.title).tag(QualityMode.constant)
                        if codec?.supportsBitrate ?? true {
                            Text(QualityMode.bitrate.title).tag(QualityMode.bitrate)
                            Text(QualityMode.targetSize.title).tag(QualityMode.targetSize)
                        }
                    }
                }
                switch item.settings.qualityMode {
                case .source:
                    EmptyView()
                case .constant:
                    qualitySlider(hint: !format.isGIF)
                case .bitrate:
                    TextField(L("Videó bitrátája (kb/s)"), value: $item.settings.videoBitrateKbps, format: .number.precision(.fractionLength(0)))
                        .multilineTextAlignment(.trailing)
                case .targetSize:
                    TextField(L("Célméret (MB)"), value: $item.settings.targetSizeMB, format: .number.precision(.fractionLength(0...1)))
                        .multilineTextAlignment(.trailing)
                }
                Picker(L("Felbontás"), selection: $item.settings.resolution) {
                    Text(L("Eredeti ({1}×{2})", src.width, src.height)).tag(0)
                    ForEach([2160, 1440, 1080, 720, 480, 360, 240].filter { $0 < short }, id: \.self) { p in
                        Text(p == 2160 ? "2160p (4K)" : "\(p)p").tag(p)
                    }
                    Text(L("Egyéni…")).tag(-1)
                }
                if item.settings.resolution == -1 {
                    LabeledContent(L("Befoglaló méret")) {
                        HStack(spacing: 6) {
                            TextField(L("Szélesség"), value: $item.settings.customWidth, format: .number.grouping(.never))
                                .labelsHidden()
                                .frame(width: 64)
                                .multilineTextAlignment(.trailing)
                            Text("×")
                            TextField(L("Magasság"), value: $item.settings.customHeight, format: .number.grouping(.never))
                                .labelsHidden()
                                .frame(width: 64)
                                .multilineTextAlignment(.trailing)
                            Text("px").foregroundStyle(.secondary)
                        }
                    }
                }
                Picker(L("Képkockasebesség"), selection: $item.settings.fps) {
                    Text(L("Eredeti ({1} fps)", Fmt.fps(src.fps))).tag(0.0)
                    ForEach([60.0, 50, 30, 25, 24, 20, 15, 12, 10, 5].filter { $0 < src.fps - 0.5 || src.fps <= 0 }, id: \.self) { f in
                        Text("\(Int(f)) fps").tag(f)
                    }
                }
                if !format.isGIF, let codec {
                    let softwareForSize = item.settings.qualityMode == .targetSize
                    if codec.hasHardware(.shared) {
                        Toggle(isOn: $item.settings.hardware) {
                            Text(L("Hardveres gyorsítás"))
                            Text(softwareForSize ? L("Célméretnél mindig szoftveres kódolás fut") : L("Sokkal gyorsabb, de valamivel nagyobb fájl"))
                        }
                        .disabled(softwareForSize)
                    }
                    let usesSoftware = !(codec.hasHardware(.shared) && item.settings.hardware) || softwareForSize
                    if codec.control == .crf, usesSoftware {
                        Picker(L("Kódolás sebessége"), selection: $item.settings.speed) {
                            ForEach(SpeedPreset.allCases) { Text($0.title).tag($0) }
                        }
                    }
                }
            }
        }
    }

    // MARK: Hang

    private func hasAudioOptions(_ info: MediaInfo) -> Bool {
        !info.audio.isEmpty && !Formats.availableAudioCodecs(item.format).isEmpty
    }

    private func trackTitle(_ a: AudioStream, number: Int) -> String {
        var t = L("{1}. sáv – {2} {3}", number, CodecNames.audio(a.codec), Fmt.channels(a.channels))
        if let lang = a.language { t += " (\(lang))" }
        return t
    }

    @ViewBuilder
    private func audioSection(_ info: MediaInfo) -> some View {
        let format = item.format
        let track = info.audio.first { $0.index == item.settings.audioTrack } ?? info.audio[0]
        let codec = Planner.chooseAudioCodec(src: track, format: format, settings: item.settings, tools: .shared)
        let codecs = Formats.availableAudioCodecs(format)
        Section(L("Hang")) {
            if format.kind == .video {
                Toggle(L("Hang eltávolítása"), isOn: $item.settings.removeAudio)
            }
            if !(format.kind == .video && item.settings.removeAudio) {
                if info.audio.count > 1 {
                    Picker(L("Hangsáv"), selection: $item.settings.audioTrack) {
                        Text(format.kind == .video && format.multiAudio ? L("Összes sáv ({1})", info.audio.count) : L("Első sáv")).tag(-1)
                        ForEach(Array(info.audio.enumerated()), id: \.element.index) { i, a in
                            Text(trackTitle(a, number: i + 1)).tag(a.index)
                        }
                    }
                }
                if codecs.count > 1 {
                    Picker(L("Kodek"), selection: $item.settings.audioCodec) {
                        Text(L("Automatikus")).tag(ACodec?.none)
                        ForEach(codecs) { c in Text(c.title).tag(ACodec?.some(c)) }
                    }
                }
                if let codec, !codec.isLossless {
                    Picker(L("Bitráta"), selection: $item.settings.audioBitrateKbps) {
                        Text(L("Automatikus")).tag(0)
                        ForEach(codec.bitrates.reversed(), id: \.self) { b in Text("\(b) kb/s").tag(b) }
                    }
                } else if let codec, codec.isLossless {
                    Picker(L("Bitmélység"), selection: $item.settings.audioBitDepth) {
                        Text(L("Automatikus")).tag(0)
                        Text("16 bit").tag(16)
                        Text("24 bit").tag(24)
                        if codec == .pcm, !format.pcmBigEndian { Text(L("32 bit (lebegőpontos)")).tag(32) }
                    }
                }
                Picker(L("Csatornák"), selection: $item.settings.audioChannels) {
                    Text(L("Eredeti ({1})", Fmt.channels(track.channels))).tag(0)
                    if track.channels > 6 { Text("5.1").tag(6) }
                    if track.channels > 2 { Text(L("Sztereó")).tag(2) }
                    if track.channels > 1 { Text(L("Monó")).tag(1) }
                }
                Picker(L("Mintavételezés"), selection: $item.settings.audioSampleRate) {
                    Text(L("Eredeti ({1})", Fmt.sampleRate(track.sampleRate))).tag(0)
                    ForEach([96000, 48000, 44100, 32000, 22050, 16000, 11025, 8000].filter { $0 < track.sampleRate }, id: \.self) { r in
                        Text(Fmt.sampleRate(r)).tag(r)
                    }
                }
            }
        }
    }

    // MARK: Kép

    @ViewBuilder
    private func imageSection(_ info: MediaInfo) -> some View {
        let format = item.format
        Section(L("Kép")) {
            if info.kind == .video, info.duration > 0 {
                LabeledContent(L("Képkocka időpontja")) {
                    TimeField(title: L("Időpont"), value: $item.settings.frameTime, range: 0...info.duration)
                        .labelsHidden()
                        .frame(width: 90)
                }
                Slider(value: $item.settings.frameTime, in: 0...info.duration)
            }
            if format.id == "webp" {
                Picker(L("Tömörítés"), selection: $item.settings.imageLossless) {
                    Text(L("Automatikus")).tag(-1)
                    Text(L("Veszteséges")).tag(0)
                    Text(L("Veszteségmentes")).tag(1)
                }
            }
            if format.imageLossy, !ImageEngine.usesLossless(info: info, settings: item.settings, format: format) || item.settings.imageQuality > 0 {
                Toggle(isOn: Binding(
                    get: { item.settings.imageQuality == 0 },
                    set: { item.settings.imageQuality = $0 ? 0 : ImageEngine.quality(settings: item.settings, format: format) }
                )) {
                    Text(L("Automatikus minőség"))
                    Text(L("A formátum legjobb, még észszerű minősége ({1}%)", Int(ImageEngine.quality(settings: ConversionSettings(formatID: format.id), format: format))))
                }
                if item.settings.imageQuality > 0 {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(L("Kisebb fájl")).font(.caption).foregroundStyle(.secondary)
                            Slider(value: rounded($item.settings.imageQuality), in: 5...100)
                            Text(L("Jobb minőség")).font(.caption).foregroundStyle(.secondary)
                        }
                        Text("\(Int(item.settings.imageQuality))%")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
            if format.squareSizes == nil {
                Picker(L("Átméretezés"), selection: $item.settings.resizeMode) {
                    ForEach(ImageResizeMode.allCases) { Text($0.title).tag($0) }
                }
                switch item.settings.resizeMode {
                case .none:
                    EmptyView()
                case .percent:
                    LabeledContent(L("Méret")) {
                        HStack(spacing: 8) {
                            Slider(value: rounded($item.settings.resizePercent, to: 5), in: 5...200)
                            Text("\(Int(item.settings.resizePercent))%").monospacedDigit().frame(width: 44, alignment: .trailing)
                        }
                    }
                case .longEdge:
                    LabeledContent(L("Hosszabb oldal")) {
                        HStack(spacing: 6) {
                            TextField(L("Hosszabb oldal"), value: $item.settings.resizeWidth, format: .number.grouping(.never))
                                .labelsHidden()
                                .frame(width: 70)
                                .multilineTextAlignment(.trailing)
                            Text("px").foregroundStyle(.secondary)
                        }
                    }
                case .box:
                    LabeledContent(L("Befoglaló méret")) {
                        HStack(spacing: 6) {
                            TextField(L("Szélesség"), value: $item.settings.resizeWidth, format: .number.grouping(.never))
                                .labelsHidden()
                                .frame(width: 64)
                                .multilineTextAlignment(.trailing)
                            Text("×")
                            TextField(L("Magasság"), value: $item.settings.resizeHeight, format: .number.grouping(.never))
                                .labelsHidden()
                                .frame(width: 64)
                                .multilineTextAlignment(.trailing)
                            Text("px").foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    // MARK: Vágás

    @ViewBuilder
    private func trimSection(_ info: MediaInfo) -> some View {
        Section(L("Vágás")) {
            Toggle(L("Csak egy részlet átalakítása"), isOn: $item.settings.trimEnabled)
            if item.settings.trimEnabled {
                LabeledContent(L("Kezdet")) {
                    TimeField(title: L("Kezdet"), value: $item.settings.trimStart, range: 0...max(item.settings.trimEnd - 0.1, 0))
                        .labelsHidden()
                        .frame(width: 90)
                }
                LabeledContent(L("Vég")) {
                    TimeField(title: L("Vég"), value: $item.settings.trimEnd, range: min(item.settings.trimStart + 0.1, info.duration)...info.duration)
                        .labelsHidden()
                        .frame(width: 90)
                }
                LabeledContent(L("Részlet hossza"), value: Fmt.duration(max(item.settings.trimEnd - item.settings.trimStart, 0)))
                if item.format.kind == .video, !item.format.isGIF {
                    Toggle(isOn: $item.settings.trimExact) {
                        Text(L("Pontos vágás"))
                        Text(L("Képkockapontos, de a videót újrakódolja"))
                    }
                }
            }
        }
    }

    // MARK: Egyéb

    @ViewBuilder
    private func otherSection(_ info: MediaInfo) -> some View {
        Section(L("Egyéb")) {
            Toggle(L("Metaadatok megtartása"), isOn: $item.settings.keepMetadata)
            if !info.subtitles.isEmpty, item.format.kind == .video, item.format.subtitles != .none {
                Toggle(L("Feliratok megtartása ({1})", info.subtitles.count), isOn: $item.settings.keepSubtitles)
            }
        }
    }
}

// MARK: - Összegzés és méretbecslés

struct SummaryCard: View {
    @ObservedObject var item: QueueItem
    let info: MediaInfo
    @EnvironmentObject var model: AppModel

    private var precisionText: String {
        if item.refining { return L("pontosítás folyamatban…") }
        if item.status == .converting, item.estimateIsLive { return L("az átalakítás eddigi része alapján") }
        switch item.estimate.precision {
        case .exact: return L("pontos érték")
        case .sampled: return L("próbakódolás alapján")
        case .rough: return L("gyors becslés")
        }
    }

    private var applyToAllTitle: String {
        switch info.kind {
        case .video: L("Alkalmazás minden videóra")
        case .audio: L("Alkalmazás minden hangfájlra")
        case .image: L("Alkalmazás minden képre")
        }
    }

    private func changeColor(from old: Int64, to new: Int64) -> Color {
        guard old > 0 else { return .secondary }
        let p = Double(new) / Double(old) - 1
        if abs(p) < 0.005 { return .secondary }
        return p < 0 ? .green : .orange
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                if let v = item.plan.videoSummary {
                    Label(v, systemImage: item.format.kind == .image ? "photo" : "film")
                }
                if let a = item.plan.audioSummary {
                    Label(a, systemImage: "waveform")
                }
                ForEach(item.plan.notes, id: \.self) { note in
                    Label(note, systemImage: item.plan.blocked ? "exclamationmark.triangle.fill" : "info.circle")
                        .foregroundStyle(item.plan.blocked ? .red : .orange)
                }
            }
            .font(.caption)
            .labelStyle(SummaryLabelStyle())
            .fixedSize(horizontal: false, vertical: true)

            Divider()

            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.status == .done ? L("Elkészült fájl") : L("Becsült méret"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        if item.status == .done {
                            Text(Fmt.bytes(item.resultSize))
                                .font(.system(size: 22, weight: .semibold))
                                .monospacedDigit()
                        } else {
                            Text("≈ " + Fmt.bytes(item.estimate.bytes))
                                .font(.system(size: 22, weight: .semibold))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                            if item.refining { ProgressView().controlSize(.small) }
                        }
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    let size = item.status == .done ? item.resultSize : item.estimate.bytes
                    Text(L("eredeti:") + " " + Fmt.bytes(info.fileSize))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(Fmt.percentChange(from: info.fileSize, to: size))
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(changeColor(from: info.fileSize, to: size))
                }
            }
            HStack {
                Text(item.status == .done ? L("indításkor becsült: ≈") + " " + Fmt.bytes(item.estimateAtStart.bytes) : precisionText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if model.countOfKind(info.kind) > 1 {
                    Button(applyToAllTitle) { model.applyToAll(from: item) }
                        .controlSize(.small)
                        .disabled(model.isConverting)
                        .help(L("A többi azonos típusú fájl is ezeket a beállításokat kapja (a vágás kivételével)"))
                }
            }
        }
        .padding(14)
        .background(.background.secondary)
    }
}

struct SummaryLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            configuration.icon.frame(width: 14)
            configuration.title
        }
    }
}
