import SwiftUI
import UIKit

struct MainPlayerScreen: View {
    let request: PlaybackRequest
    var onClose: () -> Void

    var body: some View {
        PlaybackFlowView(
            request: request,
            hostKind: .mainApp,
            onClose: onClose,
            onReturnToChrome: {
                ChromeLauncher.returnToChrome(from: nil)
            },
            onHandoffToMainApp: nil,
            onGoHome: onClose
        )
        .ignoresSafeArea()
    }
}
