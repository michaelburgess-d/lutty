import LuttyCore
import LuttyGeneration

extension GenerationKind {
    var noun: String {
        switch self {
        case .image: "an image"
        case .video: "a video"
        case .svg: "SVG artwork"
        }
    }
}
