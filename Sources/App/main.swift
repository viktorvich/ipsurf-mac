import AppKit

// IPSurf for Mac: a Chromium browser whose every connection goes through the person's own server.
// First it prepares - network filter, server, route, and the proof that the filter enforces - then
// Chromium runs behind that route until quit.

IPSEngine.createApplication()
NSApp.setActivationPolicy(.regular)
guard IPSEngine.loadLibrary() else {
    Ask.tell(L("engine.missing"), "")
    exit(1)
}
let controller = AppController(options: LaunchOptions(CommandLine.arguments))
NSApp.delegate = controller
controller.run(argc: CommandLine.argc, argv: CommandLine.unsafeArgv)
exit(0)
