// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import UniformTypeIdentifiers

/* The machines are always listed; the selected one has one large button whose words say what it does now (Start Tiger, Show Tiger's Window,
 * Continue Installation, Finish Setup); a new machine is made in its own sheet. The window, its look and the sheets: Launcher.swift. */
final class PtolemyApp: NSObject, NSApplicationDelegate, NSWindowDelegate, NSDraggingDestination, NSUserInterfaceValidations,
    NSMenuDelegate
{
    private var window: NSWindow!, library: ProductLibrary!, ui: MainWindow!, form: NewMachineForm?
    private var urls = [URL](), items = [Installation?](), index = 0, installer: URL?, identity: InstallerIdentity?,
        message = ""
    private var busy = false, quitting = false, running: URL?, started: Date?
    private let lock = NSLock()
    private var process: Process?, cancelled = false
    private var resources: ProductResources { ProductResources(root: Bundle.main.resourceURL!) }
    func applicationDidFinishLaunching(_ n: Notification) {
        if let chosen = PtolemyApp.machinesFolderChosen, !directoryExists(chosen) {  // its disk is not connected
            let a = NSAlert()
            a.messageText = "The machines folder is not available"
            a.informativeText = "\(chosen.path)\n\nConnect the disk it is on and open Ptolemy again, or use the default folder."
            a.addButton(withTitle: "Quit")
            a.addButton(withTitle: "Use the Default Folder")
            if a.runModal() == .alertFirstButtonReturn {
                NSApp.terminate(nil)
                return
            }
            UserDefaults.standard.removeObject(forKey: "MachinesFolder")
        }
        do { library = try ProductLibrary(root: PtolemyApp.machinesFolderChosen) } catch {
            NSAlert(error: error).runModal()
            NSApp.terminate(nil)
            return
        }
        NSApp.setActivationPolicy(.regular)
        ui = MainWindow(target: self)
        window = ui.window
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("PtolemyLauncher")
        ui.sidebar.selected = { [weak self] i in self?.select(i) }
        ui.sidebar.moved = { [weak self] from, to in self?.move(from, to) }
        NSApp.mainMenu = mainMenu(target: self)
        /* A second display connected: say how a machine goes on it. */
        var displays = NSScreen.screens.count
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) {
            [weak self] _ in
            defer { displays = NSScreen.screens.count }
            guard NSScreen.screens.count > displays, let name = NSScreen.screens.last?.localizedName else { return }
            self?.state("\(name) connected: a machine shows on it when its Settings say so (Show On).")
        }
        _ = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.updateCard() }
        reload()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    private func reload() {
        do {
            let order = UserDefaults.standard.stringArray(forKey: "MachineOrder") ?? []
            urls = try library.list().sorted {  // as the user arranged them; machines not arranged yet go last
                (order.firstIndex(of: $0.lastPathComponent) ?? .max) < (order.firstIndex(of: $1.lastPathComponent) ?? .max)
            }
            items = urls.map { try? Installation.load($0) }
        } catch { show(error) }
        if !urls.indices.contains(index) { index = max(0, urls.count - 1) }
        refresh()
    }
    /* A machine dragged in the list from row `from` to the gap before row `to`; the order is kept for the next start. */
    private func move(_ from: Int, _ to: Int) {
        guard urls.indices.contains(from) else { return }
        let chosen = selected
        let at = to > from ? to - 1 : to
        urls.insert(urls.remove(at: from), at: at)
        items.insert(items.remove(at: from), at: at)
        UserDefaults.standard.set(urls.map { $0.lastPathComponent }, forKey: "MachineOrder")
        index = chosen.flatMap { urls.firstIndex(of: $0) } ?? at
        refresh()
    }
    private func refresh() {
        guard ui != nil else { return }
        ui.sidebar.set(
            urls.indices.map { i -> RowModel in
                let item = items[i]
                let live = running == urls[i]
                let state =
                    live
                    ? "Running"
                    : item?.phase == .ready
                        ? "Stopped" : item?.phase == .toolsPending ? "Setup: step 2 of 3" : "Installing: step 1 of 3"
                return RowModel(
                    guest: item.map { Guest($0.installerIdentity) }, name: item?.name ?? "Unreadable machine",
                    system: item.map { "\(Art.fullName($0.shownIdentity)) (\($0.shownIdentity.shownBuild))" } ?? "",
                    state: state, running: live)
            }, selected: index)
        updateCard()
    }
    private func updateCard() {
        guard ui != nil else { return }
        let has = urls.indices.contains(index)
        let live = has && running == urls[index]
        let item: Installation? = has ? items[index] : nil
        var m = StageModel()
        m.busy = busy && running == nil
        m.actionsEnabled = has && !busy
        if let item = item {
            let minutes = started.map { Int(Date().timeIntervalSince($0) / 60) } ?? 0
            let cpu = cpus.first(where: { $0.id == item.cpu })?.name ?? item.cpu
            let card = gpuChoices(item, all: true).first(where: { $0.id == item.card })?.name ?? item.card
            let sys = item.installerIdentity.system
            m.guest = Guest(item.installerIdentity)  // the look follows the selected machine's system
            m.status =
                live
                ? (minutes < 1 ? "Running" : "Running for \(minutes) minute\(minutes == 1 ? "" : "s")")
                : item.phase == .ready
                    ? "Ready"
                    : item.phase == .toolsPending ? "Setup: Ptolemy Tools are next" : "Installation not finished"
            m.name = item.name
            m.network = item.privateLAN ? "Private LAN between machines" : "On · Web gateway on"
            m.system = "\(Art.fullName(item.shownIdentity)) (\(item.shownIdentity.shownBuild))"
            m.specs =
                "PowerPC \(cpu) · \(card) · \(item.ram >= 1024 && item.ram % 1024 == 0 ? "\(item.ram / 1024) GB" : "\(item.ram) MB") memory · \(item.diskGiB) GB disk"
            m.primary =
                live
                ? "Show \(sys)’s Window"
                : item.phase == .ready
                    ? "Start \(sys)" : item.phase == .toolsPending ? "Finish Setup" : "Continue Installation"
            m.primaryEnabled = live ? process != nil : !busy
            m.note =
                live
                ? "To stop, shut down from \(sys)’s Apple menu."
                : busy && running != nil ? "Another machine is running." : message
        } else if has {
            m.guest = .tiger
            m.status = "Unreadable"
            m.name = "Unreadable machine"
            m.specs = "This machine’s settings could not be read."
            m.note = message
            m.primary = "Start"
            m.primaryEnabled = false
            m.actionsEnabled = false
        } else {
            m.status = "Welcome"
            m.name = "No machines yet"
            m.specs = "Drop a Mac OS 9, Jaguar, Panther, Tiger or Leopard install disc image onto this window, or choose New Machine…"
            m.note = message
            m.primary = "New Machine…"
            m.primaryEnabled = !busy
        }
        primaryEnabled = m.primaryEnabled
        ui.stage.show(m)
        ui.setPrimary(m.primary, showsWindow: live)
        NSApp.mainMenu?.item(withTitle: "Machine")?.submenu?.item(at: 0)?.title = m.primary
    }
    private var primaryEnabled = true
    /* Menu commands and toolbar items are enabled as the stage's buttons are. */
    func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(primaryAction): return primaryEnabled
        case #selector(newMachine): return !busy && form == nil
        case #selector(settings), #selector(remove): return selected != nil && !busy
        case #selector(duplicate): return selected != nil && !busy && running != selected
        case #selector(reveal): return selected != nil
        case #selector(machinesFolder): return !busy && running == nil && form == nil
        case #selector(machineCommand(_:)), #selector(insertRecent(_:)):
            lock.lock()
            defer { lock.unlock() }
            return process?.isRunning == true
        default: return true
        }
    }
    private var selected: URL? { urls.indices.contains(index) ? urls[index] : nil }
    private func system(_ folder: URL?) -> String {
        folder.flatMap { urls.firstIndex(of: $0) }.flatMap { items[$0]?.installerIdentity.system } ?? "Tiger"
    }
    private func state(_ text: String) {
        DispatchQueue.main.async {
            self.message = text
            self.updateCard()
        }
    }
    private func show(_ error: Error) {
        message = String(describing: error)
        updateCard()
        if let w = window { NSAlert(error: error).beginSheetModal(for: w) }
    }
    private func work(_ body: @escaping () throws -> Void) {
        guard !busy else { return }
        busy = true
        lock.lock()
        cancelled = false
        lock.unlock()
        refresh()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try body() }
            DispatchQueue.main.async {
                self.busy = false
                self.running = nil
                self.started = nil
                self.reload()
                if case .failure(let e) = result { self.show(e) }
                if self.quitting { NSApp.terminate(nil) }
            }
        }
    }
    private func select(_ i: Int) {
        index = i
        message = ""
        updateCard()
    }
    @objc func primaryAction() {
        guard let folder = selected else {
            newMachine()
            return
        }
        if running == folder {
            lock.lock()
            let pid = process?.processIdentifier
            lock.unlock()
            if let pid { _ = NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateAllWindows]) }
            return
        }
        work {
            try self.resources.validate()
            try self.run(folder)
        }
    }
    /* About Ptolemy, with its puzzle: guest/agent/about.h (Objective-C, shared with the engine and Ptolemy Tools). */
    /* The running machine's commands from this window's Machine menu: a distributed notification for the engine's process
     * (guest_window_macos.m, launcherCommand). Disk images and files are chosen here, on this desktop. */
    @objc func machineCommand(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        lock.lock()
        let child = process
        lock.unlock()
        guard let pid = child?.processIdentifier, child?.isRunning == true else { return }
        var info: [String: Any] = ["command": name]
        if name == "insert" || name == "files" {
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = name == "files"
            panel.canChooseDirectories = name == "files"
            panel.prompt = name == "insert" ? "Insert" : "Send"
            panel.message = name == "insert"
                ? "Choose a disk image (.dmg, .img, .iso, .toast, .cdr, .sparseimage) or a .zip archive for \(system(running))."
                : "Choose files or folders to send to \(system(running))."
            guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
            info["paths"] = panel.urls.map { $0.path }
        }
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("org.ptolemy.machine"), object: String(pid), userInfo: info, deliverImmediately: true)
    }
    /* Machine > Recent Disk Images: the images the machines were given lately (the engine keeps the list, PTRecentImages). */
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let paths = (UserDefaults.standard.stringArray(forKey: "RecentDiskImages") ?? []).filter { FileManager.default.fileExists(atPath: $0) }
        for p in paths {
            let i = NSMenuItem(title: (p as NSString).lastPathComponent, action: #selector(insertRecent(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = p
            i.toolTip = p
            menu.addItem(i)
        }
        if paths.isEmpty { menu.addItem(NSMenuItem(title: "No Recent Disk Images", action: nil, keyEquivalent: "")) }
    }
    /// Machine > Recent Disk Images: asks the running machine's engine to insert this image again.
    @objc func insertRecent(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        lock.lock()
        let child = process
        lock.unlock()
        guard let pid = child?.processIdentifier, child?.isRunning == true else { return }
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("org.ptolemy.machine"), object: String(pid), userInfo: ["command": "insert", "paths": [path]],
            deliverImmediately: true)
    }
    /* The Dock icon's menu while a machine runs: the commands one most wants without its window. */
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        lock.lock()
        let live = process?.isRunning == true
        lock.unlock()
        guard live else { return nil }
        let m = NSMenu()
        for (title, name) in [
            ("Show the Machine", "show"), ("Pause or Resume", "pause"), ("Take Screenshot", "screenshot"),
            ("Mute or Unmute Sound", "mute"), ("Full Screen On or Off", "fullscreen"), ("Shut Down", "shutdown"),
        ] {
            let i = NSMenuItem(title: title, action: #selector(machineCommand(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = name
            m.addItem(i)
        }
        return m
    }
    /* File > Duplicate: a copy of the stopped machine below it in the list (ProductLibrary.duplicate). */
    @objc func duplicate() {
        guard !busy, let folder = selected, running != folder else { return }
        let at = index, shown = urls.map { $0.lastPathComponent }
        work {
            let copy = try self.library.duplicate(folder)
            var order = UserDefaults.standard.stringArray(forKey: "MachineOrder") ?? shown
            if !order.contains(folder.lastPathComponent) { order = shown }
            order.insert(copy.lastPathComponent, at: (order.firstIndex(of: folder.lastPathComponent) ?? order.count - 1) + 1)
            UserDefaults.standard.set(order, forKey: "MachineOrder")
            DispatchQueue.main.async { self.index = at + 1 }
            self.state("Duplicated: the copy shares the disk's space until either machine changes it.")
        }
    }
    /* Report a Problem: a zip on the Desktop with the selected machine's session logs and settings and this Mac's model
     * and system, to attach to an issue on GitHub. Nothing is sent. */
    @objc func report() {
        let fm = FileManager.default
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let name = "Ptolemy Report \(f.string(from: Date()))"
        let stage = fm.temporaryDirectory.appendingPathComponent(name)
        let desk = fm.urls(for: .desktopDirectory, in: .userDomainMask)[0], zip = desk.appendingPathComponent(name + ".zip")
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        var about = "Ptolemy \(Art.version)\nmacOS \(ProcessInfo.processInfo.operatingSystemVersionString)\nMac \(String(cString: model))\n"
        do {
            try? fm.removeItem(at: stage)
            try fm.createDirectory(at: stage, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: stage) }
            if let folder = selected, let i = urls.firstIndex(of: folder) {
                about += "Machine: \(items[i]?.name ?? "?"), \(system(folder))\(running == folder ? ", running" : "")\n"
                for file in ["installation.json", "session.log", "session-previous.log"]
                where fm.fileExists(atPath: folder.appendingPathComponent(file).path) {
                    try fm.copyItem(at: folder.appendingPathComponent(file), to: stage.appendingPathComponent(file))
                }
            }
            try about.write(to: stage.appendingPathComponent("about.txt"), atomically: true, encoding: .utf8)
            _ = try command("/usr/bin/ditto", ["-c", "-k", "--keepParent", stage.path, zip.path])
        } catch {
            show(error)
            return
        }
        let a = NSAlert()
        a.messageText = "The report is on your Desktop"
        a.informativeText = "\(zip.lastPathComponent) holds the selected machine’s session logs and settings and this Mac’s model and macOS version. Nothing has been sent: attach it to a new issue on GitHub and describe what happened."
        a.addButton(withTitle: "Open GitHub")
        a.addButton(withTitle: "Show in Finder")
        a.addButton(withTitle: "Done")
        a.beginSheetModal(for: window) {
            if $0 == .alertFirstButtonReturn { NSWorkspace.shared.open(URL(string: "https://github.com/dadanobel/ptolemy/issues/new")!) }
            if $0 == .alertSecondButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([zip]) }
        }
    }
    @objc func about() {
        (NSClassFromString("PTAboutView") as AnyObject?)?.perform(NSSelectorFromString("showPtolemy:"), with: Art.version)
    }
    @objc func aboutWeb() {
        let a = NSAlert()
        a.messageText = "Web pages in older systems"
        a.informativeText =
            "The browsers of older Mac systems can no longer open most of today’s secure sites. To help them, your Mac fetches http:// pages for them over a secure HTTPS connection whenever the site offers one, and adjusts them a little (links, newer picture formats) so the old browsers can show them. All of this happens on this Mac and nothing is sent anywhere else: the sites are reached the same way as when you browse on your Mac. Browsers that handle https:// themselves, such as PowerFox, connect directly."
        a.beginSheetModal(for: window)
    }
    @objc func reveal() { if let f = selected { NSWorkspace.shared.activateFileViewerSelecting([f]) } }
    /* File > Machines Folder… (asked on GitHub: the machines' disks on an external disk): the folder whose machines are
     * listed and where new ones are made - Application Support's, or one chosen here (MachinesFolder). Machines already
     * made stay where they are: the Finder moves them, with Ptolemy quit. */
    static var machinesFolderChosen: URL? {
        UserDefaults.standard.string(forKey: "MachinesFolder").map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
    /// Machines Folder...: where the machines are listed and made; the user can choose another folder (an external disk
    /// too) or go back to the default.
    @objc func machinesFolder() {
        guard !busy, running == nil, form == nil else { return }
        let a = NSAlert()
        a.messageText = "Machines Folder"
        a.informativeText =
            "Ptolemy lists the machines in this folder and makes new ones in it:\n\(library.root.path)\n\n"
            + "It can be on an external disk: keep that disk connected while its machines run. Machines already made "
            + "stay where they are; to move one, quit Ptolemy and drag its .ptolemy folder to the new folder in the Finder."
        a.addButton(withTitle: "Choose Another Folder…")
        a.addButton(withTitle: "Cancel")
        if PtolemyApp.machinesFolderChosen != nil { a.addButton(withTitle: "Use the Default Folder") }
        a.beginSheetModal(for: window) { r in
            if r == .alertThirdButtonReturn { self.useMachinesFolder(nil) }
            guard r == .alertFirstButtonReturn else { return }
            DispatchQueue.main.async {  // after the alert's sheet has gone
                let p = NSOpenPanel()
                p.canChooseFiles = false
                p.canChooseDirectories = true
                p.canCreateDirectories = true
                p.allowsMultipleSelection = false
                p.prompt = "Use This Folder"
                p.message = "Choose the folder for Ptolemy's machines"
                p.directoryURL = self.library.root
                p.beginSheetModal(for: self.window) { if $0 == .OK, let url = p.url { self.useMachinesFolder(url) } }
            }
        }
    }
    /// Lists and makes machines in this folder from now on, and remembers it.
    private func useMachinesFolder(_ url: URL?) {  // nil: Application Support's
        do {
            let next = try ProductLibrary(root: url)
            UserDefaults.standard.set(url.map { _ in next.root.path }, forKey: "MachinesFolder")
            library = next
            index = 0
            reload()
            state("Machines folder: \(next.root.path)")
        } catch { show(error) }
    }
    /* Logs: ~/Library/Logs/Ptolemy (Console lists it too) gets a link named after each machine to its session logs,
     * which stay in the machine's folder; the links are made anew each time, so renamed and removed machines follow. */
    @objc func logs() {
        let fm = FileManager.default
        let dir = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Ptolemy")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        where (try? fm.destinationOfSymbolicLink(atPath: dir.appendingPathComponent(name).path)) != nil {
            try? fm.removeItem(at: dir.appendingPathComponent(name))  // only links: anything else there is not ours
        }
        for (url, item) in zip(urls, items) {
            let name = (item?.name ?? "Machine").replacingOccurrences(of: "/", with: ":")
            for (file, suffix) in [("session.log", ""), ("session-previous.log", " (previous run)")]
            where fm.fileExists(atPath: url.appendingPathComponent(file).path) {
                let target = url.appendingPathComponent(file)
                if (try? fm.createSymbolicLink(at: dir.appendingPathComponent(name + suffix + ".log"), withDestinationURL: target)) == nil {
                    let id = url.deletingPathExtension().lastPathComponent.prefix(8)  // two machines of one name
                    try? fm.createSymbolicLink(at: dir.appendingPathComponent("\(name) \(id)\(suffix).log"), withDestinationURL: target)
                }
            }
        }
        NSWorkspace.shared.open(dir)
    }
    /* New machine: its own sheet (install image, name, disk size). */
    @objc func newMachine() {
        guard !busy, form == nil else { return }
        installer = nil
        identity = nil
        let f = NewMachineForm()
        f.choose = { [weak self] in self?.pick() }
        f.create = { [weak self] in self?.create() }
        f.cancel = { [weak self] in self?.closeSheet() }
        form = f
        window.beginSheet(f.window)
    }
    private func closeSheet() {
        if let f = form {
            window.endSheet(f.window)
            form = nil
        }
    }
    private func pick() {
        guard !busy else { return }
        let p = NSOpenPanel()
        p.title = "Choose a PowerPC Mac OS 9, Jaguar, Panther, Tiger or Leopard Install Disc Image"
        p.allowedContentTypes = [.diskImage, UTType(filenameExtension: "iso") ?? .data]
        p.allowsMultipleSelection = false
        p.beginSheetModal(for: form?.window ?? window) { if $0 == .OK, let url = p.url { self.choose(url) } }
    }
    private func choose(_ url: URL) {
        guard !busy else { return }
        form?.chosen.stringValue = "Checking \(url.lastPathComponent)…"
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try regular(url)
                let identity: InstallerIdentity
                if let classic = try? os9Installer(url) {
                    identity = classic  // HFS Standard: never attached (macOS mounts none)
                } else {
                    let image = try ImageMount(image: url, readOnly: true)
                    identity = try validateSystemVolume(image.volume)
                    try image.close()
                }
                DispatchQueue.main.async {
                    self.installer = url
                    self.identity = identity
                    guard let f = self.form else { return }
                    f.slider.maxValue = Double(maxDiskGiB(identity))  // Mac OS 9: 128
                    f.slider.doubleValue = min(f.slider.doubleValue, f.slider.maxValue)
                    f.diskLabel.stringValue = "\(Int(f.slider.doubleValue)) GB"
                    let names = ["Tiger", "Leopard", "Panther", "Jaguar", "Puma", "Cheetah", "Mac OS 9"]
                    if (names + names.map { $0 + " Server" }).contains(f.name.stringValue) {
                        f.name.stringValue = identity.machineName
                    }
                    f.chosen.stringValue = "\(Art.fullName(identity)) (\(identity.shownBuild)) for PowerPC · \(url.lastPathComponent)"
                        + (identity.early  // owner 9.12: say so before the machine is made
                            ? "\nExperimental: not tuned, and not for everyday use - limited acceleration, no Ptolemy Tools." : "")
                }
            } catch {
                DispatchQueue.main.async {
                    self.form?.chosen.stringValue = "Not a PowerPC Mac OS 9 or Mac OS X 10.0-10.5 install disc: \(error)"
                }
            }
        }
    }
    private func create() {
        guard let url = installer, let identity = identity, let f = form else {
            pick()
            return
        }
        var item = Installation(installer: url.path, installerIdentity: identity)
        item.name = f.name.stringValue
        item.diskGiB = min(Int(f.slider.doubleValue), maxDiskGiB(identity))
        if identity.classic || identity.early || ["Panther", "Jaguar"].contains(identity.system) {  // as run: 7455/512 MB, 7400/1024 MB, 7400/512 MB
            item.cpu = identity.classic ? "7455" : "7400"
            item.ram = identity.classic || identity.early ? 512 : 1024
        }  // the display follows the screen (environment)
        closeSheet()
        work {
            try self.resources.validate()
            self.state("Creating the \(identity.system) disk…")
            let folder = try self.library.create(item)
            DispatchQueue.main.async {
                self.reload()
                if let i = self.urls.firstIndex(of: folder) {
                    self.index = i
                    self.refresh()
                }
            }
            try self.run(folder)
        }
    }
    private func run(_ folder: URL) throws {
        let lease = try ProductLock(folder)
        defer { withExtendedLifetime(lease) {} }
        var item = try Installation.load(folder)
        while true {
            lock.lock()
            let cancel = cancelled
            lock.unlock()
            if cancel { return }
            if item.phase == .toolsPending && item.installerIdentity.classic {
                state("Preparing Mac OS 9…")
                do {
                    let target = try ImageMount(
                        image: folder.appendingPathComponent("Tiger.sparsebundle"), readOnly: false)
                    try disableEnergySaver(target.volume)
                    if FileManager.default.fileExists(atPath: resources.classicTools.path) {
                        try resources.installClassic(target.volume)
                        item.toolsDigest = try resources.toolsDigest(item.installerIdentity)
                    }
                    item.bootPartition = target.partition ?? item.bootPartition
                    try target.close()
                } catch {
                    throw InstallError(
                        "Mac OS 9's disk could not be prepared: \(error). The disk is kept; Settings can resume the installer."
                    )
                }
                try check(item.bootPartition != nil, "Mac OS 9's disk has no partition to start from")
                item.phase = .ready
                try item.save(folder)
                continue
            }
            if item.phase == .toolsPending && (try? resources.toolsDigest(item.installerIdentity)) == nil {  // no Tools medium for it
                item.phase = .ready
                try item.save(folder)
                continue
            }
            if item.phase == .toolsPending {
                state("Installing Ptolemy Tools…")
                let medium = try ImageMount(image: resources.medium(item.installerIdentity), readOnly: true)
                do {
                    let target = try ImageMount(
                        image: folder.appendingPathComponent("Tiger.sparsebundle"), readOnly: false)
                    try ToolsPreinstaller.install(volume: target.volume, medium: medium.volume)
                    item.systemIdentity = try? validateSystemVolume(target.volume, installer: false)
                    item.toolsDigest = try? resources.toolsDigest(item.installerIdentity)
                    try target.close()
                    try medium.close()
                } catch {
                    throw InstallError(
                        "Ptolemy Tools could not be installed: \(error). Finish Setup tries this step again; Settings can resume an unfinished installation; the disk is kept."
                    )
                }
                item.phase = .ready
                try item.save(folder)
                continue
            }
            var optical: ImageMount?
            let shadow = folder.appendingPathComponent("installer.shadow")
            if item.phase == .installer && !item.installerIdentity.classic {  // Mac OS 9's CD goes to the engine as a file
                state("Opening the \(item.installerIdentity.system) installer…")
                optical = try openInstaller(item, shadow: shadow)
                _ = try validateSystemVolume(optical!.volume)
            }
            try ImageMount.requireDetached(folder.appendingPathComponent("Tiger.sparsebundle"))
            /* Silent Tools update (owner, 17.11): a machine whose disk has other Tools than this Ptolemy carries gets them
             * before it starts - the files on the disk now, the guest's own install at the next login, with no question. A
             * failure only leaves the earlier Tools: the machine starts anyway. Before ensureBundleV1: a writable attach. */
            if item.phase == .ready, let digest = try? resources.toolsDigest(item.installerIdentity), item.toolsDigest != digest {
                state("Updating Ptolemy Tools…")
                do {
                    _ = try updateTools(folder, &item, resources)
                    state("")
                } catch {
                    state("Ptolemy Tools were not updated (\(error)); \(item.installerIdentity.system) starts with the Tools it has.")
                }
            }
            if item.phase == .ready, item.installerIdentity.classic, item.displayCard != item.card {  // b6-c322
                do {
                    let target = try ImageMount(image: folder.appendingPathComponent("Tiger.sparsebundle"), readOnly: false)
                    defer { try? target.close() }
                    try resetClassicDisplays(target.volume)
                    try target.close()
                    item.displayCard = item.card
                    try item.save(folder)
                } catch {
                    state("Mac OS 9's display settings were not reset (\(error)); it starts with the ones it has.")
                }
            }
            if item.phase == .ready, try ensureBundleV1(folder.appendingPathComponent("Tiger.sparsebundle")) {
                state("The disk had been opened in Finder; Ptolemy converted it back.")
            }
            if !item.installerIdentity.classic, (try? nativeJournal(folder.appendingPathComponent("Tiger.sparsebundle"))) == true {
                state("The disk's journal had been written by this Mac; Ptolemy put it back in the PowerPC byte order.")
            }
            let child = Process()
            if item.installerIdentity.classic {
                try regular(resources.v5Firmware)
                try regular(resources.v5Driver)
            }
            if item.privateLAN { try resources.ensureLAN() }
            child.executableURL = resources.engine
            child.arguments = resources.arguments(
                item, folder,
                cd: item.phase == .installer && item.installerIdentity.classic
                    ? item.installer : optical.map { $0.device.replacingOccurrences(of: "/dev/disk", with: "/dev/rdisk") })
            child.environment = resources.environment(item.phase, item, screen: hostScreen(item.screenName))
            child.environment?["PT_GUEST_SYSTEM"] = item.installerIdentity.system  // the engine's menus and messages name it
            child.environment?["PT_PRODUCT_VERSION"] = Art.version  // the engine's About Ptolemy
            let (logURL, log) = try openSessionLog(folder)
            child.standardOutput = log
            child.standardError = log
            child.standardInput = FileHandle.nullDevice
            lock.lock()
            if cancelled {
                lock.unlock()
                try? log.close()
                return
            }
            do {
                try child.run()
                process = child
                lock.unlock()
            } catch {
                process = nil
                lock.unlock()
                try? log.close()
                throw error
            }
            DispatchQueue.main.async {
                self.running = folder
                self.started = Date()
                self.message = ""
                self.refresh()
            }
            state(
                item.phase == .installer
                    ? "Complete the installation in \(item.installerIdentity.system); setup continues after Restart."
                    : "")
            child.waitUntilExit()
            try log.close()
            lock.lock()
            process = nil
            let stop = cancelled
            lock.unlock()
            try optical?.close()
            try? FileManager.default.removeItem(at: shadow)
            DispatchQueue.main.async {
                self.running = nil
                self.started = nil
                self.refresh()
            }
            if stop { return }
            if item.phase == .installer && item.installerIdentity.classic && child.terminationReason == .exit
                && [0, 95].contains(child.terminationStatus) && os9Installed(folder)
            {  // Mac OS 9's installer may end with Shut Down as well as with Restart
                item.phase = .toolsPending
                try item.save(folder)
                continue
            }
            if child.terminationReason == .exit && child.terminationStatus == 95 && item.phase == .installer {
                item.phase = .toolsPending
                try item.save(folder)
                continue
            }
            try check(
                child.terminationReason == .exit && child.terminationStatus == 0,
                "\(item.installerIdentity.system) stopped unexpectedly. The disk is kept; see \(logURL.lastPathComponent)."
            )
            if item.phase == .ready, let id = try? installedIdentity(folder),
                id.version != item.systemIdentity?.version || id.build != item.systemIdentity?.build
                    || id.server != item.systemIdentity?.server  // a Server's name, also for a machine made before it was read
            {
                item.systemIdentity = id  // an update installed in the guest shows in the window
                try? item.save(folder)
            }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("Tiger-v2.sparsebundle"))  // U1: started and stopped normally
            state(item.phase == .ready ? "" : "Installation paused. Continue Installation resumes it.")
            return
        }
    }
    @objc func settings() {
        guard !busy, let folder = selected else { return }
        do {
            var item = try Installation.load(folder)
            let (alert, profile, screen, cpu, gpu, vram, ram, disk, display, upscale, scale, network) = settingsAlert(item)
            alert.beginSheetModal(for: window) { response in
                if response == .alertThirdButtonReturn {
                    self.work {
                        do {
                            let lease = try ProductLock(folder)
                            defer { withExtendedLifetime(lease) {} }
                            item.phase = .installer
                            try item.save(folder)
                        }
                        try self.resources.validate()
                        try self.run(folder)
                    }
                    return
                }
                guard response == .alertFirstButtonReturn else { return }
                item.cpu = cpuChoices(item)[cpu.indexOfSelectedItem].id
                let card = gpu.selectedItem?.representedObject as? String ?? item.card
                item.gpu = card == gpuChoices(item)[0].id ? nil : card  // nil follows the default
                item.vram = nil
                if let v = vram.selectedItem?.representedObject as? Int, v != item.videoMemory { item.vram = v }  // nil: the default
                item.ram = Int(ram.titleOfSelectedItem!)!
                item.display = display.indexOfSelectedItem > 0 ? displayModes[display.indexOfSelectedItem] : nil
                item.profile = displayProfiles[profile.indexOfSelectedItem]
                let shown = screen.titleOfSelectedItem
                item.screenName = NSScreen.screens.count < 2 || shown == NSScreen.main?.localizedName ? nil : shown
                item.upscale = upscale.state == .on
                item.network = network.indexOfSelectedItem == 1 ? "lan" : nil
                let chosen = renderScales[scale.indexOfSelectedItem]
                item.renderScale = chosen == defaultRenderScale ? nil : chosen  // nil follows the default
                let limit = max(maxDiskGiB(item.installerIdentity), item.diskGiB)
                guard let size = Int(disk.stringValue), size >= item.diskGiB && size <= limit else {
                    self.show(InstallError("Disk size must stay the same or increase, up to \(limit) GB"))
                    return
                }
                self.work {
                    if size > item.diskGiB {
                        self.state("Growing a cloned disk; keeping a recovery copy…")
                        try self.library.resize(folder, to: size, settings: item)
                    } else {
                        let lease = try ProductLock(folder)
                        defer { withExtendedLifetime(lease) {} }
                        try item.save(folder)
                    }
                    self.state("Settings saved.")
                }
            }
        } catch { show(error) }
    }
    @objc func remove() {
        guard !busy, let folder = selected else { return }
        let a = NSAlert()
        a.messageText = "Move this \(system(folder)) machine to the Trash?"
        a.informativeText = "Its disk and saved files go to the Mac’s Trash. Your install DVD image is kept."
        a.addButton(withTitle: "Move to Trash")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) {
            if $0 == .alertFirstButtonReturn {
                self.work {
                    try self.library.trash(folder)
                    self.state("Moved to the Trash.")
                }
            }
        }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard busy else { return .terminateNow }
        let sys = system(running)
        let a = NSAlert()
        a.messageText = "Shut down \(sys) and quit Ptolemy?"
        a.informativeText =
            "\(sys) shuts down as from its Apple menu; its applications may ask you to save first. Ptolemy quits when \(sys) has stopped."
        a.addButton(withTitle: "Shut Down and Quit")
        a.addButton(withTitle: "Cancel")
        // SIGHUP asks Tiger to shut down (stand_window_macos.m); SIGTERM would stop it at once and lose its unwritten data.
        if a.runModal() == .alertFirstButtonReturn {
            quitting = true
            lock.lock()
            cancelled = true
            let child = process
            lock.unlock()
            if child?.isRunning == true { kill(child!.processIdentifier, SIGHUP) }
            state("Waiting for \(sys) to shut down…")
        }
        return .terminateCancel
    }
    /* An install image dropped anywhere on the window starts a new machine with it. */
    private func droppedImage(_ info: NSDraggingInfo) -> URL? {
        let urls =
            info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            as? [URL]
        return urls?.count == 1 && !busy ? urls?[0] : nil
    }
    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard droppedImage(sender) != nil else { return [] }
        ui.stage.dropTarget = true
        return .copy
    }
    func draggingExited(_ sender: NSDraggingInfo?) { ui.stage.dropTarget = false }
    func draggingEnded(_ sender: NSDraggingInfo) { ui.stage.dropTarget = false }
    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        ui.stage.dropTarget = false
        guard let url = droppedImage(sender) else { return false }
        newMachine()
        choose(url)
        return true
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if busy {
            NSApp.terminate(nil)
            return false
        }
        NSApp.terminate(nil)
        return true
    }
    static func main() {
        let app = NSApplication.shared
        let delegate = PtolemyApp()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
private func directoryExists(_ url: URL) -> Bool {
    var folder: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) && folder.boolValue
}
