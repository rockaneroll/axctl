import AppKit
import Foundation

final class SlowChildrenView: NSView {
    var shouldHang = false
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityChildren() -> [Any]? {
        if shouldHang {
            Thread.sleep(forTimeInterval: 7.0)
        }
        return super.accessibilityChildren()
    }
}

final class UnfocusableTextField: NSTextField {
    override var acceptsFirstResponder: Bool { false }
    override func becomeFirstResponder() -> Bool { false }
}

final class FixtureDelegate: NSObject, NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private var mainWindow: NSWindow!
    private var protectedWindow: NSWindow!
    private var tableWindow: NSWindow!
    private var tableView: NSTableView!
    private var tableActionLabel: NSTextField!
    private var tableNames = ["File 1", "File 2", "Copy", "Copy"]
    private var statusLabel: NSTextField!
    private var dupLabel: NSTextField!
    private var inputA: NSTextField!
    private var inputB: NSTextField!
    private var unfocusableInput: UnfocusableTextField!
    private var clickCount = 0
    private var slowClickCount = 0
    private var slowClickLabel: NSTextField!
    private var rowActionLabel: NSTextField!
    private var rowsContainer: NSView!
    private var rowNames: [String] = ["Row Alpha", "Row Beta"]
    private var slowView1: SlowChildrenView!
    private var slowView2: SlowChildrenView!
    private var stealFocusOnClipboard = false
    private var lastPasteboardChange = 0
    private var clipboardWatchTimer: Timer?
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMenus()
        setupMainWindow()
        setupProtectedWindow()
        setupTableWindow()
        setupSignalHandlers()

        mainWindow.makeKeyAndOrderFront(nil)
        protectedWindow.orderFront(nil)
        tableWindow.orderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        print("READY \(ProcessInfo.processInfo.processIdentifier)")
        fflush(stdout)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    private func setupMenus() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupMainWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 120, y: 100, width: 460, height: 520),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "axctl Test Fixture"
        window.setAccessibilityIdentifier("main-window")

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 520))

        let status = NSTextField(labelWithString: "Initial Status")
        status.frame = NSRect(x: 20, y: 270, width: 240, height: 24)
        status.setAccessibilityIdentifier("status-label")
        content.addSubview(status)
        self.statusLabel = status

        let toggleBtn = NSButton(title: "Toggle Status", target: self, action: #selector(toggleStatus))
        toggleBtn.frame = NSRect(x: 280, y: 266, width: 150, height: 32)
        toggleBtn.setAccessibilityIdentifier("toggle-btn")
        content.addSubview(toggleBtn)

        let dupStatus = NSTextField(labelWithString: "No Duplicate Clicked")
        dupStatus.frame = NSRect(x: 20, y: 220, width: 240, height: 24)
        dupStatus.setAccessibilityIdentifier("dup-label")
        content.addSubview(dupStatus)
        self.dupLabel = dupStatus

        let dupBtn1 = NSButton(title: "Duplicate Action", target: self, action: #selector(firstDuplicateClicked))
        dupBtn1.frame = NSRect(x: 20, y: 175, width: 180, height: 32)
        dupBtn1.setAccessibilityIdentifier("dup-btn-1")
        content.addSubview(dupBtn1)

        let dupBtn2 = NSButton(title: "Duplicate Action", target: self, action: #selector(secondDuplicateClicked))
        dupBtn2.frame = NSRect(x: 220, y: 175, width: 180, height: 32)
        dupBtn2.setAccessibilityIdentifier("dup-btn-2")
        content.addSubview(dupBtn2)

        let fieldA = NSTextField(frame: NSRect(x: 20, y: 125, width: 410, height: 28))
        fieldA.isEditable = true
        fieldA.isSelectable = true
        fieldA.stringValue = ""
        fieldA.placeholderString = "Input A"
        fieldA.setAccessibilityIdentifier("input-a")
        fieldA.setAccessibilityTitle("Input A")
        content.addSubview(fieldA)
        self.inputA = fieldA

        let fieldB = NSTextField(frame: NSRect(x: 20, y: 80, width: 410, height: 28))
        fieldB.isEditable = true
        fieldB.isSelectable = true
        fieldB.stringValue = ""
        fieldB.placeholderString = "Input B"
        fieldB.setAccessibilityIdentifier("input-b")
        fieldB.setAccessibilityTitle("Input B")
        content.addSubview(fieldB)
        self.inputB = fieldB

        let noFocus = UnfocusableTextField(frame: NSRect(x: 20, y: 35, width: 410, height: 28))
        noFocus.refusesFirstResponder = true
        noFocus.isEditable = true
        noFocus.isSelectable = true
        noFocus.stringValue = "Cannot Focus"
        noFocus.setAccessibilityIdentifier("unfocusable-input")
        noFocus.setAccessibilityTitle("Unfocusable Input")
        content.addSubview(noFocus)
        self.unfocusableInput = noFocus

        let rowStatus = NSTextField(labelWithString: "No Row Deleted")
        rowStatus.frame = NSRect(x: 20, y: 435, width: 240, height: 24)
        rowStatus.setAccessibilityIdentifier("row-action-label")
        content.addSubview(rowStatus)
        self.rowActionLabel = rowStatus

        let prependBtn = NSButton(title: "Prepend Row", target: self, action: #selector(prependRow))
        prependBtn.frame = NSRect(x: 280, y: 430, width: 150, height: 32)
        prependBtn.setAccessibilityIdentifier("prepend-row-btn")
        content.addSubview(prependBtn)

        let listBox = NSView(frame: NSRect(x: 20, y: 315, width: 410, height: 110))
        content.addSubview(listBox)
        self.rowsContainer = listBox
        rebuildRows()

        let armSlowBtn = NSButton(title: "Arm Slow Subtree", target: self, action: #selector(armSlowSubtree))
        armSlowBtn.frame = NSRect(x: 20, y: 2, width: 150, height: 28)
        armSlowBtn.setAccessibilityIdentifier("arm-slow-btn")
        content.addSubview(armSlowBtn)

        let sv1 = SlowChildrenView(frame: NSRect(x: 180, y: 2, width: 20, height: 20))
        sv1.setAccessibilityIdentifier("slow-subtree-1")
        content.addSubview(sv1)
        self.slowView1 = sv1

        let sv2 = SlowChildrenView(frame: NSRect(x: 210, y: 2, width: 20, height: 20))
        sv2.setAccessibilityIdentifier("slow-subtree-2")
        content.addSubview(sv2)
        self.slowView2 = sv2

        let clearBtn = NSButton(title: "Clear Inputs", target: self, action: #selector(clearInputs))
        clearBtn.frame = NSRect(x: 235, y: 2, width: 100, height: 28)
        clearBtn.setAccessibilityIdentifier("clear-inputs-btn")
        content.addSubview(clearBtn)

        let stealBtn = NSButton(title: "Toggle Focus Steal", target: self, action: #selector(toggleFocusSteal))
        stealBtn.frame = NSRect(x: 340, y: 2, width: 110, height: 28)
        stealBtn.setAccessibilityIdentifier("focus-steal-toggle")
        content.addSubview(stealBtn)

        let slowLabel = NSTextField(labelWithString: "Slow Clicks: 0")
        slowLabel.frame = NSRect(x: 20, y: 480, width: 220, height: 24)
        slowLabel.setAccessibilityIdentifier("slow-click-label")
        content.addSubview(slowLabel)
        self.slowClickLabel = slowLabel

        let slowBtn = NSButton(title: "Slow Click", target: self, action: #selector(slowClickAction))
        slowBtn.frame = NSRect(x: 280, y: 476, width: 150, height: 32)
        slowBtn.setAccessibilityIdentifier("slow-click-btn")
        content.addSubview(slowBtn)

        window.contentView = content
        self.mainWindow = window
    }

    private func setupProtectedWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 610, y: 220, width: 340, height: 160),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "axctl Protected Window"
        window.sharingType = .none
        window.setAccessibilityIdentifier("protected-window")

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 160))
        let secret = NSTextField(labelWithString: "Protected Window Secret Text")
        secret.frame = NSRect(x: 20, y: 68, width: 300, height: 24)
        secret.setAccessibilityIdentifier("protected-label")
        content.addSubview(secret)

        window.contentView = content
        self.protectedWindow = window
    }

    /// A table whose row name and Delete button are in different cells.
    private func setupTableWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 610, y: 420, width: 340, height: 230),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "axctl Table Window"
        window.setAccessibilityIdentifier("table-window")

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 230))

        let action = NSTextField(labelWithString: "No Table Row Deleted")
        action.frame = NSRect(x: 10, y: 198, width: 170, height: 22)
        action.setAccessibilityIdentifier("table-action-label")
        content.addSubview(action)
        self.tableActionLabel = action

        let insertBtn = NSButton(title: "Insert Table Row", target: self, action: #selector(insertTableRow))
        insertBtn.frame = NSRect(x: 185, y: 193, width: 145, height: 32)
        insertBtn.setAccessibilityIdentifier("insert-table-row-btn")
        content.addSubview(insertBtn)

        let table = NSTableView()
        table.rowHeight = 28
        for (id, width) in [("name", 170.0), ("action", 110.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.width = CGFloat(width)
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 340, height: 188))
        scroll.documentView = table
        content.addSubview(scroll)
        self.tableView = table

        window.contentView = content
        self.tableWindow = window
    }

    func numberOfRows(in tableView: NSTableView) -> Int { tableNames.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableColumn?.identifier.rawValue == "name" {
            return NSTextField(labelWithString: tableNames[row])
        }
        return NSButton(title: "Delete", target: self, action: #selector(deleteTableRowClicked(_:)))
    }

    @objc private func insertTableRow() {
        tableNames.insert("IMPORTANT", at: 0)
        tableView.reloadData()
    }

    @objc private func deleteTableRowClicked(_ sender: NSButton) {
        let row = tableView.row(for: sender)
        guard row >= 0 else { return }
        tableActionLabel.stringValue = "Deleted \(tableNames[row])"
        NSAccessibility.post(element: tableActionLabel!, notification: .valueChanged)
    }

    private func setupSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                NSApp.terminate(nil)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    @objc private func slowClickAction() {
        slowClickCount += 1
        slowClickLabel.stringValue = "Slow Clicks: \(slowClickCount)"
        NSAccessibility.post(element: slowClickLabel!, notification: .valueChanged)
        Thread.sleep(forTimeInterval: 7.0)
    }

    @objc private func toggleStatus() {
        clickCount += 1
        statusLabel.stringValue = "Clicked \(clickCount)"
        NSAccessibility.post(element: statusLabel!, notification: .valueChanged)
    }

    @objc private func firstDuplicateClicked() {
        dupLabel.stringValue = "First Duplicate Clicked"
        NSAccessibility.post(element: dupLabel!, notification: .valueChanged)
    }

    @objc private func secondDuplicateClicked() {
        dupLabel.stringValue = "Second Duplicate Clicked"
        NSAccessibility.post(element: dupLabel!, notification: .valueChanged)
    }

    private func rebuildRows() {
        for sub in rowsContainer.subviews { sub.removeFromSuperview() }
        for (idx, name) in rowNames.enumerated() {
            let y = CGFloat(max(0, 74 - idx * 34))
            let rowBox = NSBox(frame: NSRect(x: 0, y: y, width: 410, height: 32))
            rowBox.boxType = .custom
            rowBox.isTransparent = true
            rowBox.titlePosition = .noTitle
            rowBox.contentViewMargins = .zero

            let label = NSTextField(labelWithString: name)
            label.frame = NSRect(x: 4, y: 4, width: 220, height: 22)
            rowBox.contentView?.addSubview(label)

            let delBtn = NSButton(title: "Delete", target: self, action: #selector(deleteRowClicked(_:)))
            delBtn.frame = NSRect(x: 260, y: 0, width: 120, height: 30)
            delBtn.tag = idx
            rowBox.contentView?.addSubview(delBtn)

            rowsContainer.addSubview(rowBox)
        }
    }

    @objc private func armSlowSubtree() {
        slowView1.shouldHang = true
        slowView2.shouldHang = true
    }

    @objc private func clearInputs() {
        inputA.stringValue = ""
        inputB.stringValue = ""
        mainWindow.makeFirstResponder(inputA)
    }

    @objc private func toggleFocusSteal() {
        stealFocusOnClipboard.toggle()
        if stealFocusOnClipboard {
            lastPasteboardChange = NSPasteboard.general.changeCount
            clipboardWatchTimer?.invalidate()
            clipboardWatchTimer = Timer.scheduledTimer(withTimeInterval: 0.005, repeats: true) { [weak self] _ in
                guard let self = self, self.stealFocusOnClipboard else { return }
                let cc = NSPasteboard.general.changeCount
                if cc != self.lastPasteboardChange {
                    self.lastPasteboardChange = cc
                    self.mainWindow.makeFirstResponder(self.inputB)
                }
            }
        } else {
            clipboardWatchTimer?.invalidate()
            clipboardWatchTimer = nil
        }
    }

    @objc private func prependRow() {
        rowNames.insert("Row New", at: 0)
        rebuildRows()
    }

    @objc private func deleteRowClicked(_ sender: NSButton) {
        let idx = sender.tag
        if idx >= 0 && idx < rowNames.count {
            rowActionLabel.stringValue = "Deleted \(rowNames[idx])"
            NSAccessibility.post(element: rowActionLabel!, notification: .valueChanged)
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = FixtureDelegate()
app.delegate = delegate
app.run()
