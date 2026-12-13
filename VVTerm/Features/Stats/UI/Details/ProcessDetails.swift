import SwiftUI

struct ProcessesSheet: View {
    let processes: [ProcessInfo]
    let processCount: Int
    let terminateProcess: ((ProcessInfo) async throws -> Void)?
    let loadProcesses: (() async throws -> [ProcessInfo])?

    @State private var loadedProcesses: [ProcessInfo] = []
    @State private var searchText = ""
    @State private var sortOption: ProcessSortOption = .cpu
    @State private var filterOption: ProcessFilterOption = .all
    @State private var isLoadingProcesses = false
    @State private var selectedProcess: ProcessInfo?
    @State private var pendingKill: ProcessInfo?
    @State private var killingPID: Int?
    @State private var errorMessage = ""
    @State private var showingError = false

    var body: some View {
        sheetContent
            .confirmationDialog(
                String(localized: "Kill Process?"),
                isPresented: Binding(
                    get: { pendingKill != nil },
                    set: { if !$0 { pendingKill = nil } }
                ),
                presenting: pendingKill
            ) { process in
                Button(String(localized: "Kill"), role: .destructive) {
                    Task {
                        await kill(process)
                    }
                }
            } message: { process in
                Text(String(format: String(localized: "Send SIGTERM to %@ (PID %lld)."), process.name, Int64(process.pid)))
            }
            .alert(String(localized: "Could Not Kill Process"), isPresented: $showingError) {
                Button(String(localized: "OK"), role: .cancel) {}
            } message: {
                Text(errorMessage)
            }
            .statsDetailPresentation(item: $selectedProcess) { process in
                ProcessDetailsSheet(process: process)
            }
            .onAppear {
                if loadedProcesses.isEmpty {
                    loadedProcesses = processes
                }
                Task {
                    await loadFullProcessesIfNeeded()
                }
            }
            .onChange(of: processes.map(\.pid)) { _ in
                guard !isLoadingProcesses else { return }
                loadedProcesses = processes
            }
            .adaptiveSoftScrollEdges()
    }

    @ViewBuilder
    private var sheetContent: some View {
        #if os(macOS)
        StatsDetailShell(
            String(localized: "Processes"),
            systemImage: "list.bullet.rectangle",
            tint: .purple
        ) {
            processControlsMenu
        } content: {
            VStack(spacing: 0) {
                StatsSearchField(prompt: String(localized: "Search Processes"), text: $searchText)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                Divider()
                processList
            }
        }
        #else
        NavigationStack {
            processList
            .navigationTitle(Text("Processes"))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: Text("Search Processes"))
            .toolbar {
                ToolbarItem(placement: controlsPlacement) {
                    processControlsMenu
                }
            }
            .statsSheetCloseToolbar()
        }
        #endif
    }

    private var processList: some View {
        List {
            Section(footer: ProcessListFooter(
                visibleCount: visibleProcesses.count,
                totalCount: loadedProcesses.count,
                processCount: processCount,
                isFiltered: isFiltered
            )) {
                if isLoadingProcesses {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text(String(localized: "Loading processes"))
                            .foregroundStyle(.secondary)
                    }
                }

                if visibleProcesses.isEmpty, !isLoadingProcesses {
                    EmptyProcessListRow(isFiltered: isFiltered)
                }

                ForEach(visibleProcesses) { process in
                    Button {
                        selectedProcess = process
                    } label: {
                        ProcessSheetRow(
                            process: process,
                            isKilling: killingPID == process.pid
                        )
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if terminateProcess != nil {
                            Button(role: .destructive) {
                                pendingKill = process
                            } label: {
                                Label(String(localized: "Kill"), systemImage: "xmark.octagon")
                            }
                            .disabled(killingPID == process.pid)
                        }
                    }
                }
            }
        }
    }

    private var processControlsMenu: some View {
        Menu {
            Picker(String(localized: "Sort By"), selection: $sortOption) {
                ForEach(ProcessSortOption.allCases) { option in
                    Label(option.title, systemImage: option.systemImage)
                        .tag(option)
                }
            }

            Picker(String(localized: "Filter"), selection: $filterOption) {
                ForEach(ProcessFilterOption.allCases) { option in
                    Label(option.title, systemImage: option.systemImage)
                        .tag(option)
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 16, weight: .semibold))
        }
        .accessibilityLabel(Text("Sort and Filter"))
    }

    private var controlsPlacement: ToolbarItemPlacement {
        #if os(iOS)
        .topBarLeading
        #else
        .automatic
        #endif
    }

    private var isFiltered: Bool {
        !normalizedSearchText.isEmpty || filterOption != .all
    }

    private var normalizedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var visibleProcesses: [ProcessInfo] {
        let query = normalizedSearchText
        var result = loadedProcesses.filter { process in
            filterOption.includes(process)
        }

        if !query.isEmpty {
            result = result.filter { process in
                process.matches(query)
            }
        }

        return result.sorted { lhs, rhs in
            sortOption.areInIncreasingOrder(lhs, rhs)
        }
    }

    private func loadFullProcessesIfNeeded() async {
        guard let loadProcesses else { return }

        isLoadingProcesses = true
        defer { isLoadingProcesses = false }

        do {
            let loadedProcesses = try await loadProcesses()
            if !loadedProcesses.isEmpty {
                self.loadedProcesses = loadedProcesses
            }
        } catch {
            errorMessage = error.localizedDescription
            showingError = true
        }
    }

    private func kill(_ process: ProcessInfo) async {
        guard let terminateProcess else { return }

        pendingKill = nil
        killingPID = process.pid
        defer { killingPID = nil }

        do {
            try await terminateProcess(process)
            loadedProcesses.removeAll { $0.pid == process.pid }
        } catch {
            errorMessage = error.localizedDescription
            showingError = true
        }
    }
}
