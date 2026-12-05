// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

enum AppLanguage: String, CaseIterable, Identifiable {
    case ar
    case en

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ar: return "العربية"
        case .en: return "English"
        }
    }

    var layoutDirection: LayoutDirection {
        self == .ar ? .rightToLeft : .leftToRight
    }
}

struct L10n {
    let lang: AppLanguage
    var isArabic: Bool { lang == .ar }

    func t(_ ar: String, _ en: String) -> String {
        isArabic ? ar : en
    }

    // Tabs
    var tabShield: String { t("الدرع", "Shield") }
    var tabInstall: String { t("التثبيت", "Install") }
    var tabSources: String { t("المصادر", "Sources") }
    var tabPairing: String { t("الربط", "Pairing") }
    var tabSettings: String { t("الإعدادات", "Settings") }

    // Mode Badges
    var modeHybridAuto: String { t("هجين تلقائي (كمبيوتر أولاً ثم ذاتي)", "Hybrid Auto (PC First, then Zero-PC)") }
    var modePcOnly: String { t("الكمبيوتر فقط (Wi-Fi / Tailscale)", "PC Companion Only") }
    var modeZeroPcOnly: String { t("الآيفون فقط (Zero-PC)", "On-Device Zero-PC Only") }

    var statusPcOnline: String { t("متصل بكمبيوتر SignForge • بدون VPN", "SignForge PC Online • Zero VPN") }
    var statusZeroPcOnline: String { t("وضع Zero-PC نشط • LocalDevVPN", "Zero-PC Active • LocalDevVPN") }
    var statusOffline: String { t("غير متصل • فعّل الكمبيوتر أو LocalDevVPN", "Offline • Start PC Bridge or LocalDevVPN") }

    // Shield
    var shieldTitle: String { t("درع التجديد", "7-Day Shield") }
    var renewAll: String { t("تجديد الكل", "Renew All") }
    var renewNow: String { t("تجديد الآن", "Renew Now") }
    var refreshing: String { t("جاري التحديث...", "Refreshing...") }
    var noAppsTitle: String { t("لا توجد تطبيقات جانبية مكتشفة", "No sideloaded apps detected") }
    var noAppsHint: String {
        t(
            "اربط الآيفون بكمبيوتر SignForge عبر QR أو فعّل LocalDevVPN مع ملف الاقتران لعرض تطبيقاتك وتجديدها بضغطة زر.",
            "Pair with SignForge PC via QR or turn ON LocalDevVPN with a pairing file to inspect and renew apps in one tap."
        )
    }
    var statActive: String { t("تطبيقات نشطة", "Active Apps") }
    var statExpiring: String { t("تحتاج تجديد", "Expiring Soon") }
    var statNextExpiry: String { t("أقرب انتهاء", "Next Expiry") }
    var healthy: String { t("سليم", "Healthy") }
    var dueSoon: String { t("قريب الانتهاء", "Due Soon") }
    var critical: String { t("حرج", "Critical") }
    var expired: String { t("منتهي", "Expired") }
    var unknown: String { t("غير محدد", "Unknown") }

    // Install
    var installTitle: String { t("تثبيت وتوقيع IPA", "Install & Sign IPA") }
    var pickIpaButton: String { t("اختيار ملف IPA من الملفات", "Choose .ipa from Files") }
    var pickIpaHint: String {
        t(
            "يمكنك أيضاً مشاركة أي ملف ‎.ipa من Safari أو تطبيق الملفات مباشرة إلى SignForge.",
            "You can also share any .ipa from Safari or Files directly into SignForge."
        )
    }
    var engineSection: String { t("محرك التوقيع المستخدم", "Signing Engine") }
    var signAndInstall: String { t("توقيع وتثبيت الآن", "Sign & Install Now") }
    var localVaultTitle: String { t("خزنة ملفات IPA المحفوظة", "On-Device IPA Vault") }
    var localVaultEmpty: String {
        t(
            "كل ملف IPA تثبته يُحفظ هنا تلقائياً لتتمكن من تجديده بضغطة زر في وضع Zero-PC.",
            "IPAs you install are cached here automatically so you can renew them in 1 tap in Zero-PC mode."
        )
    }

    // Sources
    var sourcesTitle: String { t("متجر المصادر (Repos)", "Repo Sources") }
    var addRepoPlaceholder: String { t("رابط سورس AltStore / SideStore (https://...)", "AltStore / SideStore Repo URL (https://...)") }
    var addRepoButton: String { t("إضافة", "Add") }
    var installViaHybrid: String { t("تثبيت", "Install") }

    // Pairing
    var pairingTitle: String { t("الربط والوضع الهجين", "Hybrid Pairing") }
    var pcBridgeHeader: String { t("1. ربط كمبيوتر SignForge (بدون VPN)", "1. SignForge PC Bridge (Zero VPN)") }
    var scanQrBtn: String { t("مسح QR من الكمبيوتر", "Scan PC QR Code") }
    var testPcBtn: String { t("اختبار الاتصال", "Test Connection") }
    var pullPairingBtn: String { t("سحب ملف الاقتران من الكمبيوتر", "Pull Pairing File from PC") }
    var zeroPcHeader: String { t("2. وضع Zero-PC الذاتي (بدون كمبيوتر)", "2. On-Device Zero-PC (No PC)") }
    var importPairingBtn: String { t("استيراد ملف .mobiledevicepairing", "Import .mobiledevicepairing") }
    var testVpnBtn: String { t("فحص LocalDevVPN (10.7.0.1)", "Test LocalDevVPN (10.7.0.1)") }
    var appleIdHeader: String { t("3. حساب Apple ID للتوقيع الذاتي (Keychain)", "3. On-Device Apple ID (Keychain)") }
    var saveCredsBtn: String { t("حفظ مشفر في Keychain", "Save to iOS Keychain") }
    var clearCredsBtn: String { t("مسح البيانات", "Clear") }

    // Settings
    var settingsTitle: String { t("الإعدادات", "Settings") }
    var languageLabel: String { t("لغة التطبيق", "App Language") }
    var notificationsHeader: String { t("تنبيهات انتهاء الـ 7 أيام", "7-Day Expiry Alerts") }
    var enableAlertsLabel: String { t("تفعيل تنبيهات قبل الانتهاء", "Notify before apps expire") }
    var diagnosticsHeader: String { t("معلومات المحرك المدمج", "Embedded Engine Diagnostics") }

    func formatHoursRemaining(_ hours: Double?) -> String {
        guard let hours = hours else { return "—" }
        if hours <= 0 {
            return expired
        }
        let totalMinutes = Int(hours * 60.0)
        let days = totalMinutes / (24 * 60)
        let remHours = (totalMinutes % (24 * 60)) / 60
        let remMins = totalMinutes % 60
        if isArabic {
            if days > 0 {
                return "\(days) يوم \(remHours) س"
            }
            if remHours > 0 {
                return "\(remHours) س \(remMins) د"
            }
            return "\(max(1, remMins)) د"
        } else {
            if days > 0 {
                return "\(days)d \(remHours)h"
            }
            if remHours > 0 {
                return "\(remHours)h \(remMins)m"
            }
            return "\(max(1, remMins))m"
        }
    }

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter
    }()

    func formatBytes(_ bytes: Int64) -> String {
        Self.byteFormatter.string(fromByteCount: bytes)
    }
}
