import Foundation
import WhatsANEHostCore

let arguments = Array(CommandLine.arguments.dropFirst())

func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

do {
    switch arguments.first {
    case "--version":
        print(HostProtocol.hostVersion)
    case "status":
        runStatus()
    case "allow":
        guard let id = option("--extension-id") else { throw CommandError.usage("allow --extension-id <id>") }
        try runAllow(extensionID: id)
    case "prepare":
        guard let model = option("--model") else { throw CommandError.usage("prepare --model <variant> [--compute neuralEngine|all]") }
        try await runPrepare(model: model, compute: option("--compute"))
    case "adopt":
        guard let models = option("--models"), let model = option("--model") else {
            throw CommandError.usage("adopt --models <dir> --model <variant>")
        }
        try runAdopt(models: models, model: model)
    case "register":
        guard let name = option("--name"), let directory = option("--directory") else {
            throw CommandError.usage("register --name <host name> --directory <NativeMessagingHosts dir>")
        }
        try runRegister(name: name, directory: directory)
    default:
        await runHost(origin: arguments.first)
    }
} catch CommandError.usage(let text) {
    note("usage: whatsane-host \(text)")
    exit(64)
} catch CommandError.failed(let text) {
    note("whatsane-host: \(text)")
    exit(1)
} catch {
    note("whatsane-host: \(error)")
    exit(1)
}
