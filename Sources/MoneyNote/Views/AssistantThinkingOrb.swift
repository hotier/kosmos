import SwiftUI

/// 紧凑的 SwiftUI 粒子状态指示器，用于 AI 正在思考或检索账本时。
struct AssistantThinkingOrb: View {
    enum State: Equatable {
        case thinking
        case searching
    }

    let state: State
    var size: CGFloat = 22
    var color: Color = .secondary

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SwiftUI.State private var previousState: State?
    @SwiftUI.State private var transitionStartedAt: TimeInterval = 0
    @SwiftUI.State private var phaseOrigin = Date().timeIntervalSinceReferenceDate

    private static let particleCount = 72
    private static let transitionDuration = 0.46
    private static let fullTurn = Double.pi * 2
    private static let goldenAngle = Double.pi * (3 - sqrt(5))

    var body: some View {
        Group {
            if reduceMotion {
                Canvas { context, canvasSize in
                    draw(
                        context: &context,
                        canvasSize: canvasSize,
                        now: phaseOrigin,
                        isStatic: true
                    )
                }
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { timeline in
                    let now = timeline.date.timeIntervalSinceReferenceDate
                    Canvas { context, canvasSize in
                        draw(
                            context: &context,
                            canvasSize: canvasSize,
                            now: now,
                            isStatic: false
                        )
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .onChange(of: state) { oldState, newState in
            guard oldState != newState else { return }
            previousState = oldState
            transitionStartedAt = Date().timeIntervalSinceReferenceDate
        }
        .accessibilityHidden(true)
    }

    private func draw(
        context: inout GraphicsContext,
        canvasSize: CGSize,
        now: TimeInterval,
        isStatic: Bool
    ) {
        let elapsed = isStatic ? 0 : max(0, now - phaseOrigin)
        let side = min(canvasSize.width, canvasSize.height)
        let scale = Double(side * 0.39)
        let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
        let baseDotRadius = Double(max(0.55, side * 0.027))

        let transitionElapsed = now - transitionStartedAt
        let transitionProgress: Double = {
            guard !isStatic,
                  previousState != nil,
                  transitionStartedAt > 0,
                  transitionElapsed >= 0,
                  transitionElapsed < Self.transitionDuration
            else { return 1 }
            return smoothStep(transitionElapsed / Self.transitionDuration)
        }()
        let sourceElapsed = max(0, transitionStartedAt - phaseOrigin)

        for index in 0..<Self.particleCount {
            let target = particle(for: state, index: index, elapsed: elapsed)
            let rendered: Particle
            if transitionProgress < 1, let previousState {
                let source = self.particle(
                    for: previousState,
                    index: index,
                    elapsed: sourceElapsed
                )
                rendered = source.blended(to: target, progress: transitionProgress)
            } else {
                rendered = target
            }

            let depth = min(max((rendered.z + 1) / 2, 0), 1)
            let opacity = min(
                max((0.34 + 0.62 * depth) * rendered.brightness, 0.18),
                1
            )
            let dotRadius = CGFloat(baseDotRadius * (0.82 + 0.30 * depth))
            let centerX = center.x + CGFloat(rendered.x * scale)
            let centerY = center.y + CGFloat(rendered.y * scale)
            let rect = CGRect(
                x: centerX - dotRadius,
                y: centerY - dotRadius,
                width: dotRadius * 2,
                height: dotRadius * 2
            )
            context.fill(Path(ellipseIn: rect), with: .color(color.opacity(opacity)))
        }
    }

    private func particle(for state: State, index: Int, elapsed: TimeInterval) -> Particle {
        switch state {
        case .thinking:
            let lane = index % 3
            let laneCount = Self.particleCount / 3
            let laneIndex = index / 3
            let angularRates = [2.1, -1.6, 1.2]
            let planeTilts = [0.0, 1.05, -1.05]
            let angle = Double(laneIndex) / Double(laneCount) * Self.fullTurn
                + elapsed * angularRates[lane]
            let ringX = cos(angle) * 0.95
            let ringY = sin(angle) * 0.95
            let tiltedY = -ringY * sin(0.45)
            let tiltedZ = ringY * cos(0.45)
            let planeCos = cos(planeTilts[lane])
            let planeSin = sin(planeTilts[lane])
            return Particle(
                x: ringX * planeCos - tiltedY * planeSin,
                y: ringX * planeSin + tiltedY * planeCos,
                z: tiltedZ,
                brightness: 1
            )
        case .searching:
            let radius = 0.95 * sqrt((Double(index) + 0.5) / Double(Self.particleCount))
            let angle = Double(index) * Self.goldenAngle
            var wavePhase = (
                elapsed * Self.fullTurn - angle
            ).truncatingRemainder(dividingBy: Self.fullTurn)
            if wavePhase < 0 { wavePhase += Self.fullTurn }
            let brightness = 0.3 + 0.7 * exp(-wavePhase * 1.4)
            return Particle(
                x: cos(angle) * radius,
                y: sin(angle) * radius,
                z: brightness * 0.6 - 0.3,
                brightness: brightness
            )
        }
    }

    private func smoothStep(_ value: Double) -> Double {
        let clamped = min(max(value, 0), 1)
        return clamped * clamped * (3 - 2 * clamped)
    }
}

private struct Particle {
    var x: Double
    var y: Double
    var z: Double
    var brightness: Double

    func blended(to other: Particle, progress: Double) -> Particle {
        Particle(
            x: x + (other.x - x) * progress,
            y: y + (other.y - y) * progress,
            z: z + (other.z - z) * progress,
            brightness: brightness + (other.brightness - brightness) * progress
        )
    }
}
