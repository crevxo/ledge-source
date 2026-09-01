import Foundation

guard let command = CommandLine.arguments.dropFirst().first else {
    fputs("usage: swift Tools/control.swift <command>\n", stderr)
    exit(2)
}

DistributedNotificationCenter.default().postNotificationName(
    Notification.Name("com.santiago.lunette.debug"),
    object: command,
    userInfo: nil,
    deliverImmediately: true
)
