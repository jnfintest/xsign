import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $model.selectedTab) {
                ReposView().tag(AppTab.repos).toolbar(.hidden, for: .tabBar)
                AppsView().tag(AppTab.apps).toolbar(.hidden, for: .tabBar)
                HomeView().tag(AppTab.home).toolbar(.hidden, for: .tabBar)
                LibraryView().tag(AppTab.library).toolbar(.hidden, for: .tabBar)
                SettingsView().tag(AppTab.settings).toolbar(.hidden, for: .tabBar)
            }
            // Content fades out behind the tab bar instead of showing around it.
            LinearGradient(colors: [Theme.page.opacity(0), Theme.page], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .bottom)
                .frame(height: 96)
                .allowsHitTesting(false)
            FloatingTabBar(selection: $model.selectedTab, badges: [.home: model.pendingUpdates.count])
        }
        .ignoresSafeArea(.keyboard)
    }
}

/// Tab bar floating above the content.
struct FloatingTabBar: View {
    @Binding var selection: AppTab
    var badges: [AppTab: Int] = [:]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                let count = badges[tab] ?? 0
                Button {
                    if selection != tab { Haptics.tap() }
                    selection = tab
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 18, weight: .semibold))
                            .overlay(alignment: .topTrailing) {
                                if count > 0 { badge(count) }
                            }
                            .frame(width: 52, height: 32)
                            .background(selection == tab ? Theme.accentTint : .clear, in: Capsule())
                        Text(tab.title)
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .foregroundStyle(selection == tab ? Theme.accentText : Color.primary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(count > 0 ? "\(tab.title), \(count.counted("update"))" : tab.title)
                .accessibilityAddTraits(selection == tab ? .isSelected : [])
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(4)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Theme.stroke))
        .shadow(color: .black.opacity(0.18), radius: 16, y: 8)
        .padding(.horizontal, 16)
        .padding(.bottom, 2)
    }

    private func badge(_ count: Int) -> some View {
        Text("\(count)")
            .font(.caption2.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .frame(minWidth: 17, minHeight: 17)
            .background(Theme.accent, in: Capsule())
            .fixedSize()
            .offset(x: 12, y: -7)
    }
}
