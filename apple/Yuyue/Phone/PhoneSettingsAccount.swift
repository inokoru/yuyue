#if os(iOS)
import AuthenticationServices
import SwiftUI
import UniformTypeIdentifiers
import YuyueCore

// MARK: - 同步

/// 同步: how it is going and each device's last book on top, the three ways in the
/// middle, what goes along below.
struct PhoneSync: View {
    let library: Library
    @State private var picking = false
    @State private var signingIn = false
    @State private var signingInMethod: Sync.Method?
    @State private var problem: String?
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    private let tint = YYTint.standard

    private var sync: Sync { library.sync }

    var body: some View {
        YYPage {
            PhoneSettingsLead(String(localized: "通过个人云盘在多台设备间同步"))
            statusCard.padding(.top, YYUI.s(12)).padding(.bottom, YYUI.s(10))
            ConflictsBanner(library: library, spacing: YYUI.s(10))
            groupLabel(String(localized: "同步方式")).padding(.top, YYUI.s(8))
            YYGroup {
                method(.icloud, "icloud", "iCloud", sync.method == .icloud && sync.isOn ? String(localized: "iCloud 云盘中你选择的文件夹") : String(localized: "使用 iCloud 云盘中的文件夹"))
                NavigationLink { PhoneWebDAV(sync: sync) } label: {
                    methodLabel(.webdav, "server.rack", "WebDAV",
                                sync.method == .webdav ? (sync.webdav.map { $0.url.host() ?? $0.url.absoluteString } ?? "") : String(localized: "坚果云、群晖、Nextcloud…"))
                }
                .buttonStyle(.plain)
                NavigationLink { PhoneS3(sync: sync) } label: {
                    methodLabel(.s3, "cylinder.split.1x2", "S3",
                                sync.method == .s3 ? (sync.s3?.bucket ?? "") : String(localized: "R2、MinIO、OSS、AWS S3…"))
                }
                .buttonStyle(.plain)
                method(.googleDrive, "globe", "Google Drive",
                       GoogleAuth.clientID == nil ? String(localized: "适合跨 Android 同步 · 即将支持") : sync.method == .googleDrive ? (sync.googleEmail ?? String(localized: "已登录")) : String(localized: "用你自己的 Google 账号"))
                    .disabled(GoogleAuth.clientID == nil || signingIn)
                method(.oneDrive, "icloud.and.arrow.up", "OneDrive",
                       OneDriveAuth.clientID == nil ? String(localized: "跨平台个人云盘 · 即将支持") : sync.method == .oneDrive ? (sync.oneDriveEmail ?? String(localized: "已登录")) : String(localized: "用你自己的 Microsoft 账号"))
                    .disabled(OneDriveAuth.clientID == nil || signingIn)
                if signingIn {
                    HStack(spacing: YYUI.s(8)) {
                        ProgressView().controlSize(.small)
                        Text(signingInMethod == .oneDrive ? String(localized: "在弹出的页面里登录 OneDrive…") : String(localized: "在弹出的页面里登录 Google…"))
                            .font(YYUI.font(11)).foregroundStyle(YYColor.t2)
                    }
                    .frame(minHeight: YYUI.s(38))
                }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.circle").font(YYUI.font(11)).foregroundStyle(YYColor.danger)
                        .frame(minHeight: YYUI.s(38))
                }
            }
            .animation(YYMotion.standard, value: signingIn)
            .animation(YYMotion.standard, value: problem)
            .padding(.bottom, YYUI.s(14))
            groupLabel(String(localized: "同步内容"))
            YYGroup {
                included(String(localized: "进度和书签"), .reading)
                included(String(localized: "笔记和生词"), .notes)
                described(String(localized: "设置和替换规则"), String(localized: "字号按设备独立保存")) {
                    YYSwitch(isOn: Binding(get: { sync.includes(.settings) }, set: { sync.include(.settings, $0) }), label: String(localized: "设置和替换规则"))
                }
                described(
                    String(localized: "书文件"),
                    sync.syncsFilesOnCellular
                        ? String(localized: "在 Wi‑Fi 与移动网络下传输，占用你的网盘空间；播客单集体积很小，始终同步")
                        : String(localized: "仅在 Wi‑Fi 下传输，占用你的网盘空间；播客单集体积很小，始终同步")
                ) {
                    YYSwitch(isOn: Binding(get: { sync.syncsFiles }, set: { sync.syncFiles($0) }), label: String(localized: "书文件"))
                }
                if sync.syncsFiles {
                    described(String(localized: "允许使用移动网络"), String(localized: "用移动数据自动同步书文件，关闭时点书也能单独下载")) {
                        YYSwitch(isOn: Binding(get: { sync.syncsFilesOnCellular }, set: { sync.syncFilesOnCellular($0) }), label: String(localized: "允许使用移动网络"))
                    }
                }
                described(String(localized: "有声书录音"), String(localized: "仅在 Wi‑Fi 下同步完整音频文件；关闭时仅同步句级对齐信息，其他设备导入同名音频即可直接跟读")) {
                    YYSwitch(isOn: Binding(get: { sync.syncsRecordings }, set: { sync.syncRecordings($0) }), label: String(localized: "有声书录音"))
                }
            }
            .animation(YYMotion.standard, value: sync.syncsFiles)
            .padding(.bottom, YYUI.s(14))
            if sync.isOn {
                YYGroup {
                    Button { sync.stop() } label: {
                        Text("停止同步").font(YYUI.font(11.5)).foregroundStyle(YYColor.danger)
                            .frame(maxWidth: .infinity, minHeight: YYUI.s(38))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.bottom, YYUI.s(14))
                .transition(.opacity)
            }
            groupLabel(String(localized: "外部进度同步"))
            YYGroup {
                NavigationLink { PhoneKosync(library: library) } label: {
                    let kosync = library.kosync
                    let _ = kosync.targetRevision
                    let detail: String = {
                        if case .failed(let why) = kosync.state { return why }
                        if kosync.state == .syncing { return String(localized: "正在同步进度…") }
                        if kosync.isOn {
                            let host = kosync.hostSummary
                            return kosync.lastSynced.map { "\(host) · \(Sync.ago($0))" } ?? host
                        }
                        return String(localized: "BookOrbit、KOReader、Komga…")
                    }()
                    HStack(spacing: YYUI.s(10)) {
                        Image(systemName: "arrow.left.arrow.right.circle")
                            .font(YYUI.font(12, .medium))
                            .foregroundStyle(kosync.isOn ? tint.accent : YYColor.t1)
                            .frame(width: YYUI.s(26), height: YYUI.s(26))
                            .background(kosync.isOn ? tint.accentSoft : YYColor.inset, in: .rect(cornerRadius: YYUI.s(7)))
                        VStack(alignment: .leading, spacing: YYUI.s(1)) {
                            Text("KOReader 进度同步").font(YYUI.font(11.5, .semibold)).foregroundStyle(YYColor.t1)
                            Text(detail).font(YYUI.font(10)).foregroundStyle(YYColor.t3).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if kosync.isOn {
                            Image(systemName: "checkmark").font(YYUI.font(11, .bold)).foregroundStyle(tint.accent)
                        }
                    }
                    .padding(.vertical, YYUI.s(8))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("yy.settings.sync.kosync")
            }
            .padding(.bottom, YYUI.s(14))
            HStack(alignment: .firstTextBaseline, spacing: YYUI.s(5)) {
                Image(systemName: "lock").font(YYUI.font(9.5))
                Text("无需注册账号，数据仅在你的设备与个人网盘之间传输。")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(YYUI.font(10))
            .foregroundStyle(YYColor.t3)
            .padding(.horizontal, YYUI.s(4))
        }
        // 停止同步 and the devices come and go with the sync, not in a blink.
        .animation(YYMotion.standard, value: sync.isOn)
        .animation(YYMotion.layout, value: sync.devices.map(\.id))
        .navigationTitle("同步")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { sync.loadDevices() }
        .yyFolderPicker(
            isPresented: $picking,
            onPick: { url in
                do { try sync.choose(folder: url) } catch { library.alert = Library.message(for: error) }
            },
            onFailure: { error in
                library.alert = Library.message(for: error)
            }
        )
    }

    /// How it went and when, 立即同步, then every device and how long since it synced.
    /// Red when it failed; for WebDAV a tap goes to the connection check.
    private var statusCard: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            VStack(spacing: 0) {
                HStack(spacing: YYUI.s(10)) {
                    statusIcon
                    VStack(alignment: .leading, spacing: YYUI.s(2)) {
                        Text(headline).font(YYUI.font(14, .bold)).foregroundStyle(failed ? YYColor.danger : YYColor.t1)
                        Text(subline).font(YYUI.font(10).monospacedDigit()).foregroundStyle(YYColor.t3).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    if sync.isOn {
                        if failed, sync.method == .webdav {
                            NavigationLink { PhoneWebDAV(sync: sync, checkNow: true) } label: { Text("立即检查") }
                                .buttonStyle(YYButtonStyle(kind: .plain, size: .small))
                        } else if failed, sync.method == .s3 {
                            NavigationLink { PhoneS3(sync: sync, checkNow: true) } label: { Text("立即检查") }
                                .buttonStyle(YYButtonStyle(kind: .plain, size: .small))
                        } else if failed, sync.method == .googleDrive, sync.needsReauth {
                            Button("重新登录") { pick(.googleDrive) }
                                .buttonStyle(YYButtonStyle(kind: .plain, size: .small))
                                .disabled(signingIn)
                        } else if failed, sync.method == .oneDrive, sync.needsReauth {
                            Button("重新登录") { pick(.oneDrive) }
                                .buttonStyle(YYButtonStyle(kind: .plain, size: .small))
                                .disabled(signingIn)
                        } else {
                            Button("立即同步") { sync.now(force: true) }
                                .buttonStyle(YYButtonStyle(kind: .plain, size: .small))
                                .disabled(sync.state == .syncing)
                        }
                    }
                }
                if !sync.devices.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(sync.devices, id: \.id) { d in
                            Rectangle().fill(YYColor.line).frame(height: 0.5)
                            HStack(spacing: YYUI.s(9)) {
                                Image(systemName: Sync.deviceSymbol(d.platform)).font(YYUI.font(12)).foregroundStyle(YYColor.t2).frame(width: YYUI.s(14))
                                let name = d.name.isEmpty ? String(localized: "设备") : d.name
                                let label = d.thisDevice ? (d.name.isEmpty || d.name == Library.platformWord ? String(localized: "这台 \(Library.platformWord)") : String(localized: "\(d.name) · 本机")) : name
                                Text(label)
                                    .font(YYUI.font(11)).foregroundStyle(YYColor.t1).lineLimit(1)
                                Spacer(minLength: YYUI.s(8))
                                Text(detail(of: d)).font(YYUI.font(10).monospacedDigit()).foregroundStyle(YYColor.t3).lineLimit(1)
                            }
                            .frame(height: YYUI.s(34))
                        }
                    }
                    .padding(.top, YYUI.s(12))
                }
            }
            .padding(.top, YYUI.s(14))
            .padding(.bottom, YYUI.s(sync.devices.isEmpty ? 14 : 2))
            .padding(.horizontal, YYUI.s(14))
            .yyCard()
        }
    }

    private var failed: Bool {
        if case .failed = sync.state { return true }
        return false
    }

    /// `.gl`: the small grey name over a group.
    /// The Mac's small heading over a card.
    private func groupLabel(_ text: String) -> some View {
        PhoneSettingsHeading(text).padding(.top, -YYUI.s(10))
    }

    /// A switch with a grey line under its name, as the Mac's rows have.
    private func described<C: View>(_ title: String, _ detail: String, @ViewBuilder control: () -> C) -> some View {
        HStack(spacing: YYUI.s(10)) {
            VStack(alignment: .leading, spacing: YYUI.s(1)) {
                Text(title).font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                Text(detail).font(YYUI.font(10)).foregroundStyle(YYColor.t3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: YYUI.s(8))
            control()
        }
        .padding(.vertical, YYUI.s(8))
    }

    private func included(_ title: String, _ part: SyncPart) -> some View {
        YYRow(title: title) {
            YYSwitch(isOn: Binding(get: { sync.includes(part) }, set: { sync.include(part, $0) }), label: title)
        }
    }

    private func method(_ m: Sync.Method, _ symbol: String, _ title: String, _ detail: String) -> some View {
        Button { pick(m) } label: { methodLabel(m, symbol, title, detail) }
            .buttonStyle(.plain)
    }

    /// A small icon tile, the name and a grey line, a tick on the one in use.
    private func methodLabel(_ m: Sync.Method, _ symbol: String, _ title: String, _ detail: String) -> some View {
        let on = sync.method == m && sync.isOn
        return HStack(spacing: YYUI.s(10)) {
            Image(systemName: symbol)
                .font(YYUI.font(12, .medium))
                .foregroundStyle(on ? tint.accent : YYColor.t1)
                .frame(width: YYUI.s(26), height: YYUI.s(26))
                .background(on ? tint.accentSoft : YYColor.inset, in: .rect(cornerRadius: YYUI.s(7)))
            VStack(alignment: .leading, spacing: YYUI.s(1)) {
                Text(title).font(YYUI.font(11.5, .semibold)).foregroundStyle(YYColor.t1)
                Text(detail).font(YYUI.font(10)).foregroundStyle(YYColor.t3).lineLimit(1)
            }
            Spacer(minLength: 0)
            if on { Image(systemName: "checkmark").font(YYUI.font(11, .bold)).foregroundStyle(tint.accent).transition(.opacity) }
        }
        .animation(YYMotion.quick, value: on)
        .padding(.vertical, YYUI.s(8))
        .contentShape(.rect)
    }

    private func pick(_ m: Sync.Method) {
        switch m {
        case .icloud:
            picking = true
        case .googleDrive:
            guard !signingIn else { return }
            signingIn = true
            signingInMethod = .googleDrive
            problem = nil
            Task {
                do {
                    try await sync.connectGoogle { url, scheme in
                        try await webAuthenticationSession.authenticate(using: url, callbackURLScheme: scheme)
                    }
                } catch {
                    problem = Sync.message(for: error)
                }
                signingIn = false
                signingInMethod = nil
            }
        case .oneDrive:
            guard !signingIn else { return }
            signingIn = true
            signingInMethod = .oneDrive
            problem = nil
            Task {
                do {
                    try await sync.connectOneDrive { url, scheme in
                        try await webAuthenticationSession.authenticate(using: url, callbackURLScheme: scheme)
                    }
                } catch {
                    problem = Sync.message(for: error)
                }
                signingIn = false
                signingInMethod = nil
            }
        default:
            break
        }
    }

    /// A tick on green, a turning arrow, or ! on red.
    @ViewBuilder private var statusIcon: some View {
        let (symbol, color): (String, Color) = switch sync.state {
        case .syncing: ("arrow.triangle.2.circlepath", tint.accent)
        case .failed: ("exclamationmark", YYColor.danger)
        case .idle: sync.isOn ? ("checkmark", YYColor.ok) : ("icloud.slash", YYColor.t3)
        }
        Image(systemName: symbol)
            .font(YYUI.font(12, .bold))
            .foregroundStyle(color)
            .yySymbolRotate(isActive: sync.state == .syncing)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: YYUI.s(32), height: YYUI.s(32))
            .background(color.opacity(0.14), in: .circle)
            .animation(YYMotion.standard, value: sync.state)
            .animation(YYMotion.standard, value: sync.isOn)
    }

    private var headline: String {
        switch sync.state {
        case .syncing: return String(localized: "正在同步…")
        case .failed: return String(localized: "同步未成功")
        case .idle: return sync.isOn ? (sync.lastSynced == nil ? String(localized: "已连接") : String(localized: "已同步")) : String(localized: "尚未开启同步")
        }
    }

    /// "2 分钟前 · iCloud", or why it failed.
    private var subline: String {
        if case .failed(let why) = sync.state { return why }
        guard sync.isOn else { return String(localized: "选择下方任一方式，跨设备同步进度、笔记与设置") }
        let place = switch sync.method {
        case .webdav: "WebDAV"
        case .s3: "S3"
        case .googleDrive: "Google Drive"
        case .oneDrive: "OneDrive"
        default: "iCloud"
        }
        return [sync.lastSynced.map(Sync.ago), place].compactMap { $0 }.joined(separator: " · ")
    }

    private func detail(of d: DeviceInfo) -> String {
        if d.thisDevice { return sync.lastSynced.map(Sync.ago) ?? String(localized: "已连接") }
        guard let at = d.syncedAt ?? d.lastAt else { return String(localized: "尚未同步") }
        let when = Sync.ago(Date(timeIntervalSince1970: Double(at) / 1000))
        guard let book = library.books.first(where: { $0.id == d.lastBook }) else { return when }
        let percent = d.lastFraction.map { " \(Int(($0 * 100).rounded()))%" } ?? ""
        return "\(when) · \(book.title)\(percent)"
    }
}

/// WebDAV: 地址, 账号, 密码, 文件夹; 连接 runs the check step by step and
/// keeps the account once every step passes.
private struct PhoneWebDAV: View {
    let sync: Sync
    /// Opened from a failed sync: check straight away.
    var checkNow = false
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var user = ""
    @State private var password = ""
    @State private var folder = "yuyue"
    @State private var trustedCertSha256 = ""
    @State private var trustedCertHost = ""
    @State private var showPassword = false
    @State private var check: WebDAVCheck?
    @State private var checking = false

    private var activePin: PinnedCert? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URL(string: trimmed),
              u.scheme?.lowercased() == "https",
              let hostPort = PinnedTLS.canonicalHostPort(u),
              let pin = PinnedTLS.pinnedCert(hostPort: trustedCertHost, sha256: trustedCertSha256),
              pin.hostPort.lowercased() == hostPort.lowercased() else { return nil }
        return pin
    }

    private var account: Sync.WebDAVAccount? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URL(string: trimmed),
              let scheme = u.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = u.host(), !host.isEmpty else { return nil }
        let pin = activePin
        return Sync.WebDAVAccount(url: WebDAVFolder.normalizeBase(u),
                                  user: user.trimmingCharacters(in: .whitespacesAndNewlines),
                                  password: password,
                                  folder: folder.trimmingCharacters(in: CharacterSet(charactersIn: "/ \t\n\r")),
                                  trustedCertSha256: pin?.sha256 ?? "",
                                  trustedCertHost: pin?.hostPort ?? "")
    }

    var body: some View {
        YYPage {
            YYGroup {
                YYField(label: String(localized: "地址"), labelWidth: 44) {
                    TextField("", text: $url, prompt: Text(verbatim: "https://dav.jianguoyun.com/dav/").foregroundStyle(YYColor.t3))
                        .font(YYUI.font(11, design: .monospaced))
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                YYField(label: String(localized: "账号"), labelWidth: 44) {
                    TextField("", text: $user, prompt: Text("邮箱或用户名"))
                        .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                YYField(label: String(localized: "密码"), labelWidth: 44) {
                    HStack(spacing: YYUI.s(8)) {
                        Group {
                            if showPassword {
                                TextField("", text: $password).textInputAutocapitalization(.never).autocorrectionDisabled()
                            } else {
                                SecureField("", text: $password, prompt: Text("坚果云填应用密码"))
                            }
                        }
                        .font(YYUI.font(11.5, design: .monospaced))
                        Button { showPassword.toggle() } label: {
                            Image(systemName: showPassword ? "eye.slash" : "eye").font(YYUI.font(12)).foregroundStyle(YYColor.t3)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showPassword ? String(localized: "隐藏密码") : String(localized: "显示密码"))
                    }
                }
                YYField(label: String(localized: "文件夹"), labelWidth: 44) {
                    HStack(spacing: 0) {
                        Text("/").foregroundStyle(YYColor.t3)
                        TextField("", text: $folder, prompt: Text(verbatim: "yuyue").foregroundStyle(YYColor.t3))
                            .font(YYUI.font(11, design: .monospaced))
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                }
                if let pin = activePin {
                    HStack(spacing: YYUI.s(8)) {
                        Image(systemName: "checkmark.shield").font(YYUI.font(12, .medium)).foregroundStyle(YYColor.ok)
                        VStack(alignment: .leading, spacing: YYUI.s(1)) {
                            Text("已信任自定义证书").font(YYUI.font(11, .medium)).foregroundStyle(YYColor.t1)
                            Text(verbatim: pin.shortFingerprint).font(YYUI.font(9.5, design: .monospaced)).foregroundStyle(YYColor.t3).lineLimit(1)
                        }
                        Spacer(minLength: YYUI.s(6))
                        Button("移除") {
                            trustedCertSha256 = ""
                            trustedCertHost = ""
                            if !checking { check = nil }
                        }
                        .buttonStyle(YYButtonStyle(kind: .plain, size: .small))
                    }
                    .padding(.vertical, YYUI.s(8))
                }
            }
            .foregroundStyle(YYColor.t1)
            .padding(.top, YYUI.s(10))
            Group {
                if let check {
                    YYLabel(String(localized: "连接检查"), check.summary).padding(.top, -YYUI.s(4))
                    WebDAVCheckCard(check: check) { cert in
                        trustedCertSha256 = cert.sha256
                        trustedCertHost = cert.hostPort
                        run()
                    }
                } else {
                    YYNote(String(localized: "密码存在这台设备的钥匙串里。支持局域网 http:// 与 https://；OpenList / AList 地址需填到具体网盘目录（如 http://地址:5244/dav/百度网盘/），并开启「WebDAV 管理」权限。"))
                }
            }
            .transition(.opacity)
            .animation(YYMotion.standard, value: check == nil)
            Button(buttonTitle) {
                if check?.passed == true { dismiss() } else { run() }
            }
            .buttonStyle(YYButtonStyle(kind: .main, size: .large, wide: true))
            .disabled(account == nil || checking)
            .padding(.top, YYUI.s(18))
        }
        .navigationTitle("WebDAV")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let a = sync.webdav {
                url = a.url.absoluteString
                user = a.user
                password = a.password
                folder = a.folder
                trustedCertSha256 = a.trustedCertSha256
                trustedCertHost = a.trustedCertHost
                if checkNow, check == nil { run() }
            }
        }
        .onChange(of: url) { _, next in
            let nextHostPort = URL(string: next.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap(PinnedTLS.canonicalHostPort)
            if !trustedCertHost.isEmpty, nextHostPort?.lowercased() != trustedCertHost.lowercased() {
                trustedCertSha256 = ""
                trustedCertHost = ""
            }
        }
        .onChange(of: [url, user, password, folder, trustedCertSha256]) { if !checking, check?.passed == true { check = nil } }
    }

    private var buttonTitle: String {
        if checking { return String(localized: "正在检查…") }
        guard let check else { return sync.method == .webdav ? String(localized: "重新连接") : String(localized: "连接") }
        return check.passed ? String(localized: "完成") : String(localized: "重试")
    }

    private func run() {
        guard let account else { return }
        checking = true
        Task {
            let result = await WebDAVCheck.run(account) { check = $0 }
            check = result
            checking = false
            if result.passed { sync.keep(account) }
        }
    }
}

/// S3 (AWS Signature V4): 接入点, 存储桶, AccessKey ID, AccessKey Secret, 以及选填前缀/区域/寻址风格.
private struct PhoneS3: View {
    let sync: Sync
    var checkNow = false
    @Environment(\.dismiss) private var dismiss
    @State private var endpoint = ""
    @State private var bucket = ""
    @State private var accessKeyID = ""
    @State private var secretAccessKey = ""
    @State private var prefix = "yuyue"
    @State private var region = ""
    @State private var addressing: S3Addressing = .auto
    @State private var userAgent = ""
    @State private var showSecret = false
    @State private var check: WebDAVCheck?
    @State private var checking = false

    private var account: Sync.S3Account? {
        let draft = Sync.S3Account(
            endpoint: endpoint.trimmingCharacters(in: .whitespacesAndNewlines),
            bucket: bucket.trimmingCharacters(in: .whitespacesAndNewlines),
            accessKeyID: accessKeyID.trimmingCharacters(in: .whitespacesAndNewlines),
            secretAccessKey: secretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines),
            region: region.trimmingCharacters(in: .whitespacesAndNewlines),
            prefix: prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/ \t\n\r")),
            addressing: addressing,
            userAgent: userAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard !draft.accessKeyID.isEmpty, !draft.secretAccessKey.isEmpty,
              (try? s3ResolveEndpoint(config: draft.coreConfig)) != nil else { return nil }
        return draft
    }

    var body: some View {
        YYPage {
            YYGroup {
                YYField(label: String(localized: "接入点"), labelWidth: 56) {
                    TextField("", text: $endpoint, prompt: Text(verbatim: "https://…").foregroundStyle(YYColor.t3))
                        .font(YYUI.font(11, design: .monospaced))
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                YYField(label: String(localized: "存储桶"), labelWidth: 56) {
                    TextField("", text: $bucket, prompt: Text(verbatim: "my-yuyue-sync").foregroundStyle(YYColor.t3))
                        .font(YYUI.font(11, design: .monospaced))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                YYField(label: "Key ID", labelWidth: 56) {
                    TextField("", text: $accessKeyID, prompt: Text(verbatim: "AccessKey ID").foregroundStyle(YYColor.t3))
                        .font(YYUI.font(11, design: .monospaced))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                YYField(label: "Secret", labelWidth: 56) {
                    HStack(spacing: YYUI.s(8)) {
                        Group {
                            if showSecret {
                                TextField("", text: $secretAccessKey).textInputAutocapitalization(.never).autocorrectionDisabled()
                            } else {
                                SecureField("", text: $secretAccessKey, prompt: Text(verbatim: "AccessKey Secret"))
                            }
                        }
                        .font(YYUI.font(11, design: .monospaced))
                        Button { showSecret.toggle() } label: {
                            Image(systemName: showSecret ? "eye.slash" : "eye").font(YYUI.font(12)).foregroundStyle(YYColor.t3)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showSecret ? String(localized: "隐藏密钥") : String(localized: "显示密钥"))
                    }
                }
            }
            .foregroundStyle(YYColor.t1)
            .padding(.top, YYUI.s(10))
            YYGroup {
                YYField(label: String(localized: "目录前缀"), labelWidth: 56) {
                    HStack(spacing: 0) {
                        Text("/").foregroundStyle(YYColor.t3)
                        TextField("", text: $prefix, prompt: Text(verbatim: "yuyue").foregroundStyle(YYColor.t3))
                            .font(YYUI.font(11, design: .monospaced))
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                }
                YYField(label: String(localized: "区域"), labelWidth: 56) {
                    TextField("", text: $region, prompt: Text("留空自动推断"))
                        .font(YYUI.font(11, design: .monospaced))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                YYRow(title: String(localized: "寻址风格")) {
                    YYSegments(
                        items: [
                            (S3Addressing.auto, String(localized: "自动")),
                            (S3Addressing.path, String(localized: "路径")),
                            (S3Addressing.virtualHosted, String(localized: "虚拟主机")),
                        ],
                        selection: $addressing,
                        small: true
                    )
                    .fixedSize(horizontal: true, vertical: false)
                }
                YYField(label: "User-Agent", labelWidth: 56) {
                    TextField("", text: $userAgent, prompt: Text("留空使用默认（如 MyClient/1.0）"))
                        .font(YYUI.font(11, design: .monospaced))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
            }
            .foregroundStyle(YYColor.t1)
            .padding(.top, YYUI.s(10))
            Group {
                if let check {
                    YYLabel(String(localized: "连接检查"), check.summary).padding(.top, -YYUI.s(4))
                    WebDAVCheckCard(check: check)
                } else {
                    YYNote(String(localized: "密钥存在这台设备的钥匙串里。支持 Cloudflare R2、MinIO、阿里云 OSS、腾讯云 COS、AWS S3 等 V4 签名服务。"))
                }
            }
            .transition(.opacity)
            .animation(YYMotion.standard, value: check == nil)
            Button(buttonTitle) {
                if check?.passed == true { dismiss() } else { run() }
            }
            .buttonStyle(YYButtonStyle(kind: .main, size: .large, wide: true))
            .disabled(account == nil || checking)
            .padding(.top, YYUI.s(18))
        }
        .navigationTitle("S3")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let a = sync.s3 {
                endpoint = a.endpoint
                bucket = a.bucket
                accessKeyID = a.accessKeyID
                secretAccessKey = a.secretAccessKey
                prefix = a.prefix
                region = a.region
                addressing = a.addressing
                userAgent = a.userAgent
                if checkNow, check == nil { run() }
            }
        }
        .onChange(of: [endpoint, bucket, accessKeyID, secretAccessKey, prefix, region, Sync.s3AddressingKey(addressing), userAgent]) {
            if !checking, check?.passed == true { check = nil }
        }
    }

    private var buttonTitle: String {
        if checking { return String(localized: "正在检查…") }
        guard let check else { return sync.method == .s3 ? String(localized: "重新连接") : String(localized: "连接") }
        return check.passed ? String(localized: "完成") : String(localized: "重试")
    }

    private func run() {
        guard let account else { return }
        checking = true
        Task {
            let result = await S3Check.run(account) { check = $0 }
            check = result
            checking = false
            if result.passed { sync.keep(account) }
        }
    }
}

/// 外部进度同步 · KOReader Progress Sync (KOSync API v1) on iOS.
struct PhoneKosync: View {
    let library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var preset = KosyncSync.Preset.bookorbit
    @State private var serverURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var deviceName = ""
    @State private var matchMode: KosyncMatchMode = .binary
    @State private var showPassword = false
    @State private var checking = false
    @State private var problem: String?
    @State private var loaded = false

    private var kosync: KosyncSync { library.kosync }

    private var opdsSuggestion: (sourceName: String, serverURL: String)? {
        guard let suggested = KosyncSync.suggestServer(from: library.sources.all) else { return nil }
        if serverURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == suggested.serverURL.lowercased() {
            return nil
        }
        return suggested
    }

    private var draftAccount: KosyncSync.Account? {
        let cleanURL = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanURL.isEmpty, !cleanUser.isEmpty,
              (try? kosyncNormalizeServerUrl(raw: cleanURL)) != nil else { return nil }
        return KosyncSync.Account(
            serverURL: cleanURL,
            username: cleanUser,
            password: password,
            deviceName: deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? KosyncSync.defaultDeviceName()
                : deviceName.trimmingCharacters(in: .whitespacesAndNewlines),
            matchMode: matchMode
        )
    }

    var body: some View {
        YYPage {
            PhoneSettingsLead(String(localized: "与 BookOrbit、KOReader、Komga 等双向同步阅读进度，可与网盘同步同时使用"))
            if let suggested = opdsSuggestion {
                YYGroup {
                    Button {
                        serverURL = suggested.serverURL
                        preset = KosyncSync.Preset.detect(url: suggested.serverURL)
                        problem = nil
                    } label: {
                        HStack(spacing: YYUI.s(8)) {
                            Image(systemName: "wand.and.stars").font(YYUI.font(12)).foregroundStyle(YYTint.standard.accent)
                            VStack(alignment: .leading, spacing: YYUI.s(1)) {
                                Text("从 OPDS「\(suggested.sourceName)」填入").font(YYUI.font(11.5, .semibold)).foregroundStyle(YYColor.t1)
                                Text(suggested.serverURL).font(YYUI.font(10, design: .monospaced)).foregroundStyle(YYColor.t3).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, YYUI.s(8))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, YYUI.s(10))
            }
            YYGroup {
                YYRow(title: String(localized: "常见服务")) {
                    YYSegments(
                        items: [
                            (KosyncSync.Preset.bookorbit, "BookOrbit"),
                            (KosyncSync.Preset.koreader, "KOReader"),
                            (KosyncSync.Preset.komga, "Komga"),
                            (KosyncSync.Preset.custom, String(localized: "自定义")),
                        ],
                        selection: $preset,
                        small: true
                    )
                    .fixedSize(horizontal: true, vertical: false)
                }
                YYField(label: String(localized: "地址"), labelWidth: 56) {
                    TextField("", text: $serverURL, prompt: Text(verbatim: preset.urlPlaceholder).foregroundStyle(YYColor.t3))
                        .font(YYUI.font(11, design: .monospaced))
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                YYField(label: String(localized: "用户名"), labelWidth: 56) {
                    TextField("", text: $username, prompt: Text(preset.userPlaceholder).foregroundStyle(YYColor.t3))
                        .font(YYUI.font(11, design: .monospaced))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                YYField(label: String(localized: "密码"), labelWidth: 56) {
                    HStack(spacing: YYUI.s(8)) {
                        Group {
                            if showPassword {
                                TextField("", text: $password, prompt: Text(preset.passwordPlaceholder)).textInputAutocapitalization(.never).autocorrectionDisabled()
                            } else {
                                SecureField("", text: $password, prompt: Text(preset.passwordPlaceholder))
                            }
                        }
                        .font(YYUI.font(11, design: .monospaced))
                        Button { showPassword.toggle() } label: {
                            Image(systemName: showPassword ? "eye.slash" : "eye").font(YYUI.font(12)).foregroundStyle(YYColor.t3)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showPassword ? String(localized: "隐藏密码") : String(localized: "显示密码"))
                    }
                }
            }
            .foregroundStyle(YYColor.t1)
            .padding(.top, YYUI.s(10))
            YYGroup {
                YYField(label: String(localized: "设备名"), labelWidth: 56) {
                    TextField("", text: $deviceName, prompt: Text(KosyncSync.defaultDeviceName()).foregroundStyle(YYColor.t3))
                        .font(YYUI.font(11))
                }
                YYRow(title: String(localized: "匹配方式")) {
                    YYSegments(
                        items: [
                            (KosyncMatchMode.binary, String(localized: "文件内容")),
                            (KosyncMatchMode.filename, String(localized: "文件名")),
                        ],
                        selection: $matchMode,
                        small: true
                    )
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
            .foregroundStyle(YYColor.t1)
            .padding(.top, YYUI.s(10))
            if let problem {
                YYNote(problem).foregroundStyle(YYColor.danger)
            } else {
                YYNote(preset.hint)
            }
            Button(checking ? String(localized: "正在验证…") : (kosync.isOn ? String(localized: "保存并重新验证") : String(localized: "验证并启用"))) {
                run()
            }
            .buttonStyle(YYButtonStyle(kind: .main, size: .large, wide: true))
            .disabled(draftAccount == nil || checking)
            .padding(.top, YYUI.s(14))
            if kosync.isOn {
                Button(kosync.state == .syncing ? String(localized: "正在同步…") : String(localized: "立即同步进度")) {
                    kosync.syncAll(force: true)
                }
                .buttonStyle(YYButtonStyle(kind: .plain, size: .large, wide: true))
                .disabled(kosync.state == .syncing)
                .padding(.top, YYUI.s(8))
                YYGroup {
                    Button {
                        kosync.disable()
                        dismiss()
                    } label: {
                        Text("停用进度同步").font(YYUI.font(11.5)).foregroundStyle(YYColor.danger)
                            .frame(maxWidth: .infinity, minHeight: YYUI.s(38))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, YYUI.s(12))
            }
        }
        .navigationTitle("KOReader 进度同步")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let saved = kosync.account {
                serverURL = saved.serverURL
                username = saved.username
                password = saved.password
                deviceName = saved.deviceName
                matchMode = saved.matchMode
                preset = KosyncSync.Preset.detect(url: saved.serverURL)
            } else {
                deviceName = KosyncSync.defaultDeviceName()
                if let suggested = KosyncSync.suggestServer(from: library.sources.all) {
                    serverURL = suggested.serverURL
                    preset = KosyncSync.Preset.detect(url: suggested.serverURL)
                }
            }
        }
        .onChange(of: preset) { _, next in
            if next == .koreader { serverURL = next.defaultURL }
        }
    }

    private func run() {
        guard let draftAccount, !checking else { return }
        checking = true
        problem = nil
        Task {
            do {
                try await kosync.connect(draftAccount)
                dismiss()
            } catch {
                problem = KosyncSync.message(for: error)
            }
            checking = false
        }
    }
}

// MARK: - 存储空间

/// 存储空间: what 语阅 takes, the books deleted (kept 30 days), and each book from the largest.
struct PhoneStorage: View {
    let library: Library
    @State private var usage: StorageUsage?
    @State private var companionCache: Int64 = 0
    @State private var cleaning = false
    @State private var rebuildingIndex = false
    @State private var rebuiltMarkCount: UInt32?
    @State private var confirming: YYConfirm?
    private let tint = YYTint.standard

    @State private var info: BookSummary?

    var body: some View {
        YYPage {
            PhoneSettingsLead(String(localized: "书库、有声书与本地缓存占用的空间"))
            useCard.padding(.top, YYUI.s(12)).padding(.bottom, YYUI.s(14))
            YYGroup {
                HStack(spacing: YYUI.s(10)) {
                    VStack(alignment: .leading, spacing: YYUI.s(1)) {
                        Text("最近删除 · \(usage?.deleted.count ?? 0) 本（\(Self.size(usage?.deletedBytes ?? 0))）")
                            .font(YYUI.font(11.5, .medium).monospacedDigit()).foregroundStyle(YYColor.t1)
                        Text("保留 30 天以便恢复，到期自动清理").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                    }
                    Spacer(minLength: 0)
                    Button("立即清空") {
                        let n = max(usage?.deleted.count ?? 0, usage?.unpurgedCount ?? 0)
                        confirming = YYConfirm(title: String(localized: "清空最近删除的 \(n) 本书？"),
                                               message: String(localized: "清空后文件将彻底删除，无法恢复。"),
                                               button: String(localized: "立即清空")) { purge() }
                    }
                        .buttonStyle(YYButtonStyle(kind: .danger, size: .small))
                        .disabled(((usage?.deleted.isEmpty ?? true) && (usage?.unpurgedCount ?? 0) == 0) || cleaning)
                }
                .padding(.vertical, YYUI.s(9))
                if let deleted = usage?.deleted, !deleted.isEmpty {
                    ForEach(deleted) { item in
                        HStack(spacing: YYUI.s(10)) {
                            BookCover(book: item.summary).frame(width: YYUI.s(24))
                            VStack(alignment: .leading, spacing: YYUI.s(1)) {
                                Text(item.summary.title).font(YYUI.font(11.5, .semibold)).foregroundStyle(YYColor.t1).lineLimit(1)
                                Text(Self.size(item.bytes)).font(YYUI.font(10)).monospacedDigit().foregroundStyle(YYColor.t3).lineLimit(1)
                            }
                            Spacer(minLength: YYUI.s(8))
                            Button("恢复") { restore(item.summary) }
                                .buttonStyle(YYButtonStyle(kind: .raised, size: .small))
                                .disabled(cleaning)
                        }
                        .padding(.vertical, YYUI.s(7))
                    }
                }
                if let usage, usage.voiceModelBytes > 0 {
                    HStack(spacing: YYUI.s(10)) {
                        VStack(alignment: .leading, spacing: YYUI.s(1)) {
                            Text("离线朗读模型 · \(Self.size(usage.voiceModelBytes))")
                                .font(YYUI.font(11.5, .medium).monospacedDigit()).foregroundStyle(YYColor.t1)
                            Text("NeuTTS / Kokoro 离线语音模型；移除后可在朗读设置中重新下载").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Button("移除") {
                            confirming = YYConfirm(title: String(localized: "移除离线朗读模型？"),
                                                   message: String(localized: "移除后将改用系统或云端声音朗读，随时可以在朗读设置中重新下载。"),
                                                   button: String(localized: "移除")) {
                                StorageUsage.removeVoiceModels(in: library.dataDir)
                                KokoroDownload.shared.refresh()
                                NeuTtsDownload.shared.refresh()
                                PokkaDownload.shared.refresh()
                                MiliDownload.shared.refresh()
                                Task { await measure() }
                            }
                        }
                        .buttonStyle(YYButtonStyle(kind: .danger, size: .small))
                        .disabled({
                            if case .downloading = KokoroDownload.shared.phase { return true }
                            if case .downloading = NeuTtsDownload.shared.phase { return true }
                            if PokkaDownload.shared.isDownloadingAny { return true }
                            if MiliDownload.shared.isDownloading { return true }
                            return false
                        }())
                    }
                    .padding(.vertical, YYUI.s(9))
                }
                if let usage, usage.cohereBytes > 0 {
                    HStack(spacing: YYUI.s(10)) {
                        VStack(alignment: .leading, spacing: YYUI.s(1)) {
                            Text("Cohere 2.0 离线识别模型 · \(Self.size(usage.cohereBytes))")
                                .font(YYUI.font(11.5, .medium).monospacedDigit()).foregroundStyle(YYColor.t1)
                            Text("用于播客字幕、说话人分离、静音降噪与有声书转写；移除后可在朗读设置中重新下载").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Button("移除") {
                            confirming = YYConfirm(title: String(localized: "移除离线语音识别模型？"),
                                                   message: String(localized: "已生成的播客字幕与有声书文字版不受影响；移除后可随时重新下载。"),
                                                   button: String(localized: "移除")) {
                                Task {
                                    await StorageUsage.removeCohereAsync(in: library.dataDir)
                                    await measure()
                                }
                            }
                        }
                        .buttonStyle(YYButtonStyle(kind: .danger, size: .small))
                    }
                    .padding(.vertical, YYUI.s(9))
                }
                HStack(spacing: YYUI.s(10)) {
                    VStack(alignment: .leading, spacing: YYUI.s(1)) {
                        Text("阅读排版缓存 · \(Self.size(usage?.sectionCacheClearableBytes ?? 0))")
                            .font(YYUI.font(11.5, .medium).monospacedDigit()).foregroundStyle(YYColor.t1)
                        Text("仅清理章节排版与分句缓存，不影响书籍原文件、进度和笔记，下次打开自动重建").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button("清理") {
                        confirming = YYConfirm(title: String(localized: "清理阅读排版缓存？"),
                                               message: String(localized: "仅清理章节排版与分句缓存，不影响书籍原文件、进度和笔记，下次打开书籍时会自动重新生成。"),
                                               button: String(localized: "清理")) {
                            clearSectionCache()
                        }
                    }
                    .buttonStyle(YYButtonStyle(kind: .danger, size: .small))
                    .disabled((usage?.sectionCacheClearableBytes ?? 0) == 0 || cleaning)
                }
                .padding(.vertical, YYUI.s(9))
                HStack(spacing: YYUI.s(10)) {
                    VStack(alignment: .leading, spacing: YYUI.s(1)) {
                        Text("书伴问答缓存 · \(Self.size(companionCache))")
                            .font(YYUI.font(11.5, .medium).monospacedDigit()).foregroundStyle(YYColor.t1)
                        Text("同章节重复提问直接读取本地缓存，不重复调用模型").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button("清理") {
                        confirming = YYConfirm(title: String(localized: "清理书伴问答缓存？"),
                                               message: String(localized: "将清理此设备保存的书伴问答缓存。"),
                                               button: String(localized: "清理")) {
                            try? FileManager.default.removeItem(at: companionDir)
                            measureCompanion()
                            Task { await measure() }
                        }
                    }
                    .buttonStyle(YYButtonStyle(kind: .danger, size: .small))
                    .disabled(companionCache == 0)
                }
                .padding(.vertical, YYUI.s(9))
                HStack(spacing: YYUI.s(10)) {
                    VStack(alignment: .leading, spacing: YYUI.s(1)) {
                        if let rebuiltMarkCount {
                            Text("笔记搜索索引 · 已索引 \(rebuiltMarkCount) 条")
                                .font(YYUI.font(11.5, .medium).monospacedDigit()).foregroundStyle(YYColor.t1)
                        } else {
                            Text("笔记搜索索引")
                                .font(YYUI.font(11.5, .medium)).foregroundStyle(YYColor.t1)
                        }
                        Text("用于加速全部笔记列表与全局搜索；若章节名或条目未同步，可手动重建").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button("重建索引") {
                        rebuildMarkIndex()
                    }
                    .buttonStyle(YYButtonStyle(kind: .raised, size: .small))
                    .disabled(rebuildingIndex)
                }
                .padding(.vertical, YYUI.s(9))
            }
            if let usage, !usage.books.isEmpty {
                YYLabel(String(localized: "各书占用空间"), "")
                YYGroup {
                    ForEach(usage.books.prefix(30), id: \.id) { b in bookRow(b) }
                }
            }
        }
        .navigationTitle("存储")
        .navigationBarTitleDisplayMode(.inline)
        .task { await measure() }
        .onAppear(perform: measureCompanion)
        .sheet(item: $info) { PhoneBookInfo(library: library, book: $0) }
        .yyConfirm($confirming)
    }

    private var companionDir: URL { library.dataDir.appending(path: "companion", directoryHint: .isDirectory) }

    private func measureCompanion() {
        let files = (try? FileManager.default.contentsOfDirectory(at: companionDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        companionCache = files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// The total, what is left on the device, one bar split by kind and its legend.
    private var useCard: some View {
        let parts = parts
        let visible = parts.filter { $0.1 > 0 }
        let total = max(1, parts.reduce(0) { $0 + $1.1 })
        return VStack(alignment: .leading, spacing: 0) {
            Text("已用空间").font(YYUI.font(10.5)).foregroundStyle(YYColor.t3)
            HStack(alignment: .firstTextBaseline, spacing: YYUI.s(3)) {
                let (number, unit) = Self.split(usage?.total ?? 0)
                Text(usage == nil ? "…" : number).font(YYUI.font(26, .bold).monospacedDigit()).foregroundStyle(YYColor.t1)
                    .contentTransition(.numericText())
                Text(usage == nil ? "" : unit).font(YYUI.font(12, .semibold)).foregroundStyle(YYColor.t1)
                Spacer(minLength: YYUI.s(8))
                if let free = usage?.free {
                    Text("本机可用 \(Self.size(free))").font(YYUI.font(10).monospacedDigit()).foregroundStyle(YYColor.t3)
                }
            }
            .padding(.top, 1)
            GeometryReader { g in
                let gap = CGFloat(max(0, visible.count - 1)) * 2
                HStack(spacing: 2) {
                    ForEach(Array(visible.enumerated()), id: \.element.0) { _, p in
                        Rectangle().fill(p.2).frame(width: max(3, max(0, g.size.width - gap) * Double(p.1) / Double(total)))
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(height: YYUI.s(10))
            .background(YYColor.inset)
            .clipShape(.rect(cornerRadius: YYUI.s(5)))
            .padding(.top, YYUI.s(10))
            LazyVGrid(columns: [GridItem(.flexible(), spacing: YYUI.s(16)), GridItem(.flexible())], alignment: .leading, spacing: YYUI.s(7)) {
                ForEach(parts, id: \.0) { p in
                    HStack(spacing: YYUI.s(6)) {
                        RoundedRectangle(cornerRadius: 2).fill(p.2).frame(width: YYUI.s(8), height: YYUI.s(8))
                        Text(p.0).foregroundStyle(YYColor.t2).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(Self.size(p.1)).fontWeight(.medium).monospacedDigit().foregroundStyle(YYColor.t1)
                    }
                    .font(YYUI.font(10.5))
                }
            }
            .padding(.top, YYUI.s(12))
        }
        .padding(.vertical, YYUI.s(13))
        .padding(.horizontal, YYUI.s(14))
        .yyCard()
    }

    /// 书文件, 有声书录音, 朗读模型, 对齐模型, 字体, 已删除, and everything else (the library db, caches).
    private var parts: [(String, Int64, Color)] {
        guard let u = usage else {
            return [(String(localized: "书文件"), 0, tint.fill),
                    (String(localized: "已删除"), 0, YYColor.danger.opacity(0.7)),
                    (String(localized: "其他"), 0, YYColor.tint)]
        }
        return u.chartParts(tint: tint.fill)
    }

    /// Cover, title and kind, the size in ink.
    private func bookRow(_ b: StorageUsage.Book) -> some View {
        let book = library.books.first { $0.id == b.id }
        return Button { info = book } label: {
            HStack(spacing: YYUI.s(10)) {
                if let book { BookCover(book: book).frame(width: YYUI.s(24)) }
                VStack(alignment: .leading, spacing: YYUI.s(1)) {
                    Text(b.title).font(YYUI.font(11.5, .semibold)).foregroundStyle(YYColor.t1).lineLimit(1)
                    Text(book.map(Self.kind) ?? "").font(YYUI.font(10)).foregroundStyle(YYColor.t3).lineLimit(1)
                }
                Spacer(minLength: YYUI.s(8))
                Text(Self.size(b.bytes)).font(YYUI.font(11, .semibold).monospacedDigit()).foregroundStyle(YYColor.t1)
            }
            .padding(.vertical, YYUI.s(7))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private static func kind(_ b: BookSummary) -> String {
        switch b.format {
        case .pdf: "PDF"
        case .txt: "TXT"
        case .markdown: "Markdown"
        case .mobi: "MOBI"
        case .epub: "EPUB"
        case .audio: String(localized: "有声书")
        case .podcast: String(localized: "播客")
        }
    }

    /// "6.8" and "GB".
    private static func split(_ bytes: Int64) -> (String, String) {
        let s = size(bytes)
        guard let space = s.lastIndex(of: " ") else { return (s, "") }
        return (String(s[..<space]), String(s[s.index(after: space)...]))
    }

    private func measure() async {
        let active = Dictionary(library.books.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        let measured = await StorageUsage.measure(dir: library.dataDir, active: active, core: library.core)
        // The total rolls to its number and the bar grows into its parts.
        withAnimation(YYMotion.standard) { usage = measured }
    }

    private func restore(_ book: BookSummary) {
        library.restoreBook(book)
        Task { await measure() }
    }

    private func clearSectionCache() {
        cleaning = true
        let core = library.core
        Task {
            await StorageUsage.clearSectionCache(core: core)
            await measure()
            cleaning = false
        }
    }

    private func rebuildMarkIndex() {
        rebuildingIndex = true
        let core = library.core
        Task {
            if let count = await MarkIndexStore.rebuild(core: core) {
                rebuiltMarkCount = count
                NotificationCenter.default.post(name: .notesChanged, object: nil)
            }
            rebuildingIndex = false
        }
    }

    private func purge() {
        cleaning = true
        let core = library.core
        Task {
            await Self.purgeDeletedOffMain(core: core)
            await measure()
            cleaning = false
        }
    }

    @concurrent nonisolated private static func purgeDeletedOffMain(core: YuyueCore) async {
        _ = try? core.purgeDeleted(olderThanMs: 0)
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - 关于

/// 关于: free, local library and notes, opt-out anonymous analytics; licences, privacy, and links.
struct PhoneAbout: View {
    @AppStorage(AirTraffic.prefKey) private var analyticsEnabled = true
    @Environment(\.colorScheme) private var scheme

    private var starColor: Color {
        scheme == .dark
            ? Color(red: 0.94, green: 0.71, blue: 0.24)
            : Color(red: 0.90, green: 0.63, blue: 0.13)
    }

    private var starBorderColor: Color {
        scheme == .dark ? Color.white.opacity(0.14) : Color(yy: YYRGBA(212, 208, 200))
    }

    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return b.map { "\(v) (\($0))" } ?? v
    }

    var body: some View {
        YYPage {
            VStack(spacing: 0) {
                YuyueMark(px: 64)
                Text("语阅").font(YYUI.font(17, .bold)).foregroundStyle(YYColor.t1).padding(.top, YYUI.s(10))
                Text("版本 \(version)").font(YYUI.font(10).monospacedDigit()).foregroundStyle(YYColor.t3).padding(.top, 2)
                Text("免费，书库与笔记留在本地，没有账号与广告。")
                    .font(YYUI.font(12.5, .semibold)).foregroundStyle(YYColor.t1)
                    .padding(.top, YYUI.s(22)).padding(.bottom, YYUI.s(14))
                Link(destination: URL(string: "https://github.com/inokoru/yuyue")!) {
                    HStack(spacing: YYUI.s(6)) {
                        Image(systemName: "star.fill")
                            .font(.system(size: YYUI.s(12), weight: .medium))
                            .foregroundStyle(starColor)
                        Text("给语阅点个 Star")
                            .font(YYUI.font(12, .medium))
                            .foregroundStyle(YYColor.t1)
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: YYUI.s(11.5), weight: .regular))
                            .foregroundStyle(YYColor.t3)
                    }
                    .padding(.horizontal, YYUI.s(14))
                    .frame(height: YYUI.s(32))
                    .background(YYColor.card, in: Capsule())
                    .overlay(Capsule().strokeBorder(starBorderColor, lineWidth: 0.5))
                    .shadow(color: Color.black.opacity(scheme == .dark ? 0.34 : 0.06), radius: YYUI.s(6), y: YYUI.s(2))
                }
                .buttonStyle(.plain)
                .padding(.bottom, YYUI.s(24))
            }
            .frame(maxWidth: .infinity)
            .padding(.top, YYUI.s(24))
            YYGroup {
                if UpdateCenter.enabled {
                    NavigationLink { PhoneUpdate() } label: {
                        YYRow(title: String(localized: "检查更新"), icon: "arrow.down.circle",
                              value: UpdateCenter.shared.showsBadge ? UpdateCenter.shared.offer?.display : nil, chevron: true) {
                            if UpdateCenter.shared.showsBadge {
                                Circle().fill(YYColor.danger).frame(width: 8, height: 8)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
                NavigationLink { PhoneChangelog() } label: {
                    YYRow(String(localized: "更新日志"), icon: "doc.text", value: UpdateCenter.current, chevron: true)
                }
                .buttonStyle(.plain)
                NavigationLink { PhoneTextPage(title: String(localized: "开源许可"), text: Self.licences) } label: {
                    YYRow(String(localized: "开源许可"), icon: "chevron.left.forwardslash.chevron.right", chevron: true)
                }
                .buttonStyle(.plain)
                NavigationLink { PhoneTextPage(title: String(localized: "隐私说明"), text: Self.privacy) } label: {
                    YYRow(String(localized: "隐私说明"), icon: "checkmark.shield", value: String(localized: "书库仅存本机 · 可关匿名统计"), chevron: true)
                }
                .buttonStyle(.plain)
            }
            YYGroup {
                HStack(spacing: YYUI.s(10)) {
                    VStack(alignment: .leading, spacing: YYUI.s(2)) {
                        Text("匿名使用统计")
                            .font(YYUI.font(11.5))
                            .foregroundStyle(YYColor.t1)
                        Text("仅记录功能使用形态，不关联身份，绝不收集书名、笔记或搜索词")
                            .font(YYUI.font(10))
                            .foregroundStyle(YYColor.t3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    YYSwitch(
                        isOn: Binding(
                            get: { analyticsEnabled },
                            set: { newValue in
                                analyticsEnabled = newValue
                                AirTraffic.setEnabled(newValue)
                            }
                        ),
                        label: String(localized: "匿名使用统计")
                    )
                }
                .padding(.vertical, YYUI.s(8))
            }
            .padding(.top, YYUI.s(12))
            YYGroup {
                Link(destination: URL(string: "https://github.com/nowtin")!) {
                    YYRow(String(localized: "作者"), icon: "person", value: "nowtin", chevron: true)
                }
                .buttonStyle(.plain)
                Link(destination: URL(string: "https://github.com/inokoru/yuyue")!) {
                    YYRow(String(localized: "源代码"), icon: "link", value: String(localized: "GitHub"), chevron: true)
                }
                .buttonStyle(.plain)
                Link(destination: URL(string: "https://github.com/inokoru/yuyue/issues")!) {
                    YYRow(String(localized: "问题与建议"), icon: "exclamationmark.bubble", value: String(localized: "前往 GitHub 反馈"), chevron: true)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, YYUI.s(12))
            PencilSignature()
                .frame(maxWidth: .infinity)
                .padding(.top, YYUI.s(96))
                .padding(.bottom, YYUI.s(40))
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
        .airTrafficScreen("About")
    }

    static var licences: String {
        String(localized: "语阅用到了这些开源项目，感谢它们的作者：") + "\n\n"
            + "UniFFI (MPL-2.0) · rusqlite / SQLite (MIT / Public Domain) · serde, serde_json, regex, encoding_rs, chardetng, zip, html5ever, roxmltree, ICU4X, blake3, percent-encoding, thiserror, aho-corasick, base64, crypto_box, flate2, getrandom, lewton, markup5ever_rcdom, ripemd (MIT / Apache-2.0) · rars, rust-lzo1x (MIT) · foliate-js (MIT) · zhconv (GPL-2.0-or-later) · OpenCC dictionaries (Apache-2.0) · ECDICT (MIT) · pinyin, pypinyin (MIT) · ONNX Runtime, transcribe.cpp / ggml (MIT) · OkHttp, JNA (Apache-2.0) · AndroidX, Jetpack Compose, Media3, kotlinx.coroutines, Haze (Apache-2.0) · Sparkle (MIT) · PdfPig (Apache-2.0) · Simple Icons (CC0 1.0) · Kokoro-82M-v1.1-zh (Apache-2.0) · Cohere Transcribe 2.0 Nano / Full (Apache-2.0) · Silero VAD v6.2 (MIT) · NVIDIA Sortformer v2.1 (NVIDIA Open Model License)"
            + "\n\n" + String(localized: "完整的许可文本随源代码一起发布。")
    }

    static var privacy: String {
        [String(localized: "语阅没有账号、没有广告，也不做跨应用追踪。你的书、进度、笔记、划线和搜索词都只留在本地设备。"),
         String(localized: "匿名使用统计：默认开启，仅记录功能使用形态（如导入格式、界面浏览、朗读与音频功能使用），不关联个人身份，绝不收集书名、作者、文件名、笔记、划线、搜索词、网址或邮箱；随时可以在「我的 › 关于」关闭。"),
         String(localized: "书、进度、笔记和生词都保存在这台设备上。开启同步后，它们只在你的设备和你选择的网盘（iCloud 云盘、WebDAV、Google Drive 或 S3 对象存储）之间传输，语阅看不到。"),
         String(localized: "书伴默认使用设备自带模型，无需联网。当你填写自己的密钥时，提问和书中相关片段会直接发给你所选的服务商，费用和隐私条款按你与服务商的约定；密钥仅保存在这台设备的钥匙串中，不同步、不上传。"),
         String(localized: "百度在线语音和微软 Edge 语音会将当前朗读的句子发往对应在线语音服务；自行配置的云端声音和笔记导出（Notion、flomo、新枝）仅在你选用并填写密钥或链接时联网，朗读句子或笔记内容直接发往你所选服务。已朗读的音频缓存在本机。"),
         String(localized: "查词翻译与本地模型：离线词典查词在本机完成；主动使用在线多引擎翻译时，仅将选中文本发往所选翻译引擎；按需从 GitHub Releases、魔搭（ModelScope）或 Hugging Face 下载的对齐模型、声音包、开源字体与离线语音模型都在本机运行（字体预览样字按需从 Google Fonts 加载，试听页每日名句按需拉取一言接口），书库与录音不出这台设备。"),
         String(localized: "问题反馈与崩溃诊断：主动提交的反馈和截图不收集邮箱，会公开到 GitHub；应用意外闪退时会在下次启动自动上报匿名崩溃堆栈和基础设备信息，用于排查修复，不关联个人身份。"),
         String(localized: "检查更新：从 GitHub 下载安装的版本每天从 GitHub 取一个小文件，看有没有新版本，不带任何关于你和设备的信息；在我的 › 关于 › 检查更新里能关掉。App Store 和 Google Play 的版本不查，由商店更新。")].joined(separator: "\n\n")
    }
}

private struct PhoneTextPage: View {
    let title: String
    let text: String

    var body: some View {
        YYPage {
            Text(text)
                .font(YYUI.font(11.5))
                .lineSpacing(YYUI.s(11.5) * 0.7)
                .foregroundStyle(YYColor.t1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, YYUI.s(14))
                .padding(.horizontal, YYUI.s(14))
                .yyCard()
                .padding(.top, YYUI.s(10))
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PhoneChangelog: View {
    @State private var releases: [StructuredRelease] = BundledChangelog.load()

    var body: some View {
        let isEn = AppLanguage.running == .en
        YYPage {
            VStack(alignment: .leading, spacing: YYUI.s(14)) {
                ForEach(Array(releases.enumerated()), id: \.offset) { index, release in
                    let edition = releases.count - index
                    VStack(alignment: .leading, spacing: YYUI.s(6)) {
                        HStack(alignment: .firstTextBaseline, spacing: YYUI.s(8)) {
                            Text("第 \(edition) 版")
                                .font(isEn ? .system(size: YYUI.s(15), weight: .semibold, design: .serif) : YYUI.serif(YYUI.s(15), .semibold))
                                .monospacedDigit()
                                .foregroundStyle(YYColor.t1)
                            Text(verbatim: "v\(release.version)")
                                .font(.system(size: YYUI.s(11.5), design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(YYColor.t3)
                            if release.version == UpdateCenter.current {
                                Text("当前版本")
                                    .font(YYUI.font(10, .medium))
                                    .foregroundStyle(YYColor.t2)
                                    .padding(.horizontal, YYUI.s(7))
                                    .padding(.vertical, 2)
                                    .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))
                            }
                            Spacer()
                            if let day = UpdateRules.monthDay(release.date) {
                                Text(day)
                                    .font(YYUI.font(11.5))
                                    .monospacedDigit()
                                    .foregroundStyle(YYColor.t3)
                            }
                        }
                        .padding(.horizontal, YYUI.s(4))

                        VStack(alignment: .leading, spacing: YYUI.s(10)) {
                            if !release.lead.isEmpty {
                                Text(verbatim: release.lead)
                                    .font(YYUI.font(12.5))
                                    .lineSpacing(3.5)
                                    .foregroundStyle(UpdatePaper.ink2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            ForEach(Array(release.sections.enumerated()), id: \.offset) { _, section in
                                VStack(alignment: .leading, spacing: YYUI.s(6)) {
                                    Text(verbatim: section.title)
                                        .font(YYUI.font(11, .semibold))
                                        .foregroundStyle(YYColor.t3)
                                        .padding(.top, 2)
                                    ForEach(Array(section.items.enumerated()), id: \.offset) { _, item in
                                        HStack(alignment: .firstTextBaseline, spacing: YYUI.s(8)) {
                                            Circle()
                                                .fill(YYColor.t3.opacity(0.65))
                                                .frame(width: 4, height: 4)
                                                .alignmentGuide(.firstTextBaseline) { $0.height }
                                            structuredText(item, isEn: isEn)
                                                .font(YYUI.font(12.5))
                                                .lineSpacing(3)
                                                .foregroundStyle(UpdatePaper.ink)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(YYUI.s(14))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(UpdatePaper.bg, in: RoundedRectangle(cornerRadius: YYUI.s(14), style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: YYUI.s(14), style: .continuous).strokeBorder(UpdatePaper.line, lineWidth: 0.5))
                    }
                }
                HStack {
                    Spacer()
                    Link(String(localized: "在 GitHub 查看全部发布记录"), destination: URL(string: "https://github.com/inokoru/yuyue/releases")!)
                        .font(YYUI.font(12, .medium))
                    Spacer()
                }
                .padding(.vertical, YYUI.s(8))
            }
            .padding(.top, YYUI.s(8))
            .padding(.bottom, YYUI.s(20))
        }
        .navigationTitle("更新日志")
        .navigationBarTitleDisplayMode(.inline)
        .airTrafficScreen("About")
    }

    private func structuredText(_ item: ChangelogItem, isEn: Bool) -> Text {
        guard !item.label.isEmpty else { return Text(verbatim: item.body) }
        let sep = isEn ? ": " : "："
        let plat: Text = if let p = item.platform, !p.isEmpty {
            Text(verbatim: isEn ? " (\(p))" : "（\(p)）").foregroundStyle(UpdatePaper.ink2)
        } else {
            Text(verbatim: "")
        }
        return Text(verbatim: item.label).fontWeight(.semibold) + plat + Text(verbatim: "\(sep)\(item.body)")
    }
}
// MARK: - 最近改过

/// 最近改过: the settings changed on this device, grouped by day with consecutive edits to the
/// same setting folded, rich value chips (paper dot, font face, switch, 1-tap voice preview),
/// locked-width 改回 / 还原 actions, category filters, and tap-to-jump to each setting's page.
struct PhoneSettingsHistory: View {
    let library: Library
    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @State private var filterPage: String?
    @State private var expanded: Set<UUID> = []
    @State private var feedback: FeedbackNote?
    @State private var destinationPage: SettingsPage?
    @State private var confirming: YYConfirm?
    private var log: SettingsLog { .shared }
    private var tint: YYTint { YYTint.resolve(tintID) }

    private struct FeedbackNote: Equatable {
        let id = UUID()
        let text: String
    }

    var body: some View {
        let pres = log.presentation(filterPage: filterPage)
        YYPage {
            if log.entries.isEmpty {
                emptyState
            } else {
                topControls(pres: pres)
                ForEach(pres.days) { dayGroup in
                    PhoneSettingsHeading(SettingsLog.dayName(dayGroup.day))
                    YYGroup {
                        ForEach(dayGroup.runs) { run in
                            let open = expanded.contains(run.id)
                            row(
                                run.head,
                                superseded: pres.superseded.contains(run.head.id),
                                olderCount: run.older.count,
                                isExpanded: open,
                                toggleExpand: {
                                    withAnimation(.snappy(duration: 0.2)) {
                                        if open { expanded.remove(run.id) } else { expanded.insert(run.id) }
                                    }
                                }
                            )
                            if !run.older.isEmpty, open {
                                ForEach(run.older) { sub in
                                    row(
                                        sub,
                                        superseded: pres.superseded.contains(sub.id),
                                        olderCount: 0,
                                        isExpanded: false,
                                        isSubStep: true,
                                        toggleExpand: {}
                                    )
                                }
                            }
                        }
                    }
                }
                YYGroup {
                    Button(role: .destructive) {
                        confirming = YYConfirm(
                            title: String(localized: "清空修改记录？"),
                            message: String(localized: "设置本身不变，只是不能再从这里一条条撤销。"),
                            button: String(localized: "清空")
                        ) {
                            Voices.stopPreview()
                            withAnimation(.snappy(duration: 0.2)) { log.clear() }
                        }
                    } label: {
                        Text("清空记录")
                            .font(YYUI.font(11.5))
                            .foregroundStyle(YYColor.danger)
                            .frame(maxWidth: .infinity, minHeight: YYUI.s(38))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, YYUI.s(20))
            }
        }
        .navigationTitle("修改记录")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $destinationPage) { page in
            destination(for: page)
        }
        .yyConfirm($confirming)
        .task(id: feedback?.id) {
            guard feedback != nil else { return }
            try? await Task.sleep(for: .seconds(1.8))
            withAnimation(.easeOut(duration: 0.2)) { feedback = nil }
        }
        .onDisappear {
            Voices.stopPreview()
        }
    }

    private var emptyState: some View {
        VStack(spacing: YYUI.s(8)) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: YYUI.s(15), weight: .regular))
                .foregroundStyle(YYColor.t3)
                .frame(width: YYUI.s(36), height: YYUI.s(36))
                .background(YYColor.card, in: .rect(cornerRadius: YYUI.s(10)))
                .overlay(RoundedRectangle(cornerRadius: YYUI.s(10)).strokeBorder(scheme == .dark ? .white.opacity(0.07) : YYColor.line, lineWidth: 0.5))
                .padding(.bottom, YYUI.s(2))
            Text("暂无修改记录")
                .font(YYUI.font(12, .semibold))
                .foregroundStyle(YYColor.t1)
            Text("调整过的设置会记录在这里，\n每一项都能随时撤销。")
                .font(YYUI.font(10.5))
                .foregroundStyle(YYColor.t3)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, YYUI.s(44))
    }

    private func topControls(pres: SettingsLog.Presentation) -> some View {
        VStack(alignment: .leading, spacing: YYUI.s(8)) {
            HStack(spacing: YYUI.s(8)) {
                let latest = pres.latestUndoable
                Button {
                    if let latest { performUndo(latest) }
                } label: {
                    HStack(spacing: YYUI.s(5)) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: YYUI.s(9.5), weight: .semibold))
                        Text(latest.map { String(localized: "撤销「\($0.title)」") } ?? String(localized: "无可撤销项"))
                            .font(YYUI.font(10.5, .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(latest != nil ? YYColor.t1 : YYColor.t3)
                    .padding(.horizontal, YYUI.s(10))
                    .frame(height: YYUI.s(26))
                    .background(YYColor.card, in: .capsule)
                    .overlay(Capsule().strokeBorder(YYColor.pillLine, lineWidth: 0.5))
                    .contentShape(.capsule)
                }
                .buttonStyle(HistoryPressStyle())
                .disabled(latest == nil)
                .opacity(latest == nil ? 0.5 : 1)

                Spacer(minLength: YYUI.s(4))

                if let feedback {
                    HStack(spacing: YYUI.s(4)) {
                        Image(systemName: "checkmark")
                            .font(.system(size: YYUI.s(8.5), weight: .bold))
                        Text(feedback.text)
                            .font(YYUI.font(10, .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(YYColor.ok)
                    .padding(.horizontal, YYUI.s(8))
                    .padding(.vertical, YYUI.s(3))
                    .background(YYColor.ok.opacity(0.10), in: .capsule)
                    .overlay(Capsule().strokeBorder(YYColor.ok.opacity(0.28), lineWidth: 0.5))
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                } else {
                    Text(String(localized: "\(log.entries.count) 项记录"))
                        .font(YYUI.font(10).monospacedDigit())
                        .foregroundStyle(YYColor.t3)
                }
            }

            if pres.pageCounts.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: YYUI.s(5)) {
                        filterPill(title: String(localized: "全部"), count: log.entries.count, selected: pres.activeFilter == nil) {
                            withAnimation(.snappy(duration: 0.18)) { filterPage = nil }
                        }
                        ForEach(pres.pageCounts, id: \.page.id) { item in
                            filterPill(title: item.page.title, count: item.count, selected: pres.activeFilter == item.page.rawValue) {
                                withAnimation(.snappy(duration: 0.18)) { filterPage = item.page.rawValue }
                            }
                        }
                    }
                    .padding(.vertical, 1)
                }
            }
        }
        .padding(.top, YYUI.s(10))
        .padding(.bottom, YYUI.s(2))
    }

    private func filterPill(title: String, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: YYUI.s(4)) {
                Text(title)
                    .font(YYUI.font(10.5, selected ? .semibold : .regular))
                    .foregroundStyle(selected ? YYColor.t1 : YYColor.t2)
                Text("\(count)")
                    .font(YYUI.font(9.5).monospacedDigit())
                    .foregroundStyle(selected ? YYColor.t2 : YYColor.t3)
            }
            .padding(.horizontal, YYUI.s(10))
            .frame(height: YYUI.s(24))
            .background(selected ? YYColor.card : .clear, in: .capsule)
            .overlay(Capsule().strokeBorder(selected ? YYColor.pillLine : YYColor.line, lineWidth: 0.5))
            .contentShape(.capsule)
        }
        .buttonStyle(HistoryPressStyle())
    }

    private func row(
        _ entry: SettingsLog.Entry,
        superseded: Bool,
        olderCount: Int,
        isExpanded: Bool,
        isSubStep: Bool = false,
        toggleExpand: @escaping () -> Void
    ) -> some View {
        let page = entry.page.flatMap(SettingsPage.init(rawValue:))
        let undone = entry.undone == true
        return HStack(alignment: .center, spacing: YYUI.s(10)) {
            Image(systemName: page?.symbol ?? "slider.horizontal.3")
                .font(YYUI.font(isSubStep ? 10 : 11))
                .foregroundStyle(YYColor.t2)
                .frame(width: YYUI.s(isSubStep ? 22 : 25), height: YYUI.s(isSubStep ? 22 : 25))
                .background(YYColor.inset, in: .rect(cornerRadius: YYUI.s(6.5)))
                .opacity(isSubStep ? 0.72 : 1)

            VStack(alignment: .leading, spacing: YYUI.s(3.5)) {
                HStack(alignment: .firstTextBaseline, spacing: YYUI.s(5)) {
                    Text(entry.title)
                        .font(YYUI.font(11.5, .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if let page {
                        HStack(spacing: 2) {
                            Text(page.title).lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.system(size: YYUI.s(7.5), weight: .semibold))
                                .opacity(0.6)
                        }
                        .font(YYUI.font(10))
                        .foregroundStyle(YYColor.t3)
                    }
                    Spacer(minLength: YYUI.s(4))
                    Text(entry.date.formatted(date: .omitted, time: .shortened))
                        .font(YYUI.font(9.5).monospacedDigit())
                        .foregroundStyle(YYColor.t3)
                        .fixedSize()
                }

                HStack(spacing: YYUI.s(5)) {
                    SettingsHistoryValue(
                        look: entry.look,
                        raw: entry.fromRaw,
                        text: entry.from,
                        color: undone ? YYColor.t1 : YYColor.t2,
                        fontSize: YYUI.s(10.5),
                        tint: tint
                    )
                    Image(systemName: "arrow.right")
                        .font(YYUI.font(8, .medium))
                        .foregroundStyle(YYColor.t3)
                    SettingsHistoryValue(
                        look: entry.look,
                        raw: entry.toRaw,
                        text: entry.to,
                        color: undone ? YYColor.t3 : (superseded ? YYColor.t2 : YYColor.t1),
                        fontSize: YYUI.s(10.5),
                        strikethrough: undone,
                        tint: tint
                    )
                    .fontWeight(undone || superseded ? .regular : .semibold)
                }
                .font(YYUI.font(10.5))
                .lineLimit(1)

                if olderCount > 0 {
                    Button(action: toggleExpand) {
                        HStack(spacing: 3) {
                            Text(isExpanded
                                 ? String(localized: "收起早先 \(olderCount) 次")
                                 : String(localized: "早先 \(olderCount) 次调整"))
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: YYUI.s(7.5), weight: .semibold))
                        }
                        .font(YYUI.font(9.5))
                        .foregroundStyle(YYColor.t3)
                        .padding(.horizontal, YYUI.s(7))
                        .frame(height: YYUI.s(19))
                        .background(YYColor.inset, in: .capsule)
                        .contentShape(.capsule)
                    }
                    .buttonStyle(HistoryPressStyle())
                    .padding(.top, 1)
                }
            }
            .opacity(undone ? 0.68 : (superseded ? 0.84 : 1))

            actionSlot(entry: entry, undone: undone)
                .frame(width: YYUI.s(56), alignment: .trailing)
        }
        .padding(.leading, isSubStep ? YYUI.s(4) : 0)
        .padding(.vertical, YYUI.s(8.5))
        .contentShape(.rect)
        .onTapGesture {
            if let page { destinationPage = page }
        }
    }

    @ViewBuilder
    private func actionSlot(entry: SettingsLog.Entry, undone: Bool) -> some View {
        if undone, entry.redo != nil {
            Button { performRedo(entry) } label: {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.uturn.forward")
                        .font(.system(size: YYUI.s(8.5), weight: .semibold))
                    Text("还原")
                        .font(YYUI.font(10, .medium))
                }
                .foregroundStyle(YYColor.t2)
                .frame(width: YYUI.s(54), height: YYUI.s(23))
                .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                .contentShape(.capsule)
            }
            .buttonStyle(HistoryPressStyle())
        } else if !undone, entry.undo != nil {
            Button { performUndo(entry) } label: {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: YYUI.s(8.5), weight: .semibold))
                    Text("撤销")
                        .font(YYUI.font(10, .medium))
                }
                .foregroundStyle(YYColor.t1)
                .frame(width: YYUI.s(54), height: YYUI.s(23))
                .background(YYColor.pill, in: .capsule)
                .overlay(Capsule().strokeBorder(YYColor.pillLine, lineWidth: 0.5))
                .contentShape(.capsule)
            }
            .buttonStyle(HistoryPressStyle())
            .accessibilityLabel(Text("恢复为 \(entry.from)"))
        }
    }

    private func performUndo(_ entry: SettingsLog.Entry) {
        withAnimation(.snappy(duration: 0.2)) {
            log.undo(entry)
            feedback = FeedbackNote(text: String(localized: "已撤销「\(entry.from)」"))
        }
    }

    private func performRedo(_ entry: SettingsLog.Entry) {
        withAnimation(.snappy(duration: 0.2)) {
            log.redo(entry)
            feedback = FeedbackNote(text: String(localized: "已还原「\(entry.to)」"))
        }
    }

    @ViewBuilder
    private func destination(for page: SettingsPage) -> some View {
        switch page {
        case .general: PhoneGeneral(library: library)
        case .appearance: PhoneAppearance()
        case .shortcuts: PhoneGeneral(library: library)
        case .reading: PhoneReading(library: library)
        case .foreign: PhoneForeign(library: library)
        case .listening: PhoneListening(library: library)
        case .companion: PhoneCompanionSettings()
        case .tools: PhoneTools(library: library)
        case .sync: PhoneSync(library: library)
        case .notes: PhoneNoteExport()
        case .storage: PhoneStorage(library: library)
        case .data: PhoneSnapshot(library: library)
        case .update: PhoneAbout()
        }
    }
}
#endif
