import Foundation

public enum XMPMergerError: Error, Equatable, Sendable, LocalizedError {
    case invalidXMPDocument
    case invalidRating(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidXMPDocument:
            "The existing sidecar is not an XMP xmpmeta document."
        case let .invalidRating(rating):
            "XMP rating must be -1 or between 0 and 5; got \(rating)."
        }
    }
}

public struct XMPMerger: Sendable {
    private static let xmpMetaNamespaceURI = "adobe:ns:meta/"
    private static let rdfNamespaceURI = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    private static let requiredNamespaces: [(prefix: String, uri: String)] = [
        ("xmp", "http://ns.adobe.com/xap/1.0/"),
        ("xmpDM", "http://ns.adobe.com/xmp/1.0/DynamicMedia/"),
        ("dc", "http://purl.org/dc/elements/1.1/"),
        ("lr", "http://ns.adobe.com/lightroom/1.0/"),
        ("digiKam", "http://www.digikam.org/ns/1.0/"),
        ("photoshop", "http://ns.adobe.com/photoshop/1.0/"),
    ]

    public init() {}

    public func sidecarURL(for fileURL: URL) -> URL {
        fileURL.deletingPathExtension().appendingPathExtension("xmp")
    }

    public func mergedXML(existingXML: String?, update: XMPMetadataUpdate) throws -> String {
        try mergedXML(in: document(from: existingXML), update: update)
    }

    private func mergedXML(in document: XMLDocument, update: XMPMetadataUpdate) throws -> String {
        guard let root = document.rootElement(), isXMPMetaRoot(root) else {
            throw XMPMergerError.invalidXMPDocument
        }

        let rdfElement: XMLElement
        if let existing = childElements(of: root, localName: "RDF", namespaceURI: Self.rdfNamespaceURI).first {
            rdfElement = existing
        } else {
            let created = XMLElement(name: "rdf:RDF", uri: Self.rdfNamespaceURI)
            created.addNamespace(namespaceNode(prefix: "rdf", uri: Self.rdfNamespaceURI))
            root.addChild(created)
            rdfElement = created
        }

        rdfElement.addNamespace(namespaceNode(prefix: "rdf", uri: Self.rdfNamespaceURI))

        let description: XMLElement
        if let existing = childElements(of: rdfElement, localName: "Description", namespaceURI: Self.rdfNamespaceURI).first {
            description = existing
        } else {
            let created = XMLElement(name: "rdf:Description", uri: Self.rdfNamespaceURI)
            rdfElement.addChild(created)
            description = created
        }

        ensureRequiredNamespaces(on: description)
        if attribute(named: "about", namespaceURI: Self.rdfNamespaceURI, qualifiedName: "rdf:about", on: description) == nil {
            setAttribute(named: "about", namespaceURI: Self.rdfNamespaceURI, qualifiedName: "rdf:about", value: "", on: description)
        }

        if let rating = update.rating {
            guard rating == -1 || (0...5).contains(rating) else {
                throw XMPMergerError.invalidRating(rating)
            }
            setMetadataAttribute(
                named: "Rating",
                namespaceURI: "http://ns.adobe.com/xap/1.0/",
                qualifiedName: "xmp:Rating",
                value: String(rating),
                on: description
            )
        }

        if let pickFlag = update.pickFlag {
            switch pickFlag {
            case .pick:
                setMetadataAttribute(
                    named: "pick",
                    namespaceURI: "http://ns.adobe.com/xmp/1.0/DynamicMedia/",
                    qualifiedName: "xmpDM:pick",
                    value: "1",
                    on: description
                )
                setMetadataAttribute(
                    named: "good",
                    namespaceURI: "http://ns.adobe.com/xmp/1.0/DynamicMedia/",
                    qualifiedName: "xmpDM:good",
                    value: "True",
                    on: description
                )
            case .reject:
                setMetadataAttribute(
                    named: "pick",
                    namespaceURI: "http://ns.adobe.com/xmp/1.0/DynamicMedia/",
                    qualifiedName: "xmpDM:pick",
                    value: "-1",
                    on: description
                )
                setMetadataAttribute(
                    named: "good",
                    namespaceURI: "http://ns.adobe.com/xmp/1.0/DynamicMedia/",
                    qualifiedName: "xmpDM:good",
                    value: "False",
                    on: description
                )
            case .unflagged:
                setMetadataAttribute(
                    named: "pick",
                    namespaceURI: "http://ns.adobe.com/xmp/1.0/DynamicMedia/",
                    qualifiedName: "xmpDM:pick",
                    value: "0",
                    on: description
                )
                removeAttribute(
                    named: "good",
                    namespaceURI: "http://ns.adobe.com/xmp/1.0/DynamicMedia/",
                    qualifiedName: "xmpDM:good",
                    on: description
                )
                removeChildElements(
                    of: description,
                    localName: "good",
                    namespaceURI: "http://ns.adobe.com/xmp/1.0/DynamicMedia/"
                )
            }
        }

        if let colorLabel = update.colorLabel {
            let canonicalLabel = canonicalColorLabel(colorLabel)
            setMetadataAttribute(
                named: "Label",
                namespaceURI: "http://ns.adobe.com/xap/1.0/",
                qualifiedName: "xmp:Label",
                value: canonicalLabel,
                on: description
            )
            setMetadataAttribute(
                named: "LabelColor",
                namespaceURI: "http://ns.adobe.com/photoshop/1.0/",
                qualifiedName: "photoshop:LabelColor",
                value: canonicalLabel.lowercased(),
                on: description
            )
        }

        if !update.keywords.isEmpty {
            let keywords = deduplicated(existingKeywords(in: description) + update.keywords.filter { !$0.isEmpty })
            setKeywordContainer(
                on: description,
                localName: "subject",
                namespaceURI: "http://purl.org/dc/elements/1.1/",
                qualifiedName: "dc:subject",
                collectionName: "rdf:Bag",
                keywords: keywords
            )
            setKeywordContainer(
                on: description,
                localName: "hierarchicalSubject",
                namespaceURI: "http://ns.adobe.com/lightroom/1.0/",
                qualifiedName: "lr:hierarchicalSubject",
                collectionName: "rdf:Bag",
                keywords: keywords
            )
            setKeywordContainer(
                on: description,
                localName: "TagsList",
                namespaceURI: "http://www.digikam.org/ns/1.0/",
                qualifiedName: "digiKam:TagsList",
                collectionName: "rdf:Seq",
                keywords: keywords
            )
        }

        return document.xmlString(options: [.nodePrettyPrint])
    }

    @discardableResult
    public func writeSidecar(update: XMPMetadataUpdate, for fileURL: URL) throws -> URL {
        let destination = sidecarURL(for: fileURL)
        let document: XMLDocument
        if FileManager.default.fileExists(atPath: destination.path) {
            document = try XMLDocument(data: Data(contentsOf: destination))
        } else {
            document = try self.document(from: nil)
        }
        let merged = try mergedXML(in: document, update: update)
        try atomicWrite(merged, to: destination)
        return destination
    }

    private func document(from existingXML: String?) throws -> XMLDocument {
        if let existingXML, !existingXML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return try XMLDocument(xmlString: existingXML)
        }
        return try XMLDocument(
            xmlString: #"""
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about=""/></rdf:RDF></x:xmpmeta>
            """#
        )
    }

    private func isXMPMetaRoot(_ element: XMLElement) -> Bool {
        (element.localName == "xmpmeta" && (element.uri == Self.xmpMetaNamespaceURI || element.uri == nil))
            || element.name == "x:xmpmeta"
    }

    private func ensureRequiredNamespaces(on element: XMLElement) {
        for item in Self.requiredNamespaces {
            element.addNamespace(namespaceNode(prefix: item.prefix, uri: item.uri))
        }
    }

    private func namespaceNode(prefix: String, uri: String) -> XMLNode {
        XMLNode.namespace(withName: prefix, stringValue: uri) as! XMLNode
    }

    private func attributeNode(qualifiedName: String, value: String) -> XMLNode {
        XMLNode.attribute(withName: qualifiedName, stringValue: value) as! XMLNode
    }

    private func childElements(of element: XMLElement, localName: String, namespaceURI: String) -> [XMLElement] {
        (element.children ?? []).compactMap { $0 as? XMLElement }.filter { child in
            child.localName == localName && child.uri == namespaceURI
        }
    }

    private func removeChildElements(of element: XMLElement, localName: String, namespaceURI: String) {
        for child in childElements(of: element, localName: localName, namespaceURI: namespaceURI) {
            child.detach()
        }
    }

    private func attribute(
        named localName: String,
        namespaceURI: String,
        qualifiedName: String,
        on element: XMLElement
    ) -> XMLNode? {
        (element.attributes ?? []).first { attribute in
            attribute.name == qualifiedName || (attribute.localName == localName && attribute.uri == namespaceURI)
        }
    }

    private func removeAttribute(
        named localName: String,
        namespaceURI: String,
        qualifiedName: String,
        on element: XMLElement
    ) {
        for attribute in element.attributes ?? [] {
            guard attribute.name == qualifiedName || (attribute.localName == localName && attribute.uri == namespaceURI) else {
                continue
            }
            if let name = attribute.name {
                element.removeAttribute(forName: name)
            }
        }
    }

    private func setAttribute(
        named localName: String,
        namespaceURI: String,
        qualifiedName: String,
        value: String,
        on element: XMLElement
    ) {
        removeAttribute(named: localName, namespaceURI: namespaceURI, qualifiedName: qualifiedName, on: element)
        element.addAttribute(attributeNode(qualifiedName: qualifiedName, value: value))
    }

    private func setMetadataAttribute(
        named localName: String,
        namespaceURI: String,
        qualifiedName: String,
        value: String,
        on element: XMLElement
    ) {
        removeChildElements(of: element, localName: localName, namespaceURI: namespaceURI)
        setAttribute(
            named: localName,
            namespaceURI: namespaceURI,
            qualifiedName: qualifiedName,
            value: value,
            on: element
        )
    }

    private func canonicalColorLabel(_ label: MetadataColorLabel) -> String {
        switch label {
        case .red: "Red"
        case .orange: "Orange"
        case .yellow: "Yellow"
        case .green: "Green"
        case .blue: "Blue"
        case .purple: "Purple"
        case .gray: "Gray"
        }
    }

    private func existingKeywords(in description: XMLElement) -> [String] {
        var keywords: [String] = []
        collectListItemValues(
            inContainersNamed: "subject",
            namespaceURI: "http://purl.org/dc/elements/1.1/",
            of: description,
            into: &keywords
        )
        collectListItemValues(
            inContainersNamed: "hierarchicalSubject",
            namespaceURI: "http://ns.adobe.com/lightroom/1.0/",
            of: description,
            into: &keywords
        )
        collectListItemValues(
            inContainersNamed: "TagsList",
            namespaceURI: "http://www.digikam.org/ns/1.0/",
            of: description,
            into: &keywords
        )
        return keywords
    }

    private func collectListItemValues(
        inContainersNamed localName: String,
        namespaceURI: String,
        of description: XMLElement,
        into keywords: inout [String]
    ) {
        for container in childElements(of: description, localName: localName, namespaceURI: namespaceURI) {
            collectListItemValues(in: container, into: &keywords)
        }
    }

    private func collectListItemValues(in element: XMLElement, into keywords: inout [String]) {
        if element.localName == "li" && element.uri == Self.rdfNamespaceURI {
            if let value = element.stringValue, !value.isEmpty {
                keywords.append(value)
            }
            return
        }
        for child in element.children ?? [] {
            if let childElement = child as? XMLElement {
                collectListItemValues(in: childElement, into: &keywords)
            }
        }
    }

    private func deduplicated(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for value in values where seen.insert(value).inserted {
            result.append(value)
        }
        return result
    }

    private func setKeywordContainer(
        on description: XMLElement,
        localName: String,
        namespaceURI: String,
        qualifiedName: String,
        collectionName: String,
        keywords: [String]
    ) {
        let existing = childElements(of: description, localName: localName, namespaceURI: namespaceURI)
        let container: XMLElement
        if let first = existing.first {
            container = first
            for duplicate in existing.dropFirst() {
                duplicate.detach()
            }
        } else {
            container = XMLElement(name: qualifiedName, uri: namespaceURI)
            description.addChild(container)
        }

        for child in container.children ?? [] {
            child.detach()
        }

        let collection = XMLElement(name: collectionName, uri: Self.rdfNamespaceURI)
        for keyword in keywords {
            let item = XMLElement(name: "rdf:li", uri: Self.rdfNamespaceURI)
            item.stringValue = keyword
            collection.addChild(item)
        }
        container.addChild(collection)
    }

    private func atomicWrite(_ xml: String, to destination: URL) throws {
        let directory = destination.deletingLastPathComponent()
        let temporaryURL = directory.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temporaryURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var didRename = false
        defer {
            if !didRename {
                try? FileManager.default.removeItem(at: temporaryURL)
            }
        }

        let handle = try FileHandle(forWritingTo: temporaryURL)
        do {
            try handle.write(contentsOf: Data(xml.utf8))
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }

        if rename(temporaryURL.path, destination.path) != 0 {
            let code = errno
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(code),
                userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(code))]
            )
        }
        didRename = true
    }
}
