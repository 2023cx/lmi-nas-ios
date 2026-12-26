import SwiftUI

// MARK: - 添加快捷入口（底部选择面板；对齐安卓 ShortcutPicker.java）

struct ShortcutPickerView: View {
    @ObservedObject var store: ShortcutStore
    let serviceItems: [HomeShortcutItem]
    let onOpen: (HomeShortcutItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var expanded: String?
    @State private var toast: String?

    private var pages: [HomeShortcutItem] {
        HomeShortcutItem.builtins.filter(matched)
    }

    private var services: [HomeShortcutItem] {
        serviceItems.filter(matched)
    }

    private func matched(_ it: HomeShortcutItem) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return true }
        return it.label.lowercased().contains(q)
            || it.desc.lowercased().contains(q)
            || it.id.lowercased().contains(q)
    }

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color(hex: 0xD8DDE5))
                .frame(width: 38, height: 4)
                .padding(.top, 9)

            HStack(spacing: 8) {
                Text("添加快捷入口")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(.palText)
                Spacer(minLength: 6)
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(.palMuted)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }
            .padding(.leading, 18)
            .padding(.trailing, 12)
            .padding(.top, 10)
            .padding(.bottom, 2)

            Text("点一下，再点「添加」放到首页 · 应用中心装好的服务也会列出")
                .font(.system(size: 11))
                .foregroundColor(.palMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.top, 2)
                .padding(.bottom, 8)

            searchBox

            ScrollView {
                LazyVStack(spacing: 0) {
                    if pages.isEmpty && services.isEmpty {
                        Text("没有匹配的应用")
                            .font(.system(size: 12))
                            .foregroundColor(.palMuted)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 26)
                    }
                    if !pages.isEmpty {
                        sectionHeader("系统应用")
                        ForEach(pages) { it in row(it) }
                    }
                    if !services.isEmpty {
                        sectionHeader("应用中心 · 已安装服务")
                        ForEach(services) { it in row(it) }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 2)
                .padding(.bottom, 8)
            }
            .frame(maxHeight: 430)

            Text("首页最多放 \(HomeShortcutItem.maxCount) 个 · 长按首页图标可移除")
                .font(.system(size: 10.5))
                .foregroundColor(.palMuted)
                .frame(maxWidth: .infinity)
                .padding(.top, 6)
                .padding(.bottom, 14)
        }
        .background(Color.white.ignoresSafeArea())
        .overlay(alignment: .bottom) {
            if let toast {
                AppToastView(text: toast).padding(.bottom, 52)
            }
        }
    }

    private var searchBox: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.palMuted)
            TextField("搜索应用", text: $query)
                .font(.system(size: 13.5))
                .foregroundColor(.palText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundColor(.palMuted)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 42)
        .background(Color(hex: 0xF6F8FC), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(Color.palLine, lineWidth: 0.8))
        .padding(.horizontal, 18)
        .padding(.top, 2)
        .padding(.bottom, 8)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11))
            .foregroundColor(.palMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }

    private func row(_ it: HomeShortcutItem) -> some View {
        let on = expanded == it.id
        let added = store.isSelected(it.id)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                ShortcutIconView(item: it, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(it.label)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.palText)
                        .lineLimit(1)
                    Text(it.desc)
                        .font(.system(size: 11))
                        .foregroundColor(.palMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if added && !on {
                    Text("已添加")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(.palOk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(hex: 0xE9F8EF),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else if !on {
                    Text("选择")
                        .font(.system(size: 11))
                        .foregroundColor(.palBlue)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                expanded = (expanded == it.id) ? nil : it.id
            }

            if on {
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
                            onOpen(it)
                        }
                    } label: {
                        Text("打开")
                            .font(.system(size: 12))
                            .foregroundColor(.palBlue)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 7)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(Color(hex: 0xBFD3CE), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)

                    Button {
                        toggle(it)
                    } label: {
                        Text(added ? "取消" : "添加")
                            .font(.system(size: 12, weight: added ? .regular : .bold))
                            .foregroundColor(added ? .palBad : .white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 7)
                            .background(
                                added ? Color.white : Color.palBlue,
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(added ? Color(hex: 0xEFC9C9) : Color.clear, lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 8)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous)
            .fill(on ? Color(hex: 0xF1F6FF) : Color.white))
        .padding(.bottom, 4)
    }

    private func toggle(_ it: HomeShortcutItem) {
        if store.isSelected(it.id) {
            store.remove(it.id)
            flash("已取消 \(it.label)")
        } else if store.add(it.id) {
            flash("已添加 \(it.label)")
        } else {
            flash("最多放 \(HomeShortcutItem.maxCount) 个，先取消一个")
        }
        expanded = nil
    }

    @MainActor private func flash(_ s: String) {
        toast = s
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if toast == s { toast = nil }
        }
    }
}