import SwiftUI

/// 冷卻倒數 + 距離計算機。
struct CooldownSheet: View {
    @ObservedObject var viewModel: RelocViewModel
    @ObservedObject private var cooldown = CooldownTimer.shared
    @Environment(\.dismiss) private var dismiss

    @State private var kmText = ""

    /// 要前往的點：有選取中的點就用它，否則用目前位置。
    private var destination: TargetLocation {
        viewModel.pendingLocation ?? viewModel.targetLocation
    }

    private var hasPendingDestination: Bool {
        viewModel.pendingLocation != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                countdownSection
                calculatorSection
            }
            .navigationTitle("冷卻時間")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    // MARK: - 倒數

    private var countdownSection: some View {
        Section {
            if let rec = cooldown.lastAction {
                LabeledContent("上次動作", value: rec.date.formatted(date: .omitted, time: .shortened))

                if let km = cooldown.distanceKm(toLatitude: destination.latitude, longitude: destination.longitude) {
                    LabeledContent(hasPendingDestination ? "到選取點距離" : "目前位置距離", value: formatKm(km))
                    LabeledContent("需要冷卻", value: formatMinutes(CooldownTable.minutes(forKm: km)))

                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let remain = cooldown.remainingSeconds(
                            toLatitude: destination.latitude,
                            longitude: destination.longitude,
                            now: context.date
                        ) ?? 0
                        HStack {
                            Image(systemName: remain > 0 ? "hourglass" : "checkmark.circle.fill")
                                .foregroundStyle(remain > 0 ? RelocTheme.amber : RelocTheme.emerald)
                            Text(remain > 0 ? "還要等" : "可以行動了")
                                .font(.headline)
                            Spacer()
                            if remain > 0 {
                                Text(CooldownTimer.format(seconds: remain))
                                    .font(.system(.title2, design: .monospaced).weight(.bold))
                                    .foregroundStyle(RelocTheme.amber)
                            }
                        }
                    }

                    if let ready = cooldown.readyDate(toLatitude: destination.latitude, longitude: destination.longitude),
                       ready > Date() {
                        LabeledContent("可行動時間", value: ready.formatted(date: .omitted, time: .shortened))
                    }
                }
            } else {
                Text("還沒有記錄動作。在目前位置完成動作後，按下面的按鈕開始計時。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Button {
                RelocTheme.hapticMedium()
                let loc = viewModel.targetLocation
                cooldown.recordAction(latitude: loc.latitude, longitude: loc.longitude)
            } label: {
                Label("我剛在目前位置完成動作", systemImage: "flag.checkered")
            }

            if cooldown.lastAction != nil {
                Button(role: .destructive) {
                    cooldown.clear()
                } label: {
                    Label("清除紀錄", systemImage: "trash")
                }
            }
        } header: {
            Text("倒數計時")
        } footer: {
            Text("在地圖上點一個新地點（還沒確認前往前），這裡就會算出從上次動作的位置過去要等多久。")
        }
    }

    // MARK: - 計算機

    private var calculatorSection: some View {
        Section("距離計算機") {
            HStack {
                TextField("輸入距離", text: $kmText)
                    .keyboardType(.decimalPad)
                Text("km").foregroundStyle(.secondary)
            }
            if let km = Double(kmText.replacingOccurrences(of: ",", with: ".")), km > 0 {
                LabeledContent("需要冷卻", value: formatMinutes(CooldownTable.minutes(forKm: km)))
            }
        }
    }

    // MARK: - 格式

    private func formatKm(_ km: Double) -> String {
        km < 10 ? String(format: "%.2f km", km) : String(format: "%.0f km", km)
    }

    private func formatMinutes(_ m: Double) -> String {
        if m <= 0 { return "不用等" }
        if m >= 60 {
            let h = Int(m) / 60
            let r = Int(m) % 60
            return r == 0 ? "\(h) 小時" : "\(h) 小時 \(r) 分"
        }
        return "\(Int(m)) 分鐘"
    }
}
