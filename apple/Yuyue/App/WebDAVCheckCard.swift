import SwiftUI

/// 连接检查's steps down a thread, the failed one red with how to fix it under it,
/// the untested ones dashed.
struct WebDAVCheckCard: View {
    let check: WebDAVCheck
    var onTrustCert: ((CertInfo) -> Void)?
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(check.steps) { step in
                row(step)
                if check.fixAfter == step.id, let fix = check.fix { fixCard(fix).transition(.opacity) }
            }
        }
        // Each step turns from its spinner to ✓ or ✗ in turn, and the way to fix it opens under it.
        .animation(YYMotion.standard, value: check.steps.map(\.mark))
        .animation(YYMotion.standard, value: check.fix?.headline)
        .padding(.vertical, YYUI.s(4))
        .padding(.horizontal, YYUI.s(14))
        .background(alignment: .topLeading) {
            // The thread the steps hang on.
            Rectangle().fill(YYColor.line).frame(width: 1)
                .padding(.vertical, YYUI.s(23))
                .padding(.leading, YYUI.s(23))
        }
        .yyCard()
    }

    private func row(_ step: WebDAVCheck.Step) -> some View {
        HStack(spacing: YYUI.s(10)) {
            badge(step.mark)
            Text(step.title)
                .font(YYUI.font(11.5, step.mark == .bad ? .semibold : .medium))
                .foregroundStyle(step.mark == .bad ? YYColor.danger : step.mark == .untested ? YYColor.t3 : YYColor.t1)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: YYUI.s(8))
            Text(verbatim: step.note)
                .font(step.code ? YYUI.font(10, design: .monospaced) : YYUI.font(10).monospacedDigit())
                .foregroundStyle(step.mark == .bad ? YYColor.danger : YYColor.t3)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(height: YYUI.s(38))
    }

    @ViewBuilder private func badge(_ mark: WebDAVCheck.Mark) -> some View {
        let size = YYUI.s(19)
        switch mark {
        case .ok:
            Image(systemName: "checkmark").font(YYUI.font(9, .bold)).foregroundStyle(YYColor.ok)
                .frame(width: size, height: size)
                .background(Circle().fill(YYColor.card).overlay(Circle().fill(YYColor.ok.opacity(0.15))))
        case .warn:
            Image(systemName: "exclamationmark").font(YYUI.font(9, .bold)).foregroundStyle(YYColor.warn)
                .frame(width: size, height: size)
                .background(Circle().fill(YYColor.card).overlay(Circle().fill(YYColor.warn.opacity(0.15))))
        case .bad:
            Image(systemName: "xmark").font(YYUI.font(9, .bold)).foregroundStyle(YYColor.card)
                .frame(width: size, height: size)
                .background(YYColor.danger, in: .circle)
        case .running:
            ProgressView().controlSize(.mini)
                .frame(width: size, height: size)
                .background(YYColor.card, in: .circle)
        case .untested:
            Circle().fill(YYColor.card)
                .overlay(Circle().strokeBorder(YYColor.t3, style: StrokeStyle(lineWidth: 1, dash: [2, 2])))
                .frame(width: size, height: size)
        }
    }

    private func fixCard(_ fix: WebDAVCheck.Fix) -> some View {
        VStack(alignment: .leading, spacing: YYUI.s(4)) {
            Text(fix.headline).fontWeight(.semibold).foregroundStyle(YYColor.t1)
            if !fix.before.isEmpty || fix.path != nil {
                Text("\(Text(verbatim: fix.before))\(Text(verbatim: fix.path ?? "").foregroundStyle(YYColor.t1))\(Text(verbatim: fix.after))")
            }
            if let detail = fix.serverDetail, !detail.isEmpty {
                Text(verbatim: detail)
                    .font(YYUI.font(9.5, design: .monospaced))
                    .foregroundStyle(YYColor.t3)
                    .padding(.horizontal, YYUI.s(8))
                    .padding(.vertical, YYUI.s(5))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(YYColor.card, in: .rect(cornerRadius: YYUI.s(6)))
                    .padding(.top, YYUI.s(2))
            }
            if let link = fix.link, let url = fix.url {
                Button { openURL(url) } label: {
                    HStack(spacing: 2) {
                        Text(link)
                        Image(systemName: "chevron.right").font(YYUI.font(8, .bold))
                    }
                    .font(YYUI.font(10.5, .semibold))
                    .foregroundStyle(YYTint.standard.accent)
                }
                .buttonStyle(.plain)
                .padding(.top, YYUI.s(4))
            }
            if let cert = fix.untrustedCert, let onTrustCert {
                UntrustedCertDetails(cert: cert, onTrust: onTrustCert)
                    .padding(.top, YYUI.s(4))
            }
        }
        .font(YYUI.font(10.5))
        .lineSpacing(YYUI.s(10.5) * 0.5)
        .foregroundStyle(YYColor.t2)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, YYUI.s(10))
        .padding(.bottom, YYUI.s(11))
        .padding(.horizontal, YYUI.s(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(YYColor.inset, in: .rect(cornerRadius: YYUI.s(10)))
        .padding(.leading, YYUI.s(29))
        .padding(.bottom, YYUI.s(8))
    }
}

/// Reusable TOFU certificate inspection block for Remote Library forms.
struct UntrustedCertBox: View {
    let cert: CertInfo
    let onTrust: (CertInfo) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: YYUI.s(6)) {
            Text("核对证书指纹后，可仅对 \(cert.hostPort) 信任这张证书")
                .font(YYUI.font(10.5, .semibold))
                .foregroundStyle(YYColor.t1)
            UntrustedCertDetails(cert: cert, onTrust: onTrust)
        }
        .padding(YYUI.s(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(YYColor.inset, in: .rect(cornerRadius: YYUI.s(12)))
        .overlay(RoundedRectangle(cornerRadius: YYUI.s(12)).strokeBorder(YYColor.line, lineWidth: 0.5))
    }
}

private struct UntrustedCertDetails: View {
    let cert: CertInfo
    let onTrust: (CertInfo) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: YYUI.s(6)) {
            VStack(alignment: .leading, spacing: YYUI.s(3)) {
                metaRow(String(localized: "主机"), cert.hostPort, mono: true)
                metaRow(String(localized: "主题"), cert.subject, mono: false)
                if let issuer = cert.issuer, !issuer.isEmpty {
                    metaRow(String(localized: "颁发者"), issuer, mono: false)
                }
                if let expiry = cert.notAfter {
                    metaRow(String(localized: "到期"), expiry.formatted(date: .numeric, time: .omitted), mono: true)
                }
                Text(verbatim: "SHA-256")
                    .font(YYUI.font(9.5, .medium))
                    .foregroundStyle(YYColor.t3)
                    .padding(.top, YYUI.s(2))
                Text(verbatim: cert.formattedFingerprint)
                    .font(YYUI.font(9.5, design: .monospaced))
                    .foregroundStyle(YYColor.t1)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, YYUI.s(10))
            .padding(.vertical, YYUI.s(8))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(YYColor.card, in: .rect(cornerRadius: YYUI.s(8)))
            .overlay(RoundedRectangle(cornerRadius: YYUI.s(8)).strokeBorder(YYColor.line, lineWidth: 0.5))

            Button("信任这张证书并重试") { onTrust(cert) }
                .buttonStyle(YYButtonStyle(kind: .raised, size: .small, wide: true))
        }
    }

    private func metaRow(_ label: String, _ value: String, mono: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: YYUI.s(8)) {
            Text(label)
                .font(YYUI.font(9.5))
                .foregroundStyle(YYColor.t3)
            Text(verbatim: value)
                .font(mono ? YYUI.font(9.5, design: .monospaced) : YYUI.font(9.5))
                .foregroundStyle(YYColor.t1)
                .lineLimit(2)
        }
    }
}

extension WebDAVCheck {
    /// "刚刚 · 用了 1.2 秒", over the card.
    var summary: String {
        guard finished != nil else { return String(localized: "正在检查…") }
        let s = Double(took.components.seconds) + Double(took.components.attoseconds) / 1e18
        return String(localized: "刚刚 · 用了 \(String(format: "%.1f", s)) 秒")
    }
}
