import SwiftUI
import AVFoundation

struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession

    final class VideoPreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> VideoPreviewView {
        let view = VideoPreviewView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: VideoPreviewView, context: Context) {}
}

struct ZoomDialView: View {
    let minZoom: CGFloat
    let maxZoom: CGFloat
    @Binding var currentZoom: CGFloat
    let onZoomChange: (CGFloat) -> Void

    @State private var dragOffset: CGFloat = 0
    @State private var lastIndex: Int = -1
    private let tickSpacing: CGFloat = 14
    private let feedback = UISelectionFeedbackGenerator()

    private var totalTicks: Int {
        max(1, Int(round((maxZoom - minZoom) * 10)) + 1)
    }

    private var currentIndex: Int {
        min(max(0, Int(round((currentZoom - minZoom) * 10))), totalTicks - 1)
    }

    var body: some View {
        let baseShift = (CGFloat(totalTicks - 1) / 2.0 - CGFloat(currentIndex)) * tickSpacing

        ZStack(alignment: .top) {
            HStack(spacing: 0) {
                ForEach(0..<totalTicks, id: \.self) { idx in
                    let z = minZoom + CGFloat(idx) * 0.1
                    let isMajor = (abs(z - 0.5) < 0.01) || (abs(z.rounded() - z) < 0.01)
                    let isHalf = !isMajor && (Int(round(z * 10)) % 5 == 0)
                    let isActive = idx == currentIndex

                    VStack(spacing: 4) {
                        Rectangle()
                            .fill(isActive ? Color.yellow : Color.white.opacity(isMajor ? 0.95 : (isHalf ? 0.65 : 0.4)))
                            .frame(width: isMajor ? 2 : 1, height: isMajor ? 20 : (isHalf ? 15 : 11))

                        if isMajor {
                            Text(abs(z - 0.5) < 0.01 ? "0.5" : String(format: "%.0f", z))
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .foregroundColor(isActive ? .yellow : .white.opacity(0.75))
                        } else {
                            Spacer().frame(height: 12)
                        }
                    }
                    .frame(width: tickSpacing, height: 42, alignment: .top)
                }
            }
            .offset(x: baseShift + dragOffset)

            // 中央の黄色い基準針
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color.yellow)
                .frame(width: 2.5, height: 26)
        }
        .frame(height: 44)
        .frame(maxWidth: .infinity)
        .clipped()
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .black, location: 0.18),
                    .init(color: .black, location: 0.82),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        )
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if lastIndex == -1 {
                        lastIndex = currentIndex
                        feedback.prepare()
                    }
                    dragOffset = value.translation.width
                    let rawIdx = CGFloat(currentIndex) - (dragOffset / tickSpacing)
                    let nextIdx = min(max(0, Int(round(rawIdx))), totalTicks - 1)
                    if nextIdx != lastIndex {
                        lastIndex = nextIdx
                        feedback.selectionChanged()
                        let nextZoom = minZoom + CGFloat(nextIdx) * 0.1
                        onZoomChange(nextZoom)
                    }
                }
                .onEnded { _ in
                    withAnimation(.easeOut(duration: 0.12)) {
                        dragOffset = 0
                    }
                    lastIndex = -1
                }
        )
    }
}

struct ContentView: View {
    @StateObject private var camera = CameraManager()
    @Environment(\.scenePhase) private var scenePhase
    @State private var flashOpacity: Double = 0.0
    @State private var showSavedPill = false
    @State private var pillTask: DispatchWorkItem?

    private var presets: [CGFloat] {
        camera.minDisplayZoom <= 0.55 ? [0.5, 1.0, 2.0] : [1.0, 2.0]
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            CameraPreviewView(session: camera.session)
                .ignoresSafeArea()

            // シャッター時の控えめな画面フラッシュ
            Color.white
                .opacity(flashOpacity)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            VStack {
                // 邪魔にならない小さな保存バッジ
                if showSavedPill {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 7, height: 7)
                        Text("保存済み (\(camera.savedCount))")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())
                    .padding(.top, 12)
                    .transition(.opacity)
                }

                Spacer()

                // 下部コントロール群
                VStack(spacing: 14) {
                    Text(String(format: "%.1fx", camera.currentDisplayZoom))
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundColor(.yellow)
                        .monospacedDigit()

                    ZoomDialView(
                        minZoom: camera.minDisplayZoom,
                        maxZoom: camera.maxDisplayZoom,
                        currentZoom: $camera.currentDisplayZoom,
                        onZoomChange: { newZoom in
                            camera.setZoom(newZoom)
                        }
                    )
                    .frame(maxWidth: 380)

                    // 0.5x / 1.0x / 2.0x ワンタップ切替ボタン
                    HStack(spacing: 8) {
                        ForEach(presets, id: \.self) { preset in
                            let isSelected = isPresetActive(preset)
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                camera.setZoom(preset)
                            } label: {
                                Text(isSelected
                                     ? String(format: "%.1fx", camera.currentDisplayZoom)
                                     : (preset == 0.5 ? "0.5" : String(format: "%.0f", preset)))
                                    .font(.system(size: 12, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundColor(isSelected ? .yellow : .white)
                                    .frame(width: 38, height: 38)
                                    .background(isSelected ? Color.black.opacity(0.75) : Color.white.opacity(0.12))
                                    .clipShape(Circle())
                                    .overlay(
                                        Circle()
                                            .stroke(isSelected ? Color.yellow.opacity(0.45) : Color.clear, lineWidth: 1)
                                    )
                            }
                            .scaleEffect(isSelected ? 1.08 : 1.0)
                            .animation(.easeOut(duration: 0.15), value: isSelected)
                        }
                    }
                    .padding(4)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())

                    // シャッターボタン
                    Button {
                        triggerShutter()
                    } label: {
                        ZStack {
                            Circle()
                                .stroke(Color.white, lineWidth: 4)
                                .frame(width: 74, height: 74)
                            Circle()
                                .fill(Color.white)
                                .frame(width: 60, height: 60)
                        }
                    }
                    .padding(.top, 4)
                }
                .padding(.bottom, 22)
                .background(
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.65), .black.opacity(0.88)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea()
                )
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                camera.startSession()
            } else if phase == .background {
                camera.stopSession()
            }
        }
    }

    private func isPresetActive(_ preset: CGFloat) -> Bool {
        let z = camera.currentDisplayZoom
        if preset == 0.5 { return z < 0.98 }
        if preset == 1.0 { return z >= 0.98 && z < 1.98 }
        return z >= 1.98
    }

    private func triggerShutter() {
        camera.captureSilentPhoto()
        withAnimation(.easeOut(duration: 0.05)) { flashOpacity = 0.7 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            withAnimation(.easeOut(duration: 0.12)) { flashOpacity = 0.0 }
        }
    }
}
