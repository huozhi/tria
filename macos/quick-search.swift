import SwiftUI
import Carbon.HIToolbox

@MainActor
final class QuickSearchController: NSObject, NSApplicationDelegate, NSPopoverDelegate, ObservableObject {
    private var item: NSStatusItem?
    private let popover = NSPopover()
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var previousApp: NSRunningApplication?
    private var restoreFocus = true
    let library = Library()
    var openDictionary: (() -> Void)?
    @Published var pendingQuery: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item = status
        status.button?.image = NSImage(systemSymbolName: "character.book.closed", accessibilityDescription: "Tria")
        status.button?.target = self
        status.button?.action = #selector(toggle)
        popover.behavior = .transient
        popover.delegate = self
        popover.animates = false

        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let key = EventHotKeyID(signature: 0x54726961, id: 1)
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var id = EventHotKeyID()
            guard let context, let event,
                  GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == 0x54726961, id.id == 1 else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated {
                Unmanaged<QuickSearchController>.fromOpaque(context).takeUnretainedValue().toggle()
            }
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
        if installed == noErr {
            RegisterEventHotKey(UInt32(kVK_ANSI_J), UInt32(controlKey | optionKey | cmdKey), key,
                                GetApplicationEventTarget(), 0, &hotKey)
        }
        status.button?.toolTip = hotKey == nil ? "Tria · Quick Search" : "Tria · Quick Search (⌃⌥⌘J)"
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }

    @objc func toggle() {
        if popover.isShown { popover.performClose(nil); return }
        guard let button = item?.button else { return }
        restoreFocus = true
        previousApp = NSApp.isActive ? nil : NSWorkspace.shared.frontmostApplication
        let view = QuickSearch(library: library, shortcut: hotKey != nil, close: { [weak self] in
            self?.popover.performClose(nil)
        }, expand: { [weak self] query in
            guard let self else { return }
            restoreFocus = false
            popover.performClose(nil)
            pendingQuery = query
            openDictionary?()
        })
        popover.contentViewController = NSHostingController(rootView: view)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
        if restoreFocus && NSApp.isActive { previousApp?.activate() }
        previousApp = nil
    }
}

private struct QuickSearch: View {
    @ObservedObject var library: Library
    let shortcut: Bool
    let close: () -> Void
    let expand: (String) -> Void
    @State private var input = ""
    @State private var hits: [Match] = []
    @State private var index = 0
    @FocusState private var focused: Bool
    private var query: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search Tria", text: $input)
                    .textFieldStyle(.plain).font(.title3).focused($focused)
                    .onSubmit {
                        if !query.isEmpty { library.remember(query) }
                        focused = true
                    }
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                Button { input = ""; focused = true } label: { Image(systemName: "xmark.circle.fill") }
                    .opacity(input.isEmpty ? 0 : 1).disabled(input.isEmpty).help("Clear")
                Button { expand(query) } label: { Image(systemName: "arrow.up.right.square") }
                    .help("Open in Tria")
            }.buttonStyle(.plain).padding(.horizontal, 16).frame(height: 52)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if query.isEmpty {
                        let recent = Array(library.recent.prefix(6))
                        Text(recent.isEmpty ? "Try" : "Recent").font(.caption).foregroundStyle(.secondary)
                        ForEach(recent.isEmpty ? ["gehen", "电影", "whatever", "¿Me echas una mano?"] : recent, id: \.self) { word in
                            Button { input = word; focused = true } label: {
                                Label(word, systemImage: "arrow.up.left").lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    } else if hits.indices.contains(index) {
                        let hit = hits[index]
                        HStack {
                            Text(hit.title).font(.system(size: 23, weight: .medium, design: .serif)).textSelection(.enabled)
                            Spacer()
                            if hits.count > 1 {
                                Text("\(index + 1)/\(hits.count)").monospacedDigit()
                                Button { _ = move(-1) } label: { Image(systemName: "chevron.up") }
                                Button { _ = move(1) } label: { Image(systemName: "chevron.down") }
                            }
                        }.buttonStyle(.borderless)
                        Text(hit.pos).foregroundStyle(.secondary)
                        Divider()
                        gloss("English", hit.english)
                        gloss("Español", hit.spanish)
                        gloss("中文", hit.chinese)
                    } else if shouldOpenReader(query, hasExactMatch: false) {
                        Reader(text: query, token: Binding(get: { "" }, set: { input = $0 }),
                               library: library).id(query)
                    } else {
                        Text("No dictionary match").foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }.id(query)
            Divider()
            HStack {
                Text(shortcut ? "⌃⌥⌘J" : "Tria")
                Spacer()
                Text("↩ Save to Recent     esc Close")
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).frame(height: 32)
        }
        .frame(width: 410, height: 360)
        .onAppear { focused = true }
        .onExitCommand(perform: close)
        .onChange(of: query) { _, value in
            index = 0
            hits = library.quickMatches(value)
        }
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard hits.count > 1 else { return .ignored }
        index = (index + step + hits.count) % hits.count
        return .handled
    }

    @ViewBuilder private func gloss(_ language: String, _ value: String) -> some View {
        if !value.isEmpty {
            HStack(alignment: .firstTextBaseline) {
                Text(language).foregroundStyle(.secondary).frame(width: 68, alignment: .leading)
                Text(value.replacingOccurrences(of: ";", with: ", ").replacingOccurrences(of: "|", with: " "))
                    .textSelection(.enabled)
            }
        }
    }
}
