import Foundation
import Observation
import SwiftUI
import YuyueCore
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

extension Notification.Name {
    static let openCaptionSettings = Notification.Name("yuyue.openCaptionSettings")
}

// MARK: - Style Metadata (17 Curated Playback Styles)

extension CaptionStyleId {
    static let allOrdered: [CaptionStyleId] = [
        .classic, .glow, .depth, .stagger, .quote,
        .cinema, .typewriter, .marker, .wave,
        .swiss, .matrix, .mist, .verse,
        .ink, .prism, .stage, .margin,
    ]

    var jsKey: String {
        switch self {
        case .classic: "classic"
        case .glow: "glow"
        case .depth: "depth"
        case .stagger: "stagger"
        case .quote: "quote"
        case .cinema: "cinema"
        case .typewriter: "typewriter"
        case .marker: "marker"
        case .wave: "wave"
        case .swiss: "swiss"
        case .matrix: "matrix"
        case .mist: "mist"
        case .verse: "verse"
        case .ink: "ink"
        case .prism: "prism"
        case .stage: "stage"
        case .margin: "margin"
        }
    }

    var displayName: String {
        switch self {
        case .classic: String(localized: "歌行")
        case .glow: String(localized: "浮光")
        case .depth: String(localized: "景深")
        case .stagger: String(localized: "对行")
        case .quote: String(localized: "留白")
        case .cinema: String(localized: "胶片")
        case .typewriter: String(localized: "打字机")
        case .marker: String(localized: "荧光")
        case .wave: String(localized: "声潮")
        case .swiss: String(localized: "焦段")
        case .matrix: String(localized: "点阵")
        case .mist: String(localized: "雾现")
        case .verse: String(localized: "诗行")
        case .ink: String(localized: "墨光")
        case .prism: String(localized: "双语镜")
        case .stage: String(localized: "声剧")
        case .margin: String(localized: "竖笺")
        }
    }

    var shortTag: String {
        switch self {
        case .classic: String(localized: "渐层扫色")
        case .glow: String(localized: "流体辉光")
        case .depth: String(localized: "景深三行")
        case .stagger: String(localized: "左右双行")
        case .quote: String(localized: "书页引语")
        case .cinema: String(localized: "35mm 电影")
        case .typewriter: String(localized: "复古光标")
        case .marker: String(localized: "书页荧光笔")
        case .wave: String(localized: "声波基线")
        case .swiss: String(localized: "粗细对比")
        case .matrix: String(localized: "像素点阵")
        case .mist: String(localized: "日系破雾")
        case .verse: String(localized: "宽距诗笺")
        case .ink: String(localized: "书卷柔光")
        case .prism: String(localized: "悬停破雾")
        case .stage: String(localized: "角色声纹")
        case .margin: String(localized: "侧边竖排")
        }
    }

    var signatureHex: String {
        switch self {
        case .classic: "#31C27C"
        case .glow: "#F3C969"
        case .depth: "#94A3B8"
        case .stagger: "#7DD3FC"
        case .quote: "#5B7E9E"
        case .cinema: "#FB923C"
        case .typewriter: "#5B7E9E"
        case .marker: "#F3C969"
        case .wave: "#7DD3FC"
        case .swiss: "#5B7E9E"
        case .matrix: "#4ADE80"
        case .mist: "#94A3B8"
        case .verse: "#F3C969"
        case .ink: "#F3C969"
        case .prism: "#5B7E9E"
        case .stage: "#7DD3FC"
        case .margin: "#5B7E9E"
        }
    }

    var defaultFontId: String {
        switch self {
        case .quote: "kai"
        case .cinema, .typewriter, .mist, .verse, .ink, .margin: "serif"
        default: "system"
        }
    }

    var defaultFontSize: UInt16 {
        switch self {
        case .classic: 26
        case .glow: 26
        case .depth, .swiss, .mist, .ink: 24
        case .cinema, .marker: 23
        case .stagger, .quote, .wave, .prism: 22
        case .typewriter, .matrix, .verse: 21
        case .margin: 20
        case .stage: 16
        }
    }

    var defaultTracking: Int16 {
        switch self {
        case .verse: 14
        case .margin: 6
        case .cinema, .mist: 5
        case .matrix, .ink: 4
        case .quote, .typewriter: 3
        case .depth, .swiss, .stage: 1
        default: 2
        }
    }

    var craftNote: String {
        switch self {
        case .classic: String(localized: "平滑像素级双色渐层逐字扫色与锐利光学描边，内置 5 套经典渐变配色。")
        case .glow: String(localized: "无框现代逐字辉光轻抬，当前字如呼吸般泛起柔晕，日常伴听百搭耐看。")
        case .depth: String(localized: "上句柔焦退隐、当前句锐利逐字点亮、下句轻雾预告，走神一眼接上。")
        case .stagger: String(localized: "左右交替双行接力不跳眼，当前行底部一束柔光随朗读划过。")
        case .quote: String(localized: "无框角落书页引语配左侧竖向光丝，字句从薄雾中逐字凝实显影。")
        case .cinema: String(localized: "35mm 胶片字幕风格，微暖象牙字色与胶卷时间戳。")
        case .typewriter: String(localized: "随朗读节奏逐字敲出、尾随呼吸闪烁光标与极简章节印戳。")
        case .marker: String(localized: "读到的词句背后如柔和淡彩荧光笔缓缓划过，浅色文档下清晰温和。")
        case .wave: String(localized: "极细声纹在文字下方随语流律动，已读与未读自然分界。")
        case .swiss: String(localized: "粗细字重对比突出当前字，左上附句序编号与书名。")
        case .matrix: String(localized: "极简状态点与像素分段进度点阵，无框克制不挡屏。")
        case .mist: String(localized: "未读字笼在柔焦水雾中，随朗读逐字清晰显影。")
        case .verse: String(localized: "宽字距细宋体配居中微点与渐隐细线，适合深夜专注伴听。")
        case .ink: String(localized: "书卷宋体配光学柔光随字游走，底部一条极细流光进度线。")
        case .prism:
            #if os(macOS)
            String(localized: "外语原著磨耳专用：译文默认柔焦隐藏，悬停或按住 ⌥ 瞬间清晰对照。")
            #else
            String(localized: "外语原著磨耳专用：译文默认柔焦隐藏，轻点即可清晰对照。")
            #endif
        case .stage: String(localized: "多角色对话气泡与专属角色头像配色，配合实时四轨声纹。")
        case .margin:
            #if os(macOS)
            String(localized: "无框竖排书笺贴靠屏幕左右留白边缘，避开底部程序坞与工作区。")
            #else
            String(localized: "竖排书笺贴靠屏幕留白边缘，阅读简洁不遮挡。")
            #endif
        }
    }

    var isVertical: Bool { self == .margin }
}

/// Curated frosted-glass backdrop presets for the floating Desktop Book-Lyrics overlay.
enum CaptionBackdropPreset: String, CaseIterable, Identifiable {
    case frost
    case obsidian
    case paper
    case pine
    case indigo
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .frost: String(localized: "冰雾")
        case .obsidian: String(localized: "墨玻")
        case .paper: String(localized: "素笺")
        case .pine: String(localized: "松烟")
        case .indigo: String(localized: "暮靛")
        case .custom: String(localized: "自选")
        }
    }

    func isDarkSurface(systemDark: Bool, customHex: String? = nil, textTheme: String? = nil) -> Bool {
        if let t = textTheme?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            if t == "light" { return true }
            if t == "dark" { return false }
        }
        switch self {
        case .frost: return systemDark
        case .paper: return false
        case .custom:
            let rgb = CaptionBackdropPalette.parseHexRGB(customHex) ?? (36.0 / 255.0, 50.0 / 255.0, 66.0 / 255.0)
            return CaptionBackdropPalette.isDarkRGB(rgb)
        case .obsidian, .pine, .indigo: return true
        }
    }
}

/// Shared frosted-glass card palette used by macOS overlay, Settings live `样张`, and iOS PiP.
struct CaptionBackdropPalette {
    let darkSurface: Bool
    let fillRGB: (Double, Double, Double)
    let fillAlpha: Double
    let fillColor: Color
    let borderColor: Color
    let specularColor: Color
    let primaryInk: Color
    let primaryInkRGB: (Double, Double, Double)
    let mutedInk: Color
    let defaultAccent: Color
    let defaultAccentRGB: (Double, Double, Double)
    let shadowColor: Color

    static func parseHexRGB(_ raw: String?) -> (Double, Double, Double)? {
        guard let raw else { return nil }
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard clean.count == 6, let val = UInt32(clean, radix: 16) else { return nil }
        let r = Double((val >> 16) & 0xFF) / 255.0
        let g = Double((val >> 8) & 0xFF) / 255.0
        let b = Double(val & 0xFF) / 255.0
        return (r, g, b)
    }

    static func isDarkRGB(_ rgb: (Double, Double, Double)) -> Bool {
        (0.299 * rgb.0 + 0.587 * rgb.1 + 0.114 * rgb.2) < (140.0 / 255.0)
    }

    static func resolve(
        preset: CaptionBackdropPreset,
        systemDark: Bool,
        opacity: Double,
        hovered: Bool,
        customHex: String? = nil,
        textTheme: String? = nil
    ) -> CaptionBackdropPalette {
        let base = min(0.96, max(0.45, opacity))
        let alpha = min(0.96, hovered ? base + 0.12 : base)

        let basePal: CaptionBackdropPalette
        switch preset {
        case .frost:
            if systemDark {
                let rgb = (26.0 / 255.0, 28.0 / 255.0, 35.0 / 255.0)
                let ink = (244.0 / 255.0, 244.0 / 255.0, 245.0 / 255.0)
                let acc = (92.0 / 255.0, 232.0 / 255.0, 167.0 / 255.0)
                basePal = CaptionBackdropPalette(
                    darkSurface: true,
                    fillRGB: rgb,
                    fillAlpha: alpha,
                    fillColor: Color(red: rgb.0, green: rgb.1, blue: rgb.2).opacity(alpha),
                    borderColor: Color.white.opacity(hovered ? 0.17 : 0.11),
                    specularColor: Color.white.opacity(hovered ? 0.10 : 0.07),
                    primaryInk: Color(red: ink.0, green: ink.1, blue: ink.2),
                    primaryInkRGB: ink,
                    mutedInk: Color(red: ink.0, green: ink.1, blue: ink.2).opacity(0.66),
                    defaultAccent: Color(red: acc.0, green: acc.1, blue: acc.2),
                    defaultAccentRGB: acc,
                    shadowColor: .black.opacity(hovered ? 0.34 : 0.24)
                )
            } else {
                let rgb = (246.0 / 255.0, 246.0 / 255.0, 249.0 / 255.0)
                let ink = (20.0 / 255.0, 23.0 / 255.0, 31.0 / 255.0)
                let acc = (5.0 / 255.0, 150.0 / 255.0, 105.0 / 255.0)
                basePal = CaptionBackdropPalette(
                    darkSurface: false,
                    fillRGB: rgb,
                    fillAlpha: alpha,
                    fillColor: Color(red: rgb.0, green: rgb.1, blue: rgb.2).opacity(alpha),
                    borderColor: Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(hovered ? 0.13 : 0.08),
                    specularColor: Color.white.opacity(hovered ? 0.88 : 0.78),
                    primaryInk: Color(red: ink.0, green: ink.1, blue: ink.2),
                    primaryInkRGB: ink,
                    mutedInk: Color(red: 30 / 255, green: 31 / 255, blue: 34 / 255).opacity(0.62),
                    defaultAccent: Color(red: acc.0, green: acc.1, blue: acc.2),
                    defaultAccentRGB: acc,
                    shadowColor: .black.opacity(hovered ? 0.11 : 0.07)
                )
            }
        case .obsidian:
            let rgb = (18.0 / 255.0, 20.0 / 255.0, 26.0 / 255.0)
            let ink = (248.0 / 255.0, 250.0 / 255.0, 252.0 / 255.0)
            let acc = (243.0 / 255.0, 201.0 / 255.0, 105.0 / 255.0)
            basePal = CaptionBackdropPalette(
                darkSurface: true,
                fillRGB: rgb,
                fillAlpha: alpha,
                fillColor: Color(red: rgb.0, green: rgb.1, blue: rgb.2).opacity(alpha),
                borderColor: Color.white.opacity(hovered ? 0.17 : 0.11),
                specularColor: Color.white.opacity(hovered ? 0.10 : 0.07),
                primaryInk: Color(red: ink.0, green: ink.1, blue: ink.2),
                primaryInkRGB: ink,
                mutedInk: Color(red: 244 / 255, green: 244 / 255, blue: 245 / 255).opacity(0.66),
                defaultAccent: Color(red: acc.0, green: acc.1, blue: acc.2),
                defaultAccentRGB: acc,
                shadowColor: .black.opacity(hovered ? 0.34 : 0.22)
            )
        case .paper:
            let rgb = (248.0 / 255.0, 243.0 / 255.0, 233.0 / 255.0)
            let ink = (38.0 / 255.0, 32.0 / 255.0, 25.0 / 255.0)
            let acc = (140.0 / 255.0, 94.0 / 255.0, 52.0 / 255.0)
            basePal = CaptionBackdropPalette(
                darkSurface: false,
                fillRGB: rgb,
                fillAlpha: alpha,
                fillColor: Color(red: rgb.0, green: rgb.1, blue: rgb.2).opacity(alpha),
                borderColor: Color(red: 124 / 255, green: 90 / 255, blue: 56 / 255).opacity(hovered ? 0.24 : 0.15),
                specularColor: Color(red: 1, green: 253 / 255, blue: 248 / 255).opacity(hovered ? 0.92 : 0.82),
                primaryInk: Color(red: ink.0, green: ink.1, blue: ink.2),
                primaryInkRGB: ink,
                mutedInk: Color(red: 58 / 255, green: 47 / 255, blue: 36 / 255).opacity(0.62),
                defaultAccent: Color(red: acc.0, green: acc.1, blue: acc.2),
                defaultAccentRGB: acc,
                shadowColor: Color(red: 56 / 255, green: 38 / 255, blue: 18 / 255).opacity(hovered ? 0.14 : 0.09)
            )
        case .pine:
            let rgb = (21.0 / 255.0, 35.0 / 255.0, 29.0 / 255.0)
            let ink = (241.0 / 255.0, 240.0 / 255.0, 232.0 / 255.0)
            let acc = (110.0 / 255.0, 231.0 / 255.0, 183.0 / 255.0)
            basePal = CaptionBackdropPalette(
                darkSurface: true,
                fillRGB: rgb,
                fillAlpha: alpha,
                fillColor: Color(red: rgb.0, green: rgb.1, blue: rgb.2).opacity(alpha),
                borderColor: Color(red: 214 / 255, green: 236 / 255, blue: 224 / 255).opacity(hovered ? 0.22 : 0.14),
                specularColor: Color(red: 214 / 255, green: 236 / 255, blue: 224 / 255).opacity(hovered ? 0.12 : 0.08),
                primaryInk: Color(red: ink.0, green: ink.1, blue: ink.2),
                primaryInkRGB: ink,
                mutedInk: Color(red: 226 / 255, green: 232 / 255, blue: 224 / 255).opacity(0.66),
                defaultAccent: Color(red: acc.0, green: acc.1, blue: acc.2),
                defaultAccentRGB: acc,
                shadowColor: Color(red: 8 / 255, green: 18 / 255, blue: 14 / 255).opacity(hovered ? 0.36 : 0.24)
            )
        case .indigo:
            let rgb = (22.0 / 255.0, 31.0 / 255.0, 47.0 / 255.0)
            let ink = (238.0 / 255.0, 245.0 / 255.0, 255.0 / 255.0)
            let acc = (125.0 / 255.0, 211.0 / 255.0, 252.0 / 255.0)
            basePal = CaptionBackdropPalette(
                darkSurface: true,
                fillRGB: rgb,
                fillAlpha: alpha,
                fillColor: Color(red: rgb.0, green: rgb.1, blue: rgb.2).opacity(alpha),
                borderColor: Color(red: 186 / 255, green: 216 / 255, blue: 255 / 255).opacity(hovered ? 0.22 : 0.14),
                specularColor: Color(red: 186 / 255, green: 216 / 255, blue: 255 / 255).opacity(hovered ? 0.12 : 0.08),
                primaryInk: Color(red: ink.0, green: ink.1, blue: ink.2),
                primaryInkRGB: ink,
                mutedInk: Color(red: 206 / 255, green: 222 / 255, blue: 245 / 255).opacity(0.66),
                defaultAccent: Color(red: acc.0, green: acc.1, blue: acc.2),
                defaultAccentRGB: acc,
                shadowColor: Color(red: 8 / 255, green: 14 / 255, blue: 28 / 255).opacity(hovered ? 0.38 : 0.26)
            )
        case .custom:
            let rgb = parseHexRGB(customHex) ?? (36.0 / 255.0, 50.0 / 255.0, 66.0 / 255.0)
            let darkSurf = isDarkRGB(rgb)
            if darkSurf {
                let ink = (248.0 / 255.0, 250.0 / 255.0, 252.0 / 255.0)
                let acc = (143.0 / 255.0, 169.0 / 255.0, 194.0 / 255.0)
                basePal = CaptionBackdropPalette(
                    darkSurface: true,
                    fillRGB: rgb,
                    fillAlpha: alpha,
                    fillColor: Color(red: rgb.0, green: rgb.1, blue: rgb.2).opacity(alpha),
                    borderColor: Color.white.opacity(hovered ? 0.20 : 0.12),
                    specularColor: Color.white.opacity(hovered ? 0.11 : 0.07),
                    primaryInk: Color(red: ink.0, green: ink.1, blue: ink.2),
                    primaryInkRGB: ink,
                    mutedInk: Color(red: ink.0, green: ink.1, blue: ink.2).opacity(0.68),
                    defaultAccent: Color(red: acc.0, green: acc.1, blue: acc.2),
                    defaultAccentRGB: acc,
                    shadowColor: .black.opacity(hovered ? 0.36 : 0.24)
                )
            } else {
                let ink = (26.0 / 255.0, 27.0 / 255.0, 30.0 / 255.0)
                let acc = (61.0 / 255.0, 86.0 / 255.0, 110.0 / 255.0)
                basePal = CaptionBackdropPalette(
                    darkSurface: false,
                    fillRGB: rgb,
                    fillAlpha: alpha,
                    fillColor: Color(red: rgb.0, green: rgb.1, blue: rgb.2).opacity(alpha),
                    borderColor: Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(hovered ? 0.18 : 0.10),
                    specularColor: Color.white.opacity(hovered ? 0.86 : 0.74),
                    primaryInk: Color(red: ink.0, green: ink.1, blue: ink.2),
                    primaryInkRGB: ink,
                    mutedInk: Color(red: 42 / 255, green: 43 / 255, blue: 46 / 255).opacity(0.64),
                    defaultAccent: Color(red: acc.0, green: acc.1, blue: acc.2),
                    defaultAccentRGB: acc,
                    shadowColor: .black.opacity(hovered ? 0.13 : 0.08)
                )
            }
        }

        let normTheme = textTheme?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "auto"
        if normTheme == "light", !basePal.darkSurface {
            let ink = (248.0 / 255.0, 250.0 / 255.0, 252.0 / 255.0)
            return CaptionBackdropPalette(
                darkSurface: true,
                fillRGB: basePal.fillRGB,
                fillAlpha: basePal.fillAlpha,
                fillColor: basePal.fillColor,
                borderColor: Color.white.opacity(hovered ? 0.20 : 0.13),
                specularColor: Color.white.opacity(hovered ? 0.12 : 0.08),
                primaryInk: Color(red: ink.0, green: ink.1, blue: ink.2),
                primaryInkRGB: ink,
                mutedInk: Color(red: ink.0, green: ink.1, blue: ink.2).opacity(0.72),
                defaultAccent: basePal.defaultAccent,
                defaultAccentRGB: basePal.defaultAccentRGB,
                shadowColor: basePal.shadowColor
            )
        }
        if normTheme == "dark", basePal.darkSurface {
            let ink = (26.0 / 255.0, 27.0 / 255.0, 30.0 / 255.0)
            return CaptionBackdropPalette(
                darkSurface: false,
                fillRGB: basePal.fillRGB,
                fillAlpha: basePal.fillAlpha,
                fillColor: basePal.fillColor,
                borderColor: Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(hovered ? 0.20 : 0.12),
                specularColor: Color.white.opacity(hovered ? 0.80 : 0.68),
                primaryInk: Color(red: ink.0, green: ink.1, blue: ink.2),
                primaryInkRGB: ink,
                mutedInk: Color(red: 42 / 255, green: 43 / 255, blue: 46 / 255).opacity(0.68),
                defaultAccent: basePal.defaultAccent,
                defaultAccentRGB: basePal.defaultAccentRGB,
                shadowColor: basePal.shadowColor
            )
        }
        return basePal
    }

    static func swatchGradient(for preset: CaptionBackdropPreset, customHex: String? = nil) -> LinearGradient {
        switch preset {
        case .frost:
            return LinearGradient(
                colors: [Color(red: 246 / 255, green: 247 / 255, blue: 250 / 255), Color(red: 223 / 255, green: 228 / 255, blue: 236 / 255)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        case .obsidian:
            return LinearGradient(
                colors: [Color(red: 34 / 255, green: 37 / 255, blue: 48 / 255), Color(red: 17 / 255, green: 19 / 255, blue: 26 / 255)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        case .paper:
            return LinearGradient(
                colors: [Color(red: 249 / 255, green: 244 / 255, blue: 235 / 255), Color(red: 237 / 255, green: 228 / 255, blue: 210 / 255)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        case .pine:
            return LinearGradient(
                colors: [Color(red: 33 / 255, green: 54 / 255, blue: 44 / 255), Color(red: 19 / 255, green: 33 / 255, blue: 26 / 255)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        case .indigo:
            return LinearGradient(
                colors: [Color(red: 32 / 255, green: 45 / 255, blue: 66 / 255), Color(red: 20 / 255, green: 28 / 255, blue: 44 / 255)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        case .custom:
            if let rgb = parseHexRGB(customHex) {
                let c = Color(red: rgb.0, green: rgb.1, blue: rgb.2)
                return LinearGradient(colors: [c, c.opacity(0.84)], startPoint: .topLeading, endPoint: .bottomTrailing)
            } else {
                return LinearGradient(
                    colors: [Color(red: 46 / 255, green: 66 / 255, blue: 88 / 255), Color(red: 28 / 255, green: 40 / 255, blue: 54 / 255)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            }
        }
    }
}

extension CaptionSubMode {
    var jsKey: String {
        switch self {
        case .auto: "auto"
        case .translation: "translation"
        case .nextLine: "next_line"
        case .meta: "meta"
        }
    }

    var displayName: String {
        switch self {
        case .auto: String(localized: "智能（外文译文 / 下句）")
        case .translation: String(localized: "双语译文")
        case .nextLine: String(localized: "下一句预告")
        case .meta: String(localized: "书名与章节")
        }
    }
}

extension CaptionWeightMode {
    var jsKey: String {
        switch self {
        case .auto: "auto"
        case .regular: "regular"
        case .medium: "medium"
        case .semibold: "semibold"
        case .bold: "bold"
        }
    }

    var displayName: String {
        switch self {
        case .auto: String(localized: "跟随样式")
        case .regular: String(localized: "常规")
        case .medium: String(localized: "中等")
        case .semibold: String(localized: "偏粗")
        case .bold: String(localized: "粗体")
        }
    }
}

extension CaptionTriggerMode {
    var displayName: String {
        switch self {
        case .whenReaderBackground:
            #if os(macOS)
            String(localized: "切出阅读窗时自动浮现")
            #else
            String(localized: "切到其他应用时自动浮现")
            #endif
        case .alwaysWhilePlaying: String(localized: "朗读即始终显示")
        case .manualOnly: String(localized: "仅手动开启")
        }
    }
}

extension CaptionDoubleClickAction {
    var displayName: String {
        switch self {
        case .jumpToBook: String(localized: "跳回原书定位")
        case .markHeard: String(localized: "一键金句划线")
        case .playPause: String(localized: "播放 / 暂停")
        }
    }
}

/// Curated calm literary presets (zero warm-paper yellow).
struct CaptionPreset: Identifiable {
    let id: String
    let name: String
    let subtitle: String
    let apply: (inout CaptionSettings) -> Void

    static let all: [CaptionPreset] = [
        CaptionPreset(
            id: "quiet-desk",
            name: String(localized: "案头静听"),
            subtitle: String(localized: "留白引语 · 楷体单行 · 切出浮现，静静伴读"),
            apply: { s in
                s.style = .quote
                s.fontId = "kai"
                s.fontSize = 24
                s.tracking = 3
                s.rows = 1
                s.subMode = .auto
                s.accentHex = ""
                s.autoContrast = true
                s.triggerMode = .whenReaderBackground
                s.styleParamsJson = #"{"mistReveal":true,"eyebrow":true}"#
            }
        ),
        CaptionPreset(
            id: "bilingual-ear",
            name: String(localized: "外语磨耳"),
            subtitle: {
                #if os(macOS)
                String(localized: "双语镜 · 译文柔焦 · 按住 ⌥ 键瞬间清晰对照")
                #else
                String(localized: "双语镜 · 译文柔焦 · 轻点即可清晰对照")
                #endif
            }(),
            apply: { s in
                s.style = .prism
                s.fontId = "system"
                s.fontSize = 24
                s.tracking = 2
                s.rows = 2
                s.subMode = .translation
                s.accentHex = ""
                s.autoContrast = true
                s.styleParamsJson = #"{"blurPeek":true,"slantSub":true,"langBadge":true}"#
            }
        ),
        CaptionPreset(
            id: "night-drama",
            name: String(localized: "深夜声剧"),
            subtitle: String(localized: "声剧气泡 · 角色头像与实时 4 轨声纹 · 贴角不挡屏"),
            apply: { s in
                s.style = .stage
                s.fontId = "system"
                s.fontSize = 16
                s.tracking = 1
                s.rows = 2
                s.subMode = .auto
                s.accentHex = ""
                s.styleParamsJson = #"{"waveform":true,"shimmer":true}"#
            }
        ),
        CaptionPreset(
            id: "vertical-margin",
            name: String(localized: "屏边竖笺"),
            subtitle: {
                #if os(macOS)
                String(localized: "竖笺 · 贴右侧屏幕留白 · 避开底部程序坞")
                #else
                String(localized: "竖笺 · 贴右侧屏幕留白 · 简洁不挡屏")
                #endif
            }(),
            apply: { s in
                s.style = .margin
                s.fontId = "serif"
                s.fontSize = 21
                s.tracking = 6
                s.rows = 2
                s.subMode = .meta
                s.accentHex = ""
                s.styleParamsJson = #"{"dockSide":"right","metaTag":true,"progressThread":true}"#
            }
        ),
    ]
}

// MARK: - Caption chrome colours (follow the app 主题色)

enum CaptionChromePalette {

    /// Chrome follows the app's 主题色 (设置 · 外观), like the rest of settings; `scheme` is kept for callers.
    static func accent(_ scheme: ColorScheme) -> Color {
        YYTint.standard.accent
    }

    /// Switch and slider fill of the app's 主题色.
    static var fill: Color { YYTint.standard.fill }

    static func accentWash(_ scheme: ColorScheme) -> Color {
        YYTint.standard.accent.opacity(scheme == .dark ? 0.16 : 0.10)
    }

    static let literaryAccents: [(name: String, hex: String)] = [
        (String(localized: "跟随样式"), ""),
        (String(localized: "清翠"), "#31C27C"),
        (String(localized: "烟青"), "#3D566E"),
        (String(localized: "天青"), "#5B9BD5"),
        (String(localized: "琉璃金"), "#F3C969"),
        (String(localized: "樱雾"), "#E16B7D"),
        (String(localized: "暖橙"), "#FB923C"),
        (String(localized: "萤绿"), "#4ADE80"),
        (String(localized: "霜白"), "#ECEEF2"),
    ]
}

// MARK: - Presentation Mode & Dynamic Island Settings (Synced in `styleParamsJson`)

enum CaptionPresentationMode: String, CaseIterable, Identifiable, Sendable {
    case card
    case island

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .card: String(localized: "浮卡")
        case .island: String(localized: "灵动岛")
        }
    }
}

enum CaptionIslandShape: String, CaseIterable, Identifiable, Sendable {
    case notch
    case floating

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .notch: String(localized: "贴合刘海")
        case .floating: String(localized: "悬浮胶囊")
        }
    }
}

enum CaptionIslandCompactMode: String, CaseIterable, Identifiable, Sendable {
    case lyrics
    case minimal

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .lyrics: String(localized: "单行书词")
        case .minimal: String(localized: "仅封面与声波")
        }
    }
}

// MARK: - Live Audio Source Descriptor

enum CaptionSourceKind: String {
    case book
    case audiobook
    case podcast
    case pdf
}

struct CaptionLiveLine: Equatable {
    var source: CaptionSourceKind = .book
    var bookID: String?
    var bookTitle: String = ""
    var author: String = ""
    var coverPath: String?
    var chapterTitle: String = ""
    var text: String = ""
    var prevText: String = ""
    var nextText: String = ""
    var translation: String = ""
    var speaker: String = ""
    var speakerSide: String = "left"
    var timeLabel: String = ""
    var seqLabel: String = ""
    var lineIndex: Int = 0
    var totalLines: Int = 0
    var remainingSeconds: Int? = nil
    var isUnpairedAudiobook: Bool = false
    var chapterWeights: [Double] = []
    var chapterProgress: Double = 0
}

/// Deterministic literary cloth-bound hardcover tones shared by macOS card and iOS PiP
/// when a book has no cover image file (FNV-1a 64-bit, never process-random `hashValue`).
struct CaptionClothTone: Sendable {
    let midRGB: (Double, Double, Double)
    let inkRGB: (Double, Double, Double)

    nonisolated private static let palette: [CaptionClothTone] = [
        // 墨松 Deep forest charcoal (呼兰河传风格)
        CaptionClothTone(
            midRGB: (26/255, 36/255, 29/255),
            inkRGB: (236/255, 234/255, 225/255)
        ),
        // 素石 Warm stone paper (志摩的诗风格，深墨字)
        CaptionClothTone(
            midRGB: (207/255, 196/255, 182/255),
            inkRGB: (30/255, 26/255, 22/255)
        ),
        // 黛蓝 Matte slate cloth
        CaptionClothTone(
            midRGB: (39/255, 50/255, 61/255),
            inkRGB: (238/255, 240/255, 243/255)
        ),
        // 绛褐 Matte claret cloth
        CaptionClothTone(
            midRGB: (66/255, 30/255, 34/255),
            inkRGB: (242/255, 235/255, 224/255)
        ),
        // 松烟 Matte charcoal cloth
        CaptionClothTone(
            midRGB: (38/255, 40/255, 45/255),
            inkRGB: (238/255, 239/255, 242/255)
        ),
    ]

    nonisolated static func forKey(_ key: String) -> CaptionClothTone {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return palette[Int(hash % UInt64(palette.count))]
    }
}

struct CaptionBookCollection: Identifiable, Equatable, Hashable {
    let id: String
    let name: String
    let count: Int
}

enum CaptionBookFilter: Equatable, Hashable {
    case all
    case reading
    case audiobook
    case collection(String)
}

struct CaptionBookItem: Identifiable, Equatable {
    let id: String
    let title: String
    let author: String
    let coverPath: String?
    let format: BookFormat
    let status: ReadingStatus
    let progress: Double
    let page: UInt32
    let openedAt: Int64?
    let addedAt: Int64
    let collections: [String]

    var metaLabel: String {
        let pct = Int((max(0, min(1, progress)) * 100).rounded())
        let statusText: String = {
            switch format {
            case .audio:
                return pct > 0 ? String(localized: "有声书 · \(pct)%") : String(localized: "有声书")
            case .pdf:
                if page > 0 { return String(localized: "PDF · 第 \(page) 页") }
                return pct > 0 ? String(localized: "PDF · \(pct)%") : "PDF"
            default:
                if status == .finished { return String(localized: "已读完") }
                return pct > 0 ? String(localized: "已读 \(pct)%") : String(localized: "未读")
            }
        }()
        if author.isEmpty { return statusText }
        return "\(author) · \(statusText)"
    }
}

// MARK: - Shared Desktop & Mobile Book-Lyrics Coordinator

@Observable
final class CaptionEngine {
    static let shared = CaptionEngine()

    private(set) var settings: CaptionSettings = captionDefaultSettings()
    @ObservationIgnored private weak var core: YuyueCore?

    // Live playback state
    private(set) var isSessionActive = false
    private(set) var isPlaying = false
    private(set) var line = CaptionLiveLine()
    private(set) var tokenSpans: [CaptionTokenSpan] = []
    private(set) var speakerColorHex: String = "#3D566E"
    private(set) var progress: Double = 0
    private(set) var playbackRate: Double = 1.0
    private(set) var isMarkedHeard = false
    private(set) var savedPulse = false
    private(set) var toastText: String?
    /// Live sample index for the Settings `样张` preview.
    var sampleIndex: Int = 0
    /// User's playable shelf catalog and booklists (collections) for the in-overlay Book Picker.
    private(set) var catalogBooks: [CaptionBookItem] = []
    private(set) var catalogCollections: [CaptionBookCollection] = []
    /// Incremented when the book catalog changes (isolated from `stateRevision` so WKWebView never rebuilds).
    private(set) var catalogRevision: Int = 0
    @ObservationIgnored private var catalogRefreshTask: Task<Void, Never>?

    var activeBookID: String? { isSessionActive ? line.bookID : nil }
    var hasPlayableBooks: Bool { !catalogBooks.isEmpty }
    var hasBookCoverContext: Bool { isSessionActive }
    var effectiveShowCover: Bool { showCover && isSessionActive }
    var canMarkHeard: Bool { isSessionActive && onMarkHeard != nil }
    var jumpActionLabel: String {
        isSessionActive ? String(localized: "回原书") : String(localized: "打开书架")
    }
    var shortJumpLabel: String {
        isSessionActive ? String(localized: "原书") : String(localized: "书架")
    }
    /// The line rendered by the live floating overlay (active playback → honest empty idle state,
    /// never arbitrarily picking an unsolicited book from the user's library).
    var displayLine: CaptionLiveLine {
        if isSessionActive && !line.text.isEmpty { return line }
        return Self.emptyStandbyLine()
    }

    // Local device window / overlay state (never synced across devices)
    private static let xRatioKey = "caption.local.xRatio"
    private static let yRatioKey = "caption.local.yRatio"
    private static let lockedKey = "caption.local.locked"
    private static let showCoverKey = "caption.local.showCover"
    private static let backdropKey = "caption.local.backdrop"
    private static let backdropOpacityKey = "caption.local.backdropOpacity"

    @ObservationIgnored private var _xRatio: Double = UserDefaults.standard.object(forKey: CaptionEngine.xRatioKey) as? Double ?? 0.5
    @ObservationIgnored private var _yRatio: Double = UserDefaults.standard.object(forKey: CaptionEngine.yRatioKey) as? Double ?? 0.78
    var xRatio: Double {
        get { _xRatio }
        set {
            _xRatio = newValue
            UserDefaults.standard.set(newValue, forKey: Self.xRatioKey)
        }
    }
    var yRatio: Double {
        get { _yRatio }
        set {
            _yRatio = newValue
            UserDefaults.standard.set(newValue, forKey: Self.yRatioKey)
        }
    }

    /// Updates floating panel anchor ratios in memory during drag without hammering UserDefaults.
    func setPositionTransient(x: Double, y: Double) {
        _xRatio = x
        _yRatio = y
    }

    /// Flushes the current anchor ratios to UserDefaults once drag finishes.
    func persistPosition() {
        UserDefaults.standard.set(_xRatio, forKey: Self.xRatioKey)
        UserDefaults.standard.set(_yRatio, forKey: Self.yRatioKey)
    }
    var locked: Bool = UserDefaults.standard.bool(forKey: CaptionEngine.lockedKey) {
        didSet {
            UserDefaults.standard.set(locked, forKey: Self.lockedKey)
            onLockStateChanged?(locked)
        }
    }
    var showCover: Bool = UserDefaults.standard.object(forKey: CaptionEngine.showCoverKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showCover, forKey: Self.showCoverKey)
            stateRevision &+= 1
            onLineOrSettingsChanged?(false)
        }
    }
    var backdrop: CaptionBackdropPreset = {
        let raw = UserDefaults.standard.string(forKey: CaptionEngine.backdropKey) ?? ""
        return CaptionBackdropPreset(rawValue: raw) ?? .frost
    }() {
        didSet {
            UserDefaults.standard.set(backdrop.rawValue, forKey: Self.backdropKey)
            stateRevision &+= 1
            onLineOrSettingsChanged?(false)
        }
    }
    var backdropOpacity: Double = {
        let saved = UserDefaults.standard.object(forKey: CaptionEngine.backdropOpacityKey) as? Double ?? 0.72
        return min(0.96, max(0.45, saved))
    }() {
        didSet {
            let clamped = min(0.96, max(0.45, backdropOpacity))
            if clamped != backdropOpacity {
                backdropOpacity = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Self.backdropOpacityKey)
        }
    }

    /// True while user explicitly toggled desktop lyrics visible in the current session.
    var manuallyShown = false {
        didSet {
            if manuallyShown { manuallyHidden = false }
            syncOverlayVisibility()
        }
    }
    /// Local-only temporary dismiss for this Mac (never mutates synced `settings.enabled`).
    var manuallyHidden = false {
        didSet { syncOverlayVisibility() }
    }
    /// True while an external presenter (e.g. iOS Picture-in-Picture) needs live progress ticks.
    var isExternallyPresented = false {
        didSet { updateTickTimer() }
    }
    /// True when the main app is foregrounded (used for `.whenReaderBackground` smart lifecycle).
    var appIsActive = true {
        didSet { syncOverlayVisibility() }
    }
    /// True once playback has been paused continuously for > 8s with `hideOnPause` enabled.
    private(set) var pausedAutoFaded = false {
        didSet { syncOverlayVisibility() }
    }
    /// True while user holds Option (`⌥`) for bilingual blur-peek.
    var altPeek = false
    /// Incremented whenever live line content or style settings change so WebViews refresh.
    private(set) var stateRevision: Int = 0
    /// True when the latest `stateRevision` came from advancing to a new line (triggers CSS `line-in`).
    private(set) var lastLineAnimated: Bool = false
    /// Incremented at ~30Hz while playing & visible for lightweight `setProgress` updates.
    private(set) var progressTick: Int = 0

    // Callbacks wired by active playback host
    @ObservationIgnored var onTogglePlay: (() -> Void)?
    @ObservationIgnored var onPrevious: (() -> Void)?
    @ObservationIgnored var onNext: (() -> Void)?
    @ObservationIgnored var onMarkHeard: (() -> Void)?
    @ObservationIgnored var onJumpToSource: (() -> Void)?
    @ObservationIgnored var onChangeRate: ((Double) -> Void)?
    @ObservationIgnored var onSeekLine: ((Int) -> Void)?
    // Navigation, headless book switching, and book-picker callbacks
    @ObservationIgnored var onPlayBook: ((String, Bool) -> Bool)?
    @ObservationIgnored var onRequestBookPicker: (() -> Void)?
    @ObservationIgnored var onOpenBook: ((String) -> Void)?
    @ObservationIgnored var onOpenShelf: (() -> Void)?

    #if os(macOS)
    /// Pending deep-link flag consumed by `MacSettings` on appear / receive so opening
    /// Desktop Book-Lyrics settings works even before any reader or settings window exists.
    @ObservationIgnored private var pendingOpenSettings = false

    func openCaptionSettings() {
        pendingOpenSettings = true
        UserDefaults.standard.set(SettingsPage.tools.rawValue, forKey: "settings.page")
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.activate()
        let existingSettings = NSApp.windows.first { win in
            let id = win.identifier?.rawValue ?? ""
            return id.localizedCaseInsensitiveContains("settings")
                || win.title == String(localized: "设置")
                || win.title == "Settings"
        }
        if let existingSettings {
            if existingSettings.isMiniaturized { existingSettings.deminiaturize(nil) }
            existingSettings.makeKeyAndOrderFront(nil)
            existingSettings.orderFrontRegardless()
        } else if let open = MacMenuBar.openSettings {
            open()
        } else {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
        NotificationCenter.default.post(name: .openCaptionSettings, object: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            NSRunningApplication.current.activate(options: [.activateAllWindows])
            NSApp.activate()
            if let win = NSApp.windows.first(where: {
                let id = $0.identifier?.rawValue ?? ""
                return id.localizedCaseInsensitiveContains("settings")
                    || $0.title == String(localized: "设置")
                    || $0.title == "Settings"
            }) {
                if win.isMiniaturized { win.deminiaturize(nil) }
                win.makeKeyAndOrderFront(nil)
            }
        }
    }

    func consumePendingOpenSettings() -> Bool {
        guard pendingOpenSettings else { return false }
        pendingOpenSettings = false
        return true
    }
    #endif

    // Platform presentation hooks
    @ObservationIgnored var onVisibilityChanged: ((Bool) -> Void)?
    @ObservationIgnored var onLockStateChanged: ((Bool) -> Void)?
    @ObservationIgnored var onProgressUpdated: ((Double) -> Void)?
    @ObservationIgnored var onLineOrSettingsChanged: ((Bool) -> Void)?
    @ObservationIgnored private var cachedStructuralJSON: (revision: Int, lightBg: Bool, sampleIndex: Int, centered: Bool, json: String)?

    // Internal timing interpolation
    @ObservationIgnored private var durationMs: Double = 4500
    @ObservationIgnored private var baseElapsedMs: Double = 0
    @ObservationIgnored private var anchorDate: Date = Date()
    @ObservationIgnored private var tickTimer: Timer?
    @ObservationIgnored private var pauseFadeTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var savedPulseTask: Task<Void, Never>?
    @ObservationIgnored private var lastSpeaker: String = ""
    @ObservationIgnored private var lastSide: String = "left"
    @ObservationIgnored private var bookVisualCache: [String: (coverPath: String?, author: String)] = [:]

    private init() {}

    /// Returns real cover path and primary author for the displayed line, memoizing `core.book(id:)`
    /// once per book ID so callers that omit cover metadata (e.g. PDF) still display the actual jacket.
    func resolvedBookVisual(for activeLine: CaptionLiveLine) -> (coverPath: String?, author: String) {
        let directCover = (activeLine.coverPath?.isEmpty == false) ? activeLine.coverPath : nil
        let directAuthor = activeLine.author
        if directCover != nil && !directAuthor.isEmpty {
            return (directCover, directAuthor)
        }
        guard let bookID = activeLine.bookID, !bookID.isEmpty else {
            return (directCover, directAuthor)
        }
        if let cached = bookVisualCache[bookID] {
            return (directCover ?? cached.coverPath, directAuthor.isEmpty ? cached.author : directAuthor)
        }
        let summary = try? core?.book(id: bookID).summary
        let entry = (
            coverPath: (summary?.coverPath?.isEmpty == false) ? summary?.coverPath : nil,
            author: summary?.authors.first ?? ""
        )
        bookVisualCache[bookID] = entry
        return (directCover ?? entry.coverPath, directAuthor.isEmpty ? entry.author : directAuthor)
    }

    func attach(core: YuyueCore) {
        self.core = core
        #if os(macOS)
        if onOpenBook == nil {
            onOpenBook = { bookID in
                MacMenuBar.openWindow?(id: "reader", value: bookID)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        if onOpenShelf == nil {
            onOpenShelf = {
                MacMenuBar.openWindow?(id: "library")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        #endif
        reloadSettings()
        refreshCatalogInBackground()
        #if os(macOS)
        MacCaptionPanelController.shared.attach(engine: self)
        #elseif os(iOS)
        IOSCaptionPiPController.shared.attach(engine: self)
        IOSLiveActivityController.shared.attach(engine: self)
        #endif
    }

    /// Updates the in-memory catalog directly from `Library.reload()` with zero extra SQLite I/O.
    func syncCatalog(books: [BookSummary], collections: [BookCollection]) {
        let loaded = Self.buildCatalog(books: books, collections: collections, activeBookID: activeBookID)
        applyCatalog(loaded.books, collections: loaded.collections)
    }

    /// Refreshes the catalog asynchronously off the main thread so opening the Book Picker never stalls UI.
    func refreshCatalogInBackground() {
        guard let core else { return }
        let activeID = activeBookID
        catalogRefreshTask?.cancel()
        catalogRefreshTask = Task.detached(priority: .userInitiated) { [weak self] in
            let loaded = CaptionEngine.loadCatalog(from: core, activeBookID: activeID)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.applyCatalog(loaded.books, collections: loaded.collections)
            }
        }
    }

    /// Synchronous catalog refresh (used by tests or when immediate read is required).
    func refreshCatalog() {
        let loaded = Self.loadCatalog(from: core, activeBookID: activeBookID)
        applyCatalog(loaded.books, collections: loaded.collections)
    }

    private func applyCatalog(_ books: [CaptionBookItem], collections: [CaptionBookCollection]) {
        guard books != catalogBooks || collections != catalogCollections else { return }
        let hadBooks = !catalogBooks.isEmpty
        catalogBooks = books
        catalogCollections = collections
        catalogRevision &+= 1
        // Only notify overlay geometry if empty ↔ non-empty idle state actually flipped.
        if hadBooks != !books.isEmpty && !isSessionActive {
            onLineOrSettingsChanged?(false)
        }
    }

    /// Pure deterministic catalog builder shared by synchronous and background paths.
    nonisolated static func buildCatalog(
        books rawBooks: [BookSummary],
        collections rawCollections: [BookCollection],
        activeBookID: String? = nil
    ) -> (books: [CaptionBookItem], collections: [CaptionBookCollection]) {
        let playable = rawBooks.filter { !$0.record && $0.available && $0.format != .podcast }
        let items = playable.map { b in
            CaptionBookItem(
                id: b.id,
                title: b.title,
                author: b.authors.first ?? "",
                coverPath: (b.coverPath?.isEmpty == false) ? b.coverPath : nil,
                format: b.format,
                status: b.status,
                progress: b.progress,
                page: b.page,
                openedAt: b.openedAt,
                addedAt: b.addedAt,
                collections: b.collections
            )
        }.sorted { a, b in
            let aActive = activeBookID != nil && a.id == activeBookID
            let bActive = activeBookID != nil && b.id == activeBookID
            if aActive != bActive { return aActive }
            let aOpened = a.openedAt != nil
            let bOpened = b.openedAt != nil
            if aOpened != bOpened { return aOpened }
            let aTime = a.openedAt ?? a.addedAt
            let bTime = b.openedAt ?? b.addedAt
            if aTime != bTime { return aTime > bTime }
            return a.id < b.id
        }

        var counts: [String: Int] = [:]
        for item in items {
            for cid in item.collections {
                counts[cid, default: 0] += 1
            }
        }
        let collections: [CaptionBookCollection] = rawCollections.compactMap { c in
            let playableCount = counts[c.id] ?? 0
            guard playableCount > 0 else { return nil }
            return CaptionBookCollection(id: c.id, name: c.name, count: playableCount)
        }
        return (items, collections)
    }

    /// Loads playable books and non-empty booklists from `core`, sorted with the active book first,
    /// then recently opened books, then recently added books.
    nonisolated static func loadCatalog(
        from core: YuyueCore?,
        activeBookID: String? = nil
    ) -> (books: [CaptionBookItem], collections: [CaptionBookCollection]) {
        guard let core, let rawBooks = try? core.books() else { return ([], []) }
        let rawCollections = (try? core.collections()) ?? []
        return buildCatalog(books: rawBooks, collections: rawCollections, activeBookID: activeBookID)
    }

    static func filterCatalog(
        _ books: [CaptionBookItem],
        filter: CaptionBookFilter,
        query: String
    ) -> [CaptionBookItem] {
        let filtered: [CaptionBookItem] = switch filter {
        case .all:
            books
        case .reading:
            books.filter { $0.status == .reading }
        case .audiobook:
            books.filter { $0.format == .audio }
        case .collection(let cid):
            books.filter { $0.collections.contains(cid) }
        }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return filtered }
        return filtered.filter {
            $0.title.localizedCaseInsensitiveContains(needle)
                || $0.author.localizedCaseInsensitiveContains(needle)
        }
    }

    static func emptyStandbyLine() -> CaptionLiveLine {
        CaptionLiveLine(
            source: .book,
            bookID: nil,
            bookTitle: String(localized: "语阅"),
            author: "",
            coverPath: nil,
            chapterTitle: String(localized: "桌面书词"),
            text: String(localized: "暂未朗读"),
            prevText: "",
            nextText: String(localized: "选一本书，直接开始后台伴听"),
            translation: String(localized: "Pick a book to start background listening."),
            speaker: "",
            speakerSide: "left",
            timeLabel: "",
            seqLabel: "",
            lineIndex: 0
        )
    }

    /// Line rendered in Settings `样张` preview: active playback when listening,
    /// otherwise clean neutral `样张` samples (never arbitrarily pulling a user book).
    func previewLine(for style: CaptionStyleId) -> CaptionLiveLine {
        if isSessionActive && !line.text.isEmpty { return line }
        return Self.sampleLine(for: style, index: sampleIndex)
    }

    /// v2 card-hosted caption width bounds (matching `core/yuyue-core/src/caption.rs`).
    static let minWidthPx: UInt16 = 556
    static let maxWidthPx: UInt16 = 860
    /// Retired v1 frameless style parameter keys stripped on load/save/bridge export.
    static let retiredStyleParamKeys: Set<String> = ["outline", "cloud"]

    static func sanitizeSettings(_ raw: CaptionSettings) -> CaptionSettings {
        var clean = raw
        clean.widthPx = min(maxWidthPx, max(minWidthPx, raw.widthPx))
        if let data = raw.styleParamsJson.data(using: .utf8),
           var dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var changed = false
            for key in retiredStyleParamKeys where dict.removeValue(forKey: key) != nil {
                changed = true
            }
            if changed,
               let out = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
               let json = String(data: out, encoding: .utf8) {
                clean.styleParamsJson = json
            }
        }
        return clean
    }

    func reloadSettings() {
        guard let core else { return }
        if let loaded = try? core.captionSettings() {
            settings = Self.sanitizeSettings(loaded)
            lastLineAnimated = false
            stateRevision &+= 1
            onLineOrSettingsChanged?(false)
            syncOverlayVisibility()
        }
    }

    func updateSettings(_ mutate: (inout CaptionSettings) -> Void) {
        let wasEnabled = settings.enabled
        var next = settings
        mutate(&next)
        next = Self.sanitizeSettings(next)
        settings = next
        if let core {
            try? core.setCaptionSettings(settings: next)
            if let sanitized = try? core.captionSettings() {
                settings = Self.sanitizeSettings(sanitized)
            }
        }
        if settings.enabled && !wasEnabled {
            manuallyHidden = false
        } else if !settings.enabled && wasEnabled {
            manuallyShown = false
        }
        lastLineAnimated = false
        stateRevision &+= 1
        onLineOrSettingsChanged?(false)
        syncOverlayVisibility()
        #if os(iOS)
        IOSLiveActivityController.shared.syncFromEngine(self)
        #endif
        pulseSaved()
    }

    private static let customBackdropParamKeys: [String] = [
        "bgColor", "bgImage", "bgImageMode", "bgImageOpacity", "bgTextTheme",
        "presentationMode", "islandShape", "islandCompact", "islandHoverExpand", "islandMaxDodge",
    ]

    private func preservedBackdropParams() -> [String: Any] {
        let cur = styleParamsDict()
        var kept: [String: Any] = [:]
        for k in Self.customBackdropParamKeys {
            if let v = cur[k] { kept[k] = v }
        }
        return kept
    }

    var presentationMode: CaptionPresentationMode {
        let raw = (styleParamsDict()["presentationMode"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return raw == "island" ? .island : .card
    }

    var islandShape: CaptionIslandShape {
        let raw = (styleParamsDict()["islandShape"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return raw == "floating" ? .floating : .notch
    }

    var islandCompact: CaptionIslandCompactMode {
        let raw = (styleParamsDict()["islandCompact"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return raw == "minimal" ? .minimal : .lyrics
    }

    var islandHoverExpand: Bool {
        if let v = styleParamsDict()["islandHoverExpand"] as? Bool { return v }
        return true
    }

    var islandMaxDodge: Bool {
        if let v = styleParamsDict()["islandMaxDodge"] as? Bool { return v }
        return true
    }

    func setPresentationMode(_ mode: CaptionPresentationMode) {
        setOrRemoveStyleParam("presentationMode", value: mode == .island ? "island" : nil)
    }

    func setIslandShape(_ shape: CaptionIslandShape) {
        setOrRemoveStyleParam("islandShape", value: shape == .floating ? "floating" : nil)
    }

    func setIslandCompact(_ compact: CaptionIslandCompactMode) {
        setOrRemoveStyleParam("islandCompact", value: compact == .minimal ? "minimal" : nil)
    }

    func setIslandHoverExpand(_ on: Bool) {
        setOrRemoveStyleParam("islandHoverExpand", value: on ? nil : false)
    }

    func setIslandMaxDodge(_ on: Bool) {
        setOrRemoveStyleParam("islandMaxDodge", value: on ? nil : false)
    }

    private func setOrRemoveStyleParam(_ key: String, value: Any?) {
        var dict = styleParamsDict()
        if let value {
            dict[key] = value
        } else {
            dict.removeValue(forKey: key)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return }
        updateSettings { $0.styleParamsJson = json }
    }

    var customBgColorHex: String {
        let raw = (styleParamsDict()["bgColor"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if CaptionBackdropPalette.parseHexRGB(raw) != nil {
            return "#" + raw.trimmingCharacters(in: CharacterSet(charactersIn: "#")).uppercased()
        }
        return "#243242"
    }

    var bgImage: String? {
        guard let raw = (styleParamsDict()["bgImage"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return raw
    }

    var bgImageMode: PaperImageMode {
        let raw = (styleParamsDict()["bgImageMode"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch raw {
        case "stretch": return .stretch
        case "tile": return .tile
        default: return .cover
        }
    }

    var bgImageOpacity: Double {
        if let n = styleParamsDict()["bgImageOpacity"] as? Double, n.isFinite {
            return min(1.0, max(0.10, n))
        }
        if let n = styleParamsDict()["bgImageOpacity"] as? NSNumber {
            let d = n.doubleValue
            if d.isFinite { return min(1.0, max(0.10, d)) }
        }
        return 0.85
    }

    var bgTextTheme: String {
        let raw = (styleParamsDict()["bgTextTheme"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (raw == "light" || raw == "dark") ? raw! : "auto"
    }

    func setCustomBgColor(_ hex: String) {
        let clean = "#" + hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .uppercased()
        guard CaptionBackdropPalette.parseHexRGB(clean) != nil else { return }
        if backdrop != .custom { backdrop = .custom }
        updateStyleParam("bgColor", value: clean)
    }

    func setBgImage(_ file: String?, mode: PaperImageMode? = nil, opacity: Double? = nil) {
        var dict = styleParamsDict()
        if let file, !file.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            dict["bgImage"] = file.trimmingCharacters(in: .whitespacesAndNewlines)
            let m = mode ?? bgImageMode
            dict["bgImageMode"] = switch m {
            case .stretch: "stretch"
            case .tile: "tile"
            case .cover: "cover"
            }
            let op = ((min(1.0, max(0.10, opacity ?? bgImageOpacity))) * 100.0).rounded() / 100.0
            dict["bgImageOpacity"] = op
        } else {
            dict.removeValue(forKey: "bgImage")
            dict.removeValue(forKey: "bgImageMode")
            dict.removeValue(forKey: "bgImageOpacity")
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return }
        updateSettings { $0.styleParamsJson = json }
    }

    func setBgImageMode(_ mode: PaperImageMode) {
        guard let file = bgImage else { return }
        setBgImage(file, mode: mode, opacity: bgImageOpacity)
    }

    func setBgImageOpacity(_ opacity: Double) {
        guard let file = bgImage else { return }
        setBgImage(file, mode: bgImageMode, opacity: opacity)
    }

    func setBgTextTheme(_ theme: String) {
        var dict = styleParamsDict()
        let clean = theme.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if clean == "light" || clean == "dark" {
            dict["bgTextTheme"] = clean
        } else {
            dict.removeValue(forKey: "bgTextTheme")
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return }
        updateSettings { $0.styleParamsJson = json }
    }

    func applyPreset(_ preset: CaptionPreset) {
        let kept = preservedBackdropParams()
        updateSettings { s in
            preset.apply(&s)
            if !kept.isEmpty {
                var merged: [String: Any] = [:]
                if let data = s.styleParamsJson.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    merged = obj
                }
                for (k, v) in kept { merged[k] = v }
                if let out = try? JSONSerialization.data(withJSONObject: merged, options: [.sortedKeys]),
                   let json = String(data: out, encoding: .utf8) {
                    s.styleParamsJson = json
                }
            }
        }
    }

    func resetCurrentStyleDefaults() {
        let style = settings.style
        let kept = preservedBackdropParams()
        let keptJson: String = {
            guard !kept.isEmpty,
                  let data = try? JSONSerialization.data(withJSONObject: kept, options: [.sortedKeys]),
                  let str = String(data: data, encoding: .utf8) else { return "{}" }
            return str
        }()
        updateSettings { s in
            s.fontId = style.defaultFontId
            s.fontSize = style.defaultFontSize
            s.weightMode = .auto
            s.tracking = style.defaultTracking
            s.rows = 2
            s.subMode = style == .prism ? .translation : .auto
            s.unreadOpacity = 55
            s.accentHex = ""
            s.autoContrast = true
            s.styleParamsJson = keptJson
        }
        showToast(String(localized: "已恢复「\(style.displayName)」默认参数"))
    }

    func cycleSampleLine(delta: Int = 1) {
        let count = Self.samplePool.count
        guard count > 0 else { return }
        sampleIndex = ((sampleIndex + delta) % count + count) % count
        lastLineAnimated = true
        stateRevision &+= 1
        onLineOrSettingsChanged?(true)
    }

    /// Switches background read-aloud directly to `bookID` (or toggles play/pause if it is already active).
    @discardableResult
    func switchToBook(_ bookID: String) -> Bool {
        if isSessionActive && line.bookID == bookID {
            onTogglePlay?()
            return true
        }
        if let book = catalogBooks.first(where: { $0.id == bookID }) {
            ensureSourceEnabled(for: book.format)
        }
        manuallyHidden = false
        pausedAutoFaded = false
        if let playBook = onPlayBook, playBook(bookID, true) {
            return true
        }
        if let openBook = onOpenBook {
            showToast(String(localized: "无法后台朗读，正在打开原书"))
            openBook(bookID)
            return false
        }
        showToast(String(localized: "无法开始朗读这本书"))
        return false
    }

    private func ensureSourceEnabled(for format: BookFormat) {
        switch format {
        case .audio:
            if !settings.sourceAudiobook { updateSettings { $0.sourceAudiobook = true } }
        case .pdf:
            if !settings.sourcePdf { updateSettings { $0.sourcePdf = true } }
        default:
            if !settings.sourceBook { updateSettings { $0.sourceBook = true } }
        }
    }

    func togglePreviewOrLivePlay() {
        if isSessionActive {
            onTogglePlay?()
        } else if hasPlayableBooks, let openPicker = onRequestBookPicker {
            openPicker()
        } else {
            onOpenShelf?()
        }
    }

    func stepPreviewOrLive(delta: Int) {
        guard isSessionActive else { return }
        if delta < 0 { onPrevious?() } else { onNext?() }
    }

    func styleParamsDict() -> [String: Any] {
        guard let data = settings.styleParamsJson.data(using: .utf8),
              var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        for key in Self.retiredStyleParamKeys {
            obj.removeValue(forKey: key)
        }
        return obj
    }

    func updateStyleParam(_ key: String, value: Any) {
        var dict = styleParamsDict()
        dict[key] = value
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return }
        updateSettings { $0.styleParamsJson = json }
    }

    /// Computes display-safe clamped frame using Rust `caption_clamp_frame`.
    func clampedFrame(
        width: Double,
        height: Double,
        screenWidth: Double,
        screenHeight: Double,
        insetTop: Double,
        insetBottom: Double,
        snapCenter: Bool
    ) -> CaptionFrame {
        captionClampFrame(
            xRatio: xRatio,
            yRatio: yRatio,
            width: width,
            height: height,
            screenW: screenWidth,
            screenH: screenHeight,
            insetTop: insetTop,
            insetBottom: insetBottom,
            snapCenter: snapCenter
        )
    }

    // MARK: - Playback Ingestion (Unified across Books, Audiobooks, Podcasts, PDF)

    func updatePlayback(
        line nextLine: CaptionLiveLine,
        durationMs: Double,
        elapsedMs: Double,
        playing: Bool,
        rate: Double
    ) {
        guard isSourceAllowed(nextLine.source) else { return }
        let wasActive = isSessionActive
        let lineChanged = nextLine.text != line.text || nextLine.lineIndex != line.lineIndex || nextLine.bookID != line.bookID

        var resolved = nextLine
        if !resolved.speaker.isEmpty {
            if resolved.speaker != lastSpeaker {
                lastSide = (lastSide == "left") ? "right" : "left"
                lastSpeaker = resolved.speaker
            }
            resolved.speakerSide = lastSide
            speakerColorHex = captionSpeakerColorHex(speaker: resolved.speaker)
        } else {
            speakerColorHex = captionSpeakerColorHex(speaker: resolved.chapterTitle.isEmpty ? resolved.bookTitle : resolved.chapterTitle)
        }

        if !wasActive {
            manuallyHidden = false
        }
        isSessionActive = true
        isPlaying = playing
        playbackRate = max(0.5, min(3.0, rate))
        self.durationMs = max(600, durationMs)
        baseElapsedMs = max(0, elapsedMs)
        anchorDate = Date()
        progress = max(0, min(1, baseElapsedMs / self.durationMs))

        if lineChanged {
            line = resolved
            isMarkedHeard = false
            tokenSpans = captionTokenTimings(text: resolved.text)
            lastLineAnimated = true
            stateRevision &+= 1
            onLineOrSettingsChanged?(true)
        } else if resolved != line {
            line = resolved
            lastLineAnimated = false
            stateRevision &+= 1
            onLineOrSettingsChanged?(false)
        }

        handlePauseAutoFade(playing: playing)
        updateTickTimer()
        onProgressUpdated?(progress)
        syncOverlayVisibility()
        #if os(iOS)
        IOSLiveActivityController.shared.syncFromEngine(self)
        #endif
    }

    func endPlayback(source: CaptionSourceKind? = nil, bookID: String? = nil) {
        if let source, line.source != source { return }
        if let bookID, let currentID = line.bookID, currentID != bookID { return }
        isSessionActive = false
        isPlaying = false
        line = CaptionLiveLine()
        tokenSpans = []
        isMarkedHeard = false
        onTogglePlay = nil
        onPrevious = nil
        onNext = nil
        onMarkHeard = nil
        onJumpToSource = nil
        onChangeRate = nil
        onSeekLine = nil
        pausedAutoFaded = false
        pauseFadeTask?.cancel()
        pauseFadeTask = nil
        refreshCatalogInBackground()
        stateRevision &+= 1
        onLineOrSettingsChanged?(false)
        updateTickTimer()
        syncOverlayVisibility()
        #if os(iOS)
        IOSLiveActivityController.shared.syncFromEngine(self)
        #endif
    }

    /// Subtitle describing when the floating caption appears under the active `triggerMode`.
    var triggerModeSubtitle: String {
        switch settings.triggerMode {
        case .whenReaderBackground: String(localized: "切出阅读窗时在桌面伴听显示当前朗读句")
        case .alwaysWhilePlaying: String(localized: "朗读时始终在桌面显示当前朗读句")
        case .manualOnly: String(localized: "仅在手动开启浮窗时显示当前朗读句")
        }
    }

    /// Toggles Desktop Book-Lyrics from a Settings master switch.
    /// Turning it ON immediately shows the floating overlay (matching Windows) so the user
    /// sees instant feedback without needing to click a separate preview link; turning it OFF hides it.
    func setEnabledFromUI(_ on: Bool) {
        if on {
            refreshCatalogInBackground()
        }
        updateSettings { $0.enabled = on }
        if on {
            manuallyHidden = false
            pausedAutoFaded = false
            manuallyShown = true
        } else {
            manuallyShown = false
            manuallyHidden = false
        }
        syncOverlayVisibility()
        #if os(iOS)
        if on {
            if IOSCaptionPiPController.shared.isSupported && !IOSCaptionPiPController.shared.isPiPActive {
                IOSCaptionPiPController.shared.startPiP()
            }
        } else {
            IOSCaptionPiPController.shared.stopPiP()
        }
        #endif
    }

    func toggleEnabledFromUI() {
        let next = !shouldDisplayOverlay
        if next {
            refreshCatalogInBackground()
            if !settings.enabled {
                updateSettings { $0.enabled = true }
            }
            manuallyHidden = false
            manuallyShown = true
            pausedAutoFaded = false
        } else {
            hideTemporarily()
        }
        syncOverlayVisibility()
    }

    /// Closes the overlay on this device only without mutating synced `settings.enabled`.
    func hideTemporarily() {
        manuallyShown = false
        manuallyHidden = true
        syncOverlayVisibility()
    }

    func triggerJumpToSource() {
        if isSessionActive, let jump = onJumpToSource {
            jump()
            return
        }
        onOpenShelf?()
    }

    func triggerMarkHeard() {
        guard isSessionActive, let mark = onMarkHeard else {
            showToast(String(localized: "开始朗读后可一键金句划线"))
            return
        }
        mark()
        isMarkedHeard = true
        showToast(String(localized: "已加入金句划线"))
    }

    func triggerDoubleClick() {
        guard isSessionActive else {
            if hasPlayableBooks, let openPicker = onRequestBookPicker {
                openPicker()
            } else {
                onOpenShelf?()
            }
            return
        }
        switch settings.doubleClick {
        case .jumpToBook: triggerJumpToSource()
        case .markHeard: triggerMarkHeard()
        case .playPause: togglePreviewOrLivePlay()
        }
    }

    /// Sets the read-aloud rate from the caption's speed menu or inline speed strip (`YYPlaybackRate.presets`).
    func setRate(_ rate: Double) {
        let next = max(0.5, min(3.0, (rate * 100).rounded() / 100))
        playbackRate = next
        onChangeRate?(next)
        showToast(YYPlaybackRate.label(next))
        #if os(iOS)
        IOSLiveActivityController.shared.syncFromEngine(self)
        #endif
    }

    /// Steps cleanly to the adjacent preset in `YYPlaybackRate.presets` (`delta` < 0 slower, > 0 faster).
    func stepRate(delta: Int) {
        guard delta != 0 else { return }
        let presets = YYPlaybackRate.presets
        if delta > 0 {
            if let next = presets.first(where: { $0 > playbackRate + 0.04 }) {
                setRate(next)
            }
        } else {
            if let prev = presets.last(where: { $0 < playbackRate - 0.04 }) {
                setRate(prev)
            }
        }
    }

    /// Fine-adjusts rate by ±0.1× for users who prefer custom rates between presets.
    func nudgeRate(delta: Double) {
        let next = ((playbackRate + delta) * 10).rounded() / 10
        setRate(next)
    }

    /// Cycles through `YYPlaybackRate.presets`, wrapping from `3.0×` back to `0.8×`.
    func cycleRate() {
        let presets = YYPlaybackRate.presets
        if let next = presets.first(where: { $0 > playbackRate + 0.04 }) {
            setRate(next)
        } else if let first = presets.first {
            setRate(first)
        }
    }

    /// Jumps directly to a sentence or chapter index when the active player supports seeking.
    func seekLine(_ index: Int) {
        guard isSessionActive else { return }
        onSeekLine?(index)
    }

    func adjustFontSize(delta: Int) {
        let clamped = max(14, min(56, Int(settings.fontSize) + delta))
        updateSettings { $0.fontSize = UInt16(clamped) }
    }

    func showToast(_ message: String) {
        toastText = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            self?.toastText = nil
        }
    }

    // MARK: - Smart Lifecycle Visibility

    var shouldDisplayOverlay: Bool {
        if manuallyHidden { return false }
        if pausedAutoFaded { return false }
        if manuallyShown { return true }
        guard settings.enabled else { return false }
        guard isSessionActive else { return false }
        switch settings.triggerMode {
        case .whenReaderBackground:
            return !appIsActive
        case .alwaysWhilePlaying:
            return true
        case .manualOnly:
            return false
        }
    }

    private func isSourceAllowed(_ source: CaptionSourceKind) -> Bool {
        switch source {
        case .book: settings.sourceBook
        case .audiobook: settings.sourceAudiobook
        case .podcast: settings.sourcePodcast
        case .pdf: settings.sourcePdf
        }
    }

    private func handlePauseAutoFade(playing: Bool) {
        pauseFadeTask?.cancel()
        pauseFadeTask = nil
        if playing {
            if pausedAutoFaded { pausedAutoFaded = false }
            return
        }
        guard settings.hideOnPause else { return }
        pauseFadeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, !self.isPlaying else { return }
            self.pausedAutoFaded = true
        }
    }

    private func updateTickTimer() {
        if isPlaying && (shouldDisplayOverlay || isExternallyPresented) {
            stepProgress()
            if tickTimer == nil {
                let timer = Timer(timeInterval: 1.0 / 24.0, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.stepProgress() }
                }
                RunLoop.main.add(timer, forMode: .common)
                tickTimer = timer
            }
        } else {
            tickTimer?.invalidate()
            tickTimer = nil
        }
    }

    private func stepProgress() {
        guard isPlaying, durationMs > 0 else { return }
        let elapsed = baseElapsedMs + Date().timeIntervalSince(anchorDate) * 1000.0
        let next = max(0, min(1, elapsed / durationMs))
        if abs(next - progress) > 0.003 {
            progress = next
            progressTick &+= 1
            onProgressUpdated?(next)
        }
    }

    private func syncOverlayVisibility() {
        onVisibilityChanged?(shouldDisplayOverlay)
        updateTickTimer()
    }

    private func pulseSaved() {
        savedPulse = true
        savedPulseTask?.cancel()
        savedPulseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.savedPulse = false
        }
    }

    // MARK: - JSON Serialization for `window.yyCaption.updateState`

    /// Memoized structural JSON for the live overlay: excludes `progress`, `lit`, `altPeek`, and `playing`
    /// so 30Hz playback ticks, hover, Option peek, and play/pause never rebuild the WebView DOM.
    func structuralBridgeJSON(lightBg: Bool, centered: Bool = false) -> String {
        if let cached = cachedStructuralJSON,
           cached.revision == stateRevision,
           cached.lightBg == lightBg,
           cached.sampleIndex == sampleIndex,
           cached.centered == centered {
            return cached.json
        }
        let json = buildBridgeJSON(
            lightBg: lightBg,
            animateLine: lastLineAnimated,
            centered: centered
        )
        cachedStructuralJSON = (stateRevision, lightBg, sampleIndex, centered, json)
        return json
    }

    func buildBridgeJSON(
        lightBg: Bool,
        lit: Bool? = nil,
        altPeek: Bool? = nil,
        animateLine: Bool,
        previewMode: Bool = false,
        compact: Bool = false,
        centered: Bool = false,
        overrideLine: CaptionLiveLine? = nil,
        overridePlaying: Bool? = nil
    ) -> String {
        let activeLine = overrideLine ?? displayLine
        let spans = activeLine.text == line.text && !tokenSpans.isEmpty
            ? tokenSpans
            : captionTokenTimings(text: activeLine.text)
        let colorHex = activeLine.speaker.isEmpty
            ? captionSpeakerColorHex(speaker: activeLine.chapterTitle.isEmpty ? activeLine.bookTitle : activeLine.chapterTitle)
            : captionSpeakerColorHex(speaker: activeLine.speaker)
        let customFamily = FontShelf.shared.family(settings.fontId)

        var payload: [String: Any] = [
            "style": settings.style.jsKey,
            "lightBg": lightBg,
            "animateLine": animateLine,
            "previewMode": previewMode,
            "compact": compact,
            "centered": centered,
            "labels": [
                "prismPeek": String(localized: "译 · 悬停破雾"),
                "prismBilingual": String(localized: "双语对照"),
                "nextLine": String(localized: "下句预告"),
                "reading": String(localized: "朗读"),
                "prevLine": String(localized: "上一句"),
                "brand": String(localized: "语阅"),
            ],
            "config": [
                "fontId": settings.fontId,
                "customFontFamily": customFamily ?? "",
                "fontSize": Int(settings.fontSize),
                "weightMode": settings.weightMode.jsKey,
                "tracking": Int(settings.tracking),
                "rows": Int(settings.rows),
                "subMode": settings.subMode.jsKey,
                "unreadOpacity": Int(settings.unreadOpacity),
                "accentHex": settings.accentHex,
                "styleParams": styleParamsDict(),
            ],
            "line": [
                "text": activeLine.text,
                "prevText": activeLine.prevText,
                "nextText": activeLine.nextText,
                "trans": activeLine.translation,
                "speaker": activeLine.speaker,
                "speakerSide": activeLine.speakerSide,
                "speakerAvatar": activeLine.speaker.first.map(String.init) ?? "",
                "speakerColor": colorHex,
                "bookTitle": activeLine.bookTitle,
                "chapter": activeLine.chapterTitle,
                "timeLabel": activeLine.timeLabel,
                "seqLabel": activeLine.seqLabel,
                "lineIndex": activeLine.lineIndex,
                "tokens": spans.map { s -> [String: Any] in
                    [
                        "text": s.text,
                        "startRatio": s.startRatio,
                        "endRatio": s.endRatio,
                        "isWhitespace": s.isWhitespace,
                    ]
                },
            ],
        ]
        if let overridePlaying {
            payload["playing"] = overridePlaying
        }
        if let lit {
            payload["lit"] = lit
        }
        if let altPeek {
            payload["altPeek"] = altPeek
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    /// Neutral `样张` preview pool used only in Settings when the library is empty or `.prism`
    /// needs a bilingual preview pair. Never pretends to be a book on the user's shelf.
    static let samplePool: [CaptionLiveLine] = [
        CaptionLiveLine(
            source: .book,
            bookTitle: String(localized: "语阅样张"),
            author: "",
            chapterTitle: String(localized: "朗读预览"),
            text: String(localized: "字句随声轻盈流淌，在案头留下一段安静的陪伴。"),
            prevText: String(localized: "翻开书页，让声音带着思绪缓缓前行。"),
            nextText: String(localized: "切换任意窗口工作时，当前朗读句都会清晰浮现。"),
            translation: "",
            speaker: String(localized: "旁白"),
            speakerSide: "left",
            timeLabel: "01:30",
            seqLabel: "01 / 03",
            lineIndex: 0
        ),
        CaptionLiveLine(
            source: .book,
            bookTitle: String(localized: "语阅样张"),
            author: "",
            chapterTitle: String(localized: "朗读预览"),
            text: String(localized: "听到心仪的句子时，不必切回书页也能一键收进笔记。"),
            prevText: String(localized: "字句随声轻盈流淌，在案头留下一段安静的陪伴。"),
            nextText: String(localized: "双语原著亦可悬停对照译文，磨耳阅读两不误。"),
            translation: "",
            speaker: String(localized: "朗读者"),
            speakerSide: "right",
            timeLabel: "01:46",
            seqLabel: "02 / 03",
            lineIndex: 1
        ),
        CaptionLiveLine(
            source: .book,
            bookTitle: String(localized: "双语样张"),
            author: "",
            chapterTitle: String(localized: "双语对照"),
            text: "It is only with the heart that one can see rightly.",
            prevText: "Here is my secret. It is very simple.",
            nextText: "What is essential is invisible to the eye.",
            translation: String(localized: "只有用心才能看得清。"),
            speaker: "Speaker",
            speakerSide: "left",
            timeLabel: "02:04",
            seqLabel: "03 / 03",
            lineIndex: 2
        ),
    ]

    static func sampleLine(for style: CaptionStyleId, index: Int = 0) -> CaptionLiveLine {
        if style == .prism {
            return samplePool[2]
        }
        let safeIdx = ((index % samplePool.count) + samplePool.count) % samplePool.count
        return samplePool[safeIdx]
    }
}
