import SwiftUI

/// Dev Servers rack: development servers that were left running, and the daily cleanup for the ones Claude Code started.
struct DevServersRootView: View {
    @ObservedObject var model: DevServersModel

    var body: some View {
        VStack(spacing: 0) {
            scheduleRow
            Divider()
            content
            statusBar
        }
        .navigationTitle("Dev Servers")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { Task { await model.rescan() } } label: { Label("Rescan", systemImage: "arrow.clockwise") }
                    .help("Look again for running servers")
                    .disabled(model.scanning)
            }
        }
        .task {
            model.refreshSchedule()
            await model.rescan()
        }
        .alert("Close \(model.pendingManualClose?.name ?? "Server")?",
               isPresented: Binding(get: { model.pendingManualClose != nil },
                                    set: { if !$0 { model.pendingManualClose = nil } })) {
            Button("Close", role: .destructive) { model.confirmManualClose() }
            Button("Cancel", role: .cancel) { model.pendingManualClose = nil }
        } message: {
            Text("This closes it and everything it started. It cannot be undone.")
        }
    }

    private var scheduleRow: some View {
        VStack(alignment: .leading, spacing: RackLayout.xs) {
            Toggle("Close forgotten servers every day",
                   isOn: Binding(get: { model.scheduleOn }, set: { model.setSchedule($0) }))
            Text("Runs at 1:00 PM. Only closes servers started by Claude Code that have been open for over 24 hours and have nothing connected.")
                .font(.callout).foregroundStyle(.secondary)
            if model.needsApproval {
                HStack(spacing: RackLayout.s) {
                    Text("Allow File Foundry in Login Items to turn this on.").font(.callout)
                    Button("Open Login Items Settings") { model.openLoginItemsSettings() }.controlSize(.small)
                }
            }
            if let error = model.scheduleError {
                Text(error).font(.callout).foregroundStyle(.red).lineLimit(3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, RackLayout.l).padding(.vertical, RackLayout.m)
    }

    @ViewBuilder private var content: some View {
        if !model.hasScanned {
            VStack(spacing: RackLayout.m) { ProgressView(); Text("Looking for servers…").foregroundStyle(.secondary) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = model.scanError {
            RackEmptyState(symbol: "exclamationmark.triangle", title: "Could Not Look for Servers", message: error,
                           primaryTitle: "Try Again", primarySymbol: "arrow.clockwise",
                           primaryAction: { Task { await model.rescan() } })
        } else if model.servers.isEmpty {
            RackEmptyState(symbol: "server.rack", title: "No Forgotten Servers",
                           message: "No development servers have been left running for over a day.")
        } else {
            List {
                if !model.leftByClaude.isEmpty {
                    Section("Left by Claude Code") { ForEach(model.leftByClaude) { row($0) } }
                }
                if !model.inFolders.isEmpty {
                    Section("In Your Folders") { ForEach(model.inFolders) { row($0) } }
                }
            }
            .listStyle(.inset)
        }
    }

    private func row(_ server: ForgottenServer) -> some View {
        HStack(spacing: RackLayout.m) {
            VStack(alignment: .leading, spacing: RackLayout.xs) {
                Text(server.name).lineLimit(1)
                Text(DevServerFormat.folder(server.folder, home: model.home))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: RackLayout.s)
            if server.status == .inUse { CleanerTag(text: "In use", color: .orange) }
            Text(DevServerFormat.ports(server.ports)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                .help(server.ports.map(String.init).joined(separator: ", "))
            Text(DevServerFormat.age(server.age)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                .frame(minWidth: 64, alignment: .trailing)
            Button("Close") { model.requestClose(server) }
                .controlSize(.small)
                .disabled(server.status == .inUse || model.closing.contains(server.id))
        }
        .padding(.vertical, RackLayout.xs)
    }

    private var statusBar: some View {
        let count = model.servers.count
        let text = model.message ?? (model.scanning ? "Looking for servers…" : "\(count) \(count == 1 ? "server" : "servers")")
        return RackStatusBar(status: text) {
            Button("Close All") { model.closeAllLeftByClaude() }
                .buttonStyle(.borderedProminent).controlSize(.small)
                .disabled(model.closableAutomatic.isEmpty)
                .help("Closes the servers under Left by Claude Code. It cannot be undone.")
        }
    }
}
