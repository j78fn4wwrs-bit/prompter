import AVKit
import SwiftUI

/// Wraps AVRoutePickerView for selecting an AirPlay / external display route.
struct AirPlayRoutePicker: UIViewRepresentable {
    var tintColor: UIColor = .label
    var activeTintColor: UIColor = .systemYellow

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = true
        picker.tintColor = tintColor
        picker.activeTintColor = activeTintColor
        picker.backgroundColor = .clear
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = tintColor
        uiView.activeTintColor = activeTintColor
    }
}
