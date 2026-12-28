import LuttyComposite
import LuttyCore

/// Use the recording tracker and keyframe editor without coupling Core to a Composite project.
extension VideoCover {
    package init(_ cover: CompositeCover) {
        self.init(id: cover.id, start: cover.start, end: cover.end,
                  style: cover.style == .blur ? .blur : .solid, enabled: cover.enabled,
                  points: cover.points.map {
                      .init(seconds: $0.seconds, x: $0.rect.x, y: $0.rect.y,
                            width: $0.rect.width, height: $0.rect.height)
                  })
    }

    package var editable: CompositeCover {
        var cover = CompositeCover(sourceID: "video", start: start, end: end, rect: .full)
        cover.id = id
        cover.enabled = enabled
        cover.style = style == .blur ? .blur : .solid
        cover.points = points.map {
            .init(seconds: $0.seconds, rect: .init(x: $0.x, y: $0.y, width: $0.width, height: $0.height))
        }
        return cover
    }
}
