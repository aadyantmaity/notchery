import Foundation

/// Gets pages from a PDF together with their links, bookmarks, form fields and layers. It can also join such parts
/// into one PDF. The merge and split tools use this.
struct PDFPart {
    /// A bookmark and the bookmarks in it.
    struct Bookmark {
        var dict: PDFDict
        var children: [Bookmark]
    }

    let pages: [Int]
    var bookmarks: [Bookmark] = []
    /// The settings of the form, and its top-level fields.
    var form: PDFDict?
    var fields: [Int] = []
    var layers: PDFDict?
    /// The name and the file.
    var attachments: [(name: Data, file: PDFValue)] = []
    var language: PDFValue?
    var metadata: PDFValue?
}

extension PDFGraph {
    /// Keeps the pages at `indices`, where the first page is 0. It removes all data of the other pages from the
    /// graph.
    mutating func takePart(_ source: Source, keeping indices: [Int]) -> PDFPart {
        let kept = indices.map { source.pages[$0].id }
        let keptSet = Set(kept)
        let removed = source.pages.filter { !keptSet.contains($0.id) }
        let catalog = objects[source.catalog]?.dict ?? [:]
        let names = dict(catalog["Names"]) ?? [:]
        let destinations = Destinations(self, catalog: catalog, names: names, pages: source.pages.map(\.id))

        let keptAnnotations = Set(kept.flatMap { annotations(of: objects[$0]?.dict ?? [:]) ?? [] }.compactMap(\.ref))
        for page in removed {
            for id in (annotations(of: objects[page.id]?.dict ?? [:]) ?? []).compactMap(\.ref) where !keptAnnotations.contains(id) {
                objects[id] = nil
            }
            objects[page.id] = nil
        }
        // Everything that follows reads the old catalog from this copy.
        let outlines = bookmarks(under: dict(catalog["Outlines"]), destinations, dropsUnknown: !removed.isEmpty)
        let form = dict(catalog["AcroForm"])
        var layers = dict(catalog["OCProperties"])
        if !removed.isEmpty {
            keepOnlyKnownEntries(of: kept)
            dropTags()
            // Programs such as Illustrator keep a copy of the full document in this data.
            dropPrivateData()
            dropOldStructure(source)
            let reached = dropUnusedResources(source, kept: kept)
            layers = layers.flatMap { usedLayers($0, in: reached) }
            dropLayers(dict(catalog["OCProperties"]), notIn: reached)
        }
        var widgets = Set<Int>()
        for id in kept {
            guard var page = objects[id]?.dict else { continue }
            // Article threads and the tag tree refer to other pages. Thus the result does not include them.
            page["B"] = nil
            page["StructParents"] = nil
            if let annotations = annotations(of: page) {
                page["Annots"] = .array(annotations.filter { annotation in
                    guard let annotationID = annotation.ref else { return true }
                    if objects[annotationID]?.dict["Subtype"]?.name == "Widget" { widgets.insert(annotationID) }
                    return settleDestination(of: annotationID, destinations, dropsUnknown: !removed.isEmpty)
                })
            }
            objects[id]?.dict = page
        }

        var part = PDFPart(pages: kept)
        part.language = catalog["Lang"]
        // The metadata can contain small pictures of the removed pages.
        if removed.isEmpty { part.metadata = catalog["Metadata"] }
        part.layers = layers
        part.bookmarks = outlines
        if let form {
            part.form = form
            part.fields = (form["Fields"]?.array ?? []).compactMap(\.ref)
            if !removed.isEmpty {
                // The default resources can be the resources of a page.
                part.form?["DR"] = dict(form["DR"]).map { .dict($0.filter { ["Font", "Encoding"].contains($0.key) }) }
            }
        }
        if !removed.isEmpty {
            // Some files do not list all fields in the form.
            let roots = Set(part.fields).union(widgets.map(rootField))
            let left = roots.filter { pruneField($0, keeping: widgets, depth: 0) }
            part.fields = part.fields.filter(left.contains)
        }
        // An attachment belongs to the full PDF and not to some of its pages.
        if removed.isEmpty { part.attachments = entries(ofNameTree: names["EmbeddedFiles"]) }
        return part
    }

    private func rootField(of widget: Int) -> Int {
        var id = widget
        for _ in 0..<50 {
            guard let parent = objects[id]?.dict["Parent"]?.ref, objects[parent] != nil else { break }
            id = parent
        }
        return id
    }

    /// Actions that cannot refer to other pages.
    private static let safeActions: Set<String> = ["URI", "GoToR", "Launch", "Named", "JavaScript", "SubmitForm", "ResetForm", "SetOCGState"]

    private static let pageEntries: Set<String> = [
        "Type", "Parent", "Resources", "MediaBox", "CropBox", "BleedBox", "TrimBox", "ArtBox", "Rotate", "Contents", "Annots", "Group",
        "UserUnit", "Tabs",
    ]

    /// A page can refer to other pages in many ways, and new versions of PDF add more. Thus this is a list of the entries
    /// to keep and not a list of the entries to remove.
    private mutating func keepOnlyKnownEntries(of pages: [Int]) {
        for id in pages {
            let known = (objects[id]?.dict ?? [:]).filter { Self.pageEntries.contains($0.key) }
            objects[id]?.dict = known
        }
        for (id, object) in objects where object.dict["Thumb"] != nil || object.dict["AA"] != nil || object.dict["Next"] != nil && object.dict["S"] != nil {
            objects[id]?.dict["Thumb"] = nil
            // The scripts of a form calculate and format its fields.
            if let events = dict(object.dict["AA"]) {
                let scripts = events.filter { dict($0.value)?["S"]?.name == "JavaScript" }
                objects[id]?.dict["AA"] = scripts.isEmpty ? nil : .dict(scripts)
            }
            objects[id]?.dict["Next"] = nil
        }
    }

    /// Signatures and other data can refer to the old catalog, and from there to all removed pages.
    private mutating func dropOldStructure(_ source: Source) {
        objects[source.catalog] = nil
        for (id, object) in objects where object.dict["Type"]?.name == "Pages" || object.dict["Type"]?.name == "Catalog" || object.dict["Type"]?.name == "Outlines" {
            objects[id] = nil
        }
    }

    /// Only the layers that the kept pages use. The names of the other layers could be private.
    private func usedLayers(_ layers: PDFDict, in reached: Set<Int>) -> PDFDict? {
        func filter(_ value: PDFValue) -> PDFValue? {
            switch value {
            case .ref(let id) where objects[id]?.dict["Type"]?.name == "OCG" || objects[id]?.dict["Name"] != nil && objects[id]?.dict["OCGs"] == nil:
                return reached.contains(id) ? value : nil
            case .array(let values):
                let left = values.compactMap(filter)
                return left.contains { $0.string == nil } ? .array(left) : nil
            default: return value
            }
        }
        func filtered(_ dict: PDFDict) -> PDFDict { dict.compactMapValues { $0.array == nil ? $0 : filter($0) } }
        var result = filtered(layers)
        if let settings = dict(layers["D"]) {
            var left = filtered(settings)
            // For example, the layers that show only in print.
            let uses = (settings["AS"]?.array ?? []).compactMap { use -> PDFValue? in
                guard let use = dict(use) else { return nil }
                let left = filtered(use)
                return left["OCGs"] == nil ? nil : .dict(left)
            }
            left["AS"] = uses.isEmpty ? nil : .array(uses)
            result["D"] = .dict(left)
        }
        result["Configs"] = nil
        return result["OCGs"] == nil ? nil : result
    }

    /// Deletes the other layers. Thus a reference from any place cannot lead to their names.
    private mutating func dropLayers(_ layers: PDFDict?, notIn reached: Set<Int>) {
        let unused = Set((layers?["OCGs"]?.array ?? []).compactMap(\.ref)).subtracting(reached)
        guard !unused.isEmpty else { return }
        for (id, object) in objects where object.dict["S"]?.name == "SetOCGState" {
            objects[id]?.dict["State"] = .array((object.dict["State"]?.array ?? []).filter { $0.ref.map { !unused.contains($0) } ?? true })
        }
        for id in unused { objects[id] = nil }
    }

    /// The tags describe the text and pictures of all pages. Thus no part of them stays.
    private mutating func dropTags() {
        for (id, object) in objects {
            if ["StructElem", "StructTreeRoot"].contains(object.dict["Type"]?.name) { objects[id] = nil; continue }
            for key in ["SD", "SE", "StructParent", "StructParents", "DPart"] where object.dict[key] != nil { objects[id]?.dict[key] = nil }
        }
    }

    private func annotations(of page: PDFDict) -> [PDFValue]? { page["Annots"]?.array }

    /// Makes a link refer directly to its page and not to a name, because the result does not include names.
    /// Returns false if the target page is gone.
    private mutating func settleDestination(of id: Int, _ destinations: Destinations, dropsUnknown: Bool) -> Bool {
        guard let dict = objects[id]?.dict, let target = settled(dict, destinations, dropsUnknown: dropsUnknown) else { return false }
        objects[id]?.dict = target
        return true
    }

    /// Nil if the target page is gone.
    /// With `dropsUnknown`, also nil if the target is not known, because it can lead to data of removed pages.
    private mutating func settled(_ original: PDFDict, _ destinations: Destinations, dropsUnknown: Bool) -> PDFDict? {
        var dict = original
        if let destination = dict["Dest"], let resolved = destinations.resolve(destination) {
            guard destinations.isPage(resolved.page), objects[resolved.page] != nil else { return nil }
            dict["Dest"] = resolved.value
        } else if dropsUnknown, dict["Dest"] != nil {
            return nil
        }
        if let action = self.dict(dict["A"]), action["S"]?.name == "GoTo", let destination = action["D"],
           let resolved = destinations.resolve(destination) {
            guard destinations.isPage(resolved.page), objects[resolved.page] != nil else { return nil }
            var action = action
            action["D"] = resolved.value
            dict["A"] = .ref(add(action))
        } else if dropsUnknown, let action = self.dict(dict["A"]) {
            guard action["S"]?.name != "GoTo" else { return nil }
            dict["A"] = Self.safeActions.contains(action["S"]?.name ?? "") ? dict["A"] : nil
        }
        return dict
    }

    private mutating func bookmarks(under root: PDFDict?, _ destinations: Destinations, dropsUnknown: Bool) -> [PDFPart.Bookmark] {
        var seen = Set<Int>()
        func read(_ first: PDFValue?, depth: Int) -> [PDFPart.Bookmark] {
            var result: [PDFPart.Bookmark] = []
            var next = first?.ref
            while let id = next, depth < 100, seen.insert(id).inserted, let dict = objects[id]?.dict {
                let children = read(dict["First"], depth: depth + 1)
                var entry = dict.filter { ["Title", "Dest", "A", "C", "F", "Count"].contains($0.key) }
                if let settled = settled(entry, destinations, dropsUnknown: dropsUnknown) {
                    result.append(.init(dict: settled, children: children))
                } else if !children.isEmpty {
                    // The page of this bookmark is gone, but it contains bookmarks that work.
                    entry["Dest"] = nil
                    entry["A"] = nil
                    result.append(.init(dict: entry, children: children))
                }
                next = dict["Next"]?.ref
            }
            return result
        }
        return read(root?["First"], depth: 0)
    }

    /// Removes fields that were only on removed pages. Returns false if no part of this field stays.
    private mutating func pruneField(_ id: Int, keeping widgets: Set<Int>, depth: Int) -> Bool {
        if widgets.contains(id) { return true }
        guard depth < 50, let kids = objects[id]?.dict["Kids"]?.array else { objects[id] = nil; return false }
        let left = kids.filter { $0.ref.map { pruneField($0, keeping: widgets, depth: depth + 1) } ?? false }
        objects[id]?.dict["Kids"] = .array(left)
        if left.isEmpty { objects[id] = nil }
        return !left.isEmpty
    }

    fileprivate func entries(ofNameTree root: PDFValue?) -> [(name: Data, file: PDFValue)] {
        var result: [(Data, PDFValue)] = []
        var seen = Set<Int>()
        var waiting = root.map { [$0] } ?? []
        while let value = waiting.popLast() {
            if let id = value.ref, !seen.insert(id).inserted { continue }
            guard let node = dict(value) else { continue }
            let names = node["Names"]?.array ?? []
            for index in stride(from: 0, to: names.count - 1, by: 2) {
                if let name = names[index].string { result.append((name, names[index + 1])) }
            }
            waiting += (node["Kids"]?.array ?? []).reversed()
        }
        return result
    }

    /// The targets of links, with the pages for their names.
    private struct Destinations {
        private var named: [Data: PDFValue] = [:]
        private let pages: [Int]
        private let pageSet: Set<Int>

        func isPage(_ id: Int) -> Bool { pageSet.contains(id) }

        init(_ graph: PDFGraph, catalog: PDFDict, names: PDFDict, pages: [Int]) {
            self.pages = pages
            pageSet = Set(pages)
            // Before PDF 1.2, this was a plain dictionary. Some files still have this form.
            for (name, value) in graph.dict(catalog["Dests"]) ?? [:] { named[Self.key(name)] = graph.explicit(value) }
            for (name, value) in graph.entries(ofNameTree: names["Dests"]) { named[name] = graph.explicit(value) }
        }

        private static func key(_ name: String) -> Data { Data(name.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }) }

        /// Nil if the name has no target, or if the target is not a page in this PDF.
        func resolve(_ value: PDFValue) -> (page: Int, value: PDFValue)? {
            let found: PDFValue? = switch value {
            case .string(let name): named[name]
            case .name(let name): named[Self.key(name)]
            default: value
            }
            guard let found, var parts = found.array, let first = parts.first else { return nil }
            if let page = first.ref { return (page, found) }
            // Some files use the number of the page. After a merge, this number would be for a different page.
            guard let number = first.int, pages.indices.contains(number) else { return nil }
            parts[0] = .ref(pages[number])
            return (pages[number], .array(parts))
        }
    }

    private func explicit(_ value: PDFValue) -> PDFValue? { value.array == nil ? dict(value)?["D"] : value }

    // MARK: Putting together

    /// Returns the new catalog. With `titles`, each part gets a bookmark with that name, which contains its own
    /// bookmarks.
    mutating func assemble(_ parts: [PDFPart], titles: [String]? = nil) -> Int {
        var catalog: PDFDict = [:]
        catalog["Lang"] = parts.first { $0.language != nil }?.language
        if parts.count == 1 { catalog["Metadata"] = parts[0].metadata }

        var bookmarks = parts.flatMap(\.bookmarks)
        if let titles {
            bookmarks = zip(parts, titles).map { part, title in
                let start = PDFValue.array([.ref(part.pages[0]), .name("Fit")])
                // A negative count means that the bookmark is closed.
                return .init(dict: ["Title": .string(Self.text(title)), "Dest": start, "Count": .int(-1)], children: part.bookmarks)
            }
        }
        if !bookmarks.isEmpty {
            let root = add(["Type": .name("Outlines")])
            let visible = addBookmarks(bookmarks, under: root)
            objects[root]?.dict["Count"] = .int(visible)
            catalog["Outlines"] = .ref(root)
        }
        if let form = joinForms(parts) { catalog["AcroForm"] = .ref(add(form)) }
        if let layers = joinLayers(parts.compactMap(\.layers)) { catalog["OCProperties"] = .ref(add(layers)) }

        var usedNames = Set<Data>()
        let attachments = parts.flatMap(\.attachments)
            .map { (name: Self.unique($0.name, in: &usedNames), file: $0.file) }
            .sorted { $0.name.lexicographicallyPrecedes($1.name) }
        if !attachments.isEmpty {
            let tree = add(["Names": .array(attachments.flatMap { [.string($0.name), $0.file] })])
            catalog["Names"] = .ref(add(["EmbeddedFiles": .ref(tree)]))
        }
        let id = add(catalog)
        setPages(parts.flatMap(\.pages), in: id)
        return id
    }

    /// Returns the number of visible bookmarks.
    private mutating func addBookmarks(_ bookmarks: [PDFPart.Bookmark], under parent: Int) -> Int {
        var visible = 0
        let ids = bookmarks.map { add($0.dict) }
        for (index, bookmark) in bookmarks.enumerated() {
            let id = ids[index]
            let isOpen = (bookmark.dict["Count"]?.int ?? 0) > 0
            objects[id]?.dict["Parent"] = .ref(parent)
            objects[id]?.dict["Count"] = nil
            if index > 0 { objects[id]?.dict["Prev"] = .ref(ids[index - 1]) }
            if index + 1 < ids.count { objects[id]?.dict["Next"] = .ref(ids[index + 1]) }
            visible += 1
            if !bookmark.children.isEmpty {
                let inside = addBookmarks(bookmark.children, under: id)
                objects[id]?.dict["Count"] = .int(isOpen ? inside : -inside)
                if isOpen { visible += inside }
            }
        }
        if let first = ids.first, let last = ids.last {
            objects[parent]?.dict["First"] = .ref(first)
            objects[parent]?.dict["Last"] = .ref(last)
        }
        return visible
    }

    private mutating func joinForms(_ parts: [PDFPart]) -> PDFDict? {
        let parts = parts.filter { $0.form != nil && !$0.fields.isEmpty }
        guard !parts.isEmpty else { return nil }
        var fields: [PDFValue] = [], order: [PDFValue] = [], resources: PDFDict = [:], flags = 0
        var usedNames = Set<Data>()
        var result: PDFDict = [:]
        for part in parts {
            let form = part.form ?? [:]
            for id in part.fields {
                // Two fields with the same name would share one value. Then a change in one form would also change
                // the other form.
                if let name = objects[id]?.dict["T"]?.string { objects[id]?.dict["T"] = .string(Self.unique(name, in: &usedNames)) }
                for key in ["DA", "Q"] where objects[id]?.dict[key] == nil { objects[id]?.dict[key] = form[key] }
                fields.append(.ref(id))
            }
            order += (form["CO"]?.array ?? []).filter { $0.ref.map { objects[$0] != nil } ?? false }
            flags |= form["SigFlags"]?.int ?? 0
            if form["NeedAppearances"]?.isTrue == true { result["NeedAppearances"] = .bool(true) }
            if result["DA"] == nil { result["DA"] = form["DA"] }
            for (kind, value) in dict(form["DR"]) ?? [:] {
                if let more = dict(value) {
                    resources[kind] = .dict((dict(resources[kind]) ?? [:]).merging(more) { first, _ in first })
                } else if resources[kind] == nil {
                    resources[kind] = value
                }
            }
        }
        result["Fields"] = .array(fields)
        if !order.isEmpty { result["CO"] = .array(order) }
        if !resources.isEmpty { result["DR"] = .dict(resources) }
        if flags != 0 { result["SigFlags"] = .int(flags) }
        return result
    }

    /// Hidden layers must stay hidden.
    private func joinLayers(_ all: [PDFDict]) -> PDFDict? {
        guard all.count > 1 else { return all.first }
        var groups: [PDFValue] = [], off: [PDFValue] = [], order: [PDFValue] = [], uses: [PDFValue] = []
        for layers in all {
            let mine = layers["OCGs"]?.array ?? []
            let settings = dict(layers["D"]) ?? [:]
            groups += mine
            let on = settings["ON"]?.array ?? []
            off += settings["BaseState"]?.name == "OFF" ? mine.filter { !on.contains($0) } : settings["OFF"]?.array ?? []
            order += settings["Order"]?.array ?? mine
            uses += settings["AS"]?.array ?? []
        }
        return ["OCGs": .array(groups), "D": .dict(["OFF": .array(off), "Order": .array(order), "AS": .array(uses)])]
    }

    /// "name", "name 2", "name 3".
    private static func unique(_ name: Data, in used: inout Set<Data>) -> Data {
        if used.insert(name).inserted { return name }
        let isUTF16 = name.starts(with: [0xFE, 0xFF])
        for number in 2... {
            let ending = " \(number)".utf8
            let candidate = name + (isUTF16 ? Data(ending.flatMap { [0, $0] }) : Data(ending))
            if used.insert(candidate).inserted { return candidate }
        }
        return name
    }

    /// Text in the format of PDF.
    static func text(_ text: String) -> Data {
        text.allSatisfy(\.isASCII) ? Data(text.utf8) : Data([0xFE, 0xFF]) + text.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
    }
}
