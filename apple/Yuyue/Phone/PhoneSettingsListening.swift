#if os(iOS)
import SwiftUI
import YuyueCore

/// 朗读, as the Mac's: 声音来源 — this device, OpenAI, Azure, ElevenLabs — each with what it reads
/// now; one opens its voices (or, not connected, its key); 语速 under them.
struct PhoneListening: View {
    let library: Library
    @Environment(\.horizontalSizeClass) private var sizeClass
    @AppStorage("player.rate") private var rate = 1.0
    @AppStorage(AudioMixPrefs.key) private var mixWithOthers = false
    @State private var tick = 0
    @State private var lastVoiceFingerprint = Self.voiceDefaultsFingerprint()
    @State private var addingSheet = false
    @State private var pickedProvider: CloudVoice.Provider?
    private var shownRate: Double { rate == 0 ? 1 : rate }

    private static func voiceDefaultsFingerprint() -> String {
        let d = UserDefaults.standard
        let voiceKeys = d.dictionaryRepresentation().keys
            .filter { $0.hasPrefix("player.voice.") }
            .sorted()
        let books = voiceKeys.map { k in
            "\(k):\(d.string(forKey: k) ?? "")"
        }.joined(separator: "|")
        let providers = CloudVoice.Provider.allCases.map { p in
            let customCount = (d.array(forKey: p.customVoicesName) as? [[String]])?.count ?? 0
            let voicesCount = (d.array(forKey: p.voicesName) as? [[String]])?.count ?? 0
            let adv = p.localAdvancedParams.cacheSignature
            return "\(p.rawValue):\(d.bool(forKey: p.enabledName)):\(d.bool(forKey: p.dismissedName)):\(d.string(forKey: p.urlName) ?? ""):\(d.string(forKey: p.modelName) ?? ""):\(customCount):\(voicesCount):\(adv)"
        }.joined(separator: "|")
        let localTitle = d.string(forKey: "tts.local.title") ?? ""
        return "\(books)#\(providers)#\(localTitle)#\(d.double(forKey: "player.rate"))"
    }

    var body: some View {
        let _ = tick
        let _ = KokoroDownload.shared.phase
        let sources = VoiceSource.active()
        YYPage {
            PhoneSettingsLead(String(localized: "朗读、查词发音与播客音色"))
            PhoneSettingsHeading(String(localized: "声音来源"))
            YYGroup {
                ForEach(sources, id: \.self) { source in
                    NavigationLink { PhoneVoiceSourcePage(source: source) } label: { row(source) }
                        .buttonStyle(.plain)
                }
                Button { addingSheet = true } label: {
                    HStack(spacing: YYUI.s(10)) {
                        ServiceTile(mark: .add, size: YYUI.s(26))
                        VStack(alignment: .leading, spacing: YYUI.s(1)) {
                            Text("添加声音来源").font(YYUI.font(11.5, .medium)).foregroundStyle(YYColor.t2)
                            Text("火山豆包、Fish Audio、小米 MiMo（限时免费）、硅基流动、局域网语音…")
                                .font(YYUI.font(10)).foregroundStyle(YYColor.t3).lineLimit(1)
                        }
                        Spacer(minLength: YYUI.s(6))
                        Image(systemName: "chevron.right").font(YYUI.font(9, .semibold)).foregroundStyle(YYColor.t3)
                    }
                    .padding(.vertical, YYUI.s(8))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            YYNote(String(localized: "下载「米粒」、「Pokka」、「NeuTTS」或「Kokoro」离线语音可断网使用，也可直接使用设备「系统语音」或免密钥的「百度在线语音」。"))
            PhoneSettingsHeading(String(localized: "语速"))
            YYGroup {
                HStack(spacing: YYUI.s(8)) {
                    Text("慢").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                    Slider(value: Binding(get: { min(3.0, max(0.8, shownRate)) }, set: { rate = ($0 * 10).rounded() / 10 }), in: 0.8 ... 3.0)
                        .tint(YYTint.standard.fill)
                        .accessibilityLabel(Text("语速"))
                        .accessibilityValue(Text(String(format: "%.1f×", shownRate)))
                    Text("快").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                    Menu {
                        let marks = [0.8, 1.0, 1.2, 1.5, 2.0, 2.5, 3.0]
                        let choices = marks.contains { abs($0 - shownRate) < 0.05 } ? marks : (marks + [shownRate]).sorted()
                        let activeRate = choices.first { abs($0 - shownRate) < 0.05 } ?? shownRate
                        Picker(String(localized: "语速"), selection: Binding(
                            get: { activeRate },
                            set: { rate = $0 }
                        )) {
                            ForEach(choices, id: \.self) { r in
                                Text(String(format: "%.1f×", r)).tag(r)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } label: {
                        HStack(spacing: YYUI.s(3)) {
                            Text(String(format: "%.1f×", shownRate)).font(YYUI.font(11.5, .medium).monospacedDigit()).foregroundStyle(YYColor.t1)
                            Image(systemName: "chevron.up.chevron.down").font(YYUI.font(8, .semibold)).foregroundStyle(YYColor.t3)
                        }
                        .padding(.leading, YYUI.s(4))
                        .contentShape(.rect)
                    }
                    .accessibilityLabel(Text("语速"))
                }
                .frame(minHeight: YYUI.s(40))
            }
            YYNote(String(localized: "与阅读页听书面板同步。"))
            YYGroup {
                HStack(spacing: YYUI.s(10)) {
                    VStack(alignment: .leading, spacing: YYUI.s(1)) {
                        Text("与背景音乐同时播放").font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                        Text("开启后听歌切歌不会打断听书朗读").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                    }
                    Spacer(minLength: YYUI.s(8))
                    YYSwitch(isOn: $mixWithOthers, label: String(localized: "与背景音乐同时播放"))
                }
                .padding(.vertical, YYUI.s(8))
            }
            .padding(.top, YYUI.s(10))
            PhoneSettingsHeading(String(localized: "朗读高亮"))
            YYGroup {
                NavigationLink {
                    YYPage {
                        YYGroup {
                            ReadHighlightSettingsCard(library: library)
                        }
                        YYNote(String(localized: "支持文字变色、底色高亮、流光扫读、聚光专注与经典墨线，自动适配日夜纸色。"))
                    }
                    .navigationTitle("朗读高亮")
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                    PhoneReadHighlightNavRow(library: library)
                }
                .buttonStyle(.plain)
            }
            PhoneAsrSettingsSection()
        }
        .navigationTitle("朗读")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $addingSheet) {
            VoiceProviderSheet { picked in
                if picked.isFreeOnline {
                    UserDefaults.standard.set(false, forKey: picked.dismissedName)
                    ListeningFocus.shared.reload()
                }
                pickedProvider = picked
            }
        }
        .navigationDestination(item: $pickedProvider) { p in
            PhoneVoiceSourcePage(source: .cloud(p))
        }
        .onAppear {
            ListeningFocus.shared.reload()
            tick &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: KokoroModel.ready)) { _ in tick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: NeuTtsModel.ready)) { _ in tick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: PokkaModel.ready)) { _ in tick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: MiliModel.ready)) { _ in tick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: CohereListener.ready)) { _ in
            CohereDownload.shared.refresh()
            tick &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard).receive(on: RunLoop.main)) { _ in
            let next = Self.voiceDefaultsFingerprint()
            if next != lastVoiceFingerprint {
                lastVoiceFingerprint = next
                tick &+= 1
            }
        }
    }

    private func row(_ source: VoiceSource) -> some View {
        let reading = VoiceBook.displayedReads.compactMap { b in b.current.flatMap { VoiceSource.of($0) == source ? "\(b.title) · \($0.name)" : nil } }
        let visibleReading = Array(reading.prefix(2))
        let overflowCount = reading.count - visibleReading.count
        let compact = sizeClass == .compact
        return HStack(spacing: YYUI.s(10)) {
            ServiceTile(mark: source.mark, size: YYUI.s(26))
            VStack(alignment: .leading, spacing: YYUI.s(2)) {
                sourceHeader(source)
                Text(detail(source)).font(YYUI.font(10)).foregroundStyle(YYColor.t3).lineLimit(1)
                if compact, source.isSetUp, !visibleReading.isEmpty {
                    VStack(alignment: .leading, spacing: YYUI.s(1)) {
                        ForEach(Array(visibleReading.enumerated()), id: \.offset) { idx, label in
                            HStack(spacing: YYUI.s(4)) {
                                Label(label, systemImage: "pin.fill").labelStyle(PinLabelStyle(size: 9))
                                    .font(YYUI.font(10)).foregroundStyle(YYColor.t2).lineLimit(1)
                                if idx == 1 && overflowCount > 0 {
                                    Text("+\(overflowCount)")
                                        .font(YYUI.font(8.5, .semibold).monospacedDigit())
                                        .foregroundStyle(YYColor.t2)
                                        .padding(.horizontal, YYUI.s(4))
                                        .padding(.vertical, YYUI.s(0.5))
                                        .background(YYColor.t1.opacity(0.07), in: .capsule)
                                }
                            }
                        }
                    }
                    .padding(.top, YYUI.s(1))
                }
            }
            .layoutPriority(1)
            Spacer(minLength: YYUI.s(6))
            if !source.isSetUp {
                Text("未连接").font(YYUI.font(10.5)).foregroundStyle(YYColor.t2).fixedSize()
            } else if !compact, !visibleReading.isEmpty {
                VStack(alignment: .trailing, spacing: YYUI.s(1)) {
                    ForEach(Array(visibleReading.enumerated()), id: \.offset) { idx, label in
                        HStack(spacing: YYUI.s(4)) {
                            Label(label, systemImage: "pin.fill").labelStyle(PinLabelStyle(size: 9))
                                .font(YYUI.font(10)).foregroundStyle(YYColor.t2).lineLimit(1)
                            if idx == 1 && overflowCount > 0 {
                                Text("+\(overflowCount)")
                                    .font(YYUI.font(8.5, .semibold).monospacedDigit())
                                    .foregroundStyle(YYColor.t2)
                                    .padding(.horizontal, YYUI.s(4))
                                    .padding(.vertical, YYUI.s(0.5))
                                    .background(YYColor.t1.opacity(0.07), in: .capsule)
                                    .fixedSize()
                            }
                        }
                    }
                }
                .frame(maxWidth: YYUI.s(150), alignment: .trailing)
            }
            Image(systemName: "chevron.right").font(YYUI.font(9, .semibold)).foregroundStyle(YYColor.t3)
        }
        .padding(.vertical, YYUI.s(8))
        .contentShape(.rect)
    }

    @ViewBuilder
    private func sourceHeader(_ source: VoiceSource) -> some View {
        let title = Text(source.title)
            .font(YYUI.font(11.5, .medium))
            .foregroundStyle(YYColor.t1)
            .lineLimit(1)
        let badge: (String, SettingsPill.Tone)? = switch source {
        case .mili, .pokka, .neutts, .kokoro: (String(localized: "本机离线"), .quiet)
        case .mac: (String(localized: "本机离线"), .quiet)
        case .cloud(let p): p.badge.map { ($0, p.isFreeOnline || p == .xiaomi ? .ok : .quiet) }
        }
        if let (label, tone) = badge {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: YYUI.s(5)) {
                    title.fixedSize(horizontal: true, vertical: false)
                    SettingsPill(label, tone: tone)
                }
                VStack(alignment: .leading, spacing: YYUI.s(2)) {
                    title
                    SettingsPill(label, tone: tone)
                }
            }
        } else {
            title
        }
    }

    private func detail(_ source: VoiceSource) -> String {
        switch source {
        case .mili:
            if MiliModel.isInstalled {
                return String(localized: "已下载 · 中英双语 \(source.voiceCount) 个音色 · 离线可用")
            }
            switch MiliDownload.shared.phase {
            case .downloading(let frac):
                return String(localized: "正在下载 \(Int((frac * 100).rounded()))% · 下载期间可先听在线或系统语音")
            case .failed:
                return String(localized: "下载中断 · 点进去继续下载（支持断点续传）")
            default:
                return String(localized: "中英双语 \(source.voiceCount) 个音色（约 \(MiliModel.totalMegabytesLabel)）· 含多音字与停顿模型")
            }
        case .pokka:
            if let active = PokkaModel.activeTier {
                let tierLabel = active == .standard ? String(localized: "标准版 25 语") : String(localized: "精简版 15 语")
                return String(localized: "\(source.voiceCount) 个音色 · \(tierLabel) · 支持本地克隆")
            }
            switch PokkaDownload.shared.phase {
            case .downloading(let frac):
                return String(localized: "正在下载 \(Int((frac * 100).rounded()))% · 下载期间可先听在线或系统语音")
            case .failed:
                return String(localized: "下载中断 · 点进去继续下载（支持断点续传）")
            default:
                return String(localized: "15 语 30 音色（约 \(PokkaModel.miniMegabytes) MB）· 可选标准版 25 语含粤语")
            }
        case .neutts:
            if NeuTtsModel.isInstalled {
                return String(localized: "\(source.voiceCount) 个 9 语自然音色 · 超低延迟离线，支持本地克隆")
            }
            if !NeuTtsDownload.shared.runtimeAvailable {
                return String(localized: "9 语 22 音色（约 \(NeuTtsModel.totalMegabytes) MB）· 待内置原生引擎")
            }
            switch NeuTtsDownload.shared.phase {
            case .downloading(let frac):
                return String(localized: "正在下载 \(Int((frac * 100).rounded()))% · 下载期间可先听在线或系统语音")
            case .failed:
                return String(localized: "下载中断 · 点进去继续下载（支持断点续传）")
            default:
                return String(localized: "下载离线模型（约 \(NeuTtsModel.totalMegabytes) MB）· 9 语 22 音色与本地克隆")
            }
        case .kokoro:
            if KokoroModel.isInstalled {
                return String(localized: "\(source.voiceCount) 个音色 · 跨端轻量离线，无需联网")
            }
            switch KokoroDownload.shared.phase {
            case .downloading(let frac):
                return String(localized: "正在下载 \(Int((frac * 100).rounded()))% · 下载期间可先听百度在线语音")
            case .failed:
                return String(localized: "下载中断 · 点进去继续下载（支持断点续传）")
            default:
                return String(localized: "下载离线模型（\(KokoroModel.totalMegabytes) MB）· 中英 \(source.voiceCount) 音色")
            }
        case .mac:
            return String(localized: "\(source.voiceCount) 个音色 · 免下载，直接调用系统语音")
        case .cloud(let p):
            return p.isSetUp ? String(localized: "\(p.voiceCount) 个音色 · \(p.blurb)") : p.blurb
        }
    }
}

/// One source's page, as the Mac's middle column: 中文书 / 英文书, the one reading pinned, your
/// line and every voice saying it as a voice message, the box to send them another line. ⚙ in
/// the bar: its key and connection (a cloud one), or what this device has. Not connected yet: the
/// key, typed straight in.
struct PhoneVoiceSourcePage: View {
    let source: VoiceSource
    @State private var active: VoiceSource
    @State private var tick = 0

    init(source: VoiceSource) {
        self.source = source
        _active = State(initialValue: source)
    }

    var body: some View {
        let _ = tick
        Group {
            if active.isSetUp {
                VoiceSourcePage(source: active)
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 8)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            NavigationLink { PhoneSourceSettings(source: active) { tick &+= 1 } } label: {
                                Image(systemName: "gearshape")
                            }
                            .accessibilityLabel(Text("\(active.title) 的设置"))
                        }
                    }
            } else if case .cloud(let p) = active {
                ScrollView {
                    PhoneCloudKey(provider: p) { tick &+= 1 }.padding(.top, YYUI.s(10))
                }
                .scrollBounceBehavior(.basedOnSize)
                .transition(.opacity)
            }
        }
        // A Key that works: the voices take the key page's place, not in a blink.
        .animation(YYMotion.standard, value: active.isSetUp)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(YYColor.bg)
        .navigationTitle(active.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            ListeningFocus.shared.source = active
            ListeningFocus.shared.reload()
        }
        .onChange(of: source) { _, next in
            active = next
            ListeningFocus.shared.source = next
        }
        .onChange(of: ListeningFocus.shared.source) { _, next in
            if let next, next != active {
                withAnimation(YYMotion.standard) { active = next }
            }
        }
    }
}

/// ⚙ on a source's page: what the Mac shows for it in the right column — this device's voices and
/// where to get better ones; a cloud one's key, region, 检查连接, and 断开 at the foot.
private struct PhoneSourceSettings: View {
    let source: VoiceSource
    let changed: () -> Void
    @State private var removing = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                switch source {
                case .mili:
                    PhoneMiliSourceSettings(source: source)
                case .pokka:
                    PhonePokkaSourceSettings(source: source)
                case .neutts:
                    PhoneNeuTtsSourceSettings(source: source)
                case .kokoro:
                    PhoneKokoroSourceSettings(source: source)
                case .mac:
                    PhoneSystemSourceSettings(source: source)
                case .cloud(let p):
                    PhoneCloudConnected(provider: p, changed: changed).padding(.horizontal, -16)
                    PanelDestructive(p.isFreeOnline ? String(localized: "隐藏 \(p.title)") : String(localized: "断开 \(p.title)")) { removing = true }
                        .confirmationDialog(p.isFreeOnline ? String(localized: "隐藏 \(p.title)？") : String(localized: "断开 \(p.title)？"), isPresented: $removing) {
                            Button(p.isFreeOnline ? String(localized: "隐藏") : String(localized: "断开"), role: .destructive) {
                                p.remove()
                                changed()
                                dismiss()
                            }
                        } message: {
                            Text(p.isFreeOnline ? String(localized: "隐藏后可在「添加声音来源」重新开启。") : String(localized: "将同时移除 API 密钥；使用该服务音色的书籍将切回本地音色。"))
                        }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, YYUI.s(10))
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(YYColor.bg)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PhoneMiliSourceSettings: View {
    let source: VoiceSource

    var body: some View {
        let miliDl = MiliDownload.shared
        PanelHeader(title: source.title, detail: String(localized: "中英双语超轻量离线语音")) { ServiceTile(mark: source.mark, size: 30) }
        PanelCard {
            PanelRow { Text("米粒 v0.3.1") } trailing: {
                if MiliModel.isInstalled {
                    HStack(spacing: 6) {
                        SettingsPill(String(localized: "已就绪"), tone: .ok)
                        Button("删除") { miliDl.remove() }.controlSize(.small)
                    }
                } else {
                    switch miliDl.phase {
                    case .downloading(let frac):
                        HStack(spacing: 6) {
                            Text("\(Int((frac * 100).rounded()))%").font(.yy(size: 11)).monospacedDigit().foregroundStyle(YYColor.ok)
                            Button("暂停") { miliDl.pause() }.controlSize(.small)
                        }
                    case .paused(let frac):
                        Button("继续（\(Int((frac * 100).rounded()))%）") { miliDl.start() }.controlSize(.small)
                    default:
                        Button("下载（约 \(MiliModel.totalMegabytesLabel)）") { miliDl.start() }.controlSize(.small)
                    }
                }
            }
            PanelRow { Text("音色") } trailing: {
                Text("3 个 · 中英双语").font(.yy(size: PanelScale.k * 12)).foregroundStyle(YYColor.t2)
            }
            PanelRow { Text("费用") } trailing: {
                Text("免费 · 不联网").font(.yy(size: PanelScale.k * 12)).foregroundStyle(YYColor.t2)
            }
        }
        PanelHint(String(localized: "约 8.5 MB 包含中英双语共享主干、3 个音色（苏晴、林溪、陆川）与多音字停顿模型，支持中英混排离线朗读。"))
    }
}

private struct PhonePokkaSourceSettings: View {
    let source: VoiceSource

    var body: some View {
        let pokkaDl = PokkaDownload.shared
        PanelHeader(title: source.title, detail: String(localized: "多语种本机离线语音与本地克隆")) { ServiceTile(mark: source.mark, size: 30) }
        PanelCard {
            PanelRow { Text("Pokka Mini（精简版）") } trailing: {
                if PokkaModel.isInstalled(.mini) {
                    HStack(spacing: 6) {
                        if PokkaModel.activeTier == .mini {
                            SettingsPill(String(localized: "当前使用"), tone: .ok)
                        } else {
                            Button("切换使用") { pokkaDl.selectTier(.mini) }.controlSize(.small)
                        }
                        Button("删除") { pokkaDl.remove(tier: .mini) }.controlSize(.small)
                    }
                } else {
                    switch pokkaDl.miniPhase {
                    case .downloading(let frac):
                        HStack(spacing: 6) {
                            Text("\(Int((frac * 100).rounded()))%").font(.yy(size: 11)).monospacedDigit().foregroundStyle(YYColor.ok)
                            Button("暂停") { pokkaDl.pause(tier: .mini) }.controlSize(.small)
                        }
                    case .paused(let frac):
                        Button("继续（\(Int((frac * 100).rounded()))%）") { pokkaDl.start(tier: .mini) }.controlSize(.small)
                    default:
                        Button("下载（约 \(PokkaModel.miniMegabytes) MB）") { pokkaDl.start(tier: .mini) }.controlSize(.small)
                    }
                }
            }
            PanelRow { Text("Pokka 标准版（含粤语）") } trailing: {
                if !PokkaModel.standardSupported {
                    SettingsPill(String(localized: "内存不足"), tone: .quiet)
                } else if PokkaModel.isInstalled(.standard) {
                    HStack(spacing: 6) {
                        if PokkaModel.activeTier == .standard {
                            SettingsPill(String(localized: "当前使用"), tone: .ok)
                        } else {
                            Button("切换使用") { pokkaDl.selectTier(.standard) }.controlSize(.small)
                        }
                        Button("删除") { pokkaDl.remove(tier: .standard) }.controlSize(.small)
                    }
                } else {
                    switch pokkaDl.standardPhase {
                    case .downloading(let frac):
                        HStack(spacing: 6) {
                            Text("\(Int((frac * 100).rounded()))%").font(.yy(size: 11)).monospacedDigit().foregroundStyle(YYColor.ok)
                            Button("暂停") { pokkaDl.pause(tier: .standard) }.controlSize(.small)
                        }
                    case .paused(let frac):
                        Button("继续（\(Int((frac * 100).rounded()))%）") { pokkaDl.start(tier: .standard) }.controlSize(.small)
                    default:
                        Button("下载（约 \(PokkaModel.standardMegabytes) MB）") { pokkaDl.start(tier: .standard) }.controlSize(.small)
                    }
                }
            }
            PanelRow { Text("费用") } trailing: {
                Text("免费 · 不联网").font(.yy(size: PanelScale.k * 12)).foregroundStyle(YYColor.t2)
            }
        }
        PanelHint(String(localized: "精简版支持 15 语 30 音色（约 162 MB），高内存设备可选标准版 25 语含粤语（约 497 MB），均支持本地离线克隆。"))
    }
}

private struct PhoneNeuTtsSourceSettings: View {
    let source: VoiceSource

    var body: some View {
        let neuDl = NeuTtsDownload.shared
        PanelHeader(title: source.title, detail: String(localized: "9 语超轻量离线语音")) { ServiceTile(mark: source.mark, size: 30) }
        PanelCard {
            PanelRow { Text("NeuTTS Mini 1") } trailing: {
                SettingsPill(
                    NeuTtsModel.isInstalled
                        ? String(localized: "已就绪 · 9 语 22 音色")
                        : (!neuDl.runtimeAvailable
                            ? String(localized: "待内置原生引擎")
                            : String(localized: "待下载 · \(NeuTtsModel.totalMegabytes) MB")),
                    tone: NeuTtsModel.isInstalled ? .ok : (neuDl.runtimeAvailable ? .warn : .quiet)
                )
            }
            PanelRow { Text("费用") } trailing: {
                Text("免费 · 不联网").font(.yy(size: PanelScale.k * 12)).foregroundStyle(YYColor.t2)
            }
        }
        if neuDl.runtimeAvailable && !NeuTtsModel.isInstalled {
            PanelCard {
                PanelButton(systemImage: "arrow.down.circle", tint: YYColor.ok) {
                    Text("下载 NeuTTS 离线语音（\(NeuTtsModel.totalMegabytes) MB）").foregroundStyle(YYColor.ok)
                    Spacer(minLength: 0)
                } action: { neuDl.start() }
            }
        }
        PanelHint(String(localized: "支持中、英、日、韩、法、德、西、意、葡 9 语超低延迟离线朗读，并支持本地 8 秒离线克隆人声。"))
    }
}

private struct PhoneKokoroSourceSettings: View {
    let source: VoiceSource

    var body: some View {
        let _ = KokoroDownload.shared.phase
        PanelHeader(title: source.title, detail: String(localized: "跨端轻量离线语音")) { ServiceTile(mark: source.mark, size: 30) }
        PanelCard {
            PanelRow { Text("Kokoro 引擎") } trailing: {
                SettingsPill(KokoroModel.isInstalled ? String(localized: "已就绪 · \(KokoroModel.fallbackSpeakers.count) 音色") : String(localized: "待下载 · \(KokoroModel.totalMegabytes) MB"),
                             tone: KokoroModel.isInstalled ? .ok : .warn)
            }
            PanelRow { Text("费用") } trailing: {
                Text("免费 · 不联网").font(.yy(size: PanelScale.k * 12)).foregroundStyle(YYColor.t2)
            }
        }
        if !KokoroModel.isInstalled {
            PanelCard {
                PanelButton(systemImage: "arrow.down.circle", tint: YYColor.ok) {
                    Text("下载 Kokoro 离线语音（\(KokoroModel.totalMegabytes) MB）").foregroundStyle(YYColor.ok)
                    Spacer(minLength: 0)
                } action: { KokoroDownload.shared.start() }
            }
        }
        PanelHint(String(localized: "轻量级离线朗读语音，下载一次即可在断网环境下自然朗读中英文书籍。"))
    }
}

private struct PhoneSystemSourceSettings: View {
    let source: VoiceSource

    var body: some View {
        PanelHeader(title: source.title, detail: String(localized: "系统自带 · 免下载离线朗读")) { ServiceTile(mark: source.mark, size: 30) }
        PanelCard {
            PanelRow { Text("声音") } trailing: {
                Text("\(source.voiceCount) 个").font(.yy(size: PanelScale.k * 12)).foregroundStyle(YYColor.t2)
            }
            PanelRow { Text("费用") } trailing: {
                Text("免费 · 不联网").font(.yy(size: PanelScale.k * 12)).foregroundStyle(YYColor.t2)
            }
        }
        PanelHint(String(localized: "直接调用设备自带的系统语音，无需下载额外模型；可在系统「辅助功能 › 朗读内容」中下载更多音色。"))
    }
}

/// A cloud or LAN service not connected yet: Key (with 1-tap 书伴 Key reuse) or LAN URL.
private struct PhoneCloudKey: View {
    let provider: CloudVoice.Provider
    let connected: () -> Void
    @State private var key = ""
    @State private var appID = UserDefaults.standard.string(forKey: CloudVoice.Provider.volcAppIDName) ?? ""
    @State private var url = ""
    @State private var model = ""
    @State private var customName = ""
    @State private var region = CloudVoice.Provider.region
    @State private var connect = AutoConnect()
    @Environment(\.openURL) private var openURL

    var body: some View {
        let step = provider.keyStep
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader(title: provider.title, detail: provider.blurb) { ServiceTile(mark: .cloud(provider), size: 30) }
            if provider.isFreeOnline {
                PanelCard {
                    PanelButton(systemImage: "waveform.path.ecg", tint: YYColor.ok) {
                        Text("开启 \(provider.title)").foregroundStyle(YYColor.ok)
                        Spacer(minLength: 8)
                        if connect.busy { ProgressView().controlSize(.mini) }
                    } action: {
                        let p = provider
                        connect.start(String(localized: "正在检查在线语音线路…"), delay: .zero) {
                            try await p.tryFree()
                        } done: { connected() }
                    }
                }
            } else if provider.isLocal {
                PanelCard {
                    if provider == .local {
                        PanelField(label: String(localized: "名称"), text: $customName, prompt: String(localized: "比如 家里电脑"), mono: false)
                    }
                    PanelField(label: String(localized: "地址"), text: $url, prompt: provider.urlHint, bad: connect.failed, submit: { attemptLocal(now: true) })
                    PanelField(label: String(localized: "模型"), text: $model, prompt: CloudVoice.isFishTtsEndpoint(url) ? CloudVoice.defaultFishModel : provider.defaultModel, submit: { attemptLocal(now: true) })
                    PanelField(label: String(localized: "密钥"), text: $key, prompt: provider.keyHint, secure: true, submit: { attemptLocal(now: true) })
                    PanelButton(systemImage: "waveform.path.ecg", tint: YYColor.ok) {
                        Text("连接并获取音色").foregroundStyle(YYColor.ok)
                        Spacer(minLength: 8)
                        if connect.busy { ProgressView().controlSize(.mini) }
                    } action: { attemptLocal(now: true) }
                }
                if !CloudVoice.isFishTtsEndpoint(url) {
                    LocalAdvancedParamsSection(provider: provider, mode: .local, draftURL: url, draftKey: key) {}
                }
            } else {
                if let shared = provider.companionSharedKey {
                    PanelCard {
                        PanelButton(systemImage: "key.fill", tint: YYColor.ok) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("直接复用「书伴」已填密钥").font(.yy(size: PanelScale.k * 12, weight: .medium)).foregroundStyle(YYColor.ok)
                                Text(CloudVoice.Provider.mask(shared)).font(.yy(size: PanelScale.k * 10, design: .monospaced)).foregroundStyle(YYColor.t3)
                            }
                            Spacer(minLength: 6)
                            if connect.busy { ProgressView().controlSize(.mini) }
                        } action: {
                            key = shared
                            attempt(now: true)
                        }
                    }
                }
                PanelCard {
                    if provider == .azure { PhoneRegionRow(region: $region) }
                    if provider == .fish { PhoneFishModelRow(provider: provider, model: $model) }
                    if provider == .volcengine {
                        PanelField(label: "AppID", text: $appID, prompt: String(localized: "应用 AppID"), submit: { attempt(now: true) })
                    }
                    PanelField(label: provider == .volcengine ? String(localized: "访问令牌") : String(localized: "密钥"),
                               text: $key,
                               prompt: provider == .azure ? String(localized: "密钥 1") : (provider == .volcengine ? String(localized: "Access Token") : provider.keyHint),
                               secure: true, bad: connect.failed, submit: { attempt(now: true) })
                    PanelButton(systemImage: "waveform.path.ecg", tint: YYColor.ok) {
                        Text("检查连接").foregroundStyle(YYColor.ok)
                        Spacer(minLength: 8)
                        if connect.busy { ProgressView().controlSize(.mini) }
                        else if key.isEmpty { Text("请先填写密钥").font(.yy(size: PanelScale.k * 11)).foregroundStyle(YYColor.t3) }
                    } action: { attempt(now: true) }
                    .opacity(key.isEmpty && !connect.busy ? 0.6 : 1)
                }
            }
            AutoConnectStatus(connect: connect)
            PanelCard {
                PanelButton(systemImage: "arrow.up.forward", tint: YYColor.t1) {
                    Text(step.title)
                    Spacer(minLength: 0)
                } action: { openURL(step.url) }
            }
            PanelHint(step.detail + (provider.isLocal || provider.isFreeOnline ? "" : String(localized: "。API 密钥仅保存在本机钥匙串，调用费用由服务商直接结算。")))
        }
        .padding(.horizontal, 16)
        .onAppear {
            if provider.isLocal {
                url = provider.savedURL
                model = provider.savedModel
                if provider == .local { customName = UserDefaults.standard.string(forKey: "tts.local.title") ?? "" }
            } else if provider == .fish {
                model = CloudVoice.resolveFishTtsModel(for: provider)
            }
        }
        .onChange(of: key) { if !provider.isLocal && !provider.isFreeOnline { attempt(now: false) } }
        .onChange(of: region) { if !provider.isLocal && !provider.isFreeOnline && !key.isEmpty { attempt(now: true) } }
    }

    private func attempt(now: Bool) {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard now ? !k.isEmpty : AutoConnect.looksLikeKey(k) else { connect.reset(); return }
        if provider == .volcengine, !k.contains("|"), appID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !now {
            return
        }
        let p = provider
        let r: String? = provider == .azure ? region : nil
        let a: String? = provider == .volcengine ? appID : nil
        let m: String? = provider == .fish ? model : nil
        connect.start(String(localized: "正在连接 \(p.title)…"), delay: now ? .zero : .milliseconds(600)) {
            try await p.tryKey(k, region: r, appID: a, model: m)
        } done: { connected() }
    }

    private func attemptLocal(now: Bool) {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard now ? !u.isEmpty : AutoConnect.looksLikeAddress(u) else { connect.reset(); return }
        let p = provider, m = model, k = key, n = customName
        connect.start(String(localized: "正在探测 \(p.title)…"), delay: now ? .zero : .milliseconds(600)) {
            try await p.tryLocal(url: u, model: m, key: k, customTitle: n)
        } done: { connected() }
    }
}

/// A connected cloud or LAN service on iPhone.
private struct PhoneCloudConnected: View {
    let provider: CloudVoice.Provider
    let changed: () -> Void
    @State private var editing = false
    @State private var key = ""
    @State private var url = ""
    @State private var model = ""
    @State private var customName = ""
    @State private var region = CloudVoice.Provider.region
    @State private var connect = AutoConnect()
    @State private var check = AutoConnect()
    @State private var fishTick = 0

    var body: some View {
        let _ = fishTick
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader(title: provider.title, detail: provider.inUse ? String(localized: "当前使用") : provider.account) {
                ServiceTile(mark: .cloud(provider), size: 30)
            }
            PanelCard {
                if provider.isFreeOnline {
                    PanelRow { Text("模式") } trailing: {
                        SettingsPill(String(localized: "免密钥 · 零配置"), tone: .ok)
                    }
                    PanelRow { Text("线路") } trailing: {
                        Text(provider.endpointHost).font(.yy(size: PanelScale.k * 11.5, design: .monospaced)).foregroundStyle(YYColor.t2)
                    }
                } else if provider.isLocal {
                    if editing {
                        if provider == .local {
                            PanelField(label: String(localized: "名称"), text: $customName, prompt: String(localized: "比如 家里电脑"), mono: false, submit: saveLocal, cancel: stop)
                        }
                        PanelField(label: String(localized: "地址"), text: $url, prompt: provider.urlHint, autofocus: true, submit: saveLocal, cancel: stop)
                        PanelField(label: String(localized: "模型"), text: $model, prompt: CloudVoice.isFishTtsEndpoint(url) ? CloudVoice.defaultFishModel : provider.defaultModel, submit: saveLocal, cancel: stop)
                        PanelField(label: String(localized: "密钥"), text: $key, prompt: provider.keyHint, secure: true, submit: saveLocal, cancel: stop)
                        PanelButton(systemImage: "checkmark", tint: YYColor.ok) {
                            Text("保存并重连").foregroundStyle(YYColor.ok)
                            Spacer(minLength: 0)
                        } action: { saveLocal() }
                    } else {
                        PanelButton {
                            Text("地址")
                            Spacer(minLength: 8)
                            Text(provider.savedURL).font(.yy(size: PanelScale.k * 11.5, design: .monospaced)).foregroundStyle(YYColor.t2).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "chevron.right").font(.yy(size: PanelScale.k * 9.5, weight: .semibold)).foregroundStyle(YYColor.t3)
                        } action: {
                            customName = UserDefaults.standard.string(forKey: "tts.local.title") ?? ""
                            url = provider.savedURL
                            model = provider.savedModel
                            key = provider.key ?? ""
                            editing = true
                        }
                        PanelRow { Text("模型") } trailing: {
                            Text(provider.savedModel).font(.yy(size: PanelScale.k * 12, design: .monospaced)).foregroundStyle(YYColor.t2)
                        }
                    }
                } else {
                    if editing {
                        PanelField(label: String(localized: "密钥"), text: $key, prompt: String(localized: "粘贴新密钥"), secure: true, bad: connect.failed,
                                   autofocus: true, submit: { attempt(now: true) }, cancel: stop)
                    } else {
                        PanelButton {
                            Text("密钥")
                            Spacer(minLength: 8)
                            Text(provider.maskedKey).font(.yy(size: PanelScale.k * 12, design: .monospaced)).foregroundStyle(YYColor.t2).lineLimit(1)
                            Image(systemName: "chevron.right").font(.yy(size: PanelScale.k * 9.5, weight: .semibold)).foregroundStyle(YYColor.t3)
                        } action: { editing = true }
                    }
                    if provider == .azure { PhoneRegionRow(region: $region) }
                    if provider == .fish {
                        PhoneFishModelRow(provider: provider, model: $model) { chosen in
                            UserDefaults.standard.set(chosen, forKey: provider.modelName)
                            changed()
                        }
                    }
                }
                PanelButton(systemImage: "waveform.path.ecg", tint: YYColor.ok) {
                    Text(provider.isLocal ? String(localized: "刷新音色与状态") : (provider == .fish ? String(localized: "刷新音色与模型") : String(localized: "检查连接"))).foregroundStyle(YYColor.ok)
                    Spacer(minLength: 8)
                    switch check.phase {
                    case .idle: EmptyView()
                    case .checking: ProgressView().controlSize(.mini)
                    case .ok: SettingsPill(String(localized: "正常 · \(provider.voiceCount) 个音色"), tone: .ok)
                    case .failed(let why):
                        Text(why).font(.yy(size: PanelScale.k * 11)).foregroundStyle(YYColor.danger).lineLimit(2).multilineTextAlignment(.trailing)
                    }
                } action: {
                    guard !check.busy else { return }
                    let p = provider
                    if p.isFreeOnline {
                        check.start("", delay: .zero) {
                            try await p.tryFree()
                        } done: { changed() }
                    } else if p.isLocal {
                        check.start("", delay: .zero) {
                            try await p.tryLocal(url: p.savedURL, model: p.savedModel, key: p.key ?? "")
                        } done: { changed() }
                    } else if let k = p.key {
                        let r: String? = p == .azure ? region : nil
                        let a: String? = p == .volcengine ? UserDefaults.standard.string(forKey: CloudVoice.Provider.volcAppIDName) : nil
                        let m: String? = p == .fish ? CloudVoice.resolveFishTtsModel(for: p) : nil
                        check.start("", delay: .zero) { try await p.tryKey(k, region: r, appID: a, model: m) } done: { fishTick &+= 1; changed() }
                    }
                }
                if CloudVoice.isFishProvider(provider) {
                    FishLoadMoreRow(provider: provider) {
                        fishTick &+= 1
                        changed()
                    }
                }
            }
            if editing {
                AutoConnectStatus(connect: connect)
                if case .idle = connect.phase, !provider.isLocal, !provider.isFreeOnline { PanelHint(String(localized: "粘贴后自动验证，有效才会替换。")) }
            }
            if CloudVoice.isFishProvider(provider) {
                FishCustomVoicesSection(provider: provider) {
                    fishTick &+= 1
                    changed()
                }
            } else if provider.isLocal {
                VoicePreferencesSection(provider: provider, reloadTick: fishTick) {
                    fishTick &+= 1
                    changed()
                }
                LocalCustomVoicesSection(provider: provider) {
                    fishTick &+= 1
                    changed()
                }
                LocalAdvancedParamsSection(provider: provider, mode: .local) {
                    fishTick &+= 1
                    changed()
                }
            } else if provider.supportsCloudCustomAndAdvanced {
                VoicePreferencesSection(provider: provider, reloadTick: fishTick) {
                    fishTick &+= 1
                    changed()
                }
                LocalCustomVoicesSection(provider: provider) {
                    fishTick &+= 1
                    changed()
                }
                LocalAdvancedParamsSection(provider: provider, mode: .cloud) {
                    fishTick &+= 1
                    changed()
                }
            }
        }
        .animation(YYMotion.standard, value: editing)
        .padding(.horizontal, 16)
        .onAppear {
            if provider == .fish {
                model = CloudVoice.resolveFishTtsModel(for: provider)
            }
        }
        .onChange(of: key) { if !provider.isLocal && !provider.isFreeOnline { attempt(now: false) } }
        .onChange(of: region) {
            guard !provider.isLocal, !provider.isFreeOnline, let k = provider.key else { return }
            let p = provider, r = region
            check.start("", delay: .zero) { try await p.tryKey(k, region: r) } done: { changed() }
        }
    }

    private func stop() {
        editing = false
        key = ""
        connect.reset()
    }

    private func saveLocal() {
        let p = provider, u = url, m = model, k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if p == .local {
            let cleanName = customName.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanName.isEmpty {
                UserDefaults.standard.removeObject(forKey: "tts.local.title")
            } else {
                UserDefaults.standard.set(cleanName, forKey: "tts.local.title")
            }
        }
        connect.start(String(localized: "正在重连 \(p.title)…"), delay: .zero) {
            try await p.tryLocal(url: u, model: m, key: k)
        } done: {
            stop()
            changed()
        }
    }

    private func attempt(now: Bool) {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard now ? !k.isEmpty : AutoConnect.looksLikeKey(k) else { connect.reset(); return }
        let p = provider
        let r: String? = provider == .azure ? region : nil
        let m: String? = provider == .fish ? model : nil
        connect.start(String(localized: "正在验证新密钥…"), delay: now ? .zero : .milliseconds(600)) {
            try await p.tryKey(k, region: r, model: m)
        } done: {
            stop()
            changed()
        }
    }
}

/// Azure's region, from a menu at the end of the row.
private struct PhoneRegionRow: View {
    @Binding var region: String

    var body: some View {
        PanelRow { Text("区域") } trailing: {
            Menu {
                Picker(String(localized: "区域"), selection: $region) {
                    ForEach(CloudVoice.Provider.regions, id: \.id) { r in
                        Text("\(r.name) · \(r.id)").tag(r.id)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 4) {
                    Text(CloudVoice.Provider.regions.first { $0.id == region }.map { "\($0.name) · \($0.id)" } ?? region)
                        .font(.yy(size: PanelScale.k * 12)).foregroundStyle(YYColor.t2)
                    Image(systemName: "chevron.up.chevron.down").font(.yy(size: PanelScale.k * 8.5, weight: .semibold)).foregroundStyle(YYColor.t3)
                }
            }
        }
    }
}

private struct PhoneFishModelRow: View {
    let provider: CloudVoice.Provider
    @Binding var model: String
    var onCommit: ((String) -> Void)?
    @State private var editingCustom = false
    @State private var draft = ""

    var body: some View {
        let options = CloudVoice.availableFishModels(for: provider)
        let active = CloudVoice.normalizeFishTtsModel(model)
        if editingCustom {
            PanelField(
                label: String(localized: "模型"),
                text: $draft,
                prompt: CloudVoice.defaultFishModel,
                autofocus: true,
                submit: commitCustom,
                cancel: { editingCustom = false }
            )
        } else {
            PanelRow { Text("模型") } trailing: {
                Menu {
                    let selectedOption = options.first { $0.caseInsensitiveCompare(active) == .orderedSame }
                    Picker(String(localized: "模型"), selection: Binding<String?>(
                        get: { selectedOption },
                        set: { if let id = $0 { model = id; onCommit?(id) } }
                    )) {
                        ForEach(options, id: \.self) { id in
                            Text(CloudVoice.fishModelDisplayName(id)).tag(Optional(id))
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    Divider()
                    Button(String(localized: "自定义模型 ID…")) {
                        draft = active
                        editingCustom = true
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(CloudVoice.fishModelDisplayName(active))
                            .font(.yy(size: PanelScale.k * 12)).foregroundStyle(YYColor.t2)
                        Image(systemName: "chevron.up.chevron.down").font(.yy(size: PanelScale.k * 8.5, weight: .semibold)).foregroundStyle(YYColor.t3)
                    }
                }
            }
        }
    }

    private func commitCustom() {
        let normalized = CloudVoice.normalizeFishTtsModel(draft)
        model = normalized
        editingCustom = false
        onCommit?(normalized)
    }
}

// MARK: - 书伴

/// 书伴, as the Mac's: one list — this device's own (Apple 智能), the services added, 添加服务商.
/// A service opens its page: model, 书伴用它, its key typed in the row, 检查连接, 移除.
/// 添加服务商 is the picker; a service picked is typed into and tried on its own.
struct PhoneCompanionSettings: View {
    @State private var sheet: CompanionProviderSheet.Start?
    @State private var lastDefaultsFingerprint = CompanionFocus.defaultsFingerprint()
    private var focus: CompanionFocus { .shared }

    var body: some View {
        let choice = focus.choice
        let _ = focus.tick
        let apple = Companion.appleAvailability == nil
        YYPage {
            PhoneSettingsLead(String(localized: "阅读问答与播客撰稿所用的大模型"))
            PhoneSettingsHeading(String(localized: "模型服务"))
            YYGroup {
                if Companion.isAppleSupported {
                    NavigationLink { PhoneCompanionService(provider: .apple) } label: {
                        row(.thisMac, dim: !apple) {
                            Text(SettingsDevice.name)
                            SettingsPill(String(localized: "不推荐"), tone: .warn)
                            if apple && choice.current.provider.kind == .apple { SettingsPill(String(localized: "当前使用"), tone: .ok) }
                        } detail: {
                            Text("Apple 智能 · 能力与上下文受限，仅本地兜底")
                        } trailing: {
                            switch Companion.appleState {
                            case .available: EmptyView()
                            case .notEnabled: SettingsPill(String(localized: "未开启"), tone: .warn)
                            case .downloading: SettingsPill(String(localized: "准备中"), tone: .warn)
                            case .unsupported: SettingsPill(String(localized: "当前系统不支持"), tone: .warn)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
                ForEach(choice.added) { p in
                    let config = CompanionConfig.saved(p)
                    NavigationLink { PhoneCompanionService(provider: p) } label: {
                        row(.provider(p)) {
                            Text(p.title)
                            if choice.current.provider == p { SettingsPill(String(localized: "当前使用"), tone: .ok) }
                        } detail: {
                            Text(([config.model.isEmpty ? String(localized: "未选择模型") : ModelNames.name(config.model)]
                                  + (config.key.isEmpty ? [] : ["Key " + config.maskedKey])).joined(separator: " · "))
                        } trailing: {
                            EmptyView()
                        }
                    }
                    .buttonStyle(.plain)
                }
                Button { sheet = .add } label: {
                    row(.add) {
                        Text("添加服务商").foregroundStyle(YYColor.t2)
                    } detail: {
                        Text("Claude、OpenAI、DeepSeek、Gemini、Kimi、通义、本机 Ollama…")
                    } trailing: {
                        EmptyView()
                    }
                }
                .buttonStyle(.plain)
            }
            YYNote(String(localized: "API 密钥仅保存在本机钥匙串，不同步、不上传；调用费用由服务商直接结算。播客文稿生成同样使用此处所选模型。"))
            CompanionQuickPromptsSection()
            CompanionUsageAndCostSection()
        }
        .navigationTitle("书伴")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $sheet, onDismiss: { focus.reload() }) { CompanionProviderSheet(start: $0) }
        .onAppear {
            focus.reload()
            #if DEBUG
            // `-debugCompanion add` opens 添加服务商, `edit:<id>` that service's form.
            if let d = UserDefaults.standard.string(forKey: "debugCompanion"), sheet == nil {
                if d == "add" { sheet = .add }
                else if d.hasPrefix("edit:"), let p = CompanionProvider.find(String(d.dropFirst(5))) { sheet = .edit(p) }
            }
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard).receive(on: RunLoop.main)) { _ in
            let next = CompanionFocus.defaultsFingerprint()
            if next != lastDefaultsFingerprint {
                lastDefaultsFingerprint = next
                focus.tick &+= 1
            }
        }
    }

    /// A service: its tile, its name, a grey line; the chevron at the end.
    private func row<Title: View, Detail: View, Trailing: View>(
        _ mark: ServiceTile.Mark, dim: Bool = false,
        @ViewBuilder title: () -> Title, @ViewBuilder detail: () -> Detail, @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: YYUI.s(10)) {
            ServiceTile(mark: mark, size: YYUI.s(26)).opacity(dim ? 0.5 : 1)
            VStack(alignment: .leading, spacing: YYUI.s(1)) {
                HStack(spacing: YYUI.s(6)) { title() }
                    .font(YYUI.font(11.5, .medium)).foregroundStyle(dim ? YYColor.t3 : YYColor.t1)
                detail().font(YYUI.font(10)).foregroundStyle(YYColor.t3).lineLimit(1)
            }
            Spacer(minLength: YYUI.s(8))
            trailing()
            Image(systemName: "chevron.right").font(YYUI.font(9, .semibold)).foregroundStyle(YYColor.t3)
        }
        .padding(.vertical, YYUI.s(8))
        .contentShape(.rect)
    }
}

/// One service, as the Mac's right column shows it; its models one page further.
struct PhoneCompanionService: View {
    let provider: CompanionProvider
    @State private var models = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            ServicePanel(provider: provider, openModels: { models = true }, removed: { dismiss() })
                .padding(.top, YYUI.s(10))
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(YYColor.bg)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { CompanionFocus.shared.reload() }
        .navigationDestination(isPresented: $models) {
            ModelList(provider: provider, back: { models = false }, showsHeader: false)
                .padding(.top, YYUI.s(8))
                .background(YYColor.bg)
                .navigationTitle("选择模型")
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct PhoneAsrSettingsSection: View {
    @AppStorage(CohereListener.enginePrefKey) private var engineRaw = AsrEnginePref.auto.rawValue
    @AppStorage(CohereListener.modelTierKey) private var tierRaw = AsrModelTier.nano.rawValue
    @AppStorage(CohereListener.cleanModeKey) private var cleanMode = true
    @AppStorage(CohereListener.diarizeEnabledKey) private var diarizeEnabled = true
    @State private var confirming: YYConfirm?

    private var engine: AsrEnginePref { AsrEnginePref(rawValue: engineRaw) ?? .auto }
    private var tier: AsrModelTier { AsrModelTier(rawValue: tierRaw) ?? .nano }

    var body: some View {
        let dl = CohereDownload.shared
        let runtimeOK = dl.runtimeAvailable
        VStack(alignment: .leading, spacing: YYUI.s(8)) {
            PhoneSettingsHeading(String(localized: "离线语音识别"))
            YYGroup {
                HStack(spacing: YYUI.s(10)) {
                    VStack(alignment: .leading, spacing: YYUI.s(2)) {
                        Text("识别引擎").font(YYUI.font(11.5, .medium)).foregroundStyle(YYColor.t1)
                        Text(engine.summary).font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: YYUI.s(8))
                    Menu {
                        Picker(String(localized: "识别引擎"), selection: Binding(
                            get: { engine.rawValue },
                            set: { engineRaw = $0 }
                        )) {
                            ForEach(AsrEnginePref.allCases, id: \.rawValue) { choice in
                                Text(choice.title).tag(choice.rawValue)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } label: {
                        HStack(spacing: 4) {
                            Text(engine.shortTitle).font(YYUI.font(11, .medium)).foregroundStyle(YYColor.t1).lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down").font(YYUI.font(8.5, .semibold)).foregroundStyle(YYColor.t3)
                        }
                        .padding(.horizontal, YYUI.s(9)).padding(.vertical, YYUI.s(5))
                        .background(YYColor.inset, in: .rect(cornerRadius: YYUI.s(7)))
                    }
                }
                .padding(.vertical, YYUI.s(8))

                if AsrModelTier.fullSupportedOnDevice {
                    HStack(spacing: YYUI.s(10)) {
                        VStack(alignment: .leading, spacing: YYUI.s(2)) {
                            Text("模型档位").font(YYUI.font(11.5, .medium)).foregroundStyle(YYColor.t1)
                            Text(tier.summary).font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: YYUI.s(8))
                        Menu {
                            Picker(String(localized: "模型档位"), selection: Binding(
                                get: { tier.rawValue },
                                set: {
                                    tierRaw = $0
                                    CohereDownload.shared.refresh()
                                }
                            )) {
                                ForEach(AsrModelTier.allCases, id: \.rawValue) { choice in
                                    Text(choice.title).tag(choice.rawValue)
                                }
                            }
                            .pickerStyle(.inline)
                            .labelsHidden()
                        } label: {
                            HStack(spacing: 4) {
                                Text(tier.shortTitle).font(YYUI.font(11, .medium)).foregroundStyle(YYColor.t1).lineLimit(1)
                                Image(systemName: "chevron.up.chevron.down").font(YYUI.font(8.5, .semibold)).foregroundStyle(YYColor.t3)
                            }
                            .padding(.horizontal, YYUI.s(9)).padding(.vertical, YYUI.s(5))
                            .background(YYColor.inset, in: .rect(cornerRadius: YYUI.s(7)))
                        }
                    }
                    .padding(.vertical, YYUI.s(8))
                }

                HStack(spacing: YYUI.s(10)) {
                    VStack(alignment: .leading, spacing: YYUI.s(2)) {
                        Text("去除语气词与重复（纯净转写）").font(YYUI.font(11.5, .medium)).foregroundStyle(YYColor.t1)
                        Text("播客与语音想法自动整理；克隆质检与跟读评分自动保持原声").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                    }
                    Spacer(minLength: YYUI.s(8))
                    Toggle("", isOn: $cleanMode)
                        .labelsHidden()
                        .tint(YYTint.standard.fill)
                }
                .padding(.vertical, YYUI.s(8))

                HStack(spacing: YYUI.s(10)) {
                    VStack(alignment: .leading, spacing: YYUI.s(2)) {
                        Text(tier == .full ? "Cohere Transcribe 2.0 Full" : "Cohere Transcribe 2.0 Nano").font(YYUI.font(11.5, .medium)).foregroundStyle(YYColor.t1)
                        Text("14 语通用离线语音识别模型 · 约 \(tier.totalMegabytes) MB")
                            .font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                    }
                    Spacer(minLength: YYUI.s(8))
                    phoneModelAction(phase: dl.phase(for: tier), runtimeOK: runtimeOK, onStart: { dl.start(tier: tier) }, onCancel: { dl.cancel(tier: tier) }, onRemove: { dl.remove(tier: tier) })
                }
                .padding(.vertical, YYUI.s(8))

                HStack(spacing: YYUI.s(10)) {
                    VStack(alignment: .leading, spacing: YYUI.s(2)) {
                        Text("智能人声检测").font(YYUI.font(11.5, .medium)).foregroundStyle(YYColor.t1)
                        Text("约 1.2 MB · 过滤播客片头曲与背景音乐").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                    }
                    Spacer(minLength: YYUI.s(8))
                    phoneAddonAction(phase: dl.vadPhase, onStart: { dl.startVad() }, onCancel: { dl.cancelVad() }, onRemove: { dl.removeVad() })
                }
                .padding(.vertical, YYUI.s(8))

                HStack(spacing: YYUI.s(10)) {
                    VStack(alignment: .leading, spacing: YYUI.s(2)) {
                        Text("区分播客主持人与嘉宾").font(YYUI.font(11.5, .medium)).foregroundStyle(YYColor.t1)
                        Text("自动区分最多 4 位说话人 · 约 \(CohereListener.diarizeMegabytes) MB").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                    }
                    Spacer(minLength: YYUI.s(8))
                    Toggle("", isOn: $diarizeEnabled)
                        .labelsHidden()
                        .tint(YYTint.standard.fill)
                    phoneAddonAction(phase: dl.diarizePhase, onStart: { dl.startDiarize() }, onCancel: { dl.cancelDiarize() }, onRemove: { dl.removeDiarize() })
                }
                .padding(.vertical, YYUI.s(8))
            }
            YYNote(String(localized: "播客支持首屏秒出字幕与边听边转，支持 14 语离线跟读评分与语音记想法；粤语自动回退系统识别。"))
        }
        .onAppear { CohereDownload.shared.refresh() }
        .yyConfirm($confirming)
    }

    @ViewBuilder
    private func phoneModelAction(
        phase: CohereDownload.Phase,
        runtimeOK: Bool,
        onStart: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onRemove: @escaping () -> Void
    ) -> some View {
        switch phase {
        case .unsupported:
            SettingsPill(String(localized: "不支持"), tone: .quiet)
        case .downloading(let frac):
            HStack(spacing: YYUI.s(6)) {
                ProgressView().controlSize(.mini)
                Text("\(Int((frac * 100).rounded()))%")
                    .font(YYUI.font(10.5, .medium).monospacedDigit())
                    .foregroundStyle(YYColor.ok)
                Button("取消", action: onCancel)
                    .buttonStyle(YYButtonStyle(kind: .raised, size: .small))
            }
        case .ready:
            HStack(spacing: YYUI.s(6)) {
                let backend = CohereDownload.shared.activeBackend
                let readyTitle = runtimeOK
                    ? (backend.map { String(localized: "已就绪 · \($0)") } ?? String(localized: "已就绪"))
                    : String(localized: "仅存储")
                SettingsPill(readyTitle, tone: runtimeOK ? .ok : .warn)
                Button("移除") {
                    confirming = YYConfirm(
                        title: String(localized: "移除离线语音识别模型？"),
                        message: String(localized: "已生成的播客字幕与有声书文字版不受影响；移除后可随时重新下载。"),
                        button: String(localized: "移除")
                    ) {
                        onRemove()
                    }
                }
                .buttonStyle(YYButtonStyle(kind: .danger, size: .small))
            }
        case .failed:
            Button("重试", action: onStart)
                .buttonStyle(YYButtonStyle(kind: .raised, size: .small))
        case .idle:
            Button("下载", action: onStart)
                .buttonStyle(YYButtonStyle(kind: .main, size: .small))
        }
    }

    @ViewBuilder
    private func phoneAddonAction(
        phase: CohereDownload.Phase,
        onStart: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onRemove: @escaping () -> Void
    ) -> some View {
        switch phase {
        case .unsupported:
            SettingsPill(String(localized: "不支持"), tone: .quiet)
        case .downloading(let frac):
            HStack(spacing: YYUI.s(6)) {
                ProgressView().controlSize(.mini)
                Text("\(Int((frac * 100).rounded()))%")
                    .font(YYUI.font(10, .medium).monospacedDigit())
                    .foregroundStyle(YYColor.ok)
                Button("取消", action: onCancel)
                    .buttonStyle(YYButtonStyle(kind: .raised, size: .small))
            }
        case .ready:
            Button("移除", action: onRemove)
                .buttonStyle(YYButtonStyle(kind: .danger, size: .small))
        case .failed:
            Button("重试", action: onStart)
                .buttonStyle(YYButtonStyle(kind: .raised, size: .small))
        case .idle:
            Button("下载", action: onStart)
                .buttonStyle(YYButtonStyle(kind: .raised, size: .small))
        }
    }
}
#endif
