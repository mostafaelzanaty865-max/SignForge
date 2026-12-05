// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later
// Visual system aligned 1:1 with SignForge Desktop (Windows) & unslop

import SwiftUI

enum SFTheme {
    // Exact SignForge Desktop graphite neutral ramp (frontend/src/styles.css)
    static let deepest = Color(red: 0.059, green: 0.059, blue: 0.063)       // #0F0F10 (--sf-deep)
    static let bg = Color(red: 0.078, green: 0.078, blue: 0.082)            // #141415 (--sf-bg)
    static let surface = Color(red: 0.098, green: 0.098, blue: 0.106)       // #19191B (--sf-card)
    static let surfaceRaised = Color(red: 0.137, green: 0.137, blue: 0.145) // #232325 (--sf-raised)

    // Three text roles from one neutral ramp
    static let textPrimary = Color(red: 0.929, green: 0.929, blue: 0.929)   // #EDEDED (--sf-text)
    static let textSecondary = Color(red: 0.631, green: 0.631, blue: 0.651) // #A1A1A6 (--sf-text-secondary)
    static let textMuted = Color(red: 0.522, green: 0.522, blue: 0.545)     // #85858B (--sf-text-muted)

    // Hairline borders (#EDEDED at 8% / 14% opacity)
    static let border = Color(red: 0.929, green: 0.929, blue: 0.929).opacity(0.08)
    static let borderStrong = Color(red: 0.929, green: 0.929, blue: 0.929).opacity(0.14)

    // SignForge Desktop signature cobalt + toned semantic colors
    static let cobalt = Color(red: 0.231, green: 0.510, blue: 0.965)        // #3B82F6 (--sf-accent)
    static let positive = Color(red: 0.298, green: 0.765, blue: 0.541)      // #4CC38A (--sf-ok)
    static let warning = Color(red: 0.878, green: 0.635, blue: 0.263)       // #E0A243 (--sf-warn)
    static let negative = Color(red: 0.898, green: 0.282, blue: 0.302)      // #E5484D (--sf-err)

    // Generous spacious layout scale (matches Windows desktop breathing room)
    static let pageMargin: CGFloat = 20
    static let sectionGap: CGFloat = 24
    static let cardPadding: CGFloat = 20
    static let radiusCard: CGFloat = 14
    static let radiusControl: CGFloat = 10
    static let radiusKeycap: CGFloat = 6

    static func statusColor(for status: String) -> Color {
        switch status {
        case "healthy": return positive
        case "due_soon": return warning
        case "critical", "expired": return negative
        default: return textMuted
        }
    }

    static func barColor(for status: String) -> Color {
        switch status {
        case "healthy": return cobalt
        case "due_soon": return warning
        case "critical", "expired": return negative
        default: return textMuted
        }
    }
}

struct SFCardModifier: ViewModifier {
    var padding: CGFloat = SFTheme.cardPadding

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(SFTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: SFTheme.radiusCard, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SFTheme.radiusCard, style: .continuous)
                    .stroke(SFTheme.border, lineWidth: 1)
            )
    }
}

struct SFPrimaryButtonStyle: ButtonStyle {
    var isDisabled: Bool = false
    var height: CGFloat = 48

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .foregroundColor(isDisabled ? SFTheme.textMuted : SFTheme.deepest)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(isDisabled ? SFTheme.surfaceRaised : SFTheme.textPrimary)
            .clipShape(RoundedRectangle(cornerRadius: SFTheme.radiusControl, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct SFSecondaryButtonStyle: ButtonStyle {
    var height: CGFloat = 44

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .foregroundColor(SFTheme.textPrimary)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(SFTheme.surfaceRaised)
            .clipShape(RoundedRectangle(cornerRadius: SFTheme.radiusControl, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SFTheme.radiusControl, style: .continuous)
                    .stroke(SFTheme.borderStrong, lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct SFKeycap: View {
    let text: String
    var color: Color = SFTheme.textSecondary

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .regular, design: .monospaced))
            .foregroundColor(color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(SFTheme.surfaceRaised)
            .clipShape(RoundedRectangle(cornerRadius: SFTheme.radiusKeycap, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SFTheme.radiusKeycap, style: .continuous)
                    .stroke(SFTheme.border, lineWidth: 1)
            )
    }
}

struct SFStatusDot: View {
    let color: Color
    var size: CGFloat = 8

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
    }
}

/// Crisp SignForge page header matching the Windows desktop layout (26pt title + calm 1-line subtitle).
struct SFPageHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 26, weight: .semibold))
                .foregroundColor(SFTheme.textPrimary)
            Text(subtitle)
                .font(.system(size: 14, weight: .regular))
                .foregroundColor(SFTheme.textSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 2)
    }
}

/// Subtle hairline divider matching Windows desktop cards.
struct SFDivider: View {
    var body: some View {
        Rectangle()
            .fill(SFTheme.border)
            .frame(height: 1)
    }
}

extension View {
    func sfCard(padding: CGFloat = SFTheme.cardPadding) -> some View {
        modifier(SFCardModifier(padding: padding))
    }

    /// Prevents scrolled cards from visually colliding with the iOS status bar clock / Dynamic Island
    /// on pages without a visible navigation toolbar (especially on iOS 26/27 Liquid Glass).
    func sfTopSafeAreaMask() -> some View {
        self.safeAreaInset(edge: .top, spacing: 0) {
            Color.clear
                .frame(height: 2)
                .background(SFTheme.bg.ignoresSafeArea(edges: .top))
        }
    }
}
