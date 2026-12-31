import SwiftUI
import UIKit

/// Home: the device on a stage, one search field, two shortcuts and recent
/// places. Focusing the field turns the page into search in place.
struct HomeScreen: View {
    @ObservedObject var model: AppModel
    let present: (MotoSheet) -> Void

    @FocusState private var searchFocused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var showRebootConfirmation = false

    /// hero 顶部展示哪一台建模：false = 3D 方屏，true = 3D 凡尔赛 C5 X 车模。
    @AppStorage("squaredisplay.HomeStageCar") private var showsCarStage = false
    /// 方屏外壳配色（白壳 / 黑壳），只在 hero 是方屏时生效。存原始值，
    /// 「我的方屏」详情页和设备模拟页读同一个键。
    @AppStorage(MosaicoShellColor.defaultsKey) private var shellRaw = MosaicoShellColor.black.rawValue

    private var shellColorBinding: Binding<MosaicoShellColor> {
        Binding(
            get: { MosaicoShellColor(rawValue: shellRaw) ?? .black },
            set: { shellRaw = $0.rawValue }
        )
    }

    private var isSearching: Bool { searchFocused || !model.destinationQuery.isEmpty }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                // topBar/hero stay in the hierarchy while searching: collapsing
                // them with frames keeps the SceneKit stage (LiveDeviceStage)
                // alive, so cancelling a search no longer rebuilds the 3D view
                // and stutters on the way back to the home page.
                topBar
                    .frame(height: isSearching ? 0 : nil, alignment: .top)
                    .clipped()
                    .opacity(isSearching ? 0 : 1)
                    .allowsHitTesting(!isSearching)
                hero
                    .frame(height: isSearching ? 0 : nil, alignment: .top)
                    .clipped()
                    .opacity(isSearching ? 0 : 1)
                    .allowsHitTesting(!isSearching)
                searchRow
                    .padding(.top, isSearching ? 10 : 22)
                    .onChange(of: model.searchFocusRequest) { _ in
                        // 174：onChange 在 SwiftUI 更新事务里同步执行，这里直接写
                        // 状态会让整棵视图树在同一次事务里自我失效重算。越狱机上
                        // 实测会陷入 AttributeGraph 无限递归、主线程 100%。
                        // 所有状态写入一律推迟到下一个 runloop。
                        DispatchQueue.main.async { searchFocused = true }
                    }
                if isSearching {
                    searchContent
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else {
                    homeContent
                        .transition(.opacity)
                }
            }
            .padding(.bottom, 36)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollIndicators(.hidden)
        .background(backdrop)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { searchFocused = false }
            }
        }
        // 174：body 里不再读文件系统（原来 DiagFlags.isOff 每次重算都 stat 一次）。
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.4),
                   value: isSearching)
        .onAppear { MainWatchdog.mark("page home") }
        .alert("重启方屏？", isPresented: $showRebootConfirmation) {
            if model.canRebootDisplay {
                Button("取消", role: .cancel) {}
                Button("重启", role: .destructive) { model.rebootDisplay() }
            } else {
                Button("好", role: .cancel) {}
            }
        } message: {
            Text(model.canRebootDisplay
                ? "方屏会短暂黑屏，随后自动重新连接。"
                : "方屏未连接或固件不支持重启。")
        }
        .onChange(of: model.selectedPlace) { place in
            guard place != nil else { return }
            DispatchQueue.main.async { searchFocused = false }
        }
        .onChange(of: model.isNavigationActive) { active in
            guard active else { return }
            DispatchQueue.main.async { searchFocused = false }
        }
    }

    // MARK: - Stage

    private var backdrop: some View {
        ZStack {
            Moto.canvas
            RadialGradient(
                colors: [colorScheme == .dark ? Color.white.opacity(0.085) : Color.white.opacity(0.95), .clear],
                center: UnitPoint(x: 0.5, y: 0.24),
                startRadius: 0,
                endRadius: 380
            )
            .opacity(isSearching ? 0 : 1)
        }
        .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack {
            MotoLockup(height: 21)
            Spacer()
            MotoGlassIconButton(systemImage: "power", accessibilityLabel: "重启方屏") {
                searchFocused = false
                showRebootConfirmation = true
            }
            .accessibilityIdentifier("reboot-display-button")
        }
        .padding(.horizontal, Moto.gutter)
        .padding(.top, 4)
    }

    private var hero: some View {
        VStack(spacing: 4) {
            heroStage
                .frame(height: heroHeight)
            // 胶囊和切换开关作为一整组水平居中，中间固定留 14pt：靠两边贴边会让
            // 两个控件像各管各的。建模区不压浮层、hero 高度与搜索态收起逻辑照旧。
            HStack(spacing: 14) {
                Spacer(minLength: 0)
                deviceStatusPill
                HomeStageSwitch(showsCar: $showsCarStage, shellColor: shellColorBinding)
                Spacer(minLength: 0)
            }
        }
    }

    /// 首页顶部这台建模二选一：方屏 3D / 凡尔赛 C5 X 车模 3D。切换只影响 hero，
    /// 方屏的连接、投屏和画面逻辑一律照旧。
    @ViewBuilder
    private var heroStage: some View {
        if showsCarStage {
            CarStage()
        } else {
            LiveDeviceStage(model: model, use3D: true)
        }
    }

    // `containerRelativeFrame` is iOS 17 only; the sideload build targets the
    // iOS 16 SDK, so the stage is sized from the screen instead.
    private var heroHeight: CGFloat {
        let length = UIScreen.main.bounds.height
        return dynamicTypeSize.isAccessibilitySize
            ? min(length * 0.25, 185)
            : min(max(length * 0.36, 200), 350)
    }

    private var homeDeviceStatus: String {
        switch model.device.connection {
        case .idle: return "方屏未连接"
        case .connected where model.deviceReady: return "方屏已连接"
        default: return model.deviceStatusText
        }
    }

    private var deviceStatusPill: some View {
        Button {
            searchFocused = false
            present(.device)
        } label: {
            HStack(spacing: 9) {
                StatusLamp(color: model.deviceStatusColor, isLive: model.deviceIsBusy)
                Text(homeDeviceStatus)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Moto.ink)
                    .multilineTextAlignment(.leading)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Moto.inkSecondary)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(MotoPressableStyle())
        .motoGlass(in: Capsule(), interactive: true)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("我的方屏")
        .accessibilityValue(model.deviceStatusText)
        .accessibilityHint("查看连接和方屏设置")
        .accessibilityIdentifier("device-details-button")
    }

    // MARK: - Search field

    private var searchRow: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Moto.inkSecondary)
                    .accessibilityHidden(true)
                TextField(
                    "",
                    text: $model.destinationQuery,
                    prompt: Text("要去哪里？").foregroundColor(Moto.inkSecondary)
                )
                .font(.title3.weight(.medium))
                .foregroundStyle(Moto.ink)
                .accessibilityIdentifier("destination-search-field")
                .accessibilityLabel("搜索目的地")
                .focused($searchFocused)
                .submitLabel(.search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit {
                    model.submitDestinationSearch()
                    searchFocused = false
                }
                if !model.destinationQuery.isEmpty {
                    Button {
                        model.clearDestination()
                        searchFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.body)
                            .foregroundStyle(Moto.inkTertiary)
                            .frame(minWidth: 32, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空搜索")
                }
            }
            .padding(.horizontal, 18)
            .frame(minHeight: isSearching ? 52 : 62)
            .motoCard(radius: isSearching ? 18 : 22)
            .shadow(color: .black.opacity(colorScheme == .dark || isSearching ? 0 : 0.07), radius: 20, y: 10)
            .contentShape(Rectangle())
            .onTapGesture { searchFocused = true }

            if isSearching {
                Button("取消") {
                    model.clearDestination()
                    searchFocused = false
                }
                .font(.body.weight(.medium))
                .foregroundStyle(Moto.ink)
                .transition(.move(edge: .trailing).combined(with: .opacity))
                .accessibilityIdentifier("search-cancel-button")
            }
        }
        .padding(.horizontal, Moto.gutter)
    }

    // MARK: - Home content

    private var homeContent: some View {
        HomeSettingsCards(model: model, present: present)
            .padding(.horizontal, Moto.gutter)
            .padding(.top, 20)
    }

    @ViewBuilder
    private var recentSection: some View {
        if model.recentPlaces.isEmpty {
            VStack(spacing: 6) {
                Text("还没有最近的目的地")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Moto.ink)
                Text("搜索地点或地址，选好路线就出发。")
                    .font(.footnote)
                    .foregroundStyle(Moto.inkSecondary)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                MotoSectionHeader("最近搜索") {
                    Button("清空", action: model.clearRecentPlaces)
                        .font(.subheadline)
                        .foregroundStyle(Moto.inkSecondary)
                        .accessibilityLabel("清空最近搜索")
                }
                PlaceList(
                    places: model.recentPlaces,
                    symbol: "clock.arrow.circlepath",
                    identifierPrefix: "recent-place",
                    onSelect: select
                )
            }
        }
    }

    // MARK: - Search content

    private var searchContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.destinationQuery.isEmpty {
                recentSection
            } else if model.isSearchingPlaces {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("正在搜索…").foregroundStyle(Moto.inkSecondary)
                }
                .frame(maxWidth: .infinity, minHeight: 64)
                .motoCard()
                .accessibilityElement(children: .combine)
            } else if !model.placeResults.isEmpty {
                MotoSectionHeader("搜索结果")
                PlaceList(
                    places: model.placeResults,
                    symbol: "mappin",
                    identifierPrefix: "place-result",
                    onSelect: select
                )
            } else {
                searchEmptyState
            }

            if !model.destinationQuery.isEmpty {
                searchScopeNote
            }
        }
        .padding(.horizontal, Moto.gutter)
        .padding(.top, 18)
    }

    private var searchScopeNote: some View {
            VStack(alignment: .leading, spacing: 6) {
                Label(model.searchScopeText, systemImage: "location")
                    .font(.footnote)
                    .foregroundStyle(Moto.inkSecondary)
                if model.searchLocationStatus == .permissionDenied {
                    Button("前往设置开启定位") { openSystemSettings() }
                        .font(.footnote.weight(.semibold))
                }
            }
            .padding(.horizontal, 4)
    }

    private var searchEmptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: model.placeSearchFailure == nil ? "character.cursor.ibeam" : "magnifyingglass")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(Moto.inkTertiary)
                .accessibilityHidden(true)
            Text(model.placeSearchFailure == nil ? "输入地点名称" : "暂无结果")
                .font(.headline)
                .foregroundStyle(Moto.ink)
            Text(model.placeSearchFailure ?? "至少输入两个字，例如“奥体中心”。")
                .font(.subheadline)
                .foregroundStyle(Moto.inkSecondary)
                .multilineTextAlignment(.center)
            if model.placeSearchFailure != nil {
                Button("重新搜索", action: model.submitDestinationSearch)
                    .buttonStyle(MotoSecondaryButtonStyle(compact: true))
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
        .motoCard()
    }

    private func select(_ place: PlaceSearchResult) {
        searchFocused = false
        model.selectPlace(place)
    }
}

// MARK: - Parts

/// 状态胶囊右侧的开关组：方屏 3D ↔ 凡尔赛 C5 X 车模 3D，选中方屏时再给一组
/// 外壳配色（白壳 / 黑壳，对应 ESP-Mosaico_3D 成品整机的两套官方配色）。
/// 和胶囊同一行、作为一整组水平居中，建模区本身不再压任何浮层。
private struct HomeStageSwitch: View {
    @Binding var showsCar: Bool
    @Binding var shellColor: MosaicoShellColor

    var body: some View {
        HStack(spacing: 2) {
            chip("方屏", car: false)
            chip("车模", car: true)
            // 车模那台没有配色概念，配色只在方屏态出现。
            if !showsCar {
                swatch(.white)
                swatch(.black)
            }
        }
        .padding(3)
        .motoGlass(in: Capsule(), interactive: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("首页建模切换")
    }

    private func chip(_ title: String, car: Bool) -> some View {
        Button {
            showsCar = car
        } label: {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(showsCar == car ? Moto.ink : Moto.inkSecondary)
                .padding(.horizontal, 11)
                .frame(height: 32)
                .background(showsCar == car ? Moto.surface : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(MotoPressableStyle())
        .accessibilityAddTraits(showsCar == car ? .isSelected : [])
    }

    /// 外壳配色圆点：选中的一圈描边。取色和 3D 里的 Shell 材质一致。
    private func swatch(_ color: MosaicoShellColor) -> some View {
        Button {
            shellColor = color
        } label: {
            Circle()
                .fill(color == .white
                        ? Color(red: 0.949, green: 0.941, blue: 0.925)
                        : Color(red: 0.063, green: 0.067, blue: 0.078))
                .overlay(Circle().stroke(Moto.hairline, lineWidth: 1))
                .frame(width: 20, height: 20)
                .padding(4)
                .background(
                    Circle()
                        .stroke(shellColor == color ? Moto.ink : Color.clear, lineWidth: 1.5)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(color.title)
        .accessibilityAddTraits(shellColor == color ? .isSelected : [])
    }
}

/// A card of tappable places with hairline separators.
struct PlaceList: View {
    let places: [PlaceSearchResult]
    let symbol: String
    let identifierPrefix: String
    let onSelect: (PlaceSearchResult) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(places.enumerated()), id: \.offset) { index, place in
                Button { onSelect(place) } label: { row(place) }
                    .buttonStyle(RowHighlightStyle())
                    .accessibilityIdentifier("\(identifierPrefix)-\(index)")
                if index < places.count - 1 {
                    Rectangle()
                        .fill(Moto.hairline)
                        .frame(height: 0.5)
                        .padding(.leading, 66)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Moto.cardRadius, style: .continuous))
        .motoCard()
    }

    private func row(_ place: PlaceSearchResult) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Moto.ink)
                .frame(width: 36, height: 36)
                .background(Moto.raised, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(place.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Moto.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(place.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(Moto.inkSecondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            if let distance = place.distanceText {
                Text(distance)
                    .font(.footnote.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(Moto.inkSecondary)
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
        .frame(minHeight: 60)
        .contentShape(Rectangle())
    }
}

struct RowHighlightStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Moto.raised.opacity(0.7) : Color.clear)
    }
}
