#if os(Windows)
    import AppKit
    import CHoverWin
    import Foundation
    import WinSDK

    /// Explorer and Excel, worked through their own interfaces instead of the screen: what `AppScript.swift` does with Finder, Numbers
    /// and Excel on a Mac, with the same questions and answers.
    enum AppScript {
        struct Target: Sendable, Equatable { let bundleID: String, name: String, pid: pid_t }

        /// The app in front if it is one of these, unless its window or the app is hidden from Holo.
        static func inFront(_ apps: [String: String]) -> Target? {
            guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier, let name = apps[id],
                !HiddenApps.hides(id), HiddenWindows.front == nil
            else { return nil }
            return Target(bundleID: id, name: name == "Finder" ? "File Explorer" : name, pid: app.processIdentifier)
        }

        /// `slow`: what Holo is told when the app does not answer.
        static func run(
            _ source: String, _ query: [String: Any], in target: Target, slow: String, explain: (String) -> String
        ) async throws -> [String: Any] {
            if let reached = await InputDriver.reached { reached("script"); throw InputError("a self-test") }
            let windows = windows(of: target.pid), excel = source == SpreadsheetScript.source, shown = NSWorkspace.shared.folderInFront
            nonisolated(unsafe) let query = query
            let answer = Answer()
            Thread.detachNewThread {
                guard hv_com_enter() else { return answer.give(["error": "Windows did not answer"]) }
                do {
                    answer.give(try excel ? ExcelBook(query, windows: windows).run() : ExplorerFolder(query, shown: shown).run())
                } catch let failure as Failed { answer.give(["error": failure.what]) } catch { answer.give(["error": error.localizedDescription]) }
                hv_com_leave()
            }
            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
            while true {
                if let out = answer.taken {
                    if let error = out["error"] as? String { throw InputError(explain(error)) }
                    return out
                }
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw InputError(slow) }
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        private final class Answer: @unchecked Sendable {
            private let lock = NSLock()
            private var out: [String: Any]?
            func give(_ value: [String: Any]) { lock.withLock { out = value } }
            var taken: [String: Any]? { lock.withLock { out } }
        }

        struct Failed: Error { let what: String; init(_ what: String) { self.what = what } }

        /// The app's windows on screen, front first.
        private static func windows(of pid: pid_t) -> [UInt64] {
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            return list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
                .compactMap { ($0[kCGWindowNumber as String] as? Int).map(UInt64.init) }
        }

        static func text(_ p: UnsafeMutablePointer<UInt16>?) -> String {
            guard let p else { return "" }
            defer { hv_free(p) }
            return String(decodingCString: p, as: UTF16.self)
        }
        static func wide(_ s: String) -> [UInt16] { Array(s.utf16) + [0] }
    }

    // MARK: Explorer

    /// The folder of the Explorer window in front.
    private struct ExplorerFolder {
        typealias Failed = AppScript.Failed
        private let q: [String: Any]
        private let start: String, selected: [String], home = NSHomeDirectory().windowsPath

        /// `shown`: the window in front, 0 for the desktop. Never another folder than the one the user sees.
        init(_ query: [String: Any], shown: UInt64?) throws {
            q = query
            var path: UnsafeMutablePointer<UInt16>?, chosen: UnsafeMutablePointer<UInt16>?
            guard let shown, hv_folder_shown(shown, &path, &chosen) else { throw Failed("place") }
            start = AppScript.text(path)
            selected = AppScript.text(chosen).split(separator: "\n").map(String.init)
        }

        func run() throws -> [String: Any] {
            if let at = q["at"] as? String, at != start { throw Failed("changed") }
            switch q["do"] as? String {
            case "list": return try list()
            case "check":
                try mine(start)
                return ["at": start, "names": try find(names(start))]
            case "move": return try move()
            case "rename": return try rename()
            case "folder": return try folder()
            case "trash": return try trash()
            default: throw Failed("unknown")
            }
        }

        private static func plain(_ s: String) -> String { s.precomposedStringWithCanonicalMapping.lowercased() }
        private func join(_ folder: String, _ name: String) -> String { folder.hasSuffix("\\") ? folder + name : folder + "\\" + name }

        /// What Explorer shows there: hidden and system files are left alone.
        private func entries(_ folder: String) throws -> [Entry] {
            var data = WIN32_FIND_DATAW(), out: [Entry] = []
            let search = join(folder, "*").withCString(encodedAs: UTF16.self) { FindFirstFileExW($0, FindExInfoBasic, &data, FindExSearchNameMatch, nil, 0) }
            guard let search, search != INVALID_HANDLE_VALUE else { throw Failed("place") }
            defer { FindClose(search) }
            repeat {
                let name = withUnsafePointer(to: &data.cFileName) {
                    $0.withMemoryRebound(to: WCHAR.self, capacity: Int(MAX_PATH)) { String(decodingCString: $0, as: UTF16.self) }
                }
                let flags = Int32(bitPattern: data.dwFileAttributes)
                guard name != ".", name != "..", flags & (FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_SYSTEM) == 0 else { continue }
                let ticks = UInt64(data.ftLastWriteTime.dwHighDateTime) << 32 | UInt64(data.ftLastWriteTime.dwLowDateTime)
                out.append(
                    Entry(
                        name: name, folder: flags & FILE_ATTRIBUTE_DIRECTORY != 0, size: Int64(data.nFileSizeHigh) << 32 | Int64(data.nFileSizeLow),
                        date: Double(ticks) / 10_000 - 11_644_473_600_000))
            } while FindNextFileW(search, &data)
            return out
        }
        private struct Entry { let name: String, folder: Bool, size: Int64, date: Double }
        private func names(_ folder: String) throws -> [String] { try entries(folder).map(\.name) }

        /// "Photos/2024", "..", "~/Documents": every part must exist.
        private func walk(_ to: String) throws -> String {
            var at = start
            for part in to.split(separator: "/").map(String.init) where part != "." {
                if part == "~" {
                    at = home
                } else if part == ".." {
                    guard let cut = at.lastIndex(of: "\\"), at.count > 3 else { throw Failed("folder:..") }
                    at = String(at[..<cut])
                    if at.hasSuffix(":") { at += "\\" }
                } else {
                    guard let found = try entries(at).first(where: { $0.folder && Self.plain($0.name) == Self.plain(part) }) else {
                        throw Failed("folder:" + part)
                    }
                    at = join(at, found.name)
                }
            }
            return at
        }

        /// The system's and the apps' own folders are not for Holo to change.
        @discardableResult private func mine(_ folder: String) throws -> String {
            let real = Self.final(folder) ?? folder
            for path in [folder, real] where Self.protected(path, home: home) { throw Failed("system:" + folder) }
            return folder
        }
        /// Where a folder really is, links followed.
        private static func final(_ path: String) -> String? {
            let handle = path.withCString(encodedAs: UTF16.self) {
                CreateFileW(
                    $0, 0, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
            defer { CloseHandle(handle) }
            var out = [WCHAR](repeating: 0, count: 32768)
            guard GetFinalPathNameByHandleW(handle, &out, DWORD(out.count), 0) > 0 else { return nil }
            let text = String(decodingCString: out, as: UTF16.self)
            return text.hasPrefix("\\\\?\\UNC\\") ? "\\\\" + text.dropFirst(8) : text.hasPrefix("\\\\?\\") ? String(text.dropFirst(4)) : text
        }
        static func protected(_ path: String, home: String) -> Bool {
            let p = path.lowercased() + "\\", drive = ProcessInfo.processInfo.environment["SystemDrive"]?.lowercased() ?? "c:"
            let system = ["windows", "program files", "program files (x86)", "programdata", "$recycle.bin", "system volume information", "recovery", "boot"]
            if p == drive + "\\\\" || p == drive + "\\" { return true }
            return system.contains { p.hasPrefix(drive + "\\" + $0 + "\\") } || p.hasPrefix(home.lowercased() + "\\appdata\\")
                || p.contains("\\startup\\") || p == drive + "\\users\\"
        }

        /// What is really there under the names Holo gave: it may not see the extension.
        private func find(_ all: [String]) throws -> [String] {
            var gone: [String] = []
            let found = (q["names"] as? [String] ?? []).compactMap { asked -> String? in
                if let same = all.first(where: { Self.plain($0) == Self.plain(asked) }) { return same }
                let stem = all.filter { Self.plain(($0 as NSString).deletingPathExtension) == Self.plain(asked) }
                if stem.count != 1 { gone.append(asked) }
                return stem.count == 1 ? stem[0] : nil
            }
            guard gone.isEmpty else { throw Failed("missing:" + gone.joined(separator: ", ")) }
            guard Set(found).count == found.count else { throw Failed("twice") }
            return found
        }

        private func act(_ what: Int, _ name: String, _ to: String) -> String? {
            let status = hv_file_do(Int32(what), AppScript.wide(join(start, name)), AppScript.wide(to))
            guard status < 0 else { return nil }
            switch UInt32(bitPattern: status) {
            case 0x8007_0020, 0x8027_0024: return "\(name): open in another app"
            case 0x8007_0005, 0x8027_0021: return "\(name): Windows asks for an administrator"
            case 0x8007_00B7: return "\(name): that name is taken"
            case 0x8007_0032: return "\(name): this disk has no Recycle Bin, so it would be lost for good"
            default: return "\(name): Windows refused (\(String(UInt32(bitPattern: status), radix: 16)))"
            }
        }

        private func list() throws -> [String: Any] {
            let folder = try (q["folder"] as? String).map(walk) ?? start, match = (q["match"] as? String).map(Self.plain)
            var items = try entries(folder).filter { e in !e.name.hasPrefix(".") && match.map { Self.plain(e.name).contains($0) } ?? true }
            let total = items.count
            switch q["sort"] as? String {
            case "date": items.sort { $0.date > $1.date }
            case "size": items.sort { $0.size > $1.size }
            default: items.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
            let shown = items.prefix(q["max"] as? Int ?? 200).map { e -> [String: Any] in
                ["name": e.name, "kind": AppScript.text(hv_file_kind(AppScript.wide(e.name), e.folder)), "folder": e.folder, "size": e.size, "date": e.date]
            }
            return ["at": folder, "total": total, "items": shown, "selected": folder == start ? selected : []]
        }

        private func move() throws -> [String: Any] {
            try mine(start)
            let to = try mine(walk(q["to"] as? String ?? "")), found = try find(names(start))
            guard to.lowercased() != start.lowercased() else { throw Failed("same") }
            let taken = Set(try names(to).map(Self.plain)), clash = found.filter { taken.contains(Self.plain($0)) }
            guard clash.isEmpty else { throw Failed("taken:" + clash.joined(separator: ", ")) }
            let failed = found.compactMap { act(HV_FILE_MOVE, $0, to) }
            let there = Set(try names(to).map(Self.plain)), left = Set(try names(start).map(Self.plain))
            let moved = found.filter { there.contains(Self.plain($0)) }
            return ["at": start, "to": to, "failed": failed, "moved": moved, "left": moved.filter { left.contains(Self.plain($0)) }]
        }

        private func rename() throws -> [String: Any] {
            try mine(start)
            let all = try entries(start), found = try find(all.map(\.name)), asked = q["to"] as? [String] ?? []
            let files = Set(all.filter { !$0.folder }.map(\.name))
            let list = zip(found, asked).map { from, to -> (from: String, to: String) in
                let old = (from as NSString).pathExtension, bare = to.range(of: #"\.[A-Za-z][A-Za-z0-9]{0,7}$"#, options: .regularExpression) == nil
                return (from, to + (bare && files.contains(from) && !old.isEmpty ? "." + old : ""))
            }
            for x in list {
                let name = Self.plain((x.to as NSString).deletingPathExtension)
                let device = name.range(of: #"^(con|prn|aux|nul|com\d|lpt\d)$"#, options: .regularExpression) != nil
                if device || x.to.contains(where: { "<>:\"/\\|?*".contains($0) }) || x.to.hasSuffix(".") || x.to.hasSuffix(" ") {
                    throw Failed("“\(x.to)” cannot be a name on Windows")
                }
            }
            let wanted = list.map { Self.plain($0.to) }
            let clash = list.enumerated().filter { i, x in
                wanted.firstIndex(of: Self.plain(x.to)) != i
                    || (Self.plain(x.to) != Self.plain(x.from) && all.contains { Self.plain($0.name) == Self.plain(x.to) })
            }
            guard clash.isEmpty else { throw Failed("taken:" + clash.map(\.element.to).joined(separator: ", ")) }
            let failed = list.compactMap { act(HV_FILE_RENAME, $0.from, $0.to) }
            let now = Set(try names(start))
            return ["at": start, "failed": failed, "renamed": list.filter { now.contains($0.to) }.map { ["from": $0.from, "to": $0.to] }]
        }

        private func folder() throws -> [String: Any] {
            try mine(start)
            let name = q["name"] as? String ?? ""
            guard !name.contains(where: { "<>:\"/\\|?*".contains($0) }), !name.hasSuffix("."), !name.hasSuffix(" ") else {
                throw Failed("“\(name)” cannot be a name on Windows")
            }
            guard try !names(start).contains(where: { Self.plain($0) == Self.plain(name) }) else { throw Failed("taken:" + name) }
            _ = join(start, name).withCString(encodedAs: UTF16.self) { CreateDirectoryW($0, nil) }
            return ["at": start, "made": try names(start).contains(name)]
        }

        private func trash() throws -> [String: Any] {
            try mine(start)
            let found = try find(names(start)), failed = found.compactMap { act(HV_FILE_RECYCLE, $0, "") }, left = Set(try names(start))
            return ["at": start, "failed": failed, "gone": found.filter { !left.contains($0) }]
        }
    }

    // MARK: Excel

    /// An object of Excel's own model.
    private final class ComObject {
        private let raw: OpaquePointer
        init(_ raw: OpaquePointer) { self.raw = raw }
        deinit { hv_object_free(raw) }

        private func value(_ v: Any?) -> hv_value {
            var out = hv_value()
            switch v {
            case let n as Bool where CFGetTypeID(n) == CFBooleanGetTypeID(): (out.kind, out.number) = (Int32(HV_V_BOOL), n ? 1 : 0)
            case let n as NSNumber: (out.kind, out.number) = (Int32(HV_V_NUMBER), n.doubleValue)
            case let n as Int: (out.kind, out.number) = (Int32(HV_V_NUMBER), Double(n))
            case let n as Double: (out.kind, out.number) = (Int32(HV_V_NUMBER), n)
            case let s as String:
                out.kind = Int32(HV_V_TEXT)
                let units = AppScript.wide(s)
                out.text = .allocate(capacity: units.count)
                out.text.initialize(from: units, count: units.count)
            case let o as ComObject: (out.kind, out.object) = (Int32(HV_V_OBJECT), o.raw)
            case let rows as [[Any]]:
                (out.kind, out.rows, out.columns) = (Int32(HV_V_GRID), Int32(rows.count), Int32(rows.first?.count ?? 0))
                let cells = rows.flatMap { $0.map { value($0) } }
                out.cells = .allocate(capacity: cells.count)
                out.cells.initialize(from: cells, count: cells.count)
            default: break
            }
            return out
        }
        private func release(_ v: hv_value) {
            v.text?.deallocate()
            if let cells = v.cells { for i in 0..<Int(v.rows * v.columns) { release(cells[i]) }; cells.deallocate() }
        }
        private static func swift(_ v: inout hv_value) -> Any? {
            switch Int(v.kind) {
            case HV_V_NUMBER: return v.number
            case HV_V_BOOL: return v.number != 0
            case HV_V_TEXT: return String(decodingCString: v.text, as: UTF16.self)
            // Days since the end of 1899, in the PC's own time.
            case HV_V_DATE: return day(v.number)
            case HV_V_ERROR: return errors[Int(v.number) & 0xFFFF] ?? "#ERROR"
            case HV_V_OBJECT:
                defer { v.object = nil }
                return ComObject(v.object)
            case HV_V_GRID: return (0..<Int(v.rows)).map { r in (0..<Int(v.columns)).map { c in swift(&v.cells[r * Int(v.columns) + c]) ?? NSNull() } }
            default: return nil
            }
        }
        private static let errors = [2000: "#NULL!", 2007: "#DIV/0!", 2015: "#VALUE!", 2023: "#REF!", 2029: "#NAME?", 2036: "#NUM!", 2042: "#N/A"]
        private static func day(_ days: Double) -> String {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: Date(timeIntervalSince1970: ((days - 25569) * 86400).rounded()))
            let date = String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
            return c.hour == 0 && c.minute == 0 ? date : date + String(format: " %02d:%02d", c.hour!, c.minute!)
        }

        @discardableResult private func invoke(_ name: String, _ how: Int, _ arguments: [Any?]) throws -> Any? {
            let given = arguments.map(value)
            defer { given.forEach(release) }
            var out = hv_value(), said: UnsafeMutablePointer<UInt16>?
            let status = hv_invoke(raw, AppScript.wide(name), Int32(how), given, Int32(given.count), &out, &said)
            let words = AppScript.text(said)
            guard status >= 0 else {
                if [0x8001_0001, 0x8001_010A, 0x800A_C472].contains(UInt32(bitPattern: status)) {
                    throw AppScript.Failed("it is busy: a cell is being edited or a dialog is open")
                }
                throw AppScript.Failed(words.isEmpty ? "\(name) (\(String(UInt32(bitPattern: status), radix: 16)))" : words)
            }
            defer { hv_value_free(&out) }
            return Self.swift(&out)
        }
        func get(_ name: String, _ arguments: Any?...) throws -> Any? { try invoke(name, HV_GET, arguments) }
        func object(_ name: String, _ arguments: Any?...) throws -> ComObject {
            guard let o = try invoke(name, HV_GET, arguments) as? ComObject else { throw AppScript.Failed("empty") }
            return o
        }
        func call(_ name: String, _ arguments: [Any?]) throws { try invoke(name, HV_CALL, arguments) }
        func set(_ name: String, _ value: Any) throws { try invoke(name, HV_PUT, [value]) }
    }

    /// The sheet in front, with the answers of `SpreadsheetScript`'s Excel part.
    private final class ExcelBook {
        typealias Failed = AppScript.Failed
        private let q: [String: Any], sheet: ComObject, at: [String: String], rows: Int, columns: Int

        init(_ query: [String: Any], windows: [UInt64]) throws {
            q = query
            guard let window = windows.first, let raw = hv_excel(window) else { throw Failed("empty") }
            let app = ComObject(raw), book = try app.object("ActiveWorkbook")
            sheet = try app.object("ActiveSheet")
            at = [
                "id": try book.get("FullName") as? String ?? "", "document": try book.get("Name") as? String ?? "",
                "sheet": try sheet.get("Name") as? String ?? "", "table": "",
            ]
            let used = try sheet.object("UsedRange")
            func number(_ o: ComObject, _ name: String) throws -> Int { Int(try o.get(name) as? Double ?? 1) }
            rows = try number(used, "Row") + number(used.object("Rows"), "Count") - 1
            columns = try number(used, "Column") + number(used.object("Columns"), "Count") - 1
            if let wanted = q["at"] as? [String: String], ["id", "sheet", "table"].contains(where: { wanted[$0] != at[$0] }) { throw Failed("changed") }
        }

        func run() throws -> [String: Any] {
            let out: [String: Any]
            switch q["do"] as? String {
            case "read": out = try read()
            case "peek": out = ["held": try held()]
            case "write": out = try write()
            case "format": out = try format()
            case "sort": out = try sort()
            default: throw Failed("unknown")
            }
            return ["at": at, "rows": rows, "columns": columns].merging(out) { _, new in new }
        }

        private func name(_ b: [Int]) -> String { "\(Spreadsheet.letters(b[1]))\(b[0]):\(Spreadsheet.letters(b[3]))\(b[2])" }
        private var cells: [[String: Any]] { q["cells"] as? [[String: Any]] ?? [] }
        private var around: [Int] {
            let r = cells.compactMap { $0["r"] as? Int }, c = cells.compactMap { $0["c"] as? Int }
            return [r.min() ?? 1, c.min() ?? 1, r.max() ?? 1, c.max() ?? 1]
        }

        /// The filled cells there, by address, in order.
        private func look(_ b: [Int]) throws -> [(a: String, v: Any, f: String?)] {
            let range = try sheet.object("Range", name(b))
            func grid(_ v: Any?) -> [[Any]] { v as? [[Any]] ?? [[v ?? NSNull()]] }
            let values = grid(try range.get("Value")), formulas = grid(try range.get("Formula"))
            var out: [(a: String, v: Any, f: String?)] = []
            for (r, line) in formulas.enumerated() {
                for (c, x) in line.enumerated() {
                    let v = values[r][c], f = (x as? String).flatMap { $0.hasPrefix("=") ? $0 : nil }
                    guard f != nil || !(v is NSNull || v as? String == "") else { continue }
                    out.append((Spreadsheet.letters(b[1] + c) + "\(b[0] + r)", v, f))
                }
            }
            return out
        }
        private func told(_ found: [(a: String, v: Any, f: String?)]) -> [[String: Any]] {
            found.map { x in
                var cell: [String: Any] = ["a": x.a, "v": x.v]
                if let f = x.f { cell["f"] = f }
                return cell
            }
        }
        private func held() throws -> [String: String] {
            let now = Dictionary(try look(around).map { ($0.a, $0) }, uniquingKeysWith: { a, _ in a })
            return Dictionary(
                cells.compactMap { c in (c["a"] as? String).flatMap { a in now[a].map { (a, $0.f ?? "\($0.v)") } } }, uniquingKeysWith: { a, _ in a })
        }

        private func read() throws -> [String: Any] {
            let w = q["box"] as? [Int] ?? [1, 1, rows, columns], r = min(w[2], rows), c = min(w[3], columns)
            let b = [w[0], w[1], min(r, w[0] + (q["maxRows"] as? Int ?? 200) - 1), min(c, w[1] + (q["maxColumns"] as? Int ?? 30) - 1)]
            let empty = b[0] > rows || b[1] > columns
            return ["box": b, "moreRows": b[2] < r, "moreColumns": b[3] < c, "empty": empty, "cells": empty ? [] : told(try look(b))]
        }

        private func write() throws -> [String: Any] {
            let expected = q["expect"] as? [String: String] ?? [:], now = try held()
            for cell in cells { if let a = cell["a"] as? String, now[a] ?? "" != expected[a] ?? "" { throw Failed("changed") } }
            let b = around, width = b[3] - b[1] + 1, height = b[2] - b[0] + 1
            if cells.count > 1, cells.count == width * height, !cells.contains(where: { $0["text"] != nil }) {
                // In one go. The cells come row by row.
                let grid = (0..<height).map { r in cells[(r * width)..<((r + 1) * width)].map { $0["v"] ?? "" } }
                try sheet.object("Range", name(b)).set("Formula", grid)
            } else {
                for cell in cells {
                    guard let a = cell["a"] as? String, let v = cell["v"] else { continue }
                    let range = try sheet.object("Range", a)
                    if cell["text"] != nil { try range.set("NumberFormat", "@") }
                    try range.set((v as? String)?.hasPrefix("=") == true ? "Formula" : "Value", v)
                }
            }
            return ["cells": told(try look(b))]
        }

        private func format() throws -> [String: Any] {
            guard let box = q["box"] as? [Int] else { throw Failed("empty") }
            let range = try sheet.object("Range", name(box))
            func color(_ c: [Int]) -> Int { c[0] | c[1] << 8 | c[2] << 16 }
            if let f = q["format"] as? String {
                let formats = [
                    "number": "#,##0.00", "currency": "#,##0.00 \"\(q["currency"] as? String ?? "€")\"", "percent": "0.00%", "date": "yyyy-mm-dd", "text": "@",
                    "automatic": "General",
                ]
                try range.set("NumberFormat", formats[f] ?? "General")
            }
            if let fill = q["fill"] as? [Int] { try range.object("Interior").set("Color", color(fill)) }
            if let text = q["color"] as? [Int] { try range.object("Font").set("Color", color(text)) }
            if let align = q["align"] as? String { try range.set("HorizontalAlignment", ["left": -4131, "center": -4108, "right": -4152][align] ?? 1) }
            return [:]
        }

        private func sort() throws -> [String: Any] {
            guard let column = q["column"] as? Int else { throw Failed("empty") }
            let key = try sheet.object("Range", Spreadsheet.letters(column) + "\(q["row"] as? Int ?? 1)"), region = try key.object("CurrentRegion")
            // Key1, Order1, Key2, Type, Order2, Key3, Order3, Header
            try region.call("Sort", [key, q["descending"] as? Bool == true ? 2 : 1, nil, nil, nil, nil, nil, q["header"] as? Bool == false ? 2 : 1])
            return ["sorted": (try region.get("Address") as? String ?? "").replacingOccurrences(of: "$", with: "")]
        }
    }
#endif
