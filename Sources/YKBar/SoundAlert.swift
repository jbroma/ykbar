import AppKit
import Foundation

/// Plays macOS system alert sounds without overlapping and supports gentle repeat chimes
/// while a YubiKey keeps waiting for touch.
final class SoundAlert {
    private var activeSound: NSSound?
    private var repeatTask: Task<Void, Never>?

    func playOnce(named name: String) {
        guard !name.isEmpty else { return }
        activeSound?.stop()
        let url = URL(fileURLWithPath: "/System/Library/Sounds/\(name).aiff")
        if let sound = NSSound(contentsOf: url, byReference: true) {
            sound.play()
            activeSound = sound
        } else if let named = NSSound(named: NSSound.Name(name)) {
            named.play()
            activeSound = named
        }
    }

    func startWaitingAlert(soundName: String, repeatSeconds: Int) {
        stop()
        guard !soundName.isEmpty else { return }
        playOnce(named: soundName)

        guard repeatSeconds > 0 else { return }
        repeatTask = Task { [weak self] in
            var remaining = 3
            while remaining > 0, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(repeatSeconds))
                guard !Task.isCancelled, let self else { return }
                self.playOnce(named: soundName)
                remaining -= 1
            }
        }
    }

    func stop() {
        repeatTask?.cancel()
        repeatTask = nil
    }
}
