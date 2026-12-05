// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct JobProgressSheet: View {
    @EnvironmentObject private var store: AppStore
    @State private var otpCode: String = ""
    @FocusState private var otpFocused: Bool

    var body: some View {
        let l10n = store.l10n
        NavigationView {
            ZStack {
                SFTheme.bg.ignoresSafeArea()

                if let job = store.activeJob {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            // Progress Header Card
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 12) {
                                    statusIndicator(for: job.status)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(job.title)
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundColor(SFTheme.textPrimary)
                                            .lineLimit(1)
                                        Text(job.engineLabel)
                                            .font(.system(size: 12, weight: .regular, design: .monospaced))
                                            .foregroundColor(SFTheme.textMuted)
                                    }
                                    Spacer()
                                    Text("\(job.progress)%")
                                        .font(.system(size: 18, weight: .medium, design: .monospaced))
                                        .foregroundColor(SFTheme.textPrimary)
                                }

                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                                            .fill(SFTheme.surfaceRaised)
                                            .frame(height: 5)
                                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                                            .fill(progressAccent(for: job.status))
                                            .frame(
                                                width: max(5, geo.size.width * CGFloat(min(max(job.progress, 0), 100)) / 100.0),
                                                height: 5
                                            )
                                            .animation(.easeOut(duration: 0.2), value: job.progress)
                                    }
                                }
                                .frame(height: 5)

                                HStack {
                                    Text(stageTitle(job.stage, l10n: l10n))
                                        .font(.system(size: 13, weight: .regular))
                                        .foregroundColor(SFTheme.textSecondary)
                                    Spacer()
                                    SFKeycap(text: job.status, color: progressAccent(for: job.status))
                                }
                            }
                            .sfCard()

                            // Interactive 2FA Verification Card
                            if job.status == "awaiting_2fa", let tfa = job.twoFactor {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text(l10n.t("التحقق بخطوتين (Apple ID 2FA)", "Apple ID two-factor verification"))
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundColor(SFTheme.textPrimary)

                                    if let lastErr = tfa.lastError, !lastErr.isEmpty {
                                        Text(lastErr)
                                            .font(.system(size: 13, weight: .regular))
                                            .foregroundColor(SFTheme.negative)
                                    }

                                    Text(
                                        tfa.sms
                                            ? l10n.t("أدخل الرمز المرسل عبر رسالة SMS إلى رقمك الموثّق", "Enter the 6-digit SMS code sent to your trusted number")
                                            : l10n.t("أدخل الرمز المكون من 6 أرقام الظاهر على أجهزتك الموثّقة", "Enter the 6-digit code shown on your trusted Apple devices")
                                    )
                                    .font(.system(size: 13, weight: .regular))
                                    .foregroundColor(SFTheme.textSecondary)

                                    TextField("000000", text: $otpCode)
                                        .keyboardType(.numberPad)
                                        .textContentType(.oneTimeCode)
                                        .focused($otpFocused)
                                        .environment(\.layoutDirection, .leftToRight)
                                        .font(.system(size: 24, weight: .medium, design: .monospaced))
                                        .multilineTextAlignment(.center)
                                        .frame(height: 48)
                                        .background(SFTheme.surfaceRaised)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(SFTheme.borderStrong, lineWidth: 1)
                                        )
                                        .foregroundColor(SFTheme.textPrimary)

                                    HStack(spacing: 8) {
                                        Button {
                                            otpFocused = false
                                            let code = otpCode.trimmingCharacters(in: .whitespacesAndNewlines)
                                            otpCode = ""
                                            Task { await store.submitRustTwoFactor(action: "code", code: code) }
                                        } label: {
                                            Text(l10n.t("تأكيد الرمز", "Verify code"))
                                        }
                                        .buttonStyle(SFPrimaryButtonStyle(isDisabled: otpCode.trimmingCharacters(in: .whitespacesAndNewlines).count < 4, height: 48))
                                        .disabled(otpCode.trimmingCharacters(in: .whitespacesAndNewlines).count < 4)

                                        Button {
                                            otpFocused = false
                                            Task { await store.submitRustTwoFactor(action: "resend") }
                                        } label: {
                                            Text(l10n.t("إعادة إرسال", "Resend"))
                                        }
                                        .buttonStyle(SFSecondaryButtonStyle(height: 48))
                                        .frame(width: 112)
                                    }

                                    if !tfa.numbers.isEmpty {
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text(l10n.t("إرسال رمز SMS إلى رقم موثّق", "Send SMS code to a trusted number"))
                                                .font(.system(size: 12, weight: .regular))
                                                .foregroundColor(SFTheme.textMuted)
                                            ForEach(tfa.numbers) { num in
                                                Button {
                                                    Task { await store.submitRustTwoFactor(action: "sms", phoneId: num.id) }
                                                } label: {
                                                    HStack {
                                                        Text(num.numberWithDialCode)
                                                            .font(.system(size: 13, weight: .regular, design: .monospaced))
                                                        Spacer()
                                                    }
                                                    .padding(.horizontal, 12)
                                                    .frame(height: 36)
                                                    .background(SFTheme.surfaceRaised)
                                                    .foregroundColor(SFTheme.textPrimary)
                                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                                }
                                            }
                                        }
                                    }

                                    if tfa.sms || tfa.unknown {
                                        Button {
                                            Task { await store.submitRustTwoFactor(action: "device") }
                                        } label: {
                                            Text(l10n.t("إرسال إشعار للأجهزة الموثّقة بدلاً من SMS", "Push code to trusted devices instead"))
                                                .font(.system(size: 13, weight: .medium))
                                                .foregroundColor(SFTheme.textPrimary)
                                        }
                                    }
                                }
                                .sfCard()
                            }

                            // Error Detail
                            if let err = job.error, !err.isEmpty {
                                HStack(alignment: .top, spacing: 10) {
                                    SFStatusDot(color: SFTheme.negative)
                                        .padding(.top, 5)
                                    Text(err)
                                        .font(.system(size: 13, weight: .regular))
                                        .foregroundColor(SFTheme.negative)
                                        .textSelection(.enabled)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(SFTheme.negative.opacity(0.10))
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(SFTheme.negative.opacity(0.3), lineWidth: 1)
                                )
                            }

                            // Execution Log
                            VStack(alignment: .leading, spacing: 8) {
                                Text(l10n.t("سجل العملية", "Execution log"))
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundColor(SFTheme.textSecondary)

                                ScrollViewReader { proxy in
                                    VStack(alignment: .leading, spacing: 6) {
                                        ForEach(Array(job.logs.enumerated()), id: \.offset) { idx, line in
                                            Text(line)
                                                .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                                                .foregroundColor(SFTheme.textSecondary)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .id(idx)
                                        }
                                    }
                                    .onChange(of: job.logs.count) { count in
                                        guard count > 0 else { return }
                                        withAnimation(.easeOut(duration: 0.18)) {
                                            proxy.scrollTo(count - 1, anchor: .bottom)
                                        }
                                    }
                                }
                                .padding(12)
                                .background(SFTheme.deepest)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(SFTheme.border, lineWidth: 1)
                                )
                                .environment(\.layoutDirection, .leftToRight)
                            }
                            .sfCard()
                        }
                        .padding(16)
                    }
                }
            }
            .navigationTitle(l10n.t("تقدّم التوقيع", "Signing progress"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(l10n.t("تم", "Done")) {
                        otpFocused = false
                    }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    if store.hasRunningJob {
                        Button(l10n.t("إلغاء", "Cancel")) {
                            Task { await store.cancelActiveJob() }
                        }
                        .foregroundColor(SFTheme.negative)
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if let st = store.activeJob?.status, st == "completed" || st == "failed" {
                        Button(l10n.t("تم", "Done")) {
                            store.minimizeOrDismissJobSheet()
                        }
                        .foregroundColor(SFTheme.textPrimary)
                    } else {
                        Button(l10n.t("تصغير", "Minimize")) {
                            store.minimizeOrDismissJobSheet()
                        }
                        .foregroundColor(SFTheme.textSecondary)
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .environment(\.layoutDirection, store.language.layoutDirection)
    }

    @ViewBuilder
    private func statusIndicator(for status: String) -> some View {
        switch status {
        case "completed":
            SFStatusDot(color: SFTheme.positive)
        case "failed":
            SFStatusDot(color: SFTheme.negative)
        case "awaiting_2fa":
            SFStatusDot(color: SFTheme.warning)
        default:
            ProgressView()
                .tint(SFTheme.textPrimary)
        }
    }

    private func progressAccent(for status: String) -> Color {
        switch status {
        case "completed": return SFTheme.positive
        case "failed": return SFTheme.negative
        case "awaiting_2fa": return SFTheme.warning
        default: return SFTheme.textPrimary
        }
    }

    private func stageTitle(_ stage: String, l10n: L10n) -> String {
        switch stage {
        case "queued": return l10n.t("في قائمة الانتظار", "Queued")
        case "init": return l10n.t("جاري التجهيز", "Initializing")
        case "upload": return l10n.t("رفع ملف IPA إلى الكمبيوتر", "Streaming IPA to PC")
        case "download": return l10n.t("تحميل ملف IPA", "Downloading IPA")
        case "inspect": return l10n.t("فحص حزمة التطبيق", "Inspecting bundle")
        case "auth": return l10n.t("توثيق Apple ID (Anisette v3)", "Authenticating Apple ID")
        case "awaiting_2fa": return l10n.t("بانتظار رمز التحقق 2FA", "Waiting for 2FA code")
        case "provision": return l10n.t("تجهيز الشهادة وملف التزويد", "Provisioning profile")
        case "sign": return l10n.t("التوقيع الرقمي", "Code-signing binaries")
        case "install": return l10n.t("التثبيت على iOS", "Installing on iOS")
        case "done": return l10n.t("اكتملت العملية بنجاح", "Completed")
        case "cancelled": return l10n.t("تم إلغاء العملية", "Cancelled")
        case "error": return l10n.t("تعذّر إتمام العملية", "Operation failed")
        default: return stage
        }
    }
}
