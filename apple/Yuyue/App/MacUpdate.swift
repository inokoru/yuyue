#if os(macOS)
import SwiftUI
import YuyueCore

/// The shelf dialog (检查更新…) and the 设置 page. 下载并安装 hands over to Sparkle, whose own
/// window shows the download and swaps the app.
struct MacUpdateDialog: View {
    private var center: UpdateCenter { UpdateCenter.shared }

    var body: some View {
        ZStack {
            Color(yy: YYRGBA(42, 38, 34, 0.28))
                .ignoresSafeArea()
                .onTapGesture { center.dialog = .none }
            dialog
                .frame(width: center.dialog == .current || center.dialog == .offline ? 340 : 460)
                .padding(22)
                .background(YYColor.bg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.28), radius: 32, y: 16)
                .yyPopOnAppear(from: .center)
                .padding(22)
        }
        // checking → a release or 已是最新; the card resizes to it rather than jumping.
        .animation(YYMotion.layout, value: center.dialog)
        .animation(YYMotion.standard, value: center.phase)
    }

    @ViewBuilder private var dialog: some View {
        switch center.dialog {
        case .current: current
        case .offline: offline
        case .flow:
            if center.phase == .checking {
                AnyView(checking)
            } else if center.offer != nil {
                AnyView(release)
            } else {
                AnyView(current)
            }
        case .none: EmptyView()
        }
    }

    private var release: some View {
        VStack(alignment: .leading, spacing: 0) {
            head(kicker: String(localized: "新版本"), version: center.offer?.display ?? "")
            if let offer = center.offer {
                Text(meta(offer)).font(YYUI.font(12.5)).foregroundStyle(YYColor.t3).monospacedDigit().padding(.top, 6)
                ScrollView { UpdateNotesCard(offer: offer) }
                    .frame(maxHeight: 360)
                    .padding(.top, 14)
            }
            UpdateButton(
                title: center.isStaged ? String(localized: "现在重启") : String(localized: "下载并安装"),
                kind: .main,
                wide: true
            ) { center.install() }
                .padding(.top, 14)
            HStack { Spacer(); UpdateButton(title: String(localized: "稍后提醒")) { center.remindLater() }; UpdateButton(title: String(localized: "跳过此版本")) { center.skip() }; Spacer() }
                .padding(.top, 8)
            Text(center.isStaged
                ? String(localized: "安装包已在后台备好，重启即可应用；不立即重启也会在退出语阅时自动更新。")
                : String(localized: "下载并校验签名后将自动更新并重启语阅。正在进行的朗读会暂时中断，阅读进度不会丢失。"))
                .font(YYUI.font(11.5)).foregroundStyle(YYColor.t3).padding(.top, 10)
        }
    }

    private var checking: some View {
        VStack(spacing: 12) {
            YuyueMark(px: 44)
            Text("正在检查更新…").font(YYUI.font(13)).foregroundStyle(YYColor.t2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    private var current: some View {
        VStack(spacing: 0) {
            YuyueMark(px: 44).padding(.bottom, 12)
            Text("已是最新版本").font(YYUI.serif(YYUI.s(22), .semibold))
            Text("正在用 \(center.currentLabel)。\n\(center.lastSuccess.map { String(localized: "\(UpdateWhen.phrase($0)) 检查过。") } ?? "")")
                .font(YYUI.font(12.5)).foregroundStyle(YYColor.t2).multilineTextAlignment(.center).padding(.top, 8)
            UpdateButton(title: String(localized: "确定"), kind: .main) { center.dialog = .none }
                .padding(.top, 16)
        }
        .frame(maxWidth: .infinity)
    }

    private var offline: some View {
        VStack(spacing: 0) {
            YuyueMark(px: 44).padding(.bottom, 12)
            Text("无法检查更新").font(YYUI.serif(YYUI.s(22), .semibold))
            Text("请检查网络连接后重试。")
                .font(YYUI.font(12.5)).foregroundStyle(YYColor.t2).multilineTextAlignment(.center).padding(.top, 8)
            UpdateButton(title: String(localized: "重试"), kind: .main) { center.checkFromMenu() }
                .padding(.top, 16)
        }
        .frame(maxWidth: .infinity)
    }

    private func head(kicker: String, version: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            YuyueMark(px: 44)
            VStack(alignment: .leading, spacing: 0) {
                Text(kicker).font(YYUI.font(12, .semibold)).tracking(1.4)
                    .foregroundStyle(YYTint.standard.accent)
                Text(version).font(YYUI.serif(YYUI.s(version.count > 8 ? 28 : 32), .semibold)).monospacedDigit()
            }
            Spacer(minLength: 0)
        }
    }

    private func meta(_ offer: UpdateOffer) -> String {
        let day = UpdateRules.monthDay(offer.publishedAt).map { " · \($0)" } ?? ""
        return String(localized: "从 \(UpdateCenter.current)\(day)")
    }
}

extension View {
    /// 检查更新… over the shelf, and the day's check when it opens.
    func updateDialog() -> some View {
        overlay {
            if UpdateCenter.shared.dialog != .none { MacUpdateDialog().transition(.opacity) }
        }
        .animation(YYMotion.standard, value: UpdateCenter.shared.dialog != .none)
        .task { UpdateCenter.shared.boot() }
    }
}

/// 设置 › 关于: a centered, responsive two-page bookplate spread (书扉 + 牌记). The left folio
/// carries the 阅 seal, Songti title, three-line creed, and graphite signature aligned flush with
/// the cards' foot; the right folio holds version & updates, changelog, feedback, privacy, and
/// open-source credits, flexing smoothly across narrow and wide windows.
struct MacUpdateSettings: View {
    var reveal: SettingsReveal? = nil

    fileprivate enum SheetKind: String, Identifiable {
        case changelog, feedback, privacy, licences
        var id: String { rawValue }
    }

    private var center: UpdateCenter { UpdateCenter.shared }
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }
    @State private var activeSheet: SheetKind?
    @State private var hoverAuthor = false
    @State private var hoverSig = false
    @State private var hoverSkip = false
    /// A click on the signature or the line under it writes the signature out.
    @State private var signRun = 0
    @State private var releases: [StructuredRelease] = BundledChangelog.load()

    private static let author = URL(string: "https://github.com/nowtin")!
    private static let source = URL(string: "https://github.com/inokoru/yuyue")!
    private static let issues = URL(string: "https://github.com/inokoru/yuyue/issues")!
    private static let releasesURL = URL(string: "https://github.com/inokoru/yuyue/releases")!
    private static let noticeURL = URL(string: "https://github.com/inokoru/yuyue/blob/main/NOTICE")!
    private static let hair = Color.yyDynamic(light: YYRGBA(223, 219, 211), dark: YYRGBA(53, 50, 46))

    private var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    private var currentEdition: Int? {
        UpdateRules.edition(of: UpdateCenter.current, in: releases)
    }

    var body: some View {
        GeometryReader { proxy in
            let metrics = AboutSpreadMetrics(viewportWidth: proxy.size.width)
            ScrollViewReader { scrollProxy in
                ScrollView {
                    OpticalCenterLayout(viewportHeight: proxy.size.height) {
                        BookplateSpreadLayout(
                            leftWidth: metrics.leftWidth,
                            rightWidth: metrics.rightWidth,
                            spacing: metrics.gutter
                        ) {
                            leftFolio
                            rightFolio
                        }
                        .padding(.horizontal, metrics.horizontalMargin)
                    }
                    .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
                .task(id: reveal?.id) {
                    guard let reveal, reveal.anchor.page == .update else { return }
                    try? await Task.sleep(for: .milliseconds(60))
                    guard !Task.isCancelled else { return }
                    withAnimation(YYMotion.standard) {
                        scrollProxy.scrollTo(reveal.anchor, anchor: .center)
                    }
                }
            }
        }
        .onAppear { center.boot() }
        .sheet(item: $activeSheet) { kind in
            sheetView(for: kind)
        }
    }

    // MARK: Left Folio (书扉)

    private var leftFolio: some View {
        let isEn = AppLanguage.running == .en
        return VStack(alignment: .leading, spacing: 0) {
            Image(.aboutBrandMark)
                .resizable()
                .interpolation(.high)
                .aspectRatio(1, contentMode: .fit)
                .frame(width: 54, height: 54)
                .accessibilityHidden(true)
            if isEn {
                Text("语阅")
                    .font(.system(size: 28, weight: .semibold, design: .serif))
                    .tracking(0.6)
                    .foregroundStyle(YYColor.t1)
                    .padding(.top, 18)
                Text(verbatim: "语阅 · for macOS")
                    .font(.system(size: 13, design: .serif).italic())
                    .tracking(0.26)
                    .foregroundStyle(YYColor.t3)
                    .padding(.top, 5)
            } else {
                Text("语阅")
                    .font(YYUI.serif(28, .semibold))
                    .tracking(3.92)
                    .foregroundStyle(YYColor.t1)
                    .padding(.top, 16)
                Text(verbatim: "Yuyue for macOS")
                    .font(.system(size: 13, design: .serif).italic())
                    .tracking(0.26)
                    .foregroundStyle(YYColor.t3)
                    .padding(.top, 5)
            }
            Rectangle()
                .fill(Self.hair)
                .frame(width: 24, height: 1.5)
                .padding(.top, 18)
                .padding(.bottom, 16)
            Text("读着听，听着读，进度接得上。\n没有账号与广告，\n书与笔记都留在你手里。")
                .font(isEn ? .system(size: 13, design: .serif) : YYUI.serif(13.5))
                .lineSpacing(isEn ? 5.5 : 7.5)
                .foregroundStyle(YYColor.t2)
                .fixedSize(horizontal: false, vertical: true)

            AboutStarButton {
                NSWorkspace.shared.open(Self.source)
            }
            .padding(.top, 18)

            Spacer(minLength: 20)

            PencilSignature(size: 58, run: signRun)
                .opacity(hoverSig ? 1 : 0.86)
                .onHover { hoverSig = $0 }
                .animation(YYMotion.quick, value: hoverSig)
            HStack(spacing: 4) {
                Text(verbatim: "by")
                    .foregroundStyle(YYColor.t3)
                Button {
                    NSWorkspace.shared.open(Self.author)
                } label: {
                    Text(verbatim: "nowtin")
                        .font(.yy(size: 11, weight: .medium))
                        .underline(hoverAuthor, color: YYColor.t3)
                        .foregroundStyle(YYColor.t1)
                }
                .buttonStyle(.plain)
                .onHover { hoverAuthor = $0 }
                Text(verbatim: "· GPL-3.0")
                    .foregroundStyle(YYColor.t3)
            }
            .font(.yy(size: 11))
            .tracking(0.22)
            .padding(.top, 4)
            .contentShape(.rect)
            .onTapGesture { signRun += 1 }
        }
        .padding(.top, 6)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Right Folio (牌记与操作)

    @AppStorage(AirTraffic.prefKey) private var analyticsEnabled = true

    private var rightFolio: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let offer = center.offer, center.phase == .release {
                offerCard(offer)
            }

            AboutCard {
                versionHeaderRow
                    .settingsAnchor(.aboutVersion)
                AboutNavRow(title: String(localized: "更新日志"), value: changelogSummary) {
                    activeSheet = .changelog
                }
                .settingsAnchor(.aboutChangelog)
                AboutRow(String(localized: "自动检查更新"),
                         detail: String(localized: "每天启动时检查一次，仅读取版本号，不上传本地数据")) {
                    SettingsSwitch(isOn: Binding(get: { center.autoOn }, set: { center.autoOn = $0 }))
                }
                .settingsAnchor(.aboutAutoUpdate)
                AboutRow(String(localized: "更新渠道"),
                         detail: String(localized: "测试版先拿到新功能；换回正式版后随下个正式版恢复")) {
                    YYPaperDropdown(
                        entries: UpdateChannel.allCases.map { c in
                            .option(
                                id: c.id,
                                title: c.title,
                                detail: c == .stable ? String(localized: "稳定发布") : String(localized: "抢先体验"),
                                selected: c == center.channel
                            ) {
                                center.channel = c
                            }
                        },
                        align: .trailing,
                        minWidth: 168
                    ) {
                        YYPaperPickerLabel(title: center.channel.title, compact: true)
                    }
                }
                .help(UpdateChannel.detail)
                .settingsAnchor(.aboutChannel)
            }

            AboutCard {
                AboutRow(String(localized: "问题与建议"),
                         detail: String(localized: "可附截图，无需注册账号")) {
                    HStack(spacing: 10) {
                        AboutLinkButton(title: "GitHub", prominent: false) {
                            NSWorkspace.shared.open(Self.issues)
                        }
                        AboutPillButton(title: String(localized: "写反馈"), small: true, opens: true) {
                            activeSheet = .feedback
                        }
                    }
                }
                .settingsAnchor(.aboutFeedback)
                AboutRow(String(localized: "匿名使用统计"),
                         detail: String(localized: "仅记录功能使用形态，不关联身份，绝不收集书名、笔记或搜索词")) {
                    SettingsSwitch(isOn: Binding(
                        get: { analyticsEnabled },
                        set: { newValue in
                            analyticsEnabled = newValue
                            AirTraffic.setEnabled(newValue)
                        }
                    ))
                }
                .settingsAnchor(.aboutAnalytics)
                AboutNavRow(title: String(localized: "隐私说明"),
                            value: String(localized: "书库仅存本机 · 可关匿名统计")) {
                    activeSheet = .privacy
                }
                .settingsAnchor(.aboutPrivacy)
                AboutNavRow(title: String(localized: "开源许可与致谢"),
                            value: String(localized: "GPL-3.0 与组件清单")) {
                    activeSheet = .licences
                }
                .settingsAnchor(.aboutLicences)
                HStack(alignment: .center, spacing: 12) {
                    Text("源代码")
                        .font(.yy(size: 12.5, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                    Spacer(minLength: 12)
                    AboutLinkButton(title: "github.com/inokoru/yuyue", prominent: true) {
                        NSWorkspace.shared.open(Self.source)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .frame(minHeight: 39)
            }
        }
        .animation(YYMotion.standard, value: center.phase)
    }

    private var versionHeaderRow: some View {
        let isEn = AppLanguage.running == .en
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if let edition = currentEdition {
                        Text("第 \(edition) 版")
                            .font(isEn ? .system(size: 17, weight: .semibold, design: .serif) : YYUI.serif(17, .semibold))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t1)
                        Text(verbatim: "v\(UpdateCenter.current) (\(buildNumber))")
                            .font(.system(size: 12, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                    } else {
                        Text(verbatim: "v\(UpdateCenter.current) (\(buildNumber))")
                            .font(isEn ? .system(size: 17, weight: .semibold, design: .serif) : YYUI.serif(17, .semibold))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t1)
                    }
                }
                if center.phase != .release {
                    versionStatusLine
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 10)
            if center.phase == .later || center.phase == .skipped, center.offer != nil {
                AboutPillButton(title: String(localized: "查看更新")) {
                    center.lookAnyway()
                }
            } else if center.phase != .release {
                AboutPillButton(title: checkButtonTitle) {
                    Task { await center.check(manual: true) }
                }
                .disabled(center.phase == .checking)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .animation(YYMotion.standard, value: center.phase)
    }

    @ViewBuilder private var versionStatusLine: some View {
        if center.phase == .checking {
            Text("正在检查更新…")
                .font(.yy(size: 12))
                .foregroundStyle(YYColor.t2)
        } else if center.phase == .checkFailed {
            Text("无法检查更新，请检查网络连接后重试。")
                .font(.yy(size: 12))
                .foregroundStyle(YYColor.danger)
        } else if center.phase == .later, let ver = center.offer?.display {
            Text(center.remindUntil.map { String(localized: "已延后提醒 \(ver)（\(UpdateWhen.monthDay($0)) 后）") }
                 ?? String(localized: "已延后提醒 \(ver)"))
                .font(.yy(size: 12))
                .foregroundStyle(YYColor.t3)
        } else if center.phase == .skipped, let ver = center.offer?.display {
            Text("已跳过 \(ver)")
                .font(.yy(size: 12))
                .foregroundStyle(YYColor.t3)
        } else if center.lastWasCurrent, center.lastSuccess != nil {
            Text(center.checkedLine())
                .font(.yy(size: 12, weight: .medium))
                .foregroundStyle(YYColor.ok)
        } else if center.lastSuccess != nil {
            Text(center.checkedLine())
                .font(.yy(size: 12))
                .foregroundStyle(YYColor.t3)
        } else {
            Text("尚未检查更新")
                .font(.yy(size: 12))
                .foregroundStyle(YYColor.t3)
        }
    }

    private var checkButtonTitle: String {
        switch center.phase {
        case .checking: String(localized: "正在检查…")
        case .checkFailed: String(localized: "重试")
        default: String(localized: "检查更新")
        }
    }

    private var changelogSummary: String {
        guard let latest = releases.first else { return UpdateCenter.current }
        let count = latest.sections.reduce(0) { $0 + $1.items.count }
        if !latest.date.isEmpty, count > 0 {
            let day = latest.date.replacingOccurrences(of: "-", with: ".")
            return "\(day) · " + String(localized: "\(count) 项")
        }
        return latest.version
    }

    private func offerCard(_ offer: UpdateOffer) -> some View {
        let items = offer.notes.sections.flatMap(\.items)
        let meta = [UpdateRules.monthDay(offer.publishedAt), offer.assetSize > 0 ? UpdateRules.megabytes(offer.assetSize) : nil]
            .compactMap { $0 }
            .joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(offer.display)
                    .font(YYUI.serif(18, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(UpdatePaper.ink)
                Text(center.isStaged ? String(localized: "已备好") : String(localized: "可以安装"))
                    .font(.yy(size: 11, weight: .semibold))
                    .foregroundStyle(YYColor.ok)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(YYColor.ok.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(YYColor.ok.opacity(0.28), lineWidth: 0.75))
                Spacer(minLength: 8)
                if !meta.isEmpty {
                    Text(meta)
                        .font(.yy(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(UpdatePaper.ink2)
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                if !offer.notes.lede.isEmpty {
                    Text(offer.notes.lede)
                        .font(.yy(size: 12.5))
                        .lineSpacing(3)
                        .foregroundStyle(UpdatePaper.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Circle()
                            .fill(YYColor.t3.opacity(0.65))
                            .frame(width: 4, height: 4)
                            .alignmentGuide(.firstTextBaseline) { $0.height }
                        Text(item)
                            .font(.yy(size: 12.5))
                            .lineSpacing(3)
                            .foregroundStyle(UpdatePaper.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, 2)
                }
                if offer.notes.lede.isEmpty, items.isEmpty {
                    Text("这一版的说明写在发布页上。")
                        .font(.yy(size: 12.5))
                        .foregroundStyle(UpdatePaper.ink)
                }
            }
            .padding(.top, 7)
            .padding(.bottom, 10)
            HStack(spacing: 8) {
                AboutPillButton(
                    title: center.isStaged ? String(localized: "现在重启") : String(localized: "下载并安装"),
                    primary: true
                ) {
                    center.install()
                }
                AboutPillButton(title: String(localized: "稍后提醒")) {
                    center.remindLater()
                }
                Button(String(localized: "跳过此版本")) {
                    center.skip()
                }
                .buttonStyle(.plain)
                .font(.yy(size: 12))
                .foregroundStyle(hoverSkip ? YYColor.t1 : YYColor.t3)
                .onHover { hoverSkip = $0 }
                .animation(YYMotion.quick, value: hoverSkip)
                .padding(.leading, 4)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .background(UpdatePaper.bg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(UpdatePaper.line, lineWidth: 0.5))
    }

    // MARK: Sheets

    @ViewBuilder private func sheetView(for kind: SheetKind) -> some View {
        switch kind {
        case .changelog:
            AboutPaperSheet(title: String(localized: "更新日志"),
                            subtitle: String(localized: "查看各版本更新内容"),
                            close: { activeSheet = nil }) {
                ChangelogSheetContent(releases: releases, offer: center.offer, tint: tint, releasesURL: Self.releasesURL)
            }
        case .feedback:
            FeedbackForm { activeSheet = nil }
                .frame(width: 500)
                .frame(minHeight: 592, idealHeight: 608)
                .buttonStyle(.automatic)
                .paperWindow()
        case .privacy:
            AboutPaperSheet(title: String(localized: "隐私说明"),
                            subtitle: String(localized: "书库仅存本机，不含身份与广告"),
                            close: { activeSheet = nil }) {
                PrivacySheetContent()
            }
        case .licences:
            AboutPaperSheet(title: String(localized: "开源许可与致谢"),
                            subtitle: "GPL-3.0 · NOTICE",
                            close: { activeSheet = nil }) {
                LicencesSheetContent(tint: tint, noticeURL: Self.noticeURL)
            }
        }
    }
}

// MARK: - Responsive Bookplate Layout

/// Responsive geometry for the two-folio bookplate spread across narrow (860pt),
/// default (1020pt), and wide (1380pt+) macOS Settings windows.
struct AboutSpreadMetrics {
    let leftWidth: CGFloat
    let gutter: CGFloat
    let rightWidth: CGFloat
    let horizontalMargin: CGFloat

    init(viewportWidth: CGFloat) {
        let minMargin: CGFloat = 28
        let narrowViewport: CGFloat = 676  // 860pt min window - 184pt sidebar
        let wideViewport: CGFloat = 1120   // ~1304pt window - 184pt sidebar
        let t = min(max((viewportWidth - narrowViewport) / (wideViewport - narrowViewport), 0), 1)

        let desiredLeft = Self.lerp(204, 218, t).rounded()
        let desiredGutter = Self.lerp(28, 48, t).rounded()
        let desiredRight = Self.lerp(388, 600, t).rounded()

        let usable = max(0, viewportWidth - minMargin * 2)
        let desiredTotal = desiredLeft + desiredGutter + desiredRight

        if usable >= desiredTotal || usable == 0 {
            leftWidth = desiredLeft
            gutter = desiredGutter
            rightWidth = desiredRight
            horizontalMargin = minMargin
        } else {
            let compactGutter = max(20, min(desiredGutter, usable * 0.045)).rounded()
            let compactLeft = max(184, min(desiredLeft, usable * 0.34)).rounded()
            let compactRight = max(280, usable - compactLeft - compactGutter)
            leftWidth = compactLeft
            gutter = compactGutter
            rightWidth = compactRight
            horizontalMargin = minMargin
        }
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }
}

/// Places the left bookplate folio and right info folio side by side, matching the left folio's
/// height to the taller sibling in a single layout pass so the colophon aligns flush with the cards.
private nonisolated struct BookplateSpreadLayout: Layout {
    let leftWidth: CGFloat
    let rightWidth: CGFloat
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let leftMin = subviews[0].sizeThatFits(ProposedViewSize(width: leftWidth, height: nil))
        let right = subviews[1].sizeThatFits(ProposedViewSize(width: rightWidth, height: nil))
        return CGSize(width: leftWidth + spacing + rightWidth, height: max(leftMin.height, right.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let right = subviews[1].sizeThatFits(ProposedViewSize(width: rightWidth, height: nil))
        let height = max(bounds.height, right.height)
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: leftWidth, height: height)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.minX + leftWidth + spacing, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: rightWidth, height: right.height)
        )
    }
}

/// Centers its child horizontally and places it at an optical vertical balance (`topRatio` of spare
/// height, clamped to `minTop` / `minBottom`) when shorter than the viewport, while allowing natural
/// scrolling when taller.
private nonisolated struct OpticalCenterLayout: Layout {
    let viewportHeight: CGFloat
    var topRatio: CGFloat = 0.38
    var minTop: CGFloat = 48
    var minBottom: CGFloat = 32

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let childSize = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let width = proposal.width ?? childSize.width
        let minContentHeight = childSize.height + minTop + minBottom
        return CGSize(width: width, height: max(viewportHeight, minContentHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let childSize = child.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        let spare = bounds.height - childSize.height
        let top: CGFloat
        if spare <= minTop + minBottom {
            top = minTop
        } else {
            top = min(max(minTop, (spare * topRatio).rounded()), spare - minBottom)
        }
        let x = bounds.minX + ((bounds.width - childSize.width) / 2).rounded()
        child.place(
            at: CGPoint(x: x, y: bounds.minY + top),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: childSize.width, height: childSize.height)
        )
    }
}

// MARK: - About Row Pieces & Sheets

private struct AboutCard<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        YYDividedVStack(inset: 16) { content }
            .background(YYColor.card, in: .rect(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(scheme == .dark ? Color(yy: YYRGBA(255, 255, 255, 0.06)) : YYColor.line, lineWidth: 0.5))
        .shadow(color: scheme == .dark ? .clear : Color(yy: YYRGBA(51, 46, 41, 0.04)), radius: 1, y: 1)
    }
}

private struct AboutRow<Trailing: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let trailing: Trailing

    init(_ title: String, detail: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.detail = detail
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.yy(size: 12.5, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                if let detail {
                    Text(detail)
                        .font(.yy(size: 11))
                        .lineSpacing(2.5)
                        .foregroundStyle(YYColor.t3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            trailing
                .environment(\.settingsRowTitle, title)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(minHeight: 46)
    }
}

private struct AboutPillButton: View {
    let title: String
    var primary = false
    var small = false
    var opens = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if opens {
                    YYOpenLabel(title)
                } else {
                    Text(title)
                }
            }
            .font(.yy(size: 12, weight: primary ? .semibold : .medium))
            .foregroundStyle(primary ? YYTint.standard.accent : YYColor.t1)
            .padding(.horizontal, small ? 11 : 14)
            .frame(height: small ? 25 : 28)
        }
        .buttonStyle(YYPillChrome(role: primary ? .primary : .secondary))
    }
}

private struct AboutStarButton: View {
    let action: () -> Void
    @State private var hover = false
    @Environment(\.colorScheme) private var scheme

    private var starColor: Color {
        scheme == .dark
            ? Color(red: 0.94, green: 0.71, blue: 0.24)
            : Color(red: 0.90, green: 0.63, blue: 0.13)
    }

    private var borderColor: Color {
        if hover { return YYColor.t1.opacity(scheme == .dark ? 0.55 : 0.7) }
        return scheme == .dark ? Color.white.opacity(0.14) : Color(yy: YYRGBA(212, 208, 200))
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "star.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(starColor)
                Text("给语阅点个 Star")
                    .font(.yy(size: 12.5, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(hover ? YYColor.t1 : YYColor.t3)
            }
            .padding(.horizontal, 13)
            .frame(height: 30)
            .background(YYColor.card, in: Capsule())
            .overlay(Capsule().strokeBorder(borderColor, lineWidth: 0.5))
            .shadow(color: Color.black.opacity(scheme == .dark ? 0.36 : 0.06), radius: hover ? 8 : 5, y: 2)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(YYMotion.quick, value: hover)
    }
}

private struct AboutNavRow: View {
    let title: String
    var value: String?
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 12) {
                Text(title)
                    .font(.yy(size: 12.5, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                Spacer(minLength: 12)
                HStack(spacing: 3) {
                    if let value {
                        Text(value)
                            .font(.yy(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(hover ? YYColor.t1 : YYColor.t3)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(hover ? YYColor.t1 : YYColor.t3)
                        .offset(x: hover && !YYMotion.reduce ? 1.5 : 0)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .frame(minHeight: 39)
            .background(YYColor.t1.opacity(hover ? 0.028 : 0))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(YYMotion.quick, value: hover)
    }
}

private struct AboutLinkButton: View {
    let title: String
    var prominent = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(verbatim: title)
                    .underline(hover, color: YYColor.t3)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 8.5, weight: .medium))
                    .opacity(0.75)
            }
            .font(.yy(size: 12, weight: prominent ? .medium : .regular))
            .foregroundStyle(prominent ? YYColor.t1 : (hover ? YYColor.t1 : YYColor.t3))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(YYMotion.quick, value: hover)
    }
}

private struct AboutPaperSheet<Content: View>: View {
    let title: String
    var subtitle: String?
    let close: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            YYSheetHeader(title: title, subtitle: subtitle, close: close)
                .padding(.leading, YYUI.s(20))
                .padding(.trailing, YYUI.s(16))
                .padding(.top, YYUI.s(15))
                .padding(.bottom, YYUI.s(10))
            Rectangle()
                .fill(YYColor.line)
                .frame(height: 0.5)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    content
                }
                .padding(.horizontal, YYUI.s(20))
                .padding(.vertical, YYUI.s(16))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(width: 500, height: 470)
        .background(YYColor.bg)
        .buttonStyle(.automatic)
        .paperWindow()
    }
}

private struct ChangelogSheetContent: View {
    let releases: [StructuredRelease]
    let offer: UpdateOffer?
    let tint: YYTint
    let releasesURL: URL

    var body: some View {
        let isEn = AppLanguage.running == .en
        if let offer, releases.first?.version != offer.display {
            let offerEdition = offer.edition ?? (releases.isEmpty ? nil : releases.count + 1)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let offerEdition {
                        Text("第 \(offerEdition) 版")
                            .font(isEn ? .system(size: 16, weight: .semibold, design: .serif) : YYUI.serif(16, .semibold))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t1)
                        Text(verbatim: "v\(offer.display)")
                            .font(.system(size: 11.5, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                    } else {
                        Text(verbatim: "v\(offer.display)")
                            .font(isEn ? .system(size: 16, weight: .semibold, design: .serif) : YYUI.serif(16, .semibold))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t1)
                    }
                    badge(String(localized: "有更新"))
                    Spacer()
                    if let day = UpdateRules.monthDay(offer.publishedAt) {
                        Text(day).font(.yy(size: 11.5)).monospacedDigit().foregroundStyle(YYColor.t3)
                    }
                }
                UpdateNotesCard(offer: offer)
            }
        }
        ForEach(Array(releases.enumerated()), id: \.offset) { index, release in
            let edition = releases.count - index
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("第 \(edition) 版")
                        .font(isEn ? .system(size: 16, weight: .semibold, design: .serif) : YYUI.serif(16, .semibold))
                        .monospacedDigit()
                        .foregroundStyle(YYColor.t1)
                    Text(verbatim: "v\(release.version)")
                        .font(.system(size: 11.5, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(YYColor.t3)
                    if release.version == UpdateCenter.current {
                        badge(String(localized: "当前版本"))
                    }
                    Spacer()
                    if let day = UpdateRules.monthDay(release.date) {
                        Text(day).font(.yy(size: 11.5)).monospacedDigit().foregroundStyle(YYColor.t3)
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    if !release.lead.isEmpty {
                        Text(verbatim: release.lead)
                            .font(.yy(size: 12.5))
                            .lineSpacing(3.5)
                            .foregroundStyle(UpdatePaper.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(Array(release.sections.enumerated()), id: \.offset) { _, section in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: section.title)
                                .font(.yy(size: 11, weight: .semibold))
                                .foregroundStyle(YYColor.t3)
                                .padding(.top, 2)
                            ForEach(Array(section.items.enumerated()), id: \.offset) { _, item in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Circle()
                                        .fill(YYColor.t3.opacity(0.65))
                                        .frame(width: 4, height: 4)
                                        .alignmentGuide(.firstTextBaseline) { $0.height }
                                    structuredItemText(item, isEn: isEn)
                                        .font(.yy(size: 12.5))
                                        .lineSpacing(3)
                                        .foregroundStyle(UpdatePaper.ink)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(UpdatePaper.bg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(UpdatePaper.line, lineWidth: 0.5))
            }
        }
        HStack {
            Spacer()
            AboutLinkButton(title: String(localized: "在 GitHub 查看全部发布记录")) {
                NSWorkspace.shared.open(releasesURL)
            }
            Spacer()
        }
        .padding(.top, 4)
    }

    private func structuredItemText(_ item: ChangelogItem, isEn: Bool) -> Text {
        guard !item.label.isEmpty else { return Text(verbatim: item.body) }
        let sep = isEn ? ": " : "："
        let plat: Text = if let p = item.platform, !p.isEmpty {
            Text(verbatim: isEn ? " (\(p))" : "（\(p)）").foregroundStyle(UpdatePaper.ink2)
        } else {
            Text(verbatim: "")
        }
        return Text(verbatim: item.label).fontWeight(.semibold) + plat + Text(verbatim: "\(sep)\(item.body)")
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.yy(size: 10, weight: .medium))
            .foregroundStyle(YYColor.t2)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))
    }
}

private struct PrivacySheetContent: View {
    private var items: [(String, String)] {
        [
            (String(localized: "没有账号，也没有广告"),
             String(localized: "语阅没有账号、没有广告，也不做跨应用追踪。默认开启匿名使用统计，仅记录功能使用形态（如导入格式、界面浏览、朗读与音频功能使用），不关联身份，绝不收集书名、笔记、搜索词、网址或邮箱，可随时在「关于」页关闭。")),
            (String(localized: "书与笔记留在本地"),
             String(localized: "书、进度、笔记和生词都保存在这台设备上。开启同步后，它们只在你的设备和你选择的网盘（iCloud 云盘、WebDAV、Google Drive 或 S3 对象存储）之间传输，语阅看不到。")),
            (String(localized: "你自己的服务密钥"),
             String(localized: "书伴默认使用设备自带模型，无需联网。当你填写自己的密钥时，提问和书中相关片段会直接发给你所选的服务商，费用和隐私条款按你与服务商的约定；密钥仅保存在本机应用目录中，仅限当前系统账号访问，不同步、不上传。")),
            (String(localized: "云端声音与笔记导出"),
             String(localized: "百度在线语音和微软 Edge 语音会将当前朗读的句子发往对应在线语音服务；自行配置的云端声音和笔记导出（Notion、flomo、新枝）仅在你选用并填写密钥或链接时联网，朗读句子或笔记内容直接发往你所选服务。已朗读的音频缓存在本机。")),
            (String(localized: "查词翻译与本地语音"),
             String(localized: "离线词典查词在设备本地完成；主动触发在线多引擎翻译时，仅将选中文本发往你所选的翻译引擎；按需从 GitHub Releases、魔搭（ModelScope）或 Hugging Face 下载的对齐模型、声音包、开源字体与本地语音模型都在设备上离线运行（字体预览样字按需从 Google Fonts 加载，试听页每日名句按需拉取一言接口），书库与录音不出本机。")),
            (String(localized: "问题反馈与崩溃诊断"),
             String(localized: "主动提交的反馈和截图仅发给开发者，不会公开，也不收集邮箱；应用意外闪退时会在下次启动自动上报匿名崩溃堆栈和基础设备信息，用于排查修复，不关联个人身份。")),
            (String(localized: "匿名检查更新与签名校验"),
             String(localized: "自动检查更新每天仅从 GitHub 读取一次版本号文件，不附带任何个人或设备信息（可在「关于」页关闭）；安装包经安全签名校验后才会替换。")),
        ]
    }

    var body: some View {
        SettingsCard {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.0)
                        .font(.yy(size: 12.5, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                    Text(item.1)
                        .font(.yy(size: 11.5))
                        .lineSpacing(3)
                        .foregroundStyle(YYColor.t2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct LicencesSheetContent: View {
    let tint: YYTint
    let noticeURL: URL

    private let coreLibraries: [(String, String)] = [
        ("Sparkle 2", "MIT"),
        ("UniFFI", "MPL-2.0"),
        ("SQLite · rusqlite", "Public Domain · MIT"),
        ("serde · ICU4X · blake3 · html5ever · roxmltree · lewton …", "MIT / Apache-2.0"),
        ("rars · rust-lzo1x · foliate-js", "MIT"),
        ("zhconv", "GPL-2.0-or-later"),
        ("OpenCC dictionaries", "Apache-2.0"),
        ("ONNX Runtime · transcribe.cpp / ggml", "MIT"),
        ("ECDICT · pinyin / pypinyin", "MIT"),
        ("Simple Icons", "CC0 1.0"),
    ]

    private var voiceAndModels: [(String, String, String)] {
        [
            ("NeuTTS Mini 1",
             String(localized: "按需下载的本地 9 语超轻量离线旁白与本地克隆模型（语音编码器 Apache-2.0，日文词典 BSD-3-Clause）"),
             "NeuTTS Open License 1.1"),
            ("Kokoro-82M-v1.1-zh",
             String(localized: "按需下载的本地中英离线旁白语音模型"),
             "Apache-2.0"),
            ("Cohere Transcribe 2.0 (Nano / Full)",
             String(localized: "按需下载的本地 14 语离线语音识别与有声书对齐模型（Q4_K_M）"),
             "Apache-2.0"),
            ("Silero VAD v6.2 · NVIDIA Sortformer v2.1",
             String(localized: "可选神经静音降噪（MIT）与播客 4 说话人分离模型（NVIDIA Open Model License）"),
             "MIT / NVIDIA"),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: "语阅 Yuyue")
                    .font(YYUI.serif(15, .semibold))
                    .foregroundStyle(UpdatePaper.ink)
                Spacer()
                Text(verbatim: "GPL-3.0")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(tint.accent)
            }
            Text("自由软件：你可以按 GNU General Public License 第 3 版的条款自由使用、修改和再分发。完整的许可文本随源代码一起发布。")
                .font(.yy(size: 11.5))
                .lineSpacing(3)
                .foregroundStyle(UpdatePaper.ink2)
                .fixedSize(horizontal: false, vertical: true)
            AboutLinkButton(title: String(localized: "在 GitHub 查看 NOTICE")) {
                NSWorkspace.shared.open(noticeURL)
            }
            .padding(.top, 2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(UpdatePaper.bg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(UpdatePaper.line, lineWidth: 0.5))

        Text("开源组件")
            .font(.yy(size: 11.5, weight: .semibold))
            .foregroundStyle(YYColor.t2)
            .padding(.horizontal, 2)

        SettingsCard {
            ForEach(Array(coreLibraries.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: item.0)
                        .font(.yy(size: 12))
                        .foregroundStyle(YYColor.t1)
                    Spacer(minLength: 8)
                    Text(verbatim: item.1)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(YYColor.t3)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8.5)
            }
        }

        Text("声音与按需下载模型")
            .font(.yy(size: 11.5, weight: .semibold))
            .foregroundStyle(YYColor.t2)
            .padding(.horizontal, 2)

        SettingsCard {
            ForEach(Array(voiceAndModels.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.0)
                            .font(.yy(size: 12, weight: .medium))
                            .foregroundStyle(YYColor.t1)
                        Text(item.1)
                            .font(.yy(size: 10.5))
                            .foregroundStyle(YYColor.t3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Text(verbatim: item.2)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(YYColor.t3)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
            }
        }
    }
}
#endif
