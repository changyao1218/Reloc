import SwiftUI

/// 右側「工具」按鈕打開的面板：手繪路線、匯入 GPX、冷卻計時器，以及座標相關的小工具。
/// 每個選項都是先關掉面板，再由地圖頁接著做（開手繪、開檔案選擇器、開冷卻面板）。
struct ToolsSheet: View {
    @ObservedObject var viewModel: RelocViewModel
    @ObservedObject private var cooldown = CooldownTimer.shared
    @Environment(\.dismiss) private var dismiss

    let onFreehand: () -> Void
    let onImportGPX: () -> Void
    let onCooldown: () -> Void
    let onManualCoordinate: () -> Void
    let onExportPinGPX: () -> Void

    /// 前往移動中（或捷徑開的軌跡進行中）不能開手繪。
    private var canStartFreehand: Bool {
        !viewModel.isRouteSessionActive
            && !(viewModel.isGoToSessionActive && viewModel.goToPhase != .idle)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    toolRow(
                        title: "手繪路線",
                        subtitle: canStartFreehand
                            ? "在地圖上畫路線，存成收藏後在多點前往叫出來跑"
                            : "前往移動中不能畫，先暫停並中止",
                        systemImage: "scribble.variable",
                        color: Color(red: 0.48, green: 0.36, blue: 0.95),
                        disabled: !canStartFreehand,
                        action: onFreehand
                    )
                    toolRow(
                        title: L10n.tr("gpx.action.import"),
                        subtitle: "路線會存成收藏，在多點前往叫出來跑；單一個點就直接選那個點",
                        systemImage: "square.and.arrow.down",
                        color: RelocTheme.accent,
                        action: onImportGPX
                    )
                } header: {
                    Text("路線")
                }

                Section {
                    toolRow(
                        title: "冷卻計時器",
                        subtitle: cooldownSubtitle,
                        systemImage: "timer",
                        color: RelocTheme.amber,
                        action: onCooldown
                    )
                } header: {
                    Text("計時")
                }

                Section {
                    toolRow(
                        title: L10n.tr("map.menu.manual_input"),
                        subtitle: "輸入經緯度直接選點",
                        systemImage: "number",
                        color: RelocTheme.emerald,
                        action: onManualCoordinate
                    )
                    toolRow(
                        title: "匯出目前位置 GPX",
                        subtitle: "把現在的點存成 GPX 檔分享出去",
                        systemImage: "square.and.arrow.up",
                        color: .gray,
                        action: onExportPinGPX
                    )
                } header: {
                    Text(L10n.tr("map.menu.coordinates"))
                } footer: {
                    Text("地圖來源和地圖樣式在「設定」裡調整。")
                }
            }
            .navigationTitle("工具")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("common.close")) { dismiss() }
                }
            }
        }
    }

    private var cooldownSubtitle: String {
        guard let rec = cooldown.lastAction else {
            return "記下動作時間，算出移動到下一個點要等多久"
        }
        let time = rec.date.formatted(date: .omitted, time: .shortened)
        return "上次動作 \(time)"
    }

    private func toolRow(
        title: String,
        subtitle: String,
        systemImage: String,
        color: Color,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            RelocTheme.hapticLight()
            action()
            dismiss()
        } label: {
            HStack(spacing: 11) {
                SettingsIconBadge(systemName: systemImage, color: color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1.0)
    }
}
