import AppKit
import HeadlessHubCore
import SwiftUI

extension SkinRGB {
    var swiftUIColor: Color {
        Color(red: r, green: g, blue: b)
    }
}

@MainActor
func skinHexString(from color: Color) -> String? {
    guard let srgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
    var r: CGFloat = 0
    var g: CGFloat = 0
    var b: CGFloat = 0
    var a: CGFloat = 0
    srgb.getRed(&r, green: &g, blue: &b, alpha: &a)
    return SkinHexColor.formatHex(SkinRGB(r: Double(r), g: Double(g), b: Double(b)))
}

@MainActor
struct ResolvedAppTheme {
    let skin: AppSkin
    let appearanceMode: AppAppearanceMode
    let isDark: Bool
    let isColorful: Bool
    let accentColor: Color
    let secondaryColor: Color
    let accentGradient: LinearGradient
    let sidebarGradient: LinearGradient
    let titlebarGradient: LinearGradient
    let sidebarSelectionFill: Color
    let sidebarSelectionBorder: Color
    let sidebarHoverFill: Color
    let searchFieldFill: Color
    let searchFieldBorder: Color
    let cardBorder: Color
    let preferredColorScheme: ColorScheme?
    let canvasTintOpacity: Double

    init(settings: AppSettings, systemColorScheme: ColorScheme) {
        self.skin = settings.skin
        self.appearanceMode = settings.appearanceMode
        let resolvedDark: Bool
        switch settings.appearanceMode {
        case .system: resolvedDark = (systemColorScheme == .dark)
        case .light: resolvedDark = false
        case .dark: resolvedDark = true
        }
        self.isDark = resolvedDark
        self.isColorful = (settings.skin != .system)

        switch settings.appearanceMode {
        case .system: self.preferredColorScheme = nil
        case .light: self.preferredColorScheme = .light
        case .dark: self.preferredColorScheme = .dark
        }

        let primary = settings.skin == .system
            ? Color.accentColor
            : settings.skin.accentRGB(customHex: settings.customSkinHex).swiftUIColor
        let secondary = settings.skin.secondaryRGB(customHex: settings.customSkinHex).swiftUIColor
        self.accentColor = primary
        self.secondaryColor = secondary
        self.accentGradient = LinearGradient(
            colors: [primary, secondary],
            startPoint: .leading,
            endPoint: .trailing
        )

        let sidebarOpacity = settings.skin.sidebarTintOpacity(isDark: resolvedDark)
        self.sidebarGradient = LinearGradient(
            colors: [
                primary.opacity(sidebarOpacity),
                secondary.opacity(sidebarOpacity * 0.65),
                primary.opacity(sidebarOpacity * 0.25)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        self.titlebarGradient = LinearGradient(
            colors: [
                primary.opacity(sidebarOpacity),
                secondary.opacity(sidebarOpacity * 0.85)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )

        self.sidebarSelectionFill = primary.opacity(isColorful ? (resolvedDark ? 0.28 : 0.17) : (resolvedDark ? 0.26 : 0.16))
        self.sidebarSelectionBorder = primary.opacity(isColorful ? (resolvedDark ? 0.55 : 0.38) : (resolvedDark ? 0.42 : 0.28))
        self.sidebarHoverFill = primary.opacity(resolvedDark ? 0.12 : 0.08)

        if isColorful {
            self.searchFieldFill = primary.opacity(resolvedDark ? 0.14 : 0.09)
            self.searchFieldBorder = primary.opacity(resolvedDark ? 0.30 : 0.22)
            self.cardBorder = primary.opacity(resolvedDark ? 0.28 : 0.18)
        } else {
            self.searchFieldFill = Color.primary.opacity(resolvedDark ? 0.08 : 0.06)
            self.searchFieldBorder = Color.primary.opacity(0.08)
            self.cardBorder = Color.primary.opacity(0.08)
        }

        self.canvasTintOpacity = settings.skin.canvasTintOpacity(isDark: resolvedDark)
    }
}

@MainActor
struct SidebarThemedBackground: View {
    let theme: ResolvedAppTheme

    var body: some View {
        ZStack {
            SidebarVisualEffectBackground()
            if theme.isColorful {
                theme.sidebarGradient
                    .allowsHitTesting(false)
            }
        }
    }
}

@MainActor
struct TitlebarThemedBackground: View {
    let theme: ResolvedAppTheme

    var body: some View {
        ZStack {
            SidebarVisualEffectBackground()
            if theme.isColorful {
                theme.titlebarGradient
                    .allowsHitTesting(false)
            }
        }
    }
}

@MainActor
struct ThemedWorkspaceBackground: View {
    let theme: ResolvedAppTheme

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            if theme.isColorful {
                LinearGradient(
                    colors: [
                        theme.accentColor.opacity(theme.canvasTintOpacity),
                        theme.secondaryColor.opacity(theme.canvasTintOpacity * 0.65),
                        Color.clear
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .allowsHitTesting(false)

                RadialGradient(
                    colors: [
                        theme.accentColor.opacity(theme.canvasTintOpacity * 0.65),
                        Color.clear
                    ],
                    center: .topTrailing,
                    startRadius: 20,
                    endRadius: 520
                )
                .allowsHitTesting(false)
            }
        }
    }
}

@MainActor
struct ThemePickerPopoverView: View {
    @Bindable var viewModel: AppViewModel

    var body: some View {
        ThemePickerContentView(viewModel: viewModel)
            .padding(16)
            .frame(width: 348)
    }
}

@MainActor
struct ThemePickerContentView: View {
    @Bindable var viewModel: AppViewModel
    @Environment(\.colorScheme) private var colorScheme

    private var theme: ResolvedAppTheme {
        ResolvedAppTheme(settings: viewModel.settings, systemColorScheme: colorScheme)
    }

    private var customColorBinding: Binding<Color> {
        Binding(
            get: {
                (SkinHexColor.parseHex(viewModel.settings.customSkinHex)
                    ?? AppSkin.custom.accentRGB()).swiftUIColor
            },
            set: { newColor in
                if let hex = skinHexString(from: newColor) {
                    viewModel.applyCustomSkinHex(hex)
                }
            }
        )
    }

    var body: some View {
        let resolved = theme
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("外观与多彩皮肤", systemImage: "paintpalette.fill")
                    .font(.headline)
                Spacer()
                Text(viewModel.settings.skin.displayName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(resolved.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(resolved.accentColor.opacity(0.14), in: Capsule())
            }

            Picker(
                "外观模式",
                selection: Binding(
                    get: { viewModel.settings.appearanceMode },
                    set: { viewModel.applyAppearanceMode($0) }
                )
            ) {
                ForEach(AppAppearanceMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
                spacing: 10
            ) {
                ForEach(AppSkin.allCases) { skin in
                    SkinPreviewCard(
                        skin: skin,
                        customHex: viewModel.settings.customSkinHex,
                        isSelected: viewModel.settings.skin == skin,
                        isDark: resolved.isDark
                    ) {
                        viewModel.applySkin(skin)
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("自定义主题色")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(viewModel.settings.customSkinHex)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    ForEach(SkinHexColor.presetCustomHexes, id: \.self) { hex in
                        let swatchColor = (SkinHexColor.parseHex(hex) ?? AppSkin.custom.accentRGB()).swiftUIColor
                        let isSelectedSwatch = viewModel.settings.skin == .custom
                            && viewModel.settings.customSkinHex == hex
                        Button {
                            viewModel.applyCustomSkinHex(hex)
                        } label: {
                            Circle()
                                .fill(swatchColor)
                                .frame(width: 22, height: 22)
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.white.opacity(0.85), lineWidth: isSelectedSwatch ? 2 : 0)
                                )
                                .overlay(
                                    Circle()
                                        .strokeBorder(swatchColor, lineWidth: isSelectedSwatch ? 1 : 0)
                                        .padding(-2)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("切换自定义主题色 \(hex)")
                    }

                    Spacer()

                    ColorPicker("取色器", selection: customColorBinding, supportsOpacity: false)
                        .labelsHidden()
                        .help("从系统调色板任意选择自定义主题色")
                }
            }

            Text("皮肤自动保存，切换不会影响运行中的浏览器与登录态。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

@MainActor
struct SkinPreviewCard: View {
    let skin: AppSkin
    let customHex: String
    let isSelected: Bool
    let isDark: Bool
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        let primary = skin.accentRGB(customHex: customHex).swiftUIColor
        let secondary = skin.secondaryRGB(customHex: customHex).swiftUIColor
        let previewBase = isDark ? Color(white: 0.16) : Color(white: 0.96)
        let previewSidebarNeutral = isDark ? Color(white: 0.21) : Color(white: 0.90)

        Button(action: action) {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    HStack(spacing: 0) {
                        ZStack(alignment: .top) {
                            previewSidebarNeutral
                            if skin != .system {
                                LinearGradient(
                                    colors: [primary.opacity(0.75), secondary.opacity(0.50)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            }
                            VStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(primary)
                                    .frame(height: 5)
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(Color.primary.opacity(0.18))
                                    .frame(height: 4)
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(Color.primary.opacity(0.12))
                                    .frame(height: 4)
                            }
                            .padding(.horizontal, 4)
                            .padding(.top, 7)
                        }
                        .frame(width: 28)

                        ZStack(alignment: .topLeading) {
                            previewBase
                            if skin != .system {
                                LinearGradient(
                                    colors: [primary.opacity(0.18), secondary.opacity(0.10)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                LinearGradient(
                                    colors: skin == .system ? [Color.accentColor.opacity(0.55), Color.accentColor.opacity(0.25)] : [primary, secondary],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                .frame(height: 3)
                                .clipShape(Capsule())

                                RoundedRectangle(cornerRadius: 3)
                                    .fill(isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
                                    .frame(height: 22)
                                    .overlay(alignment: .leading) {
                                        Circle()
                                            .fill(primary)
                                            .frame(width: 6, height: 6)
                                            .padding(.leading, 5)
                                    }
                            }
                            .padding(6)
                        }
                    }
                    .frame(height: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                isSelected ? primary : Color.primary.opacity(hovering ? 0.25 : 0.12),
                                lineWidth: isSelected ? 2 : 1
                            )
                    )

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(primary)
                            .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).padding(1))
                            .offset(x: 3, y: -3)
                    }
                }

                VStack(spacing: 1) {
                    Text(skin.displayName)
                        .font(.caption.weight(isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? primary : Color.primary)
                        .lineLimit(1)
                    Text(skin.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(hovering && !isSelected ? Color.primary.opacity(0.04) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
