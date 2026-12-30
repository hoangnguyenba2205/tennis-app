import Foundation

/// Ngôn ngữ đang dùng cho mọi chữ hiện ra. App đặt lại khi người dùng đổi trong Cài đặt.
public enum AppLanguage: String, CaseIterable, Sendable {
    case vi, en
    nonisolated(unsafe) public static var current = AppLanguage.vi
    public var locale: Locale { Locale(identifier: self == .vi ? "vi_VN" : "en_US") }
}

public func tr(_ vi: String, _ en: String) -> String { AppLanguage.current == .vi ? vi : en }
