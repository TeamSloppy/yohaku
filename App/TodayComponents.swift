import SwiftUI
import UIKit

enum TodayColors {
    static let secondary = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.67, green: 0.71, blue: 0.69, alpha: 1)
            : UIColor(red: 0.36, green: 0.40, blue: 0.38, alpha: 1)
    })
}

struct VocabularyButtonStyle: ButtonStyle {
    var color = Color(red: 0.07, green: 0.52, blue: 0.33)
    var filled = true
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16)
        let lift: CGFloat = configuration.isPressed ? 3 : 0
        configuration.label
            .font(.system(.headline, design: .rounded, weight: .bold))
            .foregroundStyle(filled ? .white : color)
            .padding(.horizontal, 8).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(filled ? color : Palette.surface, in: shape)
            .overlay(shape.strokeBorder(color.opacity(filled ? 0 : 0.25), lineWidth: 2))
            .offset(y: lift)
            .background(shape.fill(filled ? color.mix(with: .black, by: 0.25) : color.opacity(0.25)).offset(y: 3))
            .padding(.bottom, 3)
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.45)
    }
}

extension View {
    func studyPanel(tint: Color = .secondary, highlighted: Bool = false, radius: CGFloat = 20) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        return background(Palette.surface, in: shape)
            .background(shape.fill(tint.opacity(highlighted ? 0.9 : 0.25)).offset(y: 3))
            .overlay(shape.fill(tint.opacity(highlighted ? 0.08 : 0)).allowsHitTesting(false))
            .overlay(shape.strokeBorder(tint.opacity(highlighted ? 0.95 : 0.20), lineWidth: 2).allowsHitTesting(false))
            .contentShape(shape)
    }
}

struct TodayPanel<Content: View>: View {
    private let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            .studyPanel(tint: Palette.accent, radius: 24)
    }
}

struct StudyTile: View {
    let title: String
    let subtitle: String
    let symbol: String
    let tint: Color
    var selected: Bool? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: symbol).font(.title2.bold()).foregroundStyle(tint)
                    .frame(width: 44, height: 44).background(tint.opacity(0.14), in: Circle())
                Spacer()
                if let selected {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3.bold()).foregroundStyle(selected ? tint : Color.secondary.opacity(0.35))
                } else {
                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                }
            }.accessibilityHidden(true)
            Text(title).font(.system(.headline, design: .rounded, weight: .bold)).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Text(subtitle).font(.caption).foregroundStyle(TodayColors.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .studyPanel(tint: selected == nil ? tint : selected == true ? tint : .secondary, highlighted: selected == true)
    }
}

struct TodayNotebookIllustration: View {
    let size: CGFloat
    var body: some View {
        ZStack {
            Circle().fill(.cyan.opacity(0.12))
            Group {
                RoundedRectangle(cornerRadius: size * 0.10).fill(Color.blue.mix(with: .black, by: 0.22))
                    .offset(y: size * 0.055)
                RoundedRectangle(cornerRadius: size * 0.10).fill(.white)
                    .overlay(RoundedRectangle(cornerRadius: size * 0.10).strokeBorder(.blue, lineWidth: 3))
                    .offset(y: size * 0.03)
                RoundedRectangle(cornerRadius: size * 0.10).fill(.blue.gradient)
                    .overlay {
                        StudyTypography.label("あ", size: size * 0.36).foregroundStyle(.white).offset(x: size * 0.035)
                    }
                    .overlay(alignment: .leading) {
                        VStack(spacing: size * 0.09) {
                            ForEach(0..<4, id: \.self) { _ in
                                Capsule().fill(.white).frame(width: size * 0.15, height: size * 0.045)
                                    .shadow(color: .black.opacity(0.22), radius: 0, y: 1.5)
                            }
                        }.offset(x: -size * 0.055)
                    }
            }
            .frame(width: size * 0.59, height: size * 0.70)
            .rotationEffect(.degrees(12))
            Image(systemName: "sparkle").font(.system(size: size * 0.28)).foregroundStyle(.orange)
                .offset(x: -size * 0.36, y: -size * 0.43)
            Image(systemName: "sparkle").font(.system(size: size * 0.20)).foregroundStyle(.yellow)
                .offset(x: size * 0.41, y: size * 0.29)
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}
