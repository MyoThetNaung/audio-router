import AudioRouterCore
import Darwin
import Foundation

@main
enum AudioRouterMain {
    static func main() {
        if CommandLine.arguments.contains("--self-test") {
            exit(RouteSelfTest.run())
        }
        if CommandLine.arguments.contains("--hold-tap") {
            RouteSelfTest.holdUntilKilled()
        }
        if CommandLine.arguments.contains("--list-taps") {
            RouteSelfTest.listTaps()
            exit(0)
        }
        if let iconFlag = CommandLine.arguments.firstIndex(of: "--write-icon"),
           CommandLine.arguments.indices.contains(iconFlag + 1) {
            let directory = URL(fileURLWithPath: CommandLine.arguments[iconFlag + 1], isDirectory: true)
            do {
                let icns = try MainActor.assumeIsolated {
                    try SpeakerIconFile.writeIconSet(to: directory)
                }
                print(icns.path)
                exit(0)
            } catch {
                fputs("Could not write the speaker icon: \(error)\n", stderr)
                exit(1)
            }
        }
        AudioRouterLaunch.start()
    }
}
