package app.yuyue.me

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.yuyue.design.ButtonKind
import app.yuyue.design.ButtonSize
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYButton
import app.yuyue.design.yyCard
import app.yuyue.sync.CertInfo
import app.yuyue.sync.WebDAVCheck
import app.yuyue.t
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * 4-step WebDAV diagnostic card matching Apple's `WebDAVCheckCard.swift`:
 * vertical timeline of steps, failure guidance under the failing step, and optional TOFU
 * certificate inspection + single-host fingerprint trust action.
 */
@Composable
fun WebDAVCheckCard(
    check: WebDAVCheck,
    onTrustCert: ((CertInfo) -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier
            .fillMaxWidth()
            .yyCard(radius = YY.s(14))
            .padding(horizontal = YY.s(14), vertical = YY.s(6)),
    ) {
        for (step in check.steps) {
            StepRow(step)
            val fix = check.fix
            if (check.fixAfter == step.id && fix != null) {
                FixCard(fix, onTrustCert)
            }
        }
    }
}

@Composable
private fun StepRow(step: WebDAVCheck.Step) {
    Row(
        Modifier
            .fillMaxWidth()
            .height(YY.s(38)),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(YY.s(10)),
    ) {
        StepBadge(step.mark)
        Text(
            step.title,
            style = YY.font(11.5f, if (step.mark == WebDAVCheck.Mark.BAD) FontWeight.SemiBold else FontWeight.Medium),
            color = when (step.mark) {
                WebDAVCheck.Mark.BAD -> YY.c.danger
                WebDAVCheck.Mark.UNTESTED -> YY.c.t3
                else -> YY.c.t1
            },
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        if (step.note.isNotEmpty()) {
            Text(
                step.note,
                style = if (step.code) {
                    YY.font(10f).copy(fontFamily = FontFamily.Monospace)
                } else {
                    YY.font(10f, tnum = true)
                },
                color = if (step.mark == WebDAVCheck.Mark.BAD) YY.c.danger else YY.c.t3,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun StepBadge(mark: WebDAVCheck.Mark) {
    val size = YY.s(19)
    when (mark) {
        WebDAVCheck.Mark.OK -> Box(
            Modifier
                .size(size)
                .background(YY.c.ok.copy(alpha = 0.15f), CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.check, null, tint = YY.c.ok, modifier = Modifier.size(YY.s(10)))
        }
        WebDAVCheck.Mark.WARN -> Box(
            Modifier
                .size(size)
                .background(YY.c.warn.copy(alpha = 0.16f), CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.bang, null, tint = YY.c.warn, modifier = Modifier.size(YY.s(10)))
        }
        WebDAVCheck.Mark.BAD -> Box(
            Modifier
                .size(size)
                .background(YY.c.danger, CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.close, null, tint = YY.c.card, modifier = Modifier.size(YY.s(10)))
        }
        WebDAVCheck.Mark.RUNNING -> Box(
            Modifier.size(size),
            contentAlignment = Alignment.Center,
        ) {
            CircularProgressIndicator(
                Modifier.size(YY.s(13)),
                strokeWidth = 1.8.dp,
                color = YY.tint.accent,
            )
        }
        WebDAVCheck.Mark.UNTESTED -> Box(
            Modifier
                .size(size)
                .border(1.dp, YY.c.t3.copy(alpha = 0.45f), CircleShape),
        )
    }
}

@Composable
private fun FixCard(fix: WebDAVCheck.Fix, onTrustCert: ((CertInfo) -> Unit)?) {
    val context = LocalContext.current
    Column(
        Modifier
            .padding(start = YY.s(29), bottom = YY.s(8))
            .fillMaxWidth()
            .background(YY.c.inset, RoundedCornerShape(YY.s(10)))
            .padding(horizontal = YY.s(12), vertical = YY.s(10)),
        verticalArrangement = Arrangement.spacedBy(YY.s(4)),
    ) {
        Text(fix.headline, style = YY.font(10.5f, FontWeight.SemiBold), color = YY.c.t1)
        if (fix.before.isNotEmpty() || fix.path != null || fix.after.isNotEmpty()) {
            Text(
                buildAnnotatedString {
                    append(fix.before)
                    if (fix.path != null) {
                        pushStyle(SpanStyle(color = YY.c.t1, fontWeight = FontWeight.Medium))
                        append(fix.path)
                        pop()
                    }
                    append(fix.after)
                },
                style = YY.font(10.5f).copy(lineHeight = YY.sp(16f)),
                color = YY.c.t2,
            )
        }
        if (!fix.serverDetail.isNullOrBlank()) {
            Text(
                fix.serverDetail,
                style = YY.font(9.5f).copy(fontFamily = FontFamily.Monospace, lineHeight = YY.sp(14f)),
                color = YY.c.t3,
                modifier = Modifier
                    .padding(top = YY.s(2))
                    .fillMaxWidth()
                    .background(YY.c.card, RoundedCornerShape(YY.s(6)))
                    .padding(horizontal = YY.s(8), vertical = YY.s(5)),
            )
        }
        if (fix.link != null && fix.url != null) {
            Row(
                Modifier
                    .padding(top = YY.s(4))
                    .clip(RoundedCornerShape(YY.s(6)))
                    .clickable {
                        runCatching {
                            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(fix.url)))
                        }
                    }
                    .padding(vertical = YY.s(2)),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(YY.s(3)),
            ) {
                Text(fix.link, style = YY.font(10.5f, FontWeight.SemiBold), color = YY.tint.accent)
                Icon(Icons.external, null, tint = YY.tint.accent, modifier = Modifier.size(YY.s(10)))
            }
        }
        if (fix.untrustedCert != null && onTrustCert != null) {
            Spacer(Modifier.height(YY.s(4)))
            UntrustedCertDetails(fix.untrustedCert, onTrustCert)
        }
    }
}

/**
 * Reusable TOFU certificate inspection block (used by both WebDAV Sync and Remote Library forms).
 */
@Composable
fun UntrustedCertCard(
    cert: CertInfo,
    modifier: Modifier = Modifier,
    onTrust: (CertInfo) -> Unit,
) {
    Column(
        modifier
            .fillMaxWidth()
            .background(YY.c.inset, RoundedCornerShape(YY.s(12)))
            .border(0.5.dp, YY.c.line, RoundedCornerShape(YY.s(12)))
            .padding(YY.s(12)),
        verticalArrangement = Arrangement.spacedBy(YY.s(6)),
    ) {
        Text(
            t("核对证书指纹后，可仅对 %@ 信任这张证书", cert.hostPort),
            style = YY.font(10.5f, FontWeight.SemiBold),
            color = YY.c.t1,
        )
        UntrustedCertDetails(cert, onTrust)
    }
}

@Composable
private fun UntrustedCertDetails(cert: CertInfo, onTrust: (CertInfo) -> Unit) {
    val fmt = SimpleDateFormat("yyyy-MM-dd", Locale.US)
    val validity = "${fmt.format(Date(cert.notBeforeMs))} – ${fmt.format(Date(cert.notAfterMs))}"
    Column(
        Modifier
            .fillMaxWidth()
            .background(YY.c.card, RoundedCornerShape(YY.s(8)))
            .border(0.5.dp, YY.c.line, RoundedCornerShape(YY.s(8)))
            .padding(horizontal = YY.s(10), vertical = YY.s(8)),
        verticalArrangement = Arrangement.spacedBy(YY.s(4)),
    ) {
        CertMetaLine(t("主机"), cert.hostPort, mono = true)
        CertMetaLine(t("主题"), cert.subject)
        CertMetaLine(t("颁发者"), cert.issuer)
        if (cert.sans.isNotEmpty()) {
            CertMetaLine("SAN", cert.sans.take(4).joinToString(", "), mono = true)
        }
        CertMetaLine(t("有效期"), validity, mono = true)
        Text("SHA-256", style = YY.font(9.5f, FontWeight.Medium), color = YY.c.t3, modifier = Modifier.padding(top = YY.s(2)))
        Text(
            cert.formattedFingerprint,
            style = YY.font(9.5f).copy(fontFamily = FontFamily.Monospace, lineHeight = YY.sp(14f)),
            color = YY.c.t1,
        )
    }
    Spacer(Modifier.height(YY.s(6)))
    YYButton(
        t("信任这张证书并重试"),
        ButtonKind.Raised,
        ButtonSize.Small,
        wide = true,
    ) {
        onTrust(cert)
    }
}

@Composable
private fun CertMetaLine(label: String, value: String, mono: Boolean = false) {
    Row(
        Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
        verticalAlignment = Alignment.Top,
    ) {
        Text(label, style = YY.font(9.5f), color = YY.c.t3)
        Text(
            value,
            style = if (mono) YY.font(9.5f).copy(fontFamily = FontFamily.Monospace) else YY.font(9.5f),
            color = YY.c.t1,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
    }
}
