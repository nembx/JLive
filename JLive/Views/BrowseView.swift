import SwiftUI
import UIKit
import JLiveCore

struct BrowseView: View {
    let service: LiveService
    let isSearch: Bool
    @State private var model: BrowseModel
    @State private var showingAddRoom = false
    @State private var showingSearch = false
    @State private var showingDouyinLogin = false
    @State private var categoryPlatform: LivePlatform?
    @State private var searchText = ""
    @State private var directRoom: LiveRoom?
    @State private var pendingDirectRoom: LiveRoom?
    @FocusState private var searchFocused: Bool
    @Environment(\.dismiss) private var dismiss
    private let douyinSession = DouyinSession.shared

    init(service: LiveService, isSearch: Bool) {
        self.service = service
        self.isSearch = isSearch
        _model = State(initialValue: BrowseModel(service: service, platform: isSearch ? nil : .bilibili))
    }

    var body: some View {
        Group {
            if isSearch { page }
            else {
                NavigationStack {
                    page.navigationDestination(isPresented: $showingSearch) {
                        BrowseView(service: service, isSearch: true)
                    }
                }
            }
        }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: JLiveLayout.sectionSpacing) {
                if isSearch { searchField.padding(.horizontal, JLiveLayout.pageInset) }
                else { header.padding(.horizontal, JLiveLayout.pageInset) }
                PlatformPicker(selection: $model.selectedPlatform, allowsAll: isSearch)
                if !isSearch { categoryPicker.padding(.horizontal, JLiveLayout.pageInset) }
                content.padding(.horizontal, JLiveLayout.pageInset)
            }
            .padding(.top, 12).padding(.bottom, 24)
        }
        .background(JLiveTheme.background)
        .scrollDismissesKeyboard(.interactively)
        .toolbar(isSearch ? .visible : .hidden, for: .navigationBar)
        .toolbar(isSearch ? .hidden : .automatic, for: .tabBar)
        .navigationTitle(isSearch ? "搜索" : "")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isSearch)
        .toolbar {
            if isSearch {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { searchFocused = false; dismiss() }
                        .accessibilityIdentifier("cancelSearch")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { searchFocused = false; showingAddRoom = true } label: { Image(systemName: "link") }
                        .accessibilityLabel("打开直播间链接")
                }
            }
        }
        .refreshable { await model.refresh(isSearch: isSearch) }
        .task(id: model.requestKey) { await model.loadIfNeeded(isSearch: isSearch) }
        .task {
            if isSearch {
                try? await Task.sleep(for: .milliseconds(200))
                if !Task.isCancelled { searchFocused = true }
            }
        }
        .onDisappear { searchFocused = false }
        .onChange(of: douyinSession.revision) {
            model.clearCache()
            if isSearch && !model.keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Task { await model.load(isSearch: true) }
            }
        }
        .sheet(isPresented: $showingDouyinLogin) {
            DouyinLoginView(service: service)
        }
        .sheet(item: $categoryPlatform) { platform in
            CategoriesView(platform: platform, service: service, selection: model.selectedCategory) { category in
                model.selectedCategory = category
            }
        }
        .sheet(isPresented: $showingAddRoom, onDismiss: {
            if let room = pendingDirectRoom {
                pendingDirectRoom = nil
                directRoom = room
            }
        }) {
            AddRoomSheet(service: service) { room in pendingDirectRoom = room }
                .presentationDetents([.medium, .large])
        }
        .navigationDestination(item: $directRoom) { room in RoomDetailView(room: room, service: service) }
    }

    private var categoryPicker: some View {
        HStack {
            Button { model.selectedCategory = nil } label: {
                Text("推荐").font(.subheadline.weight(model.selectedCategory == nil ? .bold : .regular))
                    .foregroundStyle(model.selectedCategory == nil ? JLiveTheme.accent : Color.secondary)
                    .frame(minHeight: 44)
            }.buttonStyle(.plain)
            Spacer()
            Button { categoryPlatform = model.selectedPlatform } label: {
                HStack(spacing: 8) {
                    Image(systemName: "square.grid.2x2")
                    Text(model.selectedCategory?.name ?? "浏览分区").lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption)
                }
                .font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: 44)
                .background(JLiveTheme.surface, in: Capsule())
            }
            .buttonStyle(.plain).accessibilityIdentifier("browseCategories")
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            HStack(spacing: 7) {
                Image("BrandMark").resizable().frame(width: 42, height: 42).clipShape(RoundedRectangle(cornerRadius: 12))
                Text("JLive").font(.system(size: 34, weight: .heavy, design: .rounded))
            }
            Spacer()
            HStack(spacing: JLiveLayout.itemSpacing) {
                CircleIconButton(symbol: "magnifyingglass", label: "搜索直播") { showingSearch = true }
                CircleIconButton(symbol: "link", label: "打开直播间链接") { showingAddRoom = true }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: JLiveLayout.itemSpacing) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索主播或直播间", text: $searchText)
                .font(.subheadline).submitLabel(.search).autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($searchFocused)
                .accessibilityIdentifier("searchField")
                .onSubmit { submitSearch() }
            if !searchText.isEmpty {
                Button { searchText = ""; model.keyword = ""; searchFocused = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 32, height: 44)
                }
                    .accessibilityLabel("清空搜索")
            }
            Button("搜索", action: submitSearch)
                .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                .disabled(searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("submitSearch")
        }
        .padding(.horizontal, JLiveLayout.cardInset).padding(.vertical, 4)
        .background(JLiveTheme.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private func submitSearch() {
        searchFocused = false
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if model.keyword == keyword { Task { await model.load(isSearch: true) } }
        else { model.keyword = keyword }
    }

    @ViewBuilder private var content: some View {
        if isSearch && model.keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if model.selectedPlatform == .douyin && !douyinSession.isLoggedIn {
                VStack(spacing: JLiveLayout.itemSpacing) {
                    Image(systemName: "person.crop.circle.badge.exclamationmark")
                        .font(.system(size: 36, weight: .light)).foregroundStyle(JLiveTheme.accent)
                        .frame(width: 82, height: 82).background(JLiveTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 24))
                    Text("登录抖音后可搜索直播间").font(.headline)
                    Text("也可点右上角通过链接或房间号打开").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button {
                        searchFocused = false
                        showingDouyinLogin = true
                    } label: {
                        Text("登录抖音").font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 20).frame(minHeight: 36)
                    }
                    .buttonStyle(.borderedProminent).tint(JLiveTheme.color(.douyin))
                    .padding(.top, 4)
                    .accessibilityIdentifier("douyinSearchLogin")
                }
                .padding(30).frame(maxWidth: .infinity).padding(.vertical, 40)
                .contentShape(Rectangle()).onTapGesture { searchFocused = false }
            } else {
                EmptyState(symbol: "magnifyingglass", title: "输入关键词搜索")
                    .contentShape(Rectangle()).onTapGesture { searchFocused = false }
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(isSearch ? "搜索结果" : (model.selectedCategory?.name ?? "正在直播")).font(.system(size: 19, weight: .bold))
                    Spacer()
                    // The list stays on screen while it is updated; pull-to-refresh already shows its own indicator.
                    if model.isLoading && !model.rooms.isEmpty && !model.isRefreshing {
                        ProgressView().controlSize(.small)
                    } else if !model.rooms.isEmpty {
                        Text("\(model.rooms.count) 个直播间").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !model.issues.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(model.issues) { issue in
                            Text("\(issue.platform.name)：\(issue.message)").font(.caption).foregroundStyle(.secondary)
                            if issue.platform == .douyin && issue.requiresLogin {
                                Button(douyinSession.isLoggedIn ? "重新登录抖音" : "登录抖音") {
                                    searchFocused = false
                                    showingDouyinLogin = true
                                }
                                .font(.subheadline.weight(.semibold))
                                .accessibilityIdentifier("douyinSearchLogin")
                            }
                            if isSearch && issue.platform == .douyin, let url = douyinWebSearchURL {
                                Link("在抖音官网搜索", destination: url).font(.caption)
                            }
                        }
                        Button("重新加载") { Task { await model.load(isSearch: isSearch) } }.font(.caption.bold())
                    }
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(JLiveTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                }
                if model.isLoading && model.rooms.isEmpty {
                    ProgressView("加载中…").frame(maxWidth: .infinity).padding(.vertical, 70)
                        .accessibilityIdentifier("roomListLoading")
                } else if model.hasLoaded && model.rooms.isEmpty {
                    EmptyState(symbol: "antenna.radiowaves.left.and.right", title: model.issues.isEmpty ? "没有找到直播间" : "暂时无法加载")
                }
                if let error = model.errorMessage {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                    Button("重试") { Task { await model.load(isSearch: isSearch) } }
                }
                RoomGrid(rooms: model.rooms, service: service)
                if model.hasMore {
                    Button { Task { await model.loadMore(isSearch: isSearch) } } label: {
                        HStack {
                            if model.isLoadingMore { ProgressView() }
                            Text(model.isLoadingMore ? "加载中…" : "加载更多")
                        }
                        .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(14)
                    }
                    .disabled(model.isLoadingMore).background(JLiveTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }
    private var douyinWebSearchURL: URL? {
        let base = URL(string: "https://www.douyin.com/search/")!
        var url = URLComponents(url: base.appendingPathComponent(model.keyword), resolvingAgainstBaseURL: false)
        url?.queryItems = [URLQueryItem(name: "type", value: "live")]
        return url?.url
    }
}

struct AddRoomSheet: View {
    let service: LiveService
    let onOpen: (LiveRoom) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var platform = LivePlatform.bilibili
    @State private var error: String?
    @State private var isResolving = false
    @State private var resolveTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(alignment: .top, spacing: 8) {
                        TextField("粘贴直播间链接、分享口令或房间号", text: $text, axis: .vertical)
                            .lineLimit(1...4)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .disabled(isResolving)
                            .accessibilityIdentifier("roomLinkInput")
                            .onSubmit { openRoom() }
                        Button("粘贴") { pasteFromClipboard() }
                            .buttonStyle(.borderless)
                            .disabled(isResolving)
                            .accessibilityIdentifier("pasteRoomLink")
                    }
                    Picker("房间号所属平台", selection: $platform) {
                        ForEach(LivePlatform.allCases) { Text($0.name).tag($0) }
                    }
                    .disabled(isResolving)
                } header: {
                    Text("直播间链接或房间号")
                } footer: {
                    Text("支持直接粘贴各平台直播间链接、分享口令或短链，会自动识别平台；仅输入纯房间号时按所选平台打开。")
                }
                if let error {
                    Text(error).foregroundStyle(.red).font(.caption)
                        .accessibilityIdentifier("roomLinkError")
                }
                Section {
                    Button { openRoom() } label: {
                        HStack(spacing: 8) {
                            if isResolving { ProgressView().controlSize(.small) }
                            Text(isResolving ? "正在解析链接…" : "打开直播间")
                        }
                    }
                    .disabled(isResolving || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("openRoomLink")
                }
            }
            .navigationTitle("打开直播间").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.accessibilityIdentifier("cancelRoomLink")
                }
            }
            .onChange(of: text) { error = nil }
            .onChange(of: platform) { error = nil }
            .onDisappear { resolveTask?.cancel() }
        }
    }

    private func pasteFromClipboard() {
        guard let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !pasted.isEmpty else {
            error = "剪贴板里没有可粘贴的内容。"
            return
        }
        text = pasted
        error = nil
    }

    private func openRoom() {
        guard !isResolving else { return }
        let input = text
        let selectedPlatform = platform
        error = nil
        isResolving = true
        resolveTask?.cancel()
        resolveTask = Task {
            defer { isResolving = false }
            do {
                let room = try await service.resolveRoomLink(input, platform: selectedPlatform)
                guard !Task.isCancelled else { return }
                onOpen(room)
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
