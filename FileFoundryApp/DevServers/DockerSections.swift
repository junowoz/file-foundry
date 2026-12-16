import SwiftUI

/// The Docker part of the Dev Servers list: things nobody is using, each deleted only after the user confirms.
struct DockerSections: View {
    @ObservedObject var model: DevServersModel

    var body: some View {
        switch model.docker {
        case .absent:
            EmptyView()
        case .notRunning:
            Section("Docker") {
                Text("Docker is not running").foregroundStyle(.secondary)
            }
        case .failed(let reason):
            Section("Docker") {
                HStack(spacing: RackLayout.m) {
                    Text(reason).foregroundStyle(.secondary).lineLimit(2)
                    Spacer(minLength: RackLayout.s)
                    Button("Try Again") { Task { await model.rescan() } }.controlSize(.small)
                }
            }
        case .inventory(let inventory):
            if !inventory.containers.isEmpty {
                Section {
                    ForEach(inventory.containers, id: \.id) { containerRow($0) }
                } header: {
                    header("Stopped Containers", button: "Delete All", label: "Delete all stopped containers",
                           items: inventory.containers.map(DockerItem.container))
                }
            }
            if !inventory.volumes.isEmpty {
                Section {
                    ForEach(inventory.volumes, id: \.name) { volumeRow($0) }
                } header: {
                    header("Unused Volumes", button: "Delete Anonymous", label: "Delete all anonymous volumes",
                           items: model.anonymousVolumes.map(DockerItem.volume))
                }
            }
            if !inventory.images.isEmpty {
                Section {
                    ForEach(inventory.images, id: \.removeTarget) { imageRow($0) }
                } header: {
                    header("Unused Images", button: "Delete All", label: "Delete all unused images",
                           items: inventory.images.map(DockerItem.image))
                }
            }
            if let cache = inventory.cache {
                Section("Build Cache") { cacheRow(cache) }
            }
        }
    }

    private func header(_ title: String, button: String, label: String, items: [DockerItem]) -> some View {
        HStack {
            Text(title)
            Spacer()
            Button(button) { model.requestDockerDeletion(items) }
                .controlSize(.small)
                .disabled(items.isEmpty || !model.dockerDeleting.isEmpty)
                .accessibilityLabel(label)
        }
    }

    private func containerRow(_ container: DockerContainer) -> some View {
        let item = DockerItem.container(container)
        return dockerRow(item, title: container.name, subtitle: container.image, trailing: container.detail,
                         tag: nil, label: "Delete container \\(container.name)")
    }

    private func volumeRow(_ volume: DockerVolume) -> some View {
        let item = DockerItem.volume(volume)
        return dockerRow(item, title: volume.displayName, subtitle: nil, trailing: DockerFormat.size(volume.bytes),
                         tag: volume.isAnonymous ? "Anonymous" : nil, label: "Delete volume \\(volume.displayName)")
    }

    private func imageRow(_ image: DockerImage) -> some View {
        dockerRow(.image(image), title: image.displayName, subtitle: nil, trailing: DockerFormat.size(image.bytes),
                  tag: nil, label: "Delete image \\(image.displayName)")
    }

    private func cacheRow(_ cache: DockerBuildCache) -> some View {
        dockerRow(.cache(cache), title: "Unused build cache", subtitle: "Up to \\(DockerFormat.size(cache.bytes))",
                  trailing: DockerFormat.size(cache.bytes), tag: nil, label: "Delete build cache")
    }

    private func dockerRow(_ item: DockerItem, title: String, subtitle: String?, trailing: String,
                           tag: String?, label: String) -> some View {
        HStack(spacing: RackLayout.m) {
            VStack(alignment: .leading, spacing: RackLayout.xs) {
                HStack(spacing: RackLayout.s) {
                    Text(title).lineLimit(1).truncationMode(.middle)
                    if let tag { CleanerTag(text: tag) }
                }
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: RackLayout.s)
            Text(trailing).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            Button("Delete") { model.requestDockerDeletion([item]) }
                .controlSize(.small)
                .disabled(!model.dockerDeleting.isEmpty)
                .accessibilityLabel(label)
        }
        .padding(.vertical, RackLayout.xs)
    }
}
