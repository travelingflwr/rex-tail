import SwiftUI

final class PanelModel: ObservableObject {
    @Published var status = ""
    /// Set by the panel controller: widen (positive) or narrow the panel, in points.
    var resize: ((CGFloat) -> Void)?
    @Published var pinned = false
    var togglePin: (() -> Void)?
    let weather = WeatherModel()
    let agents = AgentsModel()
    let hosts = HostsModel()
}

struct PanelView: View {
    @ObservedObject var model: PanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Rex's Tail")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button { model.togglePin?() } label: {
                    Image(systemName: model.pinned ? "pin.fill" : "pin")
                        .font(.system(size: 12, weight: .semibold))
                        .rotationEffect(.degrees(model.pinned ? 0 : 45))
                        .foregroundStyle(model.pinned ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(model.pinned ? "Unpin: tuck into the edge drawer" : "Pin: keep it open beside Rex")
            }
            .padding(.horizontal, 4)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 12) {
                    WeatherWidget(model: model.weather)
                    AgentsWidget(model: model.agents)
                    HostsWidget(model: model.hosts)
                }
            }

            Spacer(minLength: 0)

            Text(model.status)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 4)
        }
        .padding(.horizontal, 12)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .leading) { ResizeEdge(model: model) }
    }
}

/// The panel's left edge: drag it to make the panel wider or narrower.
private struct ResizeEdge: View {
    let model: PanelModel
    @State private var lastX: CGFloat?

    var body: some View {
        Color.clear
            .frame(width: 6)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { _ in
                    // Screen coordinates: the panel itself moves while it resizes.
                    let x = NSEvent.mouseLocation.x
                    if let last = lastX { model.resize?(last - x) }
                    lastX = x
                }
                .onEnded { _ in lastX = nil })
    }
}

struct WidgetCard<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 12, weight: .semibold))
            content
                .font(.system(size: 12))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
