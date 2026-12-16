import AVFoundation
import SwiftUI

/// What an output is. Each kind has its own family of colors; each output of a kind its own shade.
enum OutputKind: String, Codable, Hashable {
    case speaker, bluetooth, wired, usb, airPlay, carPlay, other

    init(_ port: AVAudioSession.Port?) {
        switch port {
        case .builtInSpeaker?, .builtInReceiver?: self = .speaker
        case .bluetoothA2DP?, .bluetoothLE?, .bluetoothHFP?: self = .bluetooth
        case .headphones?, .lineOut?: self = .wired
        case .usbAudio?: self = .usb
        case .carAudio?: self = .carPlay
        case .airPlay?: self = .airPlay
        default: self = .other   // HDMI, unknown
        }
    }

    /// The kind's hues (0…1 around the color wheel).
    private var hues: ClosedRange<Double> {
        switch self {
        case .wired: 0.05...0.11      // orange
        case .other: 0.12...0.17      // yellow
        case .usb: 0.24...0.36        // green
        case .speaker: 0.40...0.50    // teal
        case .bluetooth: 0.53...0.62  // blue (not indigo: dark text)
        case .airPlay: 0.72...0.82    // purple
        case .carPlay: 0.88...0.95    // pink
        }
    }

    /// The color of the `index`th output of this kind (in the order they were first seen): the
    /// first sits in the middle of the kind's hues, the next ones at its ends, then in between;
    /// saturation varies too, so neighbours differ. Saturation stays low enough for colored text
    /// to read on the dark background.
    func color(index: Int) -> Color {
        let places = [0.5, 0.0, 1.0, 0.25, 0.75]
        let place = index < places.count ? places[index]
            : (0.125 + Double(index) * 0.618_034).truncatingRemainder(dividingBy: 1)
        let hue = hues.lowerBound + (hues.upperBound - hues.lowerBound) * place
        let saturation = [0.62, 0.45, 0.70, 0.38][index % 4]
        return Color(hue: hue, saturation: saturation, brightness: 0.95)
    }
}

/// An output's place among the outputs of its kind, which picks its color.
struct OutputSlot: Codable, Hashable {
    var kind: OutputKind
    var index: Int

    var color: Color { kind.color(index: index) }
}
