// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct JobProgressSheet: View {
    @EnvironmentObject private var store: AppStore
    @State private var otpCode: String = ""

    var body: some View {
        let l10n = store.l10n
        NavigationView {
            ZStack {
                SFTheme.bg.ignoresSafeArea()

                if let job = store.activeJob {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            // Header Card
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 12) {
                                    statusIcon(for: job.status)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(job.title)
                                            .font(.headline)
                                            .foregroundColor(SFTheme.textPrimary)
                                            .lineLimit(1)
                                        Text(job.engineLabel)
                                            .font(.caption)
                                            .foregroundColor(SFTheme.textSecondary)
                                    }
                                    Spacer()
                                    Text("\(job.progress)%")
                                        .font(.system(.title3, design: .monospaced).weight(.semibold))
                                        .foregroundColor(progressAccent(for: job.status))
                                }

                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule()
                                            .fill(SFTheme.surfaceRaised)
                                            .frame(height: 8)
                                        Capsule()
                                            .fill(progressAccent(for: job.status))
                                            .frame(
                                                width: max(8, geo.size.width * CGFloat(min(max(job.progress, 0), 100)) / 100.0),
                                                height: 8
                                            )
                                            .animation(.easeInOut(duration: 0.25), value: job.progress)
                                    }
                                }
                                .frame(height: 8)

                                HStack {
                                    Text(stageTitle(job.stage, l10n: l10n))
                                        .font(.caption.weight(.medium))
                                        .foregroundColor(SFTheme.textSecondary)
                                    Spacer()
                                    Text(job.status.uppercased())
                                        .font(.caption2.weight(.bold))
                                        .foregroundColor(progressAccent(for: job.status))
                                }
                            }
                            .sfCard()

                            // Interactive 2FA Verification Card (Zero-PC On-Device Auth)
                            if job.status == "awaiting_2fa", let tfa = job.twoFactor {
                                VStack(alignment: .leading, spacing: 14) {
                                    HStack(spacing: 8) {
                                        Image(systemName: "lock.shield.fill")
                                            .foregroundColor(SFTheme.amber)
                                        Text(l10n.t("التحقق بخطوتين من Apple ID", "Apple ID Two-Factor Verification"))
                                            .font(.headline)
                                            .foregroundColor(SFTheme.textPrimary)
                                    }

                                    if let lastErr = tfa.lastError, !lastErr.isEmpty {
                                        Text(lastErr)
                                            .font(.caption)
                                            .foregroundColor(SFTheme.crimson)
                                    }

                                    Text(
                                        tfa.sms
                                            ? l10n.t("أدخل الرمز المرسل عبر رسالة SMS إلى رقمك الموثّق:", "Enter the 6-digit SMS code sent to your trusted number:")
                                            : l10n.t("أدخل الرمز المكون من 6 أرقام الذي ظهر على أجهزتك الموثّقة:", "Enter the 6-digit code shown on your trusted Apple devices:")
                                    )
                                    .font(.subheadline)
                                    .foregroundColor(SFTheme.textSecondary)

                                    TextField("123456", text: $otpCode)
                                        .keyboardType(.numberPad)
                                        .font(.system(.title2, design: .monospaced).weight(.semibold))
                                        .multilineTextAlignment(.center)
                                        .padding(12)
                                        .background(SFTheme.surfaceRaised)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .foregroundColor(SFTheme.textPrimary)

                                    HStack(spacing: 10) {
                                        Button {
                                            let code = otpCode.trimmingCharacters(in: .whitespacesAndNewlines)
                                            otpCode = ""
                                            Task { await store.submitRustTwoFactor(action: "code", code: code) }
                                        } label: {
                                            Text(l10n.t("تأكيد الرمز", "Verify Code"))
                                                .font(.subheadline.weight(.semibold))
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 11)
                                                .background(SFTheme.cyan)
                                                .foregroundColor(.black)
                                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        }
                                        .disabled(otpCode.trimmingCharacters(in: .whitespacesAndNewlines).count < 4)

                                        Button {
                                            Task { await store.submitRustTwoFactor(action: "resend") }
                                        } label: {
                                            Text(l10n.t("إعادة إرسال", "Resend"))
                                                .font(.subheadline.weight(.medium))
                                                .padding(.horizontal, 14)
                                                .padding(.vertical, 11)
                                                .background(SFTheme.surfaceRaised)
                                                .foregroundColor(SFTheme.textPrimary)
                                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        }
                                    }

                                    if !tfa.numbers.isEmpty {
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text(l10n.t("أو إرسال رمز SMS إلى:", "Or send SMS code to:"))
                                                .font(.caption)
                                                .foregroundColor(SFTheme.textSecondary)
                                            ForEach(tfa.numbers) { num in
                                                Button {
                                                    Task { await store.submitRustTwoFactor(action: "sms", phoneId: num.id) }
                                                } label: {
                                                    HStack {
                                                        Image(systemName: "message.fill")
                                                            .font(.caption)
                                                        Text(num.numberWithDialCode)
                                                            .font(.system(.caption, design: .monospaced))
                                                        Spacer()
                                                    }
                                                    .padding(.horizontal, 12)
                                                    .padding(.vertical, 8)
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
                                            Text(l10n.t("إرسال إشعار للأجهزة الموثّقة بدلاً من SMS", "Push code to Trusted Devices instead"))
                                                .font(.caption.weight(.medium))
                                                .foregroundColor(SFTheme.cyan)
                                        }
                                    }
                                }
                                .sfCard()
                            }

                            // Error Banner
                            if let err = job.error, !err.isEmpty {
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundColor(SFTheme.crimson)
                                    Text(err)
                                        .font(.caption)
                                        .foregroundColor(SFTheme.crimson)
                                        .textSelection(.enabled)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(SFTheme.crimson.opacity(0.12))
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }

                            // Live Logs Console
                            VStack(alignment: .leading, spacing: 8) {
                                Text(l10n.t("سجل العملية المباشر", "Live Execution Log"))
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(SFTheme.textSecondary)

                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(Array(job.logs.enumerated()), id: \.offset) { _, line in
                                        Text(line)
                                            .font(.system(size: 11.5, design: .monospaced))
                                            .foregroundColor(SFTheme.textPrimary.opacity(0.9))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                                .padding(12)
                                .background(Color.black.opacity(0.45))
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .environment(\.layoutDirection, .leftToRight)
                            }
                            .sfCard()
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle(l10n.t("تقدّم التوقيع والتثبيت", "Signing Progress"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if let st = store.activeJob?.status, st == "completed" || st == "failed" {
                        Button(l10n.t("تم", "Done")) {
                            store.activeJob = nil
                        }
                        .foregroundColor(SFTheme.cyan)
                    } else {
                        Button(l10n.t("إخفاء", "Hide")) {
                            store.activeJob = nil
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
    private func statusIcon(for status: String) -> some View {
        switch status {
        case "completed":
            Image(systemName: "checkmark.circle.fill")
                .font(.title2)
                .foregroundColor(SFTheme.emerald)
        case "failed":
            Image(systemName: "xmark.octagon.fill")
                .font(.title2)
                .foregroundColor(SFTheme.crimson)
        case "awaiting_2fa":
            Image(systemName: "key.fill")
                .font(.title2)
                .foregroundColor(SFTheme.amber)
        default:
            ProgressView()
                .tint(SFTheme.cyan)
        }
    }

    private func progressAccent(for status: String) -> Color {
        switch status {
        case "completed": return SFTheme.emerald
        case "failed": return SFTheme.crimson
        case "awaiting_2fa": return SFTheme.amber
        default: return SFTheme.cyan
        }
    }

    private func stageTitle(_ stage: String, l10n: L10n) -> String {
        switch stage {
        case "upload": return l10n.t("رفع ملف IPA إلى الكمبيوتر", "Streaming IPA to PC")
        case "download": return l10n.t("تحميل ملف IPA", "Downloading IPA")
        case "inspect": return l10n.t("فحص حزمة التطبيق", "Inspecting IPA bundle")
        case "auth": return l10n.t("توثيق Apple ID (Anisette v3)", "Authenticating Apple ID (Anisette v3)")
        case "awaiting_2fa": return l10n.t("بانتظار رمز التحقق 2FA", "Waiting for 2FA verification")
        case "provision": return l10n.t("تجهيز شهادة وملف التزويد", "Provisioning certificate & profile")
        case "sign": return l10n.t("التوقيع الرقمي لثنائيات Mach-O", "Code-signing Mach-O binaries")
        case "install": return l10n.t("التثبيت على نظام iOS", "Installing to iOS")
        case "done": return l10n.t("اكتمل بنجاح!", "Completed successfully")
        case "error": return l10n.t("تعذّر إتمام العملية", "Operation failed")
        default: return stage
        }
    }
}
