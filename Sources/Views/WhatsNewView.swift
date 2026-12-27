//
//  WhatsNewView.swift
//  BatKill
//
//  The one-shot update overview window (v0.2.9, AC-901~905). Two modes share
//  this view: `.updated` (scenario A — shown once after the app was updated)
//  and `.available` (scenario B — shown once per remote version when a new
//  release is found). Layout and copy follow `design-spec.md` §2 and the
//  `update-notes-matrix.md` authority table.
//

import SwiftUI

struct WhatsNewView: View {

    enum Mode {
        /// Post-update overview (AC-901): title "已更新到 vX", single close button.
        case updated
        /// New version found (AC-902): title "发现新版本 vX", Update Now + Later.
        case available
    }

    @ObservedObject var lm: LocalizationManager

    /// Version being presented (current version in `.updated`, remote in `.available`).
    let version: String
    let mode: Mode
    /// Built-in bilingual notes (nil when the version is not in the table).
    let notes: LocalizedUpdateNotes?
    /// GitHub release body, used as plain-text fallback in `.available` mode.
    let fallbackBody: String?

    /// "Update Now" tapped (`.available` only): caller closes the window,
    /// records the notified version and starts the download.
    var onUpdate: (() -> Void)?
    /// Window is closing by any path (button / ⌘W / red light handled by the
    /// caller's delegate); this button-level close writes the memory key and
    /// closes the window.
    var onClose: () -> Void

    /// Measured height of the notes content. A `ScrollView` has no intrinsic
    /// height, so without this the hosting controller would fit the window to
    /// a zero-height scroll area and the notes would overflow the frame
    /// (verified on-device). The measured height drives the scroll frame up to
    /// the cap; longer content scrolls.
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title3)
                .fontWeight(.semibold)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let sections = currentSections {
                        sectionView(title: lm.translate("What's New", "新增"),
                                    items: sections.added)
                        sectionView(title: lm.translate("Improved", "优化"),
                                    items: sections.improved)
                        sectionView(title: lm.translate("Fixed", "修复"),
                                    items: sections.fixed)
                    } else if let body = fallbackBody, !body.isEmpty {
                        Text(body)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(lm.translate(UpdateNotes.genericFallbackEn,
                                          UpdateNotes.genericFallbackZh))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: NotesHeightKey.self,
                                               value: proxy.size.height)
                    }
                )
                .onPreferenceChange(NotesHeightKey.self) { contentHeight = $0 }
            }
            .frame(height: min(max(contentHeight, 1), 360))

            Divider()

            HStack {
                Spacer()
                switch mode {
                case .updated:
                    Button(lm.translate("Close", "关闭")) { onClose() }
                        .keyboardShortcut(.defaultAction)
                case .available:
                    Button(lm.translate("Later", "稍后")) { onClose() }
                    Button(lm.translate("Update Now", "立即更新")) { onUpdate?() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding()
        .frame(width: 400)
    }

    /// Carries the measured notes height out of the scroll view (see `contentHeight`).
    private struct NotesHeightKey: PreferenceKey {
        static var defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value = max(value, nextValue())
        }
    }

    private var title: String {
        switch mode {
        case .updated:
            return lm.translate("BatKill was updated to v\(version)",
                                "BatKill 已更新到 v\(version)")
        case .available:
            return lm.translate("New version available: v\(version)",
                                "发现新版本 v\(version)")
        }
    }

    private var currentSections: UpdateNoteSections? {
        guard let notes else { return nil }
        return lm.currentLanguage == .chinese ? notes.zh : notes.en
    }

    @ViewBuilder
    private func sectionView(title: String, items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.secondary)
                ForEach(items, id: \.self) { item in
                    HStack(alignment: .top, spacing: 6) {
                        Text("•")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text(item)
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }
}
