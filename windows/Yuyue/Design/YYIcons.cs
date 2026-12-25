using System.Collections.Concurrent;
using System.Globalization;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;

namespace Yuyue.Design;

/// <summary>
/// Crisp 1.5px-stroke vector icons ported 1:1 from <c>apple/Yuyue/Assets.xcassets</c>,
/// <c>MacShelfView.swift (ProtoShape)</c>, and <c>MacSettings.swift (SF Symbols)</c>.
/// </summary>
public static class YYIcons
{
    public static FrameworkElement Make(string name, double size = 14, Brush? stroke = null, bool filled = false)
    {
        var brush = stroke ?? (Brush)Application.Current.Resources["YYText2Brush"];
        if (name is "panel-right" or "panel-float")
            return BuildCompanionModeGlyph(floating: name == "panel-float", size, brush);
        if (name is "drop.halffull")
            return BuildDropHalffullGlyph(size, brush);

        var (data, viewBox, isFill) = name switch
        {
            // Shelf sidebar icons (tab-shelf-line.svg when unselected, tab-shelf.svg when selected)
            "shelf" => ("M2.75,5.45 A1.2,1.2 0 0,1 3.95,4.25 H6.05 A1.2,1.2 0 0,1 7.25,5.45 V18.55 A1.2,1.2 0 0,1 6.05,19.75 H3.95 A1.2,1.2 0 0,1 2.75,18.55 Z M8.75,7.95 A1.2,1.2 0 0,1 9.95,6.75 H12.05 A1.2,1.2 0 0,1 13.25,7.95 V18.55 A1.2,1.2 0 0,1 12.05,19.75 H9.95 A1.2,1.2 0 0,1 8.75,18.55 Z M17.67,19.75 L21.73,18.66 L18.31,5.91 L14.25,7 Z", 24.0, filled),
            "book" => ("M6.5,3.5 H17 A1,1 0 0,1 18,4.5 V19.5 A1,1 0 0,1 17,20.5 H6.5 A1.5,1.5 0 0,1 5,19 V5 A1.5,1.5 0 0,1 6.5,3.5 Z M5,17.5 H18 M14,3.5 V10.5 L12.25,9.1 L10.5,10.5 V3.5", 24.0, false),
            "radio" => ("M6,9 H18 A3,3 0 0,1 21,12 V17.25 A3,3 0 0,1 18,20.25 H6 A3,3 0 0,1 3,17.25 V12 A3,3 0 0,1 6,9 Z M7.5,9 L17.25,3.75 M6.75,14.55 H9.75 M15.75,12.15 A2.4,2.4 0 1,1 15.74,12.15 Z", 24.0, false),
            "wave" or "waveform" => ("M2,8 H2.5 M4.5,5.5 V10.5 M7,3 V13 M9.5,5 V11 M12,6.5 V9.5 M14,8 H14.5", 16.0, false),
            // SF Symbol square.and.pencil (笔记 in shelf/1.png & MacShelfView.swift:371) — optically centered at (8,8)
            "square.and.pencil" or "notes-edit" => ("M8.55,3.35 H3.95 A1.6,1.6 0 0,0 2.35,4.95 V12.15 A1.6,1.6 0 0,0 3.95,13.75 H11.15 A1.6,1.6 0 0,0 12.75,12.15 V7.55 M11.55,2.25 L13.65,4.35 L8.05,9.95 H5.95 V7.85 Z", 16.0, false),
            // SF Symbol highlighter (荧光笔 + 底线, matching Apple/Android Icons.highlighter)
            "highlighter" => ("M14.75,4.25 L19.25,8.75 L10.5,17.5 H6 L5.25,16.75 L6,13 Z M12.25,6.75 L16.75,11.25 M4.5,20.25 H14.5", 24.0, false),
            // Custom apple/Yuyue/Assets.xcassets/vocab.imageset/vocab.svg (生词本 — stacked word flashcards)
            "vocab" => ("M5.4,7.75 H18.6 A2.4,2.4 0 0,1 21,10.15 V17.85 A2.4,2.4 0 0,1 18.6,20.25 H5.4 A2.4,2.4 0 0,1 3,17.85 V10.15 A2.4,2.4 0 0,1 5.4,7.75 Z M6,7.75 V6.1 A1.85,1.85 0 0,1 7.85,4.25 H16.15 A1.85,1.85 0 0,1 18,6.1 V7.75 M6.1,16.8 L8.1,11.1 L10.1,16.8 M6.75,15 H9.45 M13.2,12.2 H18 M13.2,15.8 H16.5", 24.0, false),
            // SF Symbol translate (overlapping A / 文 tiles in shelf/1.png & MacReaderView.swift:500)
            "a-wen" => ("M2.2,2.2 H8.8 A1.4,1.4 0 0,1 10.2,3.6 V8.8 A1.4,1.4 0 0,1 8.8,10.2 H2.2 A1.4,1.4 0 0,1 0.8,8.8 V3.6 A1.4,1.4 0 0,1 2.2,2.2 Z M4.3,8.2 L5.5,4.3 L6.7,8.2 M4.6,7.1 H6.4 M10.2,5.8 H13.8 A1.4,1.4 0 0,1 15.2,7.2 V12.6 A1.4,1.4 0 0,1 13.8,14 H7.2 A1.4,1.4 0 0,1 5.8,12.6 V10.2 M9.2,8.5 H12.8 M11,7.5 V8.5 M9.8,8.5 C10.1,10.2 11.2,11.4 12.6,12.2 M12.2,8.5 C11.8,10.3 10.6,11.5 9.1,12.3", 16.0, false),
            "translate" => ("M2.5,4 H8.5 M5.5,2.4 V4 M4,4 C4.3,6.2 5.8,8 8,9 M7.5,4 C7.1,6.4 5.5,8.3 3,9.3 M9.2,13.4 L11.6,7.6 L14,13.4 M10,11.7 H13.2", 16.0, false),
            "stack" or "square.stack" => ("M4.3,5.8 H11.7 A1.5,1.5 0 0,1 13.2,7.3 V12.3 A1.5,1.5 0 0,1 11.7,13.8 H4.3 A1.5,1.5 0 0,1 2.8,12.3 V7.3 A1.5,1.5 0 0,1 4.3,5.8 Z M4,4 H12 M5.4,2.3 H10.6", 16.0, false),

            // Settings 11 sidebar SF Symbols (settings-general/2.png & MacSettings.swift)
            // 1. slider.horizontal.3 (通用 — 3 horizontal tracks with hollow circular knobs, NOT vertical crosses!)
            "sliders" => ("M2,4.2 H4.4 M7.4,4.2 H14 M5.9,2.7 A1.5,1.5 0 1,1 5.89,2.7 Z M2,8 H9.1 M12.1,8 H14 M10.6,6.5 A1.5,1.5 0 1,1 10.59,6.5 Z M2,11.8 H5.3 M8.3,11.8 H14 M6.8,10.3 A1.5,1.5 0 1,1 6.79,10.3 Z", 16.0, false),
            // 2. sun.max (外观)
            "sun" => ("M8,5.2 A2.8,2.8 0 1,1 7.99,5.2 Z M8,1.5 V2.9 M8,13.1 V14.5 M1.5,8 H2.9 M13.1,8 H14.5 M3.4,3.4 L4.4,4.4 M11.6,11.6 L12.6,12.6 M12.6,3.4 L11.6,4.4 M4.4,11.6 L3.4,12.6", 16.0, false),
            // 3. book (open book — 阅读)
            "book-open" => ("M8,4.2 C6.6,3.1 4.4,2.9 2.2,3.4 V12.6 C4.4,12.1 6.6,12.3 8,13.4 C9.4,12.3 11.6,12.1 13.8,12.6 V3.4 C11.6,2.9 9.4,3.1 8,4.2 Z M8,4.2 V13.4", 16.0, false),
            // 4. character.book.closed (外文 — closed book + inner framed square)
            "char-book" => ("M4.3,2 H12 A1.2,1.2 0 0,1 13.2,3.2 V12.8 A1.2,1.2 0 0,1 12,14 H4.3 A1.4,1.4 0 0,1 2.9,12.6 V3.4 A1.4,1.4 0 0,1 4.3,2 Z M2.9,11.8 H13.2 M5.3,4.2 H10.8 V9.6 H5.3 Z M6.6,5.8 H9.5 M8.05,4.9 V5.8 M6.8,7.3 H9.3 M8.05,7.3 V8.8", 16.0, false),
            // 5. headphones (朗读) — optically centered at (8,8)
            "headphones" => ("M2.8,9.8 V7.6 A5.2,5.2 0 0,1 13.2,7.6 V9.8 M2.9,9.2 H4.7 A0.8,0.8 0 0,1 5.5,10 V12.8 A0.8,0.8 0 0,1 4.7,13.6 H2.9 A0.8,0.8 0 0,1 2.1,12.8 V10 A0.8,0.8 0 0,1 2.9,9.2 Z M11.3,9.2 H13.1 A0.8,0.8 0 0,1 13.9,10 V12.8 A0.8,0.8 0 0,1 13.1,13.6 H11.3 A0.8,0.8 0 0,1 10.5,12.8 V10 A0.8,0.8 0 0,1 11.3,9.2 Z", 16.0, false),
            // Thin-line 42x42 headset for Listen-Only cover (matches prototype headsetLg & Apple ListenOnlyHeadsetIcon)
            "headset-lg" => ("M11,27 V19.6 A10,10 0 0,1 31,19.6 V27 M8,22.5 H13 V31.5 H8 Z M29,22.5 H34 V31.5 H29 Z", 42.0, false),
            // 6. text.bubble (书伴)
            "bubble-lines" => ("M3.5,2.8 H12.5 A1.6,1.6 0 0,1 14.1,4.4 V10.2 A1.6,1.6 0 0,1 12.5,11.8 H7 L4,14.1 V11.8 H3.5 A1.6,1.6 0 0,1 1.9,10.2 V4.4 A1.6,1.6 0 0,1 3.5,2.8 Z M5.2,6.1 H10.8 M5.2,8.6 H9.2", 16.0, false),
            // 7. arrow.triangle.2.circlepath (同步)
            "sync-arrows" => ("M12.8,6.2 A5.1,5.1 0 0,0 4.1,4.7 M3.6,2.6 V5.1 H6.1 M3.2,9.8 A5.1,5.1 0 0,0 11.9,11.3 M12.4,13.4 V10.9 H9.9", 16.0, false),
            // 8. square.and.arrow.up (笔记导出 / 分享)
            "share-up" or "share" => ("M8,2.2 V9.8 M5.4,4.8 L8,2.2 L10.6,4.8 M4.8,6.8 H3.8 A1.4,1.4 0 0,0 2.4,8.2 V12.4 A1.4,1.4 0 0,0 3.8,13.8 H12.2 A1.4,1.4 0 0,0 13.6,12.4 V8.2 A1.4,1.4 0 0,0 12.2,6.8 H11.2", 16.0, false),
            "share-down" => ("M8,2.2 V9.8 M5.4,7.2 L8,9.8 L10.6,7.2 M4.8,6.8 H3.8 A1.4,1.4 0 0,0 2.4,8.2 V12.4 A1.4,1.4 0 0,0 3.8,13.8 H12.2 A1.4,1.4 0 0,0 13.6,12.4 V8.2 A1.4,1.4 0 0,0 12.2,6.8 H11.2", 16.0, false),
            "text-quote" => ("M3.1,5.3 A1.05,1.05 0 1,1 3.09,5.3 Z M2.9,4.4 C3.1,3.2 3.9,2.5 4.9,2.2 M6.5,5.3 A1.05,1.05 0 1,1 6.49,5.3 Z M6.3,4.4 C6.5,3.2 7.3,2.5 8.3,2.2 M9.8,5.1 H13.6 M2.8,8.8 H13.6 M2.8,12.2 H10.4", 16.0, false),
            // 9. internaldrive (存储)
            "drive" => ("M3.6,3.4 L12.4,3.4 L14,8.8 V12.2 A1.2,1.2 0 0,1 12.8,13.4 H3.2 A1.2,1.2 0 0,1 2,12.2 V8.8 Z M2.2,9 H13.8 M5,11.2 H8.5 M11.4,11.2 H11.6", 16.0, false),
            // 10. shippingbox (数据)
            "cube" => ("M8,1.8 L13.6,4.9 V11.1 L8,14.2 L2.4,11.1 V4.9 Z M2.4,4.9 L8,8 L13.6,4.9 M8,8 V14.2", 16.0, false),
            // 11. info.circle (关于)
            "info-circle" => ("M8,2 A6,6 0 1,1 7.99,2 Z M8,7.3 V11.2 M8,4.9 H8.05", 16.0, false),

            // Sync & Reader extra icons
            "cloud" => ("M4.8,12.4 H11.6 A2.7,2.7 0 0,0 12.1,7.1 A3.9,3.9 0 0,0 4.6,6.1 A2.9,2.9 0 0,0 4.8,12.4 Z", 16.0, false),
            "cloud-down" or "icloud.and.arrow.down" => ("M4.6,11.2 H6.2 M9.8,11.2 H11.6 A2.5,2.5 0 0,0 12.1,6.3 A3.7,3.7 0 0,0 4.8,5.3 A2.7,2.7 0 0,0 4.6,11.2 M8,7.8 V13.8 M6,11.8 L8,13.8 L10,11.8", 16.0, false),
            "cloud-slash" => ("M4.8,12.4 H11.4 M12.2,7.2 A3.8,3.8 0 0,0 5.3,5.2 M2.4,2.4 L13.6,13.6 M3.1,7.5 A2.8,2.8 0 0,0 4.8,12.4", 16.0, false),
            "server" => ("M3.5,2.8 H12.5 A1.2,1.2 0 0,1 13.7,4 V6.4 A1.2,1.2 0 0,1 12.5,7.6 H3.5 A1.2,1.2 0 0,1 2.3,6.4 V4 A1.2,1.2 0 0,1 3.5,2.8 Z M8,7.6 V11.8 M4.2,11.8 H11.8 M6.8,10.8 H9.2 V12.8 H6.8 Z", 16.0, false),
            "globe" => ("M8,2 A6,6 0 1,1 7.99,2 Z M2.2,8 H13.8 M8,2 C9.8,3.8 9.8,12.2 8,14 M8,2 C6.2,3.8 6.2,12.2 8,14", 16.0, false),
            "laptop" => ("M3.4,3.6 H12.6 A1,1 0 0,1 13.6,4.6 V10.6 H2.4 V4.6 A1,1 0 0,1 3.4,3.6 Z M1.4,12.2 H14.6", 16.0, false),
            "phone" => ("M5.2,2.2 H10.8 A1.2,1.2 0 0,1 12,3.4 V12.6 A1.2,1.2 0 0,1 10.8,13.8 H5.2 A1.2,1.2 0 0,1 4,12.6 V3.4 A1.2,1.2 0 0,1 5.2,2.2 Z M7.2,11.8 H8.8", 16.0, false),
            "tablet" => ("M3.6,2.2 H12.4 A1.2,1.2 0 0,1 13.6,3.4 V12.6 A1.2,1.2 0 0,1 12.4,13.8 H3.6 A1.2,1.2 0 0,1 2.4,12.6 V3.4 A1.2,1.2 0 0,1 3.6,2.2 Z M7.2,11.9 H8.8", 16.0, false),
            "lock" => ("M4.4,7.4 H11.6 A1,1 0 0,1 12.6,8.4 V12.8 A1,1 0 0,1 11.6,13.8 H4.4 A1,1 0 0,1 3.4,12.8 V8.4 A1,1 0 0,1 4.4,7.4 Z M5.5,7.4 V5.2 A2.5,2.5 0 0,1 10.5,5.2 V7.4", 16.0, false),
            "clock-history" or "history" => ("M3.2,5.2 A5.5,5.5 0 1,1 2.7,8.8 M2.6,2.8 V5.5 H5.3 M8,5.2 V8.2 L10.2,9.5", 16.0, false),
            "checkmark" => ("M3.2,8.4 L6.4,11.6 L12.8,4.6", 16.0, false),
            "folder" => ("M2.2,4.4 A1.2,1.2 0 0,1 3.4,3.2 H6.3 L7.6,4.8 H12.6 A1.2,1.2 0 0,1 13.8,6 V11.8 A1.2,1.2 0 0,1 12.6,13 H3.4 A1.2,1.2 0 0,1 2.2,11.8 Z", 16.0, false),
            "speaker" => ("M2.8,6.2 H5.2 L8.4,3.5 V12.5 L5.2,9.8 H2.8 Z M10.6,5.6 C11.5,6.8 11.5,9.2 10.6,10.4 M12.4,4 C14,6.2 14,9.8 12.4,12", 16.0, false),
            "speaker-low" => ("M2.8,6.2 H5.2 L8.4,3.5 V12.5 L5.2,9.8 H2.8 Z M10.6,5.6 C11.5,6.8 11.5,9.2 10.6,10.4", 16.0, false),
            "speaker-slash" => ("M2.8,6.2 H5.2 L8.4,3.5 V12.5 L5.2,9.8 H2.8 Z M10.5,6 L14,10 M14,6 L10.5,10", 16.0, false),
            // Exact apple/Yuyue/Assets.xcassets/cast.imageset/cast.svg (speech bubble + 3 soundwave bars), vertically centered at (12,12)
            "cast" => ("M20.5,11.7 C20.5,16 16.7,19.5 12,19.5 C10.6,19.5 9.3,19.2 8.1,18.6 L3.5,20 L4.7,16 C3.9,14.8 3.5,13.3 3.5,11.7 C3.5,7.4 7.3,4 12,4 C16.7,4 20.5,7.4 20.5,11.7 Z M8.8,10.3 V13.1 M12,8.7 V14.7 M15.2,10.3 V13.1", 24.0, false),
            "arrow-up-right" => ("M4.5,11.5 L11.5,4.5 M6,4.5 H11.5 V10", 16.0, false),

            // Shared UI icons — exact apple/Yuyue/Assets.xcassets/note-card.imageset/note-card.svg & bug.svg
            "note-card" => ("M5.8,3 H18.2 A2.8,2.8 0 0,1 21,5.8 V14.2 L14.2,21 H5.8 A2.8,2.8 0 0,1 3,18.2 V5.8 A2.8,2.8 0 0,1 5.8,3 Z M14.2,21 V15.8 A1.6,1.6 0 0,1 15.8,14.2 H21 M7.5,8.8 H16.5 M7.5,12.8 H13", 24.0, false),
            "bug" => ("M8.5,2.2 L10.1,4.4 M15.5,2.2 L13.9,4.4 M8,7.8 C8,5.3 9.7,3.9 12,3.9 C14.3,3.9 16,5.3 16,7.8 M6,8.5 C6,8.1 6.3,7.8 6.7,7.8 H17.3 C17.7,7.8 18,8.1 18,8.5 V14.8 C18,18.6 15.3,21.5 12,21.5 C8.7,21.5 6,18.6 6,14.8 Z M12,11 V21.2 M2.2,8.2 L6,10.2 M21.8,8.2 L18,10.2 M1.8,14 H6 M22.2,14 H18 M2.6,19.8 L6.6,17.6 M21.4,19.8 L17.4,17.6", 24.0, false),
            "search" => ("M7,2.2 A4.8,4.8 0 1,1 6.99,2.2 Z M10.4,10.4 L13.8,13.8", 16.0, false),
            "sidebar" => ("M3.8,3 H12.2 A1.8,1.8 0 0,1 14,4.8 V11.2 A1.8,1.8 0 0,1 12.2,13 H3.8 A1.8,1.8 0 0,1 2,11.2 V4.8 A1.8,1.8 0 0,1 3.8,3 Z M6,3 V13", 16.0, false),
            "plus" => ("M8,3 V13 M3,8 H13", 16.0, false),
            "chart-bar" => ("M3,13 V8.8 H5.6 V13 M6.7,13 V5.8 H9.3 V13 M10.4,13 V3 H13 V13 M2,13 H14", 16.0, false),
            "minus" => ("M3,8 H13", 16.0, false),
            "updown" => ("M5.2,6.2 L8,3.4 L10.8,6.2 M5.2,9.8 L8,12.6 L10.8,9.8", 16.0, false),
            "sparkle" => ("M8,1.8 C8.4,5.4 10.6,7.6 14.2,8 C10.6,8.4 8.4,10.6 8,14.2 C7.6,10.6 5.4,8.4 1.8,8 C5.4,7.6 7.6,5.4 8,1.8 Z", 16.0, false),
            "feedback" => ("M3.5,3 H12.5 A1.5,1.5 0 0,1 14,4.5 V10.5 A1.5,1.5 0 0,1 12.5,12 H7 L4,14.2 V12 H3.5 A1.5,1.5 0 0,1 2,10.5 V4.5 A1.5,1.5 0 0,1 3.5,3 Z M8,5.5 V8.2 M8,10 H8.05", 16.0, false),
            // Proper SF Symbol gearshape (6-tooth cog + inner ring)
            "gear" => ("M8,5.7 A2.3,2.3 0 1,1 7.99,5.7 Z M6.7,1.9 H9.3 L9.7,3.5 C10.3,3.7 10.9,4.1 11.4,4.5 L13,4 L14.3,6.2 L13.1,7.3 C13.2,7.5 13.2,7.8 13.2,8 C13.2,8.2 13.2,8.5 13.1,8.7 L14.3,9.8 L13,12 L11.4,11.5 C10.9,11.9 10.3,12.3 9.7,12.5 L9.3,14.1 H6.7 L6.3,12.5 C5.7,12.3 5.1,11.9 4.6,11.5 L3,12 L1.7,9.8 L2.9,8.7 C2.8,8.5 2.8,8.2 2.8,8 C2.8,7.8 2.8,7.5 2.9,7.3 L1.7,6.2 L3,4 L4.6,4.5 C5.1,4.1 5.7,3.7 6.3,3.5 Z", 16.0, false),
            // Extra macOS icons (Settings / Podcast / NoteExport / Companion / Reader)
            "folder-plus" => ("M2.2,4.4 A1.2,1.2 0 0,1 3.4,3.2 H6.3 L7.6,4.8 H12.6 A1.2,1.2 0 0,1 13.8,6 V11.8 A1.2,1.2 0 0,1 12.6,13 H3.4 A1.2,1.2 0 0,1 2.2,11.8 Z M8,7.2 V10.8 M6.2,9 H9.8", 16.0, false),
            "arrow-down-circle" => ("M8,2 A6,6 0 1,1 7.99,2 Z M8,5 V10.8 M5.6,8.5 L8,11 L10.4,8.5", 16.0, false),
            "doc-lines" => ("M3,4.2 H13 M3,8 H10.5 M3,11.8 H8", 16.0, false),
            "link-chain" => ("M6.8,9.2 L9.2,6.8 M5.2,10.8 A2.5,2.5 0 0,1 5.2,7.2 L6.8,5.6 A2.5,2.5 0 0,1 10.4,5.6 M10.8,5.2 A2.5,2.5 0 0,1 10.8,8.8 L9.2,10.4 A2.5,2.5 0 0,1 5.6,10.4", 16.0, false),
            "paperclip" => ("M10.8,5.2 L6.1,9.9 A1.4,1.4 0 0,1 4.1,7.9 L8.9,3.1 A2.7,2.7 0 0,1 12.7,6.9 L7.6,12 A4,4 0 0,1 1.9,6.3 L6.6,1.6", 16.0, false),
            "camera" => ("M2.2,5.2 A1.4,1.4 0 0,1 3.6,3.8 H5.1 L6.1,2.5 H9.9 L10.9,3.8 H12.4 A1.4,1.4 0 0,1 13.8,5.2 V11.8 A1.4,1.4 0 0,1 12.4,13.2 H3.6 A1.4,1.4 0 0,1 2.2,11.8 Z M8,6.2 A2.3,2.3 0 1,1 7.99,6.2 Z", 16.0, false),
            "photo" => ("M2.2,3.4 A1.4,1.4 0 0,1 3.6,2 H12.4 A1.4,1.4 0 0,1 13.8,3.4 V12.6 A1.4,1.4 0 0,1 12.4,14 H3.6 A1.4,1.4 0 0,1 2.2,12.6 Z M5.5,5.2 A1.1,1.1 0 1,1 5.49,5.2 Z M2.4,11.6 L5.6,8.4 L8.1,10.9 L10.6,8.2 L13.6,11.6", 16.0, false),
            "circles-venn" => ("M6.2,5.3 A2.7,2.7 0 1,1 6.19,5.3 Z M9.8,5.3 A2.7,2.7 0 1,1 9.79,5.3 Z", 16.0, false),
            "checklist-lines" => ("M3,4.8 H12.5 M3,8 H9 M3,11.2 H7.5 M11.4,9.2 A1.7,1.7 0 1,1 11.39,9.2 Z", 16.0, false),
            "waveform-ecg" => ("M1.5,8 H4.2 L5.8,3.8 L8.1,12.2 L10.1,6.2 L11.5,8 H14.5", 16.0, false),
            "obsidian" => ("M8.4,1.6 L12.8,4.6 L13.8,10.4 L9.2,14.4 L4.2,12.4 L2.6,6.4 Z M8.4,1.6 L6.8,7.4 L9.2,14.4 M12.8,4.6 L6.8,7.4 L2.6,6.4", 16.0, false),
            "notion" => ("M3.4,2.8 H12.6 A1,1 0 0,1 13.6,3.8 V12.2 A1,1 0 0,1 12.6,13.2 H3.4 A1,1 0 0,1 2.4,12.2 V3.8 A1,1 0 0,1 3.4,2.8 Z M5.5,11 V5 L10.5,11 V5", 16.0, false),
            "flomo" => ("M5.8,12.8 V6.4 A2.6,2.6 0 0,1 8.4,3.8 H12.2 M4.2,7.8 H10.2 M10.6,6.4 A1.4,1.4 0 1,1 10.59,6.4 Z", 16.0, false),
            "xinzhi" => ("M8,1.8 L12.4,5.6 L11.2,12.6 L8,14.2 L4.8,12.6 L3.6,5.6 Z M8,1.8 V14.2", 16.0, false),
            "claude" => ("M8,2 V14 M2,8 H14 M3.8,3.8 L12.2,12.2 M12.2,3.8 L3.8,12.2", 16.0, false),
            "openai" => ("M8,2.2 A2.8,2.8 0 0,1 12.2,5.6 A2.8,2.8 0 0,1 12.2,10.4 A2.8,2.8 0 0,1 8,13.8 A2.8,2.8 0 0,1 3.8,10.4 A2.8,2.8 0 0,1 3.8,5.6 A2.8,2.8 0 0,1 8,2.2 Z M8,5.8 A2.2,2.2 0 1,1 7.99,5.8 Z", 16.0, false),
            "deepseek" => ("M2.4,9.2 C3.8,5.4 8.2,4.4 11.4,6.4 C12.4,7 13.4,6.2 14,5.4 C13.8,7.6 12.8,9.8 10.2,11.2 C7.2,12.6 3.6,11.6 2.4,9.2 Z M7.8,7.6 A0.6,0.6 0 1,1 7.79,7.6 Z", 16.0, false),
            "gemini" => ("M8,1.6 C8.6,5.6 10.4,7.4 14.4,8 C10.4,8.6 8.6,10.4 8,14.4 C7.4,10.4 5.6,8.6 1.6,8 C5.6,7.4 7.4,5.6 8,1.6 Z", 16.0, true),
            "openrouter" => ("M2.4,8 A3.4,3.4 0 0,1 9,6.6 H13.6 M11.4,4.4 L13.6,6.6 L11.4,8.8 M2.4,8 A3.4,3.4 0 0,0 9,9.4 H13.6", 16.0, false),
            "list" => ("M5.5,4.2 H13.5 M5.5,8 H13.5 M5.5,11.8 H13.5 M2.5,4.2 H3 M2.5,8 H3 M2.5,11.8 H3", 16.0, false),
            "bookmark" => ("M4.5,2.5 H11.5 V13.5 L8,11 L4.5,13.5 Z", 16.0, filled),
            "play" => ("M5.2,3.2 L13,8 L5.2,12.8 Z", 16.0, true),
            "pause" => ("M4.6,3.2 H7 V12.8 H4.6 Z M9,3.2 H11.4 V12.8 H9 Z", 16.0, true),
            "stop" => ("M4.2,4.2 H11.8 V11.8 H4.2 Z", 16.0, true),
            "backward-end" => ("M3.6,3.8 V12.2 M12.4,4.0 L6.4,8 L12.4,12.0 Z", 16.0, false),
            "forward-end" => ("M3.6,4.0 L9.6,8 L3.6,12.0 Z M12.4,3.8 V12.2", 16.0, false),
            "chevron-left" => ("M10,3.2 L5.2,8 L10,12.8", 16.0, false),
            "chevron-right" => ("M6,3.2 L10.8,8 L6,12.8", 16.0, false),
            "chevron-down" => ("M3.5,5.75 L8,10.25 L12.5,5.75", 16.0, false),
            "chevron-up" => ("M3.5,10.25 L8,5.75 L12.5,10.25", 16.0, false),
            "col-1" => ("M3.5,2.5 H12.5 A1,1 0 0,1 13.5,3.5 V12.5 A1,1 0 0,1 12.5,13.5 H3.5 A1,1 0 0,1 2.5,12.5 V3.5 A1,1 0 0,1 3.5,2.5 Z M5.2,6 H10.8 M5.2,8.5 H10.8 M5.2,11 H8.8", 16.0, false),
            "col-2" => ("M2.5,3.2 H13.5 A1,1 0 0,1 14.5,4.2 V11.8 A1,1 0 0,1 13.5,12.8 H2.5 A1,1 0 0,1 1.5,11.8 V4.2 A1,1 0 0,1 2.5,3.2 Z M8,3.2 V12.8", 16.0, false),
            "col-scroll" => ("M3.5,2 H12.5 A1,1 0 0,1 13.5,3 V13 A1,1 0 0,1 12.5,14 H3.5 A1,1 0 0,1 2.5,13 V3 A1,1 0 0,1 3.5,2 Z M2.5,8 H13.5", 16.0, false),
            "doc-search" => ("M4.2,2.2 H9.8 L12.8,5.2 V8.6 M4.2,2.2 A1.2,1.2 0 0,0 3,3.4 V12.6 A1.2,1.2 0 0,0 4.2,13.8 H8.4 M5.2,6 H8.8 M5.2,8.4 H7.6 M10.6,9.4 A2.1,2.1 0 1,1 10.59,9.4 Z M12.2,12.4 L14,14.2", 16.0, false),
            "goback-15" => ("M8,3.2 A5.2,5.2 0 1,1 3.2,9.8 M8,1.5 L5.6,3.4 L8,5.3 M6.2,7.3 V10.8 M8.5,7.3 H10.6 M8.5,7.3 V8.9 H10.3 A0.9,0.9 0 0,1 10.3,10.8 H8.4", 16.0, false),
            "goforward-30" => ("M8,3.2 A5.2,5.2 0 1,0 12.8,9.8 M8,1.5 L10.4,3.4 L8,5.3 M5.4,7.4 H7.3 L6.2,8.9 H7.1 A0.9,0.9 0 0,1 7.1,10.8 H5.4 M9.8,7.3 A1.1,1.75 0 1,1 9.79,7.3 Z", 16.0, false),
            "moon" => ("M11.6,10.4 A4.8,4.8 0 0,1 5.6,4.4 A4.9,4.9 0 1,0 11.6,10.4 Z", 16.0, filled),
            "crop" => ("M4.5,1.8 V11.5 H14.2 M1.8,4.5 H11.5 V14.2", 16.0, false),
            "pin" => ("M6,2.5 H10 L9.5,6.8 L11.5,8.8 V9.8 H4.5 V8.8 L6.5,6.8 Z M8,9.8 V13.8", 16.0, filled),
            "pencil" => ("M10.8,2.6 L13.4,5.2 L5.8,12.8 H3.2 V10.2 Z M9.2,4.2 L11.8,6.8", 16.0, false),
            "trash" => ("M3.2,4.5 H12.8 M6.2,4.5 V3 A0.8,0.8 0 0,1 7,2.2 H9 A0.8,0.8 0 0,1 9.8,3 V4.5 M4.4,4.5 L5,13 A1,1 0 0,0 6,13.8 H10 A1,1 0 0,0 11,13 L11.6,4.5 M6.8,7 V11.2 M9.2,7 V11.2", 16.0, false),
            "copy" => ("M5.8,5.2 H12.2 A1.2,1.2 0 0,1 13.4,6.4 V12.6 A1.2,1.2 0 0,1 12.2,13.8 H5.8 A1.2,1.2 0 0,1 4.6,12.6 V6.4 A1.2,1.2 0 0,1 5.8,5.2 Z M3.8,10.8 H3.2 A1.2,1.2 0 0,1 2,9.6 V3.4 A1.2,1.2 0 0,1 3.2,2.2 H9.6 A1.2,1.2 0 0,1 10.8,3.4 V4", 16.0, false),
            "check-circle" => ("M8,2 A6,6 0 1,1 7.99,2 Z M5.2,8.2 L7.1,10.1 L10.9,6.1", 16.0, false),
            "pause-circle" => ("M8,2 A6,6 0 1,1 7.99,2 Z M6.5,5.8 V10.2 M9.5,5.8 V10.2", 16.0, false),
            "xmark-circle" => ("M8,2 A6,6 0 1,1 7.99,2 Z M5.8,5.8 L10.2,10.2 M10.2,5.8 L5.8,10.2", 16.0, false),
            "xmark" => ("M4,4 L12,12 M12,4 L4,12", 16.0, false),
            "arrow-undo" => ("M5.5,4.2 L2.8,6.8 L5.5,9.4 M3,6.8 H9.8 A3.2,3.2 0 0,1 9.8,13.2 H6.5", 16.0, false),
            "arrow-down" => ("M8,2.5 V11.2 M4.8,8.2 L8,11.4 L11.2,8.2 M3.2,13.5 H12.8", 16.0, false),
            "drop-import" => ("M12,3.75 V14.5 M7.75,10.5 L12,14.75 L16.25,10.5 M4.75,16 V18 A1.75,1.75 0 0,0 6.5,19.75 H17.5 A1.75,1.75 0 0,0 19.25,18 V16", 24.0, false),
            "refresh" => ("M13.2,5.2 A5.2,5.2 0 1,0 13.4,9.8 M13.4,2.4 V5.4 H10.4", 16.0, false),
            "people" => ("M6,4.2 A2,2 0 1,1 5.99,4.2 Z M2.4,12.6 C2.6,10.4 4.1,9.3 6,9.3 C7.9,9.3 9.4,10.4 9.6,12.6 M10.6,4.8 A1.7,1.7 0 1,1 10.59,4.8 Z M10.6,9.5 C12.1,9.6 13.3,10.6 13.6,12.6", 16.0, false),
            "repeat-1" => ("M3.2,5.5 H12.2 L10.4,3.7 M12.8,10.5 H3.8 L5.6,12.3 M8.2,6.6 V9.6", 16.0, false),
            "eye-slash" => ("M2.2,8 C3.8,5.1 5.8,4 8,4 C10.2,4 12.2,5.1 13.8,8 C12.2,10.9 10.2,12 8,12 C5.8,12 3.8,10.9 2.2,8 Z M2.8,2.8 L13.2,13.2", 16.0, false),
            "mic" => ("M8,2.2 A2,2 0 0,1 10,4.2 V7.8 A2,2 0 0,1 6,7.8 V4.2 A2,2 0 0,1 8,2.2 Z M4.2,7.6 A3.8,3.8 0 0,0 11.8,7.6 M8,11.4 V13.8 M5.8,13.8 H10.2", 16.0, false),
            "grid-all" => ("M2.8,2.8 H6.8 V6.8 H2.8 Z M9.2,2.8 H13.2 V6.8 H9.2 Z M2.8,9.2 H6.8 V13.2 H2.8 Z M9.2,9.2 H13.2 V13.2 H9.2 Z", 16.0, false),
            "heart" => ("M8,13.2 C8,13.2 2.4,9.6 2.4,5.8 A2.9,2.9 0 0,1 8,4.6 A2.9,2.9 0 0,1 13.6,5.8 C13.6,9.6 8,13.2 8,13.2 Z", 16.0, filled),
            "clock" => ("M8,2 A6,6 0 1,1 7.99,2 Z M8,4.8 V8.2 L10.4,9.6", 16.0, false),
            "lh-tight" => ("M2.8,5 H13.2 M2.8,8 H13.2 M2.8,11 H13.2", 16.0, false),
            "lh-normal" => ("M2.8,3.8 H13.2 M2.8,8 H13.2 M2.8,12.2 H13.2", 16.0, false),
            "lh-loose" => ("M2.8,2.6 H13.2 M2.8,8 H13.2 M2.8,13.4 H13.2", 16.0, false),
            "more" or "ellipsis" => ("M3.2,6.85 A1.15,1.15 0 1,1 3.19,6.85 Z M8,6.85 A1.15,1.15 0 1,1 7.99,6.85 Z M12.8,6.85 A1.15,1.15 0 1,1 12.79,6.85 Z", 16.0, true),

            // macOS CollectionIcon SF Symbols (Shelf.swift 1:1) & cross-device aliases
            "books.vertical" => ("M2.8,3.6 H5.4 V13.2 H2.8 Z M6.6,2.8 H9.2 V13.2 H6.6 Z M10.6,4 L12.9,3.4 L14.4,12.8 L12.1,13.4 Z", 16.0, false),
            "book.closed" => ("M6.5,3.5 H17 A1,1 0 0,1 18,4.5 V19.5 A1,1 0 0,1 17,20.5 H6.5 A1.5,1.5 0 0,1 5,19 V5 A1.5,1.5 0 0,1 6.5,3.5 Z M5,17.5 H18 M14,3.5 V10.5 L12.25,9.1 L10.5,10.5 V3.5", 24.0, false),
            "moon.stars" => ("M11.6,10.4 A4.8,4.8 0 0,1 5.6,4.4 A4.9,4.9 0 1,0 11.6,10.4 Z", 16.0, filled),
            "sparkles" => ("M8,1.8 C8.4,5.4 10.6,7.6 14.2,8 C10.6,8.4 8.4,10.6 8,14.2 C7.6,10.6 5.4,8.4 1.8,8 C5.4,7.6 7.6,5.4 8,1.8 Z", 16.0, false),
            "sun.max" => ("M8,5.2 A2.8,2.8 0 1,1 7.99,5.2 Z M8,1.5 V2.9 M8,13.1 V14.5 M1.5,8 H2.9 M13.1,8 H14.5 M3.4,3.4 L4.4,4.4 M11.6,11.6 L12.6,12.6 M12.6,3.4 L11.6,4.4 M4.4,11.6 L3.4,12.6", 16.0, false),
            "arrow.trianglehead.2.clockwise" => ("M12.8,6.2 A5.1,5.1 0 0,0 4.1,4.7 M3.6,2.6 V5.1 H6.1 M3.2,9.8 A5.1,5.1 0 0,0 11.9,11.3 M12.4,13.4 V10.9 H9.9", 16.0, false),
            "cup.and.saucer" or "coffee" => ("M3,5.2 H11 V9.5 A2.8,2.8 0 0,1 8.2,12.3 H5.8 A2.8,2.8 0 0,1 3,9.5 Z M11,6.2 H12.4 A1.4,1.4 0 0,1 12.4,9 H11 M2.4,13.6 H11.8", 16.0, false),
            "key" => ("M5.6,8 A2.6,2.6 0 1,1 5.59,8 Z M8.2,8 H14 M11.6,8 V10.2 M13.6,8 V9.8", 16.0, false),
            "quote.opening" => ("M3.4,9.2 A1.8,1.8 0 1,1 3.39,9.2 Z M3.2,7.6 C3.4,5.4 4.8,4 6.8,3.4 M9.6,9.2 A1.8,1.8 0 1,1 9.59,9.2 Z M9.4,7.6 C9.6,5.4 11,4 13,3.4", 16.0, false),
            "eye" => ("M2.2,8 C3.8,5.1 5.8,4 8,4 C10.2,4 12.2,5.1 13.8,8 C12.2,10.9 10.2,12 8,12 C5.8,12 3.8,10.9 2.2,8 Z M8,6.3 A1.7,1.7 0 1,1 7.99,6.3 Z", 16.0, false),
            "leaf" => ("M13.2,2.8 C8,2.8 3.6,6 3.2,12.8 C10,12.4 13.2,8 13.2,2.8 Z M3.2,12.8 L9.2,6.8", 16.0, false),
            "star" => ("M8,2.2 L9.7,5.8 L13.7,6.3 L10.8,9 L11.5,13 L8,11.1 L4.5,13 L5.2,9 L2.3,6.3 L6.3,5.8 Z", 16.0, filled),
            "flame" => ("M8.2,2.2 C10.6,4.8 12.4,7.1 12.4,9.5 A4.4,4.4 0 1,1 3.6,9.5 C3.6,7.6 4.7,6.1 5.8,5.2 C5.8,6.6 6.7,7.3 7.3,6.6 C7.9,5.8 7.6,3.8 8.2,2.2 Z", 16.0, false),
            "tag" => ("M2.8,7.8 L7.8,2.8 H13.2 V8.2 L8.2,13.2 Z M10.4,5.6 A0.7,0.7 0 1,1 10.39,5.6 Z", 16.0, false),
            "music" or "music.note" => ("M6.4,11.4 V3.8 L13,2.6 V10.2 M6.4,11.4 A1.6,1.3 0 1,1 6.39,11.4 Z M13,10.2 A1.6,1.3 0 1,1 12.99,10.2 Z", 16.0, false),
            "film" => ("M2.4,3.4 H13.6 V12.6 H2.4 Z M5.2,3.4 V12.6 M10.8,3.4 V12.6 M2.4,6.4 H5.2 M2.4,9.6 H5.2 M10.8,6.4 H13.6 M10.8,9.6 H13.6", 16.0, false),
            "compass" => ("M8,2 A6,6 0 1,1 7.99,2 Z M10.4,5.6 L8.8,8.8 L5.6,10.4 L7.2,7.2 Z", 16.0, false),
            "lamp" => ("M4.5,3.2 H11.5 L13,8 H3 Z M8,8 V13.2 M5.2,13.2 H10.8", 16.0, false),

            // Windows 11 Native Fluent 2 workspace icons
            "grid-view" => ("M2.5,2.5 H6.8 V6.8 H2.5 Z M9.2,2.5 H13.5 V6.8 H9.2 Z M2.5,9.2 H6.8 V13.5 H2.5 Z M9.2,9.2 H13.5 V13.5 H9.2 Z", 16.0, false),
            "list-view" => ("M2.4,4.2 H4.4 M6.4,4.2 H13.6 M2.4,8 H4.4 M6.4,8 H13.6 M2.4,11.8 H4.4 M6.4,11.8 H13.6", 16.0, false),
            "split-view" => ("M3.2,2.8 H12.8 A1.4,1.4 0 0,1 14.2,4.2 V11.8 A1.4,1.4 0 0,1 12.8,13.2 H3.2 A1.4,1.4 0 0,1 1.8,11.8 V4.2 A1.4,1.4 0 0,1 3.2,2.8 Z M8,2.8 V13.2", 16.0, false),
            "pip" => ("M2.4,3 H13.6 A1.2,1.2 0 0,1 14.8,4.2 V11.8 A1.2,1.2 0 0,1 13.6,13 H2.4 A1.2,1.2 0 0,1 1.2,11.8 V4.2 A1.2,1.2 0 0,1 2.4,3 Z M8.2,7.8 H13.2 V11.6 H8.2 Z", 16.0, false),
            "panel-left" => ("M3.2,2.8 H12.8 A1.4,1.4 0 0,1 14.2,4.2 V11.8 A1.4,1.4 0 0,1 12.8,13.2 H3.2 A1.4,1.4 0 0,1 1.8,11.8 V4.2 A1.4,1.4 0 0,1 3.2,2.8 Z M5.8,2.8 V13.2", 16.0, false),
            "panel-right" => ("M3.2,2.8 H12.8 A1.4,1.4 0 0,1 14.2,4.2 V11.8 A1.4,1.4 0 0,1 12.8,13.2 H3.2 A1.4,1.4 0 0,1 1.8,11.8 V4.2 A1.4,1.4 0 0,1 3.2,2.8 Z M10.2,2.8 V13.2", 16.0, false),
            "panel-float" => ("M3.2,2.8 H12.8 A1.4,1.4 0 0,1 14.2,4.2 V11.8 A1.4,1.4 0 0,1 12.8,13.2 H3.2 A1.4,1.4 0 0,1 1.8,11.8 V4.2 A1.4,1.4 0 0,1 3.2,2.8 Z M8.2,6.4 H12.2 A0.7,0.7 0 0,1 12.9,7.1 V10.9 A0.7,0.7 0 0,1 12.2,11.6 H8.2 A0.7,0.7 0 0,1 7.5,10.9 V7.1 A0.7,0.7 0 0,1 8.2,6.4 Z", 16.0, false),
            "shield" => ("M8,1.9 L13.2,3.9 V7.9 C13.2,11.1 10.9,13.3 8,14.2 C5.1,13.3 2.8,11.1 2.8,7.9 V3.9 Z", 16.0, false),
            "lock-open" => ("M4.4,7.4 H11.6 A1,1 0 0,1 12.6,8.4 V12.8 A1,1 0 0,1 11.6,13.8 H4.4 A1,1 0 0,1 3.4,12.8 V8.4 A1,1 0 0,1 4.4,7.4 Z M5.5,7.4 V5.2 A2.5,2.5 0 0,1 10.3,4.2", 16.0, false),
            "alert-triangle" => ("M7.1,2.9 L2.1,11.9 A1,1 0 0,0 3,13.4 H13 A1,1 0 0,0 13.9,11.9 L8.9,2.9 A1,1 0 0,0 7.1,2.9 Z M8,6.2 V9.2 M8,11.2 H8.05", 16.0, false),
            "checklist" => ("M2.6,4.6 L4,6 L6.3,3.5 M8,4.8 H13.4 M2.6,8.2 L4,9.6 L6.3,7.1 M8,8.4 H13.4 M2.8,12 H13.4", 16.0, false),
            "fullscreen" => ("M2.5,5.8 V2.5 H5.8 M10.2,2.5 H13.5 V5.8 M13.5,10.2 V13.5 H10.2 M5.8,13.5 H2.5 V10.2", 16.0, false),
            "arrow-left" => ("M13,8 H3.4 M7.2,4.2 L3.4,8 L7.2,11.8", 16.0, false),
            "arrow-right" => ("M3,8 H12.6 M8.8,4.2 L12.6,8 L8.8,11.8", 16.0, false),
            "arrow-left-right" => ("M3,5.5 H13 M10.2,3 L13,5.5 L10.2,8 M13,10.5 H3 M5.8,8 L3,10.5 L5.8,13", 16.0, false),
            "tap-zone" => ("M2.4,3 H13.6 A1.2,1.2 0 0,1 14.8,4.2 V11.8 A1.2,1.2 0 0,1 13.6,13 H2.4 A1.2,1.2 0 0,1 1.2,11.8 V4.2 A1.2,1.2 0 0,1 2.4,3 Z M5.5,3 V13 M10.5,3 V13", 16.0, false),
            "arrow-up" => ("M8,12.8 V3.4 M4.2,7.2 L8,3.4 L11.8,7.2", 16.0, false),
            "envelope" => ("M2.4,4.2 H13.6 A1.2,1.2 0 0,1 14.8,5.4 V11.6 A1.2,1.2 0 0,1 13.6,12.8 H2.4 A1.2,1.2 0 0,1 1.2,11.6 V5.4 A1.2,1.2 0 0,1 2.4,4.2 Z M1.8,4.8 L8,9.2 L14.2,4.8", 16.0, false),
            "arrow-down-plain" => ("M8,3.2 V12.6 M4.2,8.8 L8,12.6 L11.8,8.8", 16.0, false),
            "wifi" => ("M2.4,6.4 C5.4,3.6 10.6,3.6 13.6,6.4 M4.6,8.8 C6.5,7 9.5,7 11.4,8.8 M6.8,11.2 C7.5,10.5 8.5,10.5 9.2,11.2 M8,13.2 A0.6,0.6 0 1,1 7.99,13.2 Z", 16.0, false),
            "keyboard" => ("M2.2,4.2 H13.8 A1.2,1.2 0 0,1 15,5.4 V11.2 A1.2,1.2 0 0,1 13.8,12.4 H2.2 A1.2,1.2 0 0,1 1,11.2 V5.4 A1.2,1.2 0 0,1 2.2,4.2 Z M3.8,6.8 H4.8 M6.8,6.8 H7.8 M9.8,6.8 H10.8 M12.2,6.8 H12.8 M5,9.8 H11", 16.0, false),
            "filter" => ("M2.4,3.4 H13.6 L9.4,8.2 V12.6 L6.6,11.2 V8.2 Z", 16.0, false),
            "sort-asc" => ("M4.5,12.5 V3.5 M2.2,5.8 L4.5,3.5 L6.8,5.8 M9.2,5 H13.8 M9.2,8 H12.6 M9.2,11 H11.2", 16.0, false),
            "sort-desc" => ("M4.5,3.5 V12.5 M2.2,10.2 L4.5,12.5 L6.8,10.2 M9.2,5 H13.8 M9.2,8 H12.6 M9.2,11 H11.2", 16.0, false),
            "detach" => ("M9,2.5 H13.5 V7 M13.5,2.5 L7.5,8.5 M12.5,9.5 V12.5 A1,1 0 0,1 11.5,13.5 H3.5 A1,1 0 0,1 2.5,12.5 V4.5 A1,1 0 0,1 3.5,3.5 H6.5", 16.0, false),
            "restore-tab" => ("M3.2,5.6 A5.2,5.2 0 1,1 3.4,10.8 M3,2.8 V5.8 H6 M7.5,6.2 V9.4 H10.2", 16.0, false),
            "nav-toggle" => ("M2.5,4.2 H13.5 M2.5,8 H13.5 M2.5,11.8 H13.5", 16.0, false),
            _ => ("M8,2 A6,6 0 1,1 7.99,2 Z", 16.0, false),
        };

        double scale = size / viewBox;
        double baseThickness = name == "headset-lg" ? 1.6 : (viewBox > 20 ? 1.75 : (name == "a-wen" ? 1.25 : 1.45));
        var geometry = ParseGeometry(data);
        if (Math.Abs(scale - 1.0) > 0.0001)
            geometry.Transform = new ScaleTransform { ScaleX = scale, ScaleY = scale };

        var path = new Microsoft.UI.Xaml.Shapes.Path
        {
            Data = geometry,
            Width = size,
            Height = size,
            Stretch = Stretch.None,
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Center,
            StrokeThickness = baseThickness * scale,
            StrokeStartLineCap = PenLineCap.Round,
            StrokeEndLineCap = PenLineCap.Round,
            StrokeLineJoin = PenLineJoin.Round,
        };

        if (isFill || filled)
        {
            path.Fill = brush;
            if (name == "shelf")
            {
                path.Stroke = brush;
                path.StrokeThickness = 1.2 * scale;
            }
            else if (name == "pin")
            {
                path.Stroke = brush;
                path.StrokeThickness = 1.35 * scale;
            }
        }
        else
        {
            path.Stroke = brush;
            if (name == "shelf")
                path.StrokeThickness = 1.6 * scale;
        }

        return path;
    }

    /// <summary>
    /// Updates the stroke/fill brush of an icon created by <see cref="Make"/> in place without
    /// rebuilding UI elements or re-parsing geometry.
    /// </summary>
    public static bool SetBrush(FrameworkElement? icon, Brush brush)
    {
        if (icon is Microsoft.UI.Xaml.Shapes.Path single)
        {
            if (single.Fill is not null) single.Fill = brush;
            if (single.Stroke is not null) single.Stroke = brush;
            return true;
        }
        if (icon is Viewbox vb && vb.Child is Panel panel)
        {
            foreach (var child in panel.Children)
            {
                if (child is Microsoft.UI.Xaml.Shapes.Shape shape)
                {
                    if (shape.Fill is not null) shape.Fill = brush;
                    if (shape.Stroke is not null) shape.Stroke = brush;
                }
            }
            return true;
        }
        return false;
    }

    /// <summary>
    /// 1:1 port of macOS <c>CompanionModeGlyph</c> (<c>apple/Yuyue/Reader/MacReaderCards.swift</c>):
    /// two-tone rounded frame with 0.18-opacity right sidebar fill (sidebar) or solid bottom-right floating card (floating).
    /// </summary>
    private static FrameworkElement BuildCompanionModeGlyph(bool floating, double size, Brush brush)
    {
        const double vb = 16.0;
        var canvas = new Canvas { Width = vb, Height = vb };

        const string outerData = "M3.8,2 H12.2 A2.6,2.6 0 0,1 14.8,4.6 V11.4 A2.6,2.6 0 0,1 12.2,14 H3.8 A2.6,2.6 0 0,1 1.2,11.4 V4.6 A2.6,2.6 0 0,1 3.8,2 Z";
        var outerPath = new Microsoft.UI.Xaml.Shapes.Path
        {
            Data = ParseGeometry(outerData),
            Stretch = Stretch.None,
            Stroke = brush,
            StrokeThickness = 1.35,
            StrokeStartLineCap = PenLineCap.Round,
            StrokeEndLineCap = PenLineCap.Round,
            StrokeLineJoin = PenLineJoin.Round,
        };

        if (!floating)
        {
            const string paneFillData = "M9.6,2 H12.2 A2.6,2.6 0 0,1 14.8,4.6 V11.4 A2.6,2.6 0 0,1 12.2,14 H9.6 Z";
            canvas.Children.Add(new Microsoft.UI.Xaml.Shapes.Path
            {
                Data = ParseGeometry(paneFillData),
                Stretch = Stretch.None,
                Fill = brush,
                Opacity = 0.18,
            });
            canvas.Children.Add(outerPath);
            canvas.Children.Add(new Line
            {
                X1 = 9.6,
                Y1 = 2.0,
                X2 = 9.6,
                Y2 = 14.0,
                Stroke = brush,
                StrokeThickness = 1.35,
                StrokeStartLineCap = PenLineCap.Round,
                StrokeEndLineCap = PenLineCap.Round,
            });
        }
        else
        {
            canvas.Children.Add(outerPath);
            var floatCard = new Rectangle
            {
                Width = vb * 0.34,
                Height = vb * 0.32,
                RadiusX = 1.2,
                RadiusY = 1.2,
                Fill = brush,
            };
            Canvas.SetLeft(floatCard, vb * 0.48);
            Canvas.SetTop(floatCard, vb * 0.44);
            canvas.Children.Add(floatCard);
        }

        return new Viewbox
        {
            Width = size,
            Height = size,
            Stretch = Stretch.Uniform,
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Center,
            Child = canvas,
        };
    }

    /// <summary>
    /// 1:1 port of SF Symbol <c>drop.halffull</c> (半满墨滴: teardrop outline + solid lower semicircle fill).
    /// </summary>
    private static FrameworkElement BuildDropHalffullGlyph(double size, Brush brush)
    {
        const double vb = 24.0;
        var canvas = new Canvas { Width = vb, Height = vb };
        const string outlineData = "M12,3.1 C12,3.1 6.1,10.2 6.1,14.5 A5.9,5.9 0 0,0 17.9,14.5 C17.9,10.2 12,3.1 12,3.1 Z";
        const string halfFillData = "M6.1,14.5 A5.9,5.9 0 0,0 17.9,14.5 Z";
        canvas.Children.Add(new Microsoft.UI.Xaml.Shapes.Path
        {
            Data = ParseGeometry(halfFillData),
            Stretch = Stretch.None,
            Fill = brush,
        });
        canvas.Children.Add(new Microsoft.UI.Xaml.Shapes.Path
        {
            Data = ParseGeometry(outlineData),
            Stretch = Stretch.None,
            Stroke = brush,
            StrokeThickness = 1.75,
            StrokeStartLineCap = PenLineCap.Round,
            StrokeEndLineCap = PenLineCap.Round,
            StrokeLineJoin = PenLineJoin.Round,
        });
        return new Viewbox
        {
            Width = size,
            Height = size,
            Stretch = Stretch.Uniform,
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Center,
            Child = canvas,
        };
    }

    private enum PathOp : byte { Move, Line, Cubic, Arc, Close }

    private readonly struct PathCommand
    {
        public readonly PathOp Op;
        public readonly double A, B, C, D, E, F;
        public readonly bool LargeArc, SweepCw;

        public PathCommand(PathOp op, double a = 0, double b = 0, double c = 0, double d = 0, double e = 0, double f = 0, bool largeArc = false, bool sweepCw = false)
        {
            Op = op; A = a; B = b; C = c; D = d; E = e; F = f; LargeArc = largeArc; SweepCw = sweepCw;
        }
    }

    private static readonly ConcurrentDictionary<string, PathCommand[]?> s_parsedPathCache = new(StringComparer.Ordinal);

    private static PathCommand[]? TryParseFastSvgPath(string data)
    {
        var cmds = new List<PathCommand>(16);
        int i = 0;
        int n = data.Length;
        double curX = 0, curY = 0, startX = 0, startY = 0;
        char activeCmd = '\0';

        static void SkipSep(string s, ref int idx)
        {
            while (idx < s.Length && (s[idx] == ' ' || s[idx] == ',' || s[idx] == '\t' || s[idx] == '\r' || s[idx] == '\n'))
                idx++;
        }

        static bool TryReadDouble(string s, ref int idx, out double val)
        {
            SkipSep(s, ref idx);
            int start = idx;
            if (idx < s.Length && (s[idx] == '+' || s[idx] == '-')) idx++;
            bool hasDigit = false;
            while (idx < s.Length && s[idx] >= '0' && s[idx] <= '9') { idx++; hasDigit = true; }
            if (idx < s.Length && s[idx] == '.')
            {
                idx++;
                while (idx < s.Length && s[idx] >= '0' && s[idx] <= '9') { idx++; hasDigit = true; }
            }
            if (!hasDigit) { idx = start; val = 0; return false; }
            if (idx < s.Length && (s[idx] == 'e' || s[idx] == 'E'))
            {
                int eIdx = idx++;
                if (idx < s.Length && (s[idx] == '+' || s[idx] == '-')) idx++;
                bool expDigit = false;
                while (idx < s.Length && s[idx] >= '0' && s[idx] <= '9') { idx++; expDigit = true; }
                if (!expDigit) idx = eIdx;
            }
            return double.TryParse(s.AsSpan(start, idx - start), NumberStyles.Float, CultureInfo.InvariantCulture, out val);
        }

        while (true)
        {
            SkipSep(data, ref i);
            if (i >= n) break;
            char ch = data[i];
            if ((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z'))
            {
                activeCmd = ch;
                i++;
            }
            else if (activeCmd == '\0')
            {
                return null;
            }

            switch (activeCmd)
            {
                case 'M':
                    if (!TryReadDouble(data, ref i, out double mx) || !TryReadDouble(data, ref i, out double my)) return null;
                    curX = startX = mx; curY = startY = my;
                    cmds.Add(new PathCommand(PathOp.Move, mx, my));
                    activeCmd = 'L';
                    break;
                case 'L':
                    if (!TryReadDouble(data, ref i, out double lx) || !TryReadDouble(data, ref i, out double ly)) return null;
                    curX = lx; curY = ly;
                    cmds.Add(new PathCommand(PathOp.Line, lx, ly));
                    break;
                case 'H':
                    if (!TryReadDouble(data, ref i, out double hx)) return null;
                    curX = hx;
                    cmds.Add(new PathCommand(PathOp.Line, curX, curY));
                    break;
                case 'V':
                    if (!TryReadDouble(data, ref i, out double vy)) return null;
                    curY = vy;
                    cmds.Add(new PathCommand(PathOp.Line, curX, curY));
                    break;
                case 'C':
                    if (!TryReadDouble(data, ref i, out double x1) || !TryReadDouble(data, ref i, out double y1)
                        || !TryReadDouble(data, ref i, out double x2) || !TryReadDouble(data, ref i, out double y2)
                        || !TryReadDouble(data, ref i, out double cx) || !TryReadDouble(data, ref i, out double cy)) return null;
                    curX = cx; curY = cy;
                    cmds.Add(new PathCommand(PathOp.Cubic, x1, y1, x2, y2, cx, cy));
                    break;
                case 'A':
                    if (!TryReadDouble(data, ref i, out double rx) || !TryReadDouble(data, ref i, out double ry)
                        || !TryReadDouble(data, ref i, out double rot) || !TryReadDouble(data, ref i, out double la)
                        || !TryReadDouble(data, ref i, out double sw) || !TryReadDouble(data, ref i, out double ax)
                        || !TryReadDouble(data, ref i, out double ay)) return null;
                    curX = ax; curY = ay;
                    cmds.Add(new PathCommand(PathOp.Arc, rx, ry, rot, ax, ay, 0, la != 0, sw != 0));
                    break;
                case 'Z':
                case 'z':
                    curX = startX; curY = startY;
                    cmds.Add(new PathCommand(PathOp.Close));
                    activeCmd = '\0';
                    break;
                default:
                    return null;
            }
        }
        return cmds.ToArray();
    }

    public static Geometry ParseGeometry(string data)
    {
        var parsed = s_parsedPathCache.GetOrAdd(data, static d => TryParseFastSvgPath(d));
        if (parsed is null)
            return (Geometry)XamlBindingHelper.ConvertValue(typeof(Geometry), data);

        var geom = new PathGeometry();
        PathFigure? fig = null;
        foreach (ref readonly var c in parsed.AsSpan())
        {
            switch (c.Op)
            {
                case PathOp.Move:
                    fig = new PathFigure { StartPoint = new Windows.Foundation.Point(c.A, c.B), IsFilled = true, IsClosed = false };
                    geom.Figures.Add(fig);
                    break;
                case PathOp.Line:
                    fig?.Segments.Add(new LineSegment { Point = new Windows.Foundation.Point(c.A, c.B) });
                    break;
                case PathOp.Cubic:
                    fig?.Segments.Add(new BezierSegment
                    {
                        Point1 = new Windows.Foundation.Point(c.A, c.B),
                        Point2 = new Windows.Foundation.Point(c.C, c.D),
                        Point3 = new Windows.Foundation.Point(c.E, c.F),
                    });
                    break;
                case PathOp.Arc:
                    fig?.Segments.Add(new ArcSegment
                    {
                        Size = new Windows.Foundation.Size(c.A, c.B),
                        RotationAngle = c.C,
                        IsLargeArc = c.LargeArc,
                        SweepDirection = c.SweepCw ? SweepDirection.Clockwise : SweepDirection.Counterclockwise,
                        Point = new Windows.Foundation.Point(c.D, c.E),
                    });
                    break;
                case PathOp.Close:
                    if (fig is not null) fig.IsClosed = true;
                    break;
            }
        }
        return geom;
    }

    /// <summary>
    /// 1:1 <c>Shelf.swift (CollectionIcon.choices)</c> — uses identical SF Symbol identifiers stored in shared SQLite so macOS/iOS/Windows stay synced.
    /// </summary>
    public static readonly (string Symbol, string Label)[] CollectionIconChoices =
    [
        ("books.vertical", "书"),
        ("moon", "睡前"),
        ("headphones", "听"),
        ("sparkle", "科幻"),
        ("globe", "外文"),
        ("cup.and.saucer", "闲读"),
        ("key", "推理"),
        ("quote.opening", "诗词"),
        ("sun.max", "孩子"),
        ("arrow.trianglehead.2.clockwise", "重读"),
        ("heart", "最爱"),
        ("clock", "历史"),
        ("eye", "科普"),
        ("pencil", "写作"),
    ];

    /// <summary>
    /// Returns the user's explicit collection icon or the default shelf icon.
    /// </summary>
    public static string CollectionIconName(string name, string? customIcon = null)
    {
        return !string.IsNullOrWhiteSpace(customIcon) ? customIcon : "books.vertical";
    }
}
