import AppKit

// 命令行：CatPets --hooks install|uninstall|status …（装卸联动配置，对照测试也用它）。不启动应用
if let code = HooksInstaller.cli(CommandLine.arguments) { exit(code) }

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
