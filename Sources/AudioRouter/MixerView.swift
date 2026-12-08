import AppKit
import SwiftUI

struct MixerView: View {
    @ObservedObject var store: RouteStore
    @State private var anchors: [PatchAnchor] = []
    @State private var dragBundleID: String?
    @State private var dragPoint: CGPoint?
    @State private var deleteCables = false
    @State private var showGuide = false

    var body: some View {
        VStack(spacing: 0) {
            header
            if store.needsCapturePermission {
                permissionBanner
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
            }
            channelRack
            patchBay
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MixerPalette.background)
        .preferredColorScheme(.dark)
        .ignoresSafeArea(edges: .top)
        .onAppear(perform: revealWindow)
    }

    private func revealWindow() {
        DispatchQueue.main.async {
            guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: \.canBecomeKey) else { return }
            let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
            let width = min(960, visible.width - 40)
            let height = min(760, visible.height - 40)
            window.setContentSize(NSSize(width: width, height: height))
            window.center()
        }
    }

    private let brandSize: CGFloat = 30

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            BrandMark()
                .frame(width: brandSize, height: brandSize)
            Text("AUDIO ROUTER")
                .font(.custom(BrandFont.postScriptName, size: wordmarkSize))
                .foregroundStyle(Color(red: 0.93, green: 0.90, blue: 0.84))
                .frame(height: brandSize * 0.68, alignment: .center)
            Spacer(minLength: 0)
            HeaderButton(symbol: "questionmark", help: "How to use") {
                showGuide = true
            }
            .popover(isPresented: $showGuide, arrowEdge: .top) {
                UsageGuide()
            }
            HeaderButton(symbol: "gearshape", help: "Privacy Settings") {
                store.openPrivacySettings()
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 12)
        .padding(.top, 36)
        .padding(.bottom, 8)
        .background(WindowDragArea())
    }

    /// Capitals sit a little under the logo so the mark stays the focus.
    private var wordmarkSize: CGFloat {
        let sample = NSFont(name: BrandFont.postScriptName, size: 100)
        let ratio = (sample?.capHeight ?? 72) / 100
        return brandSize * 0.62 / ratio
    }

    private var permissionBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text("System audio recording is off, so a routed app stays silent.")
                    .font(.caption)
                Button("Open System Settings") {
                    store.openPrivacySettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            Spacer()
        }
        .padding(12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var channelRack: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 12) {
                if store.apps.isEmpty {
                    Text("Play audio in Spotify or another app. It will show up here.")
                        .font(.callout)
                        .foregroundStyle(MixerPalette.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 28)
                } else {
                    ForEach(store.apps) { app in
                        ChannelStrip(store: store, app: app)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        }
        .frame(height: store.apps.isEmpty ? 56 : 236)
    }

    private var patchBay: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 12, weight: .semibold))
                Text("PATCH BAY")
                    .font(.system(size: 12, weight: .bold))
                    .tracking(1.2)
                Text(patchSummary)
                    .font(.system(size: 12))
                    .foregroundStyle(MixerPalette.secondaryText)
                Spacer()
                Button {
                    deleteCables.toggle()
                } label: {
                    Label("Delete", systemImage: "scissors")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(deleteCables ? Color.red.opacity(0.38) : Color.white.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Turn on, then click a cable to remove it")
            }
            Text(deleteCables
                 ? "Delete tool is on. Click a cable to remove it. Right-click a cable to delete it too."
                 : "Drag a cable from an app to each speaker it should play on. Right-click a cable, or use Delete and click it, to remove it.")
                .font(.system(size: 12))
                .foregroundStyle(MixerPalette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            legend

            patchCanvas
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(MixerPalette.panel)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(MixerPalette.hairline, lineWidth: 1)
                )
        )
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var patchSummary: String {
        let cables = store.routes.values.reduce(0) { $0 + $1.deviceUIDs.count }
        let outputs = Set(store.routes.values.flatMap(\.deviceUIDs)).count
        let apps = store.apps.count
        return "\(apps) apps → \(outputs) outputs · \(cables) cables"
    }

    private var legend: some View {
        HStack(spacing: 14) {
            ForEach(outputModels) { output in
                HStack(spacing: 6) {
                    Circle()
                        .fill(output.color)
                        .frame(width: 8, height: 8)
                    Text(output.title)
                        .font(.system(size: 11))
                        .foregroundStyle(MixerPalette.secondaryText)
                        .lineLimit(1)
                }
            }
            Spacer()
        }
    }

    private var patchCanvas: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                ForEach(store.apps) { app in
                    AppNode(app: app, color: badgeColor(for: app.bundleID))
                        .gesture(dragGesture(for: app.bundleID))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 36)

            HStack(alignment: .top, spacing: 16) {
                ForEach(outputModels) { output in
                    OutputNode(
                        store: store,
                        output: output,
                        highlighted: dragTargetID == output.id
                    ) {
                        store.disconnect(deviceUID: output.id)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay(cableLayer)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .coordinateSpace(name: "patchbay")
        .onPreferenceChange(PatchAnchorKey.self) { anchors = $0 }
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private var cableLayer: some View {
        ZStack {
            ForEach(store.apps) { app in
                if let route = store.savedRoute(for: app.bundleID) {
                    ForEach(route.deviceUIDs, id: \.self) { deviceUID in
                        if let start = anchor(role: .app, id: app.bundleID),
                           let end = anchor(role: .output, id: deviceUID) {
                            CableLink(
                                start: start,
                                end: end,
                                color: deviceColor(deviceUID),
                                armed: deleteCables
                            ) {
                                store.removeConnection(bundleID: app.bundleID, deviceUID: deviceUID)
                            }
                        }
                    }
                }
            }
            if let dragBundleID,
               let start = anchor(role: .app, id: dragBundleID),
               let dragPoint {
                let color = dragTargetID.map { deviceColor($0) } ?? Color.white.opacity(0.7)
                CableShape(start: start, end: dragPoint)
                    .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [7, 6]))
            }
        }
        .allowsHitTesting(dragBundleID == nil)
    }

    private var dragTargetID: String? {
        guard let dragPoint else { return nil }
        return anchors.first { $0.role == .output && $0.frame.contains(dragPoint) }?.id
    }

    private func dragGesture(for bundleID: String) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("patchbay"))
            .onChanged { value in
                dragBundleID = bundleID
                dragPoint = value.location
            }
            .onEnded { value in
                if let outputID = anchors.first(where: { $0.role == .output && $0.frame.contains(value.location) })?.id {
                    store.addConnection(bundleID: bundleID, deviceUID: outputID)
                }
                dragBundleID = nil
                dragPoint = nil
            }
    }

    private func anchor(role: PatchRole, id: String) -> CGPoint? {
        guard let frame = anchors.first(where: { $0.role == role && $0.id == id })?.frame else { return nil }
        switch role {
        case .app:
            return CGPoint(x: frame.midX, y: frame.maxY)
        case .output:
            return CGPoint(x: frame.midX, y: frame.minY)
        }
    }

    private var outputModels: [MixerOutput] {
        var rows: [(id: String, title: String, subtitle: String, connected: Bool, missing: Bool)] = store.devices.map { device in
            (
                device.uid,
                device.name,
                device.isSystemDefault ? "System · \(device.transportLabel.isEmpty ? "Output" : device.transportLabel)" : (device.transportLabel.isEmpty ? "Output" : device.transportLabel),
                store.routes.values.contains { $0.deviceUIDs.contains(device.uid) },
                false
            )
        }
        let known = Set(store.devices.map(\.uid))
        for uid in Set(store.routes.values.flatMap(\.deviceUIDs)).sorted() where !known.contains(uid) {
            rows.append((uid, "Saved speaker", "Disconnected", true, true))
        }
        return rows.enumerated().map { index, row in
            MixerOutput(
                id: row.id,
                title: row.title,
                subtitle: row.subtitle,
                connected: row.connected,
                missing: row.missing,
                color: MixerPalette.cables[index % MixerPalette.cables.count]
            )
        }
    }

    private func deviceColor(_ uid: String) -> Color {
        outputModels.first { $0.id == uid }?.color ?? MixerPalette.cables[0]
    }

    private func badgeColor(for bundleID: String) -> Color {
        MixerPalette.badges[abs(bundleID.hashValue) % MixerPalette.badges.count]
    }
}

private struct ChannelStrip: View {
    @ObservedObject var store: RouteStore
    let app: AudioApp
    @State private var hovering = false

    var body: some View {
        let route = store.savedRoute(for: app.bundleID)
        let boosted = (route?.volume ?? 1) > 1.001
        let routed = route != nil
        VStack(spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                AppIconView(bundleID: app.bundleID, name: app.name, side: 26)
                VStack(alignment: .leading, spacing: 0) {
                    Text(app.name)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                    Text(app.isPlaying ? "Playing" : "Idle")
                        .font(.system(size: 9))
                        .foregroundStyle(MixerPalette.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            Text(percentText(route))
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(percentColor(route, boosted: boosted))
                .frame(maxWidth: .infinity, alignment: .leading)
            ChannelFader(
                value: volumeBinding,
                meter: Double(store.levels[app.bundleID] ?? 0),
                enabled: routed,
                boosted: boosted && routed && route?.muted != true
            )
            .frame(height: 96)
            Text(store.status[app.bundleID] ?? " ")
                .font(.system(size: 9))
                .foregroundStyle(MixerPalette.secondaryText)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                guard let route else { return }
                store.setMuted(bundleID: app.bundleID, muted: !route.muted)
            } label: {
                Image(systemName: route?.muted == true ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 11))
                    .frame(width: 26, height: 26)
                    .background(Color.white.opacity(route?.muted == true ? 0.16 : 0.06), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(route == nil)
            .foregroundStyle(route?.muted == true ? Color.orange : Color.white.opacity(0.85))
            HStack(spacing: 4) {
                if let route, !route.deviceUIDs.isEmpty {
                    ForEach(route.deviceUIDs, id: \.self) { uid in
                        Circle()
                            .fill(deviceColor(uid))
                            .frame(width: 6, height: 6)
                    }
                } else {
                    Circle()
                        .fill(Color.white.opacity(0.18))
                        .frame(width: 6, height: 6)
                }
            }
        }
        .padding(8)
        .frame(width: 112)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(hovering ? MixerPalette.node : MixerPalette.strip)
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(hovering ? Color.white.opacity(0.42) : MixerPalette.hairline, lineWidth: hovering ? 1.5 : 1)
                )
        )
        .scaleEffect(hovering ? 1.03 : 1)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }

    private func percentText(_ route: SavedRoute?) -> String {
        guard let route else { return "—" }
        return "\(Int((route.volume * 100).rounded())) %"
    }

    private func percentColor(_ route: SavedRoute?, boosted: Bool) -> Color {
        guard let route else { return MixerPalette.secondaryText }
        if route.muted { return MixerPalette.secondaryText }
        return boosted ? MixerPalette.boost : .white
    }

    private func deviceColor(_ uid: String) -> Color {
        let ids = store.devices.map(\.uid)
        let index = ids.firstIndex(of: uid) ?? 0
        return MixerPalette.cables[index % MixerPalette.cables.count]
    }

    private var volumeBinding: Binding<Double> {
        Binding(
            get: { store.savedRoute(for: app.bundleID)?.volume ?? 1 },
            set: { store.setVolume(bundleID: app.bundleID, volume: $0) }
        )
    }
}

private struct ChannelFader: View {
    @Binding var value: Double
    var meter: Double
    var enabled: Bool
    var boosted: Bool

    private var maximum: Double { SavedRoute.maximumVolume }

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height
            let thumbY = thumbCenter(in: height)
            let unityY = height * (1 - (1 / maximum))
            ZStack {
                tickColumn(height: height)
                    .position(x: 16, y: height / 2)
                Capsule()
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 5, height: height - 8)
                    .position(x: geo.size.width / 2, y: height / 2)
                if boosted {
                    Capsule()
                        .fill(MixerPalette.boost)
                        .frame(width: 5, height: max(0, unityY - thumbY))
                        .position(x: geo.size.width / 2, y: thumbY + max(0, unityY - thumbY) / 2)
                }
                meterColumn(height: height)
                    .position(x: geo.size.width / 2 + 18, y: height / 2)
                Path { path in
                    path.move(to: CGPoint(x: 4, y: unityY))
                    path.addLine(to: CGPoint(x: geo.size.width - 4, y: unityY))
                }
                .stroke(Color.white.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                Text("100")
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .position(x: 18, y: max(8, unityY - 8))
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(white: 0.2))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(boosted ? MixerPalette.boost : Color.white.opacity(0.18), lineWidth: 1)
                    )
                    .overlay(
                        Capsule()
                            .fill(boosted ? MixerPalette.boost : Color.white.opacity(0.8))
                            .frame(width: 16, height: 2)
                    )
                    .frame(width: 28, height: 16)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .position(x: geo.size.width / 2, y: thumbY)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard enabled else { return }
                        let y = min(max(gesture.location.y, 0), height)
                        value = min(max((1 - y / height) * maximum, 0), maximum)
                    }
            )
            .opacity(enabled ? 1 : 0.38)
        }
    }

    private func thumbCenter(in height: CGFloat) -> CGFloat {
        let y = height * (1 - value / maximum)
        return min(max(y, 11), height - 11)
    }

    private func tickColumn(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(0..<11, id: \.self) { index in
                Rectangle()
                    .fill(Color.white.opacity(index == 3 ? 0.01 : 0.16))
                    .frame(width: index.isMultiple(of: 2) ? 12 : 7, height: 1)
                if index < 10 { Spacer(minLength: 0) }
            }
        }
        .frame(width: 14, height: height)
    }

    private func meterColumn(height: CGFloat) -> some View {
        let bars = 10
        let lit = Int((min(max(meter, 0), 1) * Double(bars)).rounded(.up))
        return VStack(spacing: 3) {
            ForEach(0..<bars, id: \.self) { index in
                let on = bars - index <= lit
                Capsule()
                    .fill(on ? MixerPalette.meter : Color.white.opacity(0.08))
                    .frame(width: 4, height: max(3, (height - CGFloat(bars - 1) * 3) / CGFloat(bars)))
            }
        }
    }
}

private struct AppNode: View {
    let app: AudioApp
    let color: Color
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 6) {
            AppIconView(bundleID: app.bundleID, name: app.name, side: 36)
            Text(app.name)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .frame(width: 88)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(hovering ? Color.white.opacity(0.08) : MixerPalette.node)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(hovering ? color.opacity(0.9) : MixerPalette.hairline, lineWidth: hovering ? 1.5 : 1)
                )
        )
        .scaleEffect(hovering ? 1.04 : 1)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .anchor(.app, id: app.bundleID)
    }
}

private struct AppIconView: View {
    let bundleID: String
    let name: String
    var side: CGFloat = 28

    var body: some View {
        Group {
            if let image = AppIconCache.image(for: bundleID) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: side * 0.22, style: .continuous))
            } else {
                LetterBadge(
                    letter: String(name.prefix(1)),
                    color: MixerPalette.color(for: bundleID, palette: MixerPalette.badges)
                )
            }
        }
    }
}

private enum AppIconCache {
    private static var images: [String: NSImage] = [:]

    static func image(for bundleID: String) -> NSImage? {
        if let cached = images[bundleID] { return cached }
        let icon = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.icon
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map {
                NSWorkspace.shared.icon(forFile: $0.path)
            }
        if let icon {
            images[bundleID] = icon
        }
        return icon
    }
}

private struct OutputNode: View {
    @ObservedObject var store: RouteStore
    let output: MixerOutput
    var highlighted: Bool
    var disconnect: () -> Void
    @State private var showEQ = false

    var body: some View {
        let eqActive = store.equalizer(for: output.id).isActive
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: output.missing ? "speaker.slash" : "speaker.wave.2.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(output.color)
                Text(output.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 0)
                if output.connected {
                    Button(action: disconnect) {
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .bold))
                            .frame(width: 14, height: 14)
                            .background(Color.white.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Disconnect every app from this speaker")
                }
            }
            Text(output.subtitle)
                .font(.system(size: 9))
                .foregroundStyle(MixerPalette.secondaryText)
                .lineLimit(1)
            HStack(spacing: 6) {
                Slider(
                    value: Binding(
                        get: { store.outputVolume(for: output.id) },
                        set: { store.setOutputVolume(deviceUID: output.id, volume: $0) }
                    ),
                    in: 0...1
                )
                .controlSize(.mini)
                Text("\(Int((store.outputVolume(for: output.id) * 100).rounded()))%")
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .foregroundStyle(MixerPalette.secondaryText)
                    .frame(width: 32, alignment: .trailing)
            }
            Button {
                showEQ = true
            } label: {
                Text("EQ")
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(eqActive ? output.color.opacity(0.35) : Color.white.opacity(0.08), in: Capsule())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showEQ, arrowEdge: .top) {
                OutputEQEditor(store: store, deviceUID: output.id, title: output.title, color: output.color)
            }
        }
        .padding(8)
        .frame(width: 188, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(MixerPalette.node)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(highlighted ? output.color : (output.connected ? output.color.opacity(0.7) : MixerPalette.hairline), lineWidth: highlighted ? 2 : 1)
                )
        )
        .anchor(.output, id: output.id)
    }
}

private struct OutputEQEditor: View {
    @ObservedObject var store: RouteStore
    let deviceUID: String
    let title: String
    let color: Color

    var body: some View {
        let eq = store.equalizer(for: deviceUID)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Toggle("On", isOn: enabledBinding)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                Button("Reset") {
                    store.resetEqualizer(deviceUID: deviceUID)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(MixerPalette.secondaryText)
            }
            HStack(spacing: 8) {
                Text("PRESET")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(MixerPalette.secondaryText)
                Picker("Preset", selection: presetBinding) {
                    if EQPreset.matching(eq.bands) == nil {
                        Text("Custom").tag("custom")
                    }
                    ForEach(EQPreset.allCases) { preset in
                        Text(preset.name).tag(preset.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(GraphicEQ.frequencies.indices, id: \.self) { index in
                    VStack(spacing: 4) {
                        Text(decibelText(eq.bands[index]))
                            .font(.system(size: 8, weight: .medium, design: .rounded))
                            .foregroundStyle(abs(eq.bands[index]) > 0.05 ? color : MixerPalette.secondaryText)
                        EQBandFader(value: bandBinding(index), tint: color)
                            .frame(width: 22, height: 110)
                        Text(GraphicEQ.labels[index])
                            .font(.system(size: 8, weight: .medium))
                            .foregroundStyle(MixerPalette.secondaryText)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 420)
        .background(MixerPalette.panel)
        .preferredColorScheme(.dark)
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { store.equalizer(for: deviceUID).enabled },
            set: { store.setEqualizerEnabled(deviceUID: deviceUID, enabled: $0) }
        )
    }

    private var presetBinding: Binding<String> {
        Binding(
            get: { EQPreset.matching(store.equalizer(for: deviceUID).bands)?.rawValue ?? "custom" },
            set: { value in
                guard let preset = EQPreset(rawValue: value) else { return }
                store.applyEqualizerPreset(deviceUID: deviceUID, bands: preset.bands)
            }
        )
    }

    private func bandBinding(_ index: Int) -> Binding<Double> {
        Binding(
            get: { store.equalizer(for: deviceUID).bands[index] },
            set: { store.setEqualizerBand(deviceUID: deviceUID, index: index, decibels: $0) }
        )
    }

    private func decibelText(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        if rounded > 0 { return "+\(rounded)" }
        return "\(rounded)"
    }
}

private enum EQPreset: String, CaseIterable, Identifiable {
    case flat
    case bassBoost
    case bassReducer
    case trebleBoost
    case vocal
    case rock
    case pop
    case jazz
    case classical
    case electronic
    case hipHop
    case acoustic
    case podcast
    case loudness
    case dance

    var id: String { rawValue }

    var name: String {
        switch self {
        case .flat: return "Flat"
        case .bassBoost: return "Bass Boost"
        case .bassReducer: return "Bass Reducer"
        case .trebleBoost: return "Treble Boost"
        case .vocal: return "Vocal"
        case .rock: return "Rock"
        case .pop: return "Pop"
        case .jazz: return "Jazz"
        case .classical: return "Classical"
        case .electronic: return "Electronic"
        case .hipHop: return "Hip-Hop"
        case .acoustic: return "Acoustic"
        case .podcast: return "Podcast"
        case .loudness: return "Loudness"
        case .dance: return "Dance"
        }
    }

    /// Gains for 32 Hz through 16 kHz, within the ±12 dB faders.
    var bands: [Double] {
        switch self {
        case .flat: return Array(repeating: 0, count: 10)
        case .bassBoost: return [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]
        case .bassReducer: return [-6, -4, -2, 0, 0, 0, 0, 0, 0, 0]
        case .trebleBoost: return [0, 0, 0, 0, 0, 1, 2, 4, 5, 6]
        case .vocal: return [-2, -1, 0, 1, 3, 4, 3, 1, 0, -1]
        case .rock: return [4, 3, 1, 0, -1, -1, 1, 3, 4, 4]
        case .pop: return [-1, 1, 3, 4, 2, 0, -1, 1, 3, 3]
        case .jazz: return [3, 2, 1, 2, -1, -1, 0, 1, 2, 3]
        case .classical: return [3, 2, 1, 0, 0, 0, -1, 1, 2, 3]
        case .electronic: return [5, 4, 1, 0, -2, -1, 1, 3, 4, 5]
        case .hipHop: return [6, 5, 2, 1, -1, -1, 1, 2, 3, 3]
        case .acoustic: return [2, 1, 0, 1, 2, 2, 1, 2, 2, 1]
        case .podcast: return [-3, -2, 0, 2, 4, 4, 3, 1, 0, -2]
        case .loudness: return [4, 3, 1, 0, -1, 0, 1, 2, 4, 4]
        case .dance: return [5, 4, 2, 0, -1, -1, 0, 2, 4, 5]
        }
    }

    static func matching(_ bands: [Double]) -> EQPreset? {
        allCases.first { preset in
            zip(preset.bands, bands).allSatisfy { abs($0 - $1) < 0.2 }
        }
    }
}

private struct EQBandFader: View {
    @Binding var value: Double
    var tint: Color

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height
            let fraction = (value + 12) / 24
            let thumbY = height * (1 - fraction)
            let centerY = height / 2
            ZStack {
                Capsule()
                    .fill(Color.white.opacity(0.1))
                    .frame(width: 4, height: height)
                Capsule()
                    .fill(tint)
                    .frame(width: 4, height: abs(centerY - thumbY))
                    .position(x: geo.size.width / 2, y: (centerY + thumbY) / 2)
                Circle()
                    .fill(Color(white: 0.92))
                    .frame(width: 12, height: 12)
                    .position(x: geo.size.width / 2, y: min(max(thumbY, 6), height - 6))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let y = min(max(gesture.location.y, 0), height)
                        value = min(max((1 - y / height) * 24 - 12, -12), 12)
                    }
            )
        }
    }
}

private struct LetterBadge: View {
    let letter: String
    let color: Color

    var body: some View {
        Text(letter.uppercased())
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

private struct CableLink: View {
    var start: CGPoint
    var end: CGPoint
    var color: Color
    var armed: Bool
    var remove: () -> Void

    var body: some View {
        ZStack {
            CableShape(start: start, end: end)
                .stroke(color.opacity(armed ? 1 : 0.95), style: StrokeStyle(lineWidth: armed ? 5 : 3.5, lineCap: .round))
                .allowsHitTesting(false)
            CableHitShape(start: start, end: end)
                .fill(Color.white.opacity(0.001))
                .contextMenu {
                    Button("Delete Cable", role: .destructive, action: remove)
                }
                .onTapGesture {
                    if armed { remove() }
                }
        }
    }
}

private struct CableHitShape: Shape {
    var start: CGPoint
    var end: CGPoint

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let drop = max(36, (end.y - start.y) * 0.45)
        let steps = 28
        for step in 0...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let point = Self.point(t, start: start, end: end, drop: drop)
            path.addEllipse(in: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
        }
        return path
    }

    private static func point(_ t: CGFloat, start: CGPoint, end: CGPoint, drop: CGFloat) -> CGPoint {
        let one = 1 - t
        let control1 = CGPoint(x: start.x, y: start.y + drop)
        let control2 = CGPoint(x: end.x, y: end.y - drop)
        let x = one * one * one * start.x
            + 3 * one * one * t * control1.x
            + 3 * one * t * t * control2.x
            + t * t * t * end.x
        let y = one * one * one * start.y
            + 3 * one * one * t * control1.y
            + 3 * one * t * t * control2.y
            + t * t * t * end.y
        return CGPoint(x: x, y: y)
    }
}

private struct CableShape: Shape {
    var start: CGPoint
    var end: CGPoint

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: start)
        let drop = max(36, (end.y - start.y) * 0.45)
        path.addCurve(
            to: end,
            control1: CGPoint(x: start.x, y: start.y + drop),
            control2: CGPoint(x: end.x, y: end.y - drop)
        )
        return path
    }
}

private struct UsageGuide: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("WHAT IT'S FOR")
                .font(.system(size: 11, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(MixerPalette.secondaryText)
            Text("Audio Router plays one app on a speaker you choose, such as a Bluetooth speaker, while every other app stays on the Mac’s normal output.")
                .font(.system(size: 13))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)

            Text("HOW TO USE")
                .font(.system(size: 11, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(MixerPalette.secondaryText)
            VStack(alignment: .leading, spacing: 8) {
                guideLine("1", "Leave the Mac’s sound output on the speaker you want for other apps.")
                guideLine("2", "Play Spotify, Safari, YouTube, or any other app. It appears with its icon.")
                guideLine("3", "Drag a cable from that app to each speaker it should play on.")
                guideLine("4", "The fader sets the app volume. The slider under a speaker sets that speaker. EQ shapes that speaker.")
                guideLine("5", "Remove a cable with Delete, or right-click the cable and choose Delete Cable.")
            }

            Divider().overlay(MixerPalette.hairline)
            Text("DEVELOP BY SENA")
                .font(.custom(BrandFont.postScriptName, size: 16))
                .foregroundStyle(Color(red: 0.93, green: 0.90, blue: 0.84))
        }
        .padding(16)
        .frame(width: 340)
        .background(MixerPalette.panel)
    }

    private func guideLine(_ number: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(number)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(MixerPalette.boost)
                .frame(width: 14, alignment: .leading)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct HeaderButton: View {
    let symbol: String
    let help: String
    var tint: Color = Color.white.opacity(0.08)
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .frame(width: 28, height: 28)
                .background(tint, in: Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        DragWindowView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class DragWindowView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
}

private struct MixerOutput: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let connected: Bool
    let missing: Bool
    let color: Color
}

private enum PatchRole: Hashable {
    case app
    case output
}

private struct PatchAnchor: Equatable {
    var role: PatchRole
    var id: String
    var frame: CGRect
}

private struct PatchAnchorKey: PreferenceKey {
    static var defaultValue: [PatchAnchor] = []

    static func reduce(value: inout [PatchAnchor], nextValue: () -> [PatchAnchor]) {
        value.append(contentsOf: nextValue())
    }
}

private extension View {
    func anchor(_ role: PatchRole, id: String) -> some View {
        background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: PatchAnchorKey.self,
                    value: [PatchAnchor(role: role, id: id, frame: geo.frame(in: .named("patchbay")))]
                )
            }
        )
    }
}

enum MixerPalette {
    static let background = Color(red: 0.086, green: 0.082, blue: 0.076)
    static let panel = Color(red: 0.118, green: 0.112, blue: 0.104)
    static let strip = Color(red: 0.148, green: 0.140, blue: 0.128)
    static let node = Color(red: 0.176, green: 0.166, blue: 0.152)
    static let hairline = Color.white.opacity(0.08)
    static let secondaryText = Color.white.opacity(0.46)
    static let boost = Color(red: 0.78, green: 0.62, blue: 0.44)
    static let meter = Color(red: 0.72, green: 0.66, blue: 0.56)
    static let cables = [
        Color(red: 0.35, green: 0.62, blue: 1.0),
        Color(red: 0.45, green: 0.78, blue: 1.0),
        Color(red: 0.25, green: 0.48, blue: 0.96),
        Color(red: 0.55, green: 0.70, blue: 1.0),
        Color(red: 0.30, green: 0.55, blue: 0.95)
    ]
    static let badges = [
        Color(red: 0.72, green: 0.56, blue: 0.40),
        Color(red: 0.60, green: 0.46, blue: 0.42),
        Color(red: 0.46, green: 0.54, blue: 0.46),
        Color(red: 0.50, green: 0.52, blue: 0.54),
        Color(red: 0.56, green: 0.50, blue: 0.44)
    ]

    static func color(for key: String, palette: [Color] = cables) -> Color {
        let index = abs(key.hashValue) % palette.count
        return palette[index]
    }
}

struct MixerMenu: View {
    @ObservedObject var store: RouteStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Audio Router")
                .font(.headline)
            if store.apps.isEmpty {
                Text("Play something to see it here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.apps.prefix(8)) { app in
                    HStack {
                        Text(app.name)
                            .lineLimit(1)
                        Spacer()
                        Text(routeTitle(for: app))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            Divider()
            Button("Open Mixer") {
                openWindow(id: "main")
                NSApp.activate()
            }
            Button("Quit") {
                store.stopAll()
                NSApp.terminate(nil)
            }
        }
        .padding(12)
        .frame(width: 280)
    }

    private func routeTitle(for app: AudioApp) -> String {
        guard let route = store.savedRoute(for: app.bundleID), !route.deviceUIDs.isEmpty else { return "System" }
        let names = route.deviceUIDs.compactMap { uid in store.devices.first { $0.uid == uid }?.name }
        return names.isEmpty ? "Speaker" : names.joined(separator: ", ")
    }
}
