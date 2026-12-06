# App icon

The primary app icon is the blue fish and open book. The six original Apple app icons come from
the original 64-unit 阅 logo geometry (bold Songti SC 阅 centred
horizontally and 3 units high, over the 24×2.5 capsule rule 13 units up from the bottom):

| Asset name | Chinese | English | Role |
| :--- | :--- | :--- | :--- |
| `AppIconFish` | 蓝鱼 | Blue Fish | Primary app icon |
| `AppIcon` | 宣纸 | Rice paper | Original app icon, available in Appearance |
| `AppIconNight` | 暗夜 | Night | Always-dark obsidian edition |
| `AppIconCamelCloth` | 暖纸 | Paper | Hardcover bookcloth (`YYTint.camel`) |
| `AppIconSageCloth` | 草木 | Sage | Hardcover bookcloth (`YYTint.sage`) |
| `AppIconMistCloth` | 烟雨 | Mist | Hardcover bookcloth (`YYTint.mist`) |
| `AppIconBlushCloth` | 海棠 | Blush | Hardcover bookcloth (`YYTint.blush`) |

Regenerate the original paper and cloth variants after changing their geometry or palette:

```sh
swift scripts/make_app_icon.swift
cd apple && xcodegen
```

The script writes three sets of files:

- `apple/Yuyue/<Name>.icon` — Icon Composer bundles used on iOS 26+ and macOS 26+. Each bundle
  contains `Light`, `Dark`, and `Tinted` layer groups with Liquid Glass specular/shadow parameters
  so default, dark, clear, and tinted system appearances all maintain legible contrast.
- `apple/Yuyue/Assets.xcassets/<Name>.appiconset` — fallback PNGs for iOS 17–25 (Light, Dark, and
  Tinted 1024×1024) and macOS 14–15 (`AppIcon.appiconset` 16–1024px on Apple's 824-of-1024 grid).
- `android/app/src/main/res/mipmap-anydpi-v26/ic_launcher_<key>.xml` and `drawable/ic_launcher_*`
  (`--android-only` refreshes only Android) — API 26+ adaptive icons for the six original 阅 variants,
  using XML vertical-gradient backgrounds, exact `Songti SC Bold` VectorDrawable foregrounds, and a
  shared `ic_launcher_yue_monochrome.xml` layer for Android 13+ themed icons.

`apple/project.yml` sets `ASSETCATALOG_COMPILER_APPICON_NAME: AppIconFish` and
`ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS: YES`, so `actool` compiles the primary and alternate icons and
populates `CFBundleAlternateIcons` on iOS/iPadOS automatically.

In-app icon picker thumbnails live in `apple/Yuyue/Assets.xcassets/IconPreview_<Name>.imageset`
(rendered via Xcode's `ictool` for iOS Light/Dark `@3x` and macOS Light/Dark `@2x`). On iOS,
`PhoneAppearance` switches icons through `UIApplication.shared.setAlternateIconName(_:)`. On macOS,
every picker choice renders onto an 824/1024 Dock grid and is applied to the running app, using
its light or dark preview as the effective appearance changes. A stopped app uses the bundled
blue fish icon. The About page displays the transparent `AboutBrandMark` image.

The macOS menu bar uses the fixed `menubar` template and the 30-frame `menubar-playing` strip.
The Apple About and update views render `AboutBrandMark`. Android uses the blue fish adaptive
launcher layers (`mipmap-*/ic_launcher_foreground.png` over `@color/icon_paper` `#F7EFE6`, plus
`ic_launcher_monochrome.png` for themed icons and update notifications), `drawable-nodpi/about_brand_mark.png`
for its About and update views, and seven `<activity-alias>` launcher entries targeting `.AppActivity`
(keeping `.MainActivity` enabled by default for blue fish so existing launcher shortcuts survive upgrades)
so `外观 › 应用图标` (`AppIcon.kt` / `AppIconCard.kt`) switches among all seven icons via
`PackageManager.setComponentEnabledSetting`. The Windows title bar button uses `Assets/TitlebarLogo.png`, the
About bookplate uses `Assets/AboutBrandMark.png`, and the Windows app icon picker uses
`Assets/AppIcon.ico` for 蓝鱼 and `Assets/AppIcons/default-*.ico` for 宣纸.

If the Dock or Finder still shows an old icon after a rebuild, that's the system's icon cache:
`lsregister -f` the app, or move it once.
