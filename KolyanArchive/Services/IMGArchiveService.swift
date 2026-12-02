
import Foundation


enum IMGArchiveServiceError: LocalizedError {
    case destinationAlreadyExists
    case invalidDestination
    case noSelectedFiles
    case invalidFileName(String)
    case unsupportedFile(String)
    case fileTooLarge(String)
    case imageCreationFailed(Int32)
    case imageOpenFailed
    case directoryReadFailed(Int32)
    case directoryListingTooLarge
    case noSelectedEntries
    case fileExtractionFailed(Int32)

    var errorDescription: String? {
        description(isEnglish: false)
    }

    func description(isEnglish: Bool) -> String {
        switch self {
        case .destinationAlreadyExists:
            return isEnglish
                ? "A file with this name already exists."
                : "Файл с таким именем уже существует."

        case .invalidDestination:
            return isEnglish
                ? "Could not determine the destination path for the IMG image."
                : "Не удалось определить путь для IMG-образа."

        case .noSelectedFiles:
            return isEnglish
                ? "No files selected to add."
                : "Не выбраны файлы для добавления."

        case .invalidFileName(let name):
            return isEnglish
                ? "Invalid file name: \(name)."
                : "Недопустимое имя файла: \(name)."

        case .unsupportedFile(let name):
            return isEnglish
                ? "Unsupported item type: \(name)."
                : "Неподдерживаемый тип объекта: \(name)."

        case .fileTooLarge(let name):
            return isEnglish
                ? "File is too large for FAT32: \(name)."
                : "Файл слишком большой для FAT32: \(name)."

        case .imageCreationFailed(let code):
            return isEnglish
                ? "Failed to create FAT32 image. Error code: \(code)."
                : "Не удалось создать FAT32-образ. Код ошибки: \(code)."

        case .imageOpenFailed:
            return isEnglish
                ? "Failed to open IMG image."
                : "Не удалось открыть IMG-образ."

        case .directoryReadFailed(let code):
            return isEnglish
                ? "Failed to read IMG directory. Error code: \(code)."
                : "Не удалось прочитать папку IMG. Код ошибки: \(code)."

        case .directoryListingTooLarge:
            return isEnglish
                ? "Too many items in the IMG directory."
                : "Слишком много элементов в папке IMG."
        
        case .noSelectedEntries:
            return isEnglish
                ? "No entries selected for extraction."
                : "Не выбраны элементы для извлечения."

        case .fileExtractionFailed(let code):
            return isEnglish
                ? "Failed to extract IMG file. Error code: \(code)."
                : "Не удалось извлечь файл из IMG. Код ошибки: \(code)."
        }
    }
}

struct IMGArchiveService {

    private let fileManager = FileManager.default

    private let minimumImageSize: UInt64 = 64 * 1024 * 1024
    private let maximumFAT32FileSize: UInt64 = 4_294_967_295

    func createImage(
        from sourceURLs: [URL],
        at destinationURL: URL
    ) throws -> URL {

        guard !sourceURLs.isEmpty else {
            throw IMGArchiveServiceError.noSelectedFiles
        }

        guard destinationURL.pathExtension.lowercased() == "img" else {
            throw IMGArchiveServiceError.invalidDestination
        }

        guard !fileManager.fileExists(atPath: destinationURL.path) else {
            throw IMGArchiveServiceError.destinationAlreadyExists
        }

        let temporaryFolder = fileManager.temporaryDirectory
            .appendingPathComponent("KolyanIMG-\(UUID().uuidString)")

        try fileManager.createDirectory(
            at: temporaryFolder,
            withIntermediateDirectories: true
        )

        defer {
            try? fileManager.removeItem(at: temporaryFolder)
        }

        // MARK: - Stage selected files

        var stagedURLs: [URL] = []
        var usedNames = Set<String>()

        for sourceURL in sourceURLs {

            let hasAccess = sourceURL.startAccessingSecurityScopedResource()

            defer {
                if hasAccess {
                    sourceURL.stopAccessingSecurityScopedResource()
                }
            }

            let name = sourceURL.lastPathComponent

            try validateName(name)

            guard usedNames.insert(name.lowercased()).inserted else {
                throw IMGArchiveServiceError.invalidFileName(name)
            }

            let targetURL = temporaryFolder.appendingPathComponent(name)

            let values = try sourceURL.resourceValues(
                forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
            )

            guard values.isSymbolicLink != true,
                  values.isDirectory == true || values.isRegularFile == true else {
                throw IMGArchiveServiceError.unsupportedFile(name)
            }

            try fileManager.copyItem(at: sourceURL, to: targetURL)
            stagedURLs.append(targetURL)
        }

        // MARK: - Collect contents

        var directories: [String] = []
        var files: [(source: URL, destination: String, size: UInt64)] = []
        var totalSize: UInt64 = 0

        let enumerator = fileManager.enumerator(
            at: temporaryFolder,
            includingPropertiesForKeys: [
                .isDirectoryKey,
                .isRegularFileKey,
                .isSymbolicLinkKey,
                .fileSizeKey
            ],
            options: []
        )

        while let itemURL = enumerator?.nextObject() as? URL {

            let relativePath = String(
                itemURL.path.dropFirst(temporaryFolder.path.count + 1)
            )

            let values = try itemURL.resourceValues(
                forKeys: [
                    .isDirectoryKey,
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                    .fileSizeKey
                ]
            )

            try validateRelativePath(relativePath)

            guard values.isSymbolicLink != true else {
                throw IMGArchiveServiceError.unsupportedFile(relativePath)
            }

            if values.isDirectory == true {
                directories.append(relativePath)
            } else if values.isRegularFile == true {

                let size = UInt64(max(0, values.fileSize ?? 0))

                guard size <= maximumFAT32FileSize else {
                    throw IMGArchiveServiceError.fileTooLarge(relativePath)
                }

                files.append((
                    source: itemURL,
                    destination: "0:/\(relativePath)",
                    size: size
                ))

                totalSize += size
            } else {
                throw IMGArchiveServiceError.unsupportedFile(relativePath)
            }
        }

        // MARK: - Calculate image size

        let estimatedSize = totalSize + 64 * 1024 * 1024
        let alignedSize = ((estimatedSize + 4 * 1024 * 1024 - 1)
            / (4 * 1024 * 1024)) * (4 * 1024 * 1024)

        let imageSize = max(minimumImageSize, alignedSize)

        // MARK: - Create FAT32 image

        let beginResult = destinationURL.withUnsafeFileSystemRepresentation {
            path -> Int32 in

            guard let path else { return -1 }

            return img_fatfs_begin(path, imageSize)
        }

        guard beginResult == 0 else {
            try? fileManager.removeItem(at: destinationURL)
            throw IMGArchiveServiceError.imageCreationFailed(beginResult)
        }

        defer {
            img_fatfs_finish()
        }

        do {

            // Create directories from parent to child.
            let sortedDirectories = Set(directories).sorted {
                let leftDepth = $0.split(separator: "/").count
                let rightDepth = $1.split(separator: "/").count

                if leftDepth != rightDepth {
                    return leftDepth < rightDepth
                }

                return $0.localizedStandardCompare($1) == .orderedAscending
            }

            for directory in sortedDirectories {

                let destination = "0:/\(directory)"

                let result = destination.withCString {
                    img_fatfs_add_directory($0)
                }

                guard result == 0 else {
                    throw IMGArchiveServiceError.imageCreationFailed(result)
                }
            }

            // Copy files.
            for file in files {

                let result = file.source.withUnsafeFileSystemRepresentation {
                    sourcePath -> Int32 in

                    guard let sourcePath else { return -1 }

                    return file.destination.withCString {
                        destinationPath in

                        img_fatfs_add_file(sourcePath, destinationPath)
                    }
                }

                guard result == 0 else {
                    throw IMGArchiveServiceError.imageCreationFailed(result)
                }
            }

            return destinationURL

        } catch {
            try? fileManager.removeItem(at: destinationURL)
            throw error
        }
    }
      
    // MARK: - Open existing IMG

    private func openImage(_ url: URL) throws {
        let result = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return img_fatfs_open_existing(path)
        }

        guard result == 0 else {
            throw IMGArchiveServiceError.imageOpenFailed
        }
    }

    // MARK: - Read IMG directory

    private func readDirectory(_ path: String) throws -> [ArchiveEntry] {
        var capacity = 65_536

        while capacity <= 4_194_304 {
            var buffer = [CChar](repeating: 0, count: capacity)

            let result = path.withCString { directoryPath in
                buffer.withUnsafeMutableBufferPointer { output in
                    img_fatfs_list_directory(
                        directoryPath,
                        output.baseAddress,
                        UInt32(output.count)
                    )
                }
            }

            if result == -2 {
                capacity *= 2
                continue
            }

            guard result >= 0 else {
                throw IMGArchiveServiceError.directoryReadFailed(result)
            }

            let contents = String(cString: buffer)

            return contents
                .split(separator: "\n")
                .compactMap { line in
                    let fields = line.split(
                        separator: "\t",
                        omittingEmptySubsequences: false
                    )

                    guard fields.count == 3,
                          let size = Int64(fields[2]) else {
                        return nil
                    }

                    let name = String(fields[1])
                    let isDirectory = fields[0] == "D"

                    let relativePath = path == "0:/"
                        ? name
                        : String(path.dropFirst(3)) + "/" + name

                    return ArchiveEntry(
                        id: relativePath,
                        path: relativePath,
                        sizeDescription: isDirectory
                            ? "Папка"
                            : ByteCountFormatter.string(
                                fromByteCount: size,
                                countStyle: .file
                            ),
                        isDirectory: isDirectory,
                        sizeInBytes: size
                    )
                }
        }

        throw IMGArchiveServiceError.directoryListingTooLarge
    }

    // MARK: - List IMG contents

    func listContents(
        of archiveURL: URL,
        in directoryPath: String = ""
    ) throws -> [ArchiveEntry] {
        let hasAccess = archiveURL.startAccessingSecurityScopedResource()
        defer {
            img_fatfs_finish()
            if hasAccess {
                archiveURL.stopAccessingSecurityScopedResource()
            }
        }

        try openImage(archiveURL)

        let normalizedPath = directoryPath
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        let fatPath = normalizedPath.isEmpty
            ? "0:/"
            : "0:/" + normalizedPath

        return try readDirectory(fatPath).sorted {
            if $0.isDirectory != $1.isDirectory {
                return $0.isDirectory
            }

            return $0.name.localizedStandardCompare($1.name)
                == .orderedAscending
        }
    }

    // MARK: - Search IMG contents

    func searchContents(
        of archiveURL: URL,
        matching query: String
    ) throws -> [ArchiveEntry] {
        let searchQuery = query.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        guard !searchQuery.isEmpty else {
            return []
        }

        let hasAccess = archiveURL.startAccessingSecurityScopedResource()
        defer {
            img_fatfs_finish()
            if hasAccess {
                archiveURL.stopAccessingSecurityScopedResource()
            }
        }

        try openImage(archiveURL)

        var results: [ArchiveEntry] = []

        func scanDirectory(_ path: String) throws {
            let entries = try readDirectory(path)

            for entry in entries {
                if entry.name.localizedCaseInsensitiveContains(searchQuery) ||
                    entry.path.localizedCaseInsensitiveContains(searchQuery) {
                    results.append(entry)
                }

                if entry.isDirectory {
                    try scanDirectory("0:/" + entry.path)
                }
            }
        }

        try scanDirectory("0:/")

        return results.sorted {
            if $0.isDirectory != $1.isDirectory {
                return $0.isDirectory
            }

            return $0.path.localizedStandardCompare($1.path)
                == .orderedAscending
        }
    }
    
    // MARK: - Extract one IMG file

    private func extractFile(
        from sourcePath: String,
        to destinationURL: URL
    ) throws {

        try validateRelativePath(sourcePath)

        let fatPath = "0:/" + sourcePath

        let result = fatPath.withCString { source in
            destinationURL.withUnsafeFileSystemRepresentation { destination in
                guard let destination else {
                    return Int32(-1)
                }

                return img_fatfs_extract_file(
                    source,
                    destination
                )
            }
        }

        guard result == 0 else {
            try? fileManager.removeItem(at: destinationURL)
            throw IMGArchiveServiceError.fileExtractionFailed(result)
        }
    }
    
    // MARK: - Extract IMG file for preview

    func extractPreviewFile(
        archiveURL: URL,
        path: String
    ) throws -> URL {

        let hasAccess = archiveURL.startAccessingSecurityScopedResource()

        defer {
            img_fatfs_finish()

            if hasAccess {
                archiveURL.stopAccessingSecurityScopedResource()
            }
        }

        try openImage(archiveURL)

        let previewURL = fileManager.temporaryDirectory
            .appendingPathComponent(
                "KolyanIMGPreview-\(UUID().uuidString)-\(URL(fileURLWithPath: path).lastPathComponent)"
            )

        try extractFile(
            from: path,
            to: previewURL
        )

        return previewURL
    }
    
    // MARK: - Full IMG extraction

    func extract(
        archiveURL: URL,
        to destinationURL: URL,
        folderName: String,
        progress: Progress? = nil
    ) throws -> URL {

        let hasAccess = archiveURL.startAccessingSecurityScopedResource()

        defer {
            img_fatfs_finish()

            if hasAccess {
                archiveURL.stopAccessingSecurityScopedResource()
            }
        }

        try openImage(archiveURL)

        var entries: [ArchiveEntry] = []

        func scanDirectory(_ path: String) throws {
            let contents = try readDirectory(path)

            for entry in contents {
                try validateRelativePath(entry.path)
                entries.append(entry)

                if entry.isDirectory {
                    try scanDirectory("0:/" + entry.path)
                }
            }
        }

        try scanDirectory("0:/")

        let totalSize = entries.reduce(Int64(0)) {
            $0 + ($1.isDirectory ? 0 : max(0, $1.sizeInBytes))
        }

        progress?.totalUnitCount = max(1, totalSize)
        progress?.completedUnitCount = 0

        let outputFolder = try createUniqueOutputFolder(
            folderName: folderName,
            inside: destinationURL
        )

        do {
            for entry in entries {
                let targetURL = try safeTargetURL(
                    entry.path,
                    inside: outputFolder
                )

                if entry.isDirectory {
                    try fileManager.createDirectory(
                        at: targetURL,
                        withIntermediateDirectories: true
                    )
                } else {
                    let parentURL = targetURL.deletingLastPathComponent()

                    try fileManager.createDirectory(
                        at: parentURL,
                        withIntermediateDirectories: true
                    )

                    try extractFile(
                        from: entry.path,
                        to: targetURL
                    )

                    progress?.completedUnitCount +=
                        max(0, entry.sizeInBytes)
                }
            }

            if totalSize == 0 {
                progress?.completedUnitCount = 1
            }

            return outputFolder

        } catch {
            try? fileManager.removeItem(at: outputFolder)
            throw error
        }
    }

    // MARK: - Selected IMG extraction

    func extractSelected(
        archiveURL: URL,
        selectedPaths: Set<String>,
        to destinationURL: URL,
        folderName: String,
        progress: Progress? = nil
    ) throws -> URL {

        guard !selectedPaths.isEmpty else {
            throw IMGArchiveServiceError.noSelectedEntries
        }

        let hasAccess = archiveURL.startAccessingSecurityScopedResource()

        defer {
            img_fatfs_finish()

            if hasAccess {
                archiveURL.stopAccessingSecurityScopedResource()
            }
        }

        try openImage(archiveURL)

        var entries: [ArchiveEntry] = []

        func scanDirectory(_ path: String) throws {
            let contents = try readDirectory(path)

            for entry in contents {
                try validateRelativePath(entry.path)
                entries.append(entry)

                if entry.isDirectory {
                    try scanDirectory("0:/" + entry.path)
                }
            }
        }

        try scanDirectory("0:/")

        let entryPaths = Set(entries.map(\.path))
        let directoryPaths = Set(
            entries.filter(\.isDirectory).map(\.path)
        )

        var normalizedSelections = Set<String>()

        for path in selectedPaths {
            try validateRelativePath(path)

            guard entryPaths.contains(path) else {
                continue
            }

            normalizedSelections.insert(path)
        }

        guard !normalizedSelections.isEmpty else {
            throw IMGArchiveServiceError.noSelectedEntries
        }

        let effectiveSelections = normalizedSelections.filter { selected in
            !directoryPaths.contains(where: { folder in
                folder != selected &&
                selected.hasPrefix(folder + "/") &&
                normalizedSelections.contains(folder)
            })
        }

        var targetPaths: [String: String] = [:]
        var usedTargets = Set<String>()

        for selected in effectiveSelections {
            let name = URL(
                fileURLWithPath: selected
            ).lastPathComponent

            guard usedTargets.insert(name.lowercased()).inserted else {
                throw IMGArchiveServiceError.invalidFileName(name)
            }

            for entry in entries {
                if entry.path == selected {
                    targetPaths[entry.path] = name
                } else if directoryPaths.contains(selected),
                          entry.path.hasPrefix(selected + "/") {

                    let suffix = String(
                        entry.path.dropFirst(selected.count + 1)
                    )

                    targetPaths[entry.path] = name + "/" + suffix
                }
            }
        }

        guard !targetPaths.isEmpty else {
            throw IMGArchiveServiceError.noSelectedEntries
        }

        let totalSize = entries.reduce(Int64(0)) { total, entry in
            guard targetPaths[entry.path] != nil,
                  !entry.isDirectory else {
                return total
            }

            return total + max(0, entry.sizeInBytes)
        }

        progress?.totalUnitCount = max(1, totalSize)
        progress?.completedUnitCount = 0

        let outputFolder = try createUniqueOutputFolder(
            folderName: folderName,
            inside: destinationURL
        )

        do {
            for entry in entries {
                guard let targetPath = targetPaths[entry.path] else {
                    continue
                }

                let targetURL = try safeTargetURL(
                    targetPath,
                    inside: outputFolder
                )

                if entry.isDirectory {
                    try fileManager.createDirectory(
                        at: targetURL,
                        withIntermediateDirectories: true
                    )
                } else {
                    let parentURL = targetURL.deletingLastPathComponent()

                    try fileManager.createDirectory(
                        at: parentURL,
                        withIntermediateDirectories: true
                    )

                    try extractFile(
                        from: entry.path,
                        to: targetURL
                    )

                    progress?.completedUnitCount +=
                        max(0, entry.sizeInBytes)
                }
            }

            if totalSize == 0 {
                progress?.completedUnitCount = 1
            }

            return outputFolder

        } catch {
            try? fileManager.removeItem(at: outputFolder)
            throw error
        }
    }

    // MARK: - Extraction helpers

    private func createUniqueOutputFolder(
        folderName: String,
        inside destinationURL: URL
    ) throws -> URL {

        let cleanName = folderName.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        try validateName(cleanName)

        let destination = destinationURL.standardizedFileURL

        try fileManager.createDirectory(
            at: destination,
            withIntermediateDirectories: true
        )

        var index = 0

        while true {
            let name = index == 0
                ? cleanName
                : "\(cleanName) + (\(index))"

            let candidate = destination.appendingPathComponent(name)

            if !fileManager.fileExists(atPath: candidate.path) {
                try fileManager.createDirectory(
                    at: candidate,
                    withIntermediateDirectories: true
                )

                return candidate
            }

            index += 1
        }
    }

    private func safeTargetURL(
        _ relativePath: String,
        inside rootURL: URL
    ) throws -> URL {

        try validateRelativePath(relativePath)

        guard !relativePath.hasPrefix("/"),
              !relativePath.contains("\\") else {
            throw IMGArchiveServiceError.invalidFileName(relativePath)
        }

        let root = rootURL.standardizedFileURL
        let target = root
            .appendingPathComponent(relativePath)
            .standardizedFileURL

        guard target.path.hasPrefix(root.path + "/") else {
            throw IMGArchiveServiceError.invalidFileName(relativePath)
        }

        return target
    }

    // MARK: - FAT32 name validation

    private func validateName(_ name: String) throws {

        let invalidCharacters = CharacterSet(
            charactersIn: "<>:\"/\\|?*"
        )

        guard !name.isEmpty,
              name != ".",
              name != "..",
              name == name.trimmingCharacters(in: .whitespaces),
              !name.unicodeScalars.contains(where: {
                  invalidCharacters.contains($0) || CharacterSet.controlCharacters.contains($0)
              }) else {
            throw IMGArchiveServiceError.invalidFileName(name)
        }
    }

    private func validateRelativePath(_ path: String) throws {

        let components = path.split(separator: "/")

        guard !components.isEmpty else {
            throw IMGArchiveServiceError.invalidFileName(path)
        }

        for component in components {
            try validateName(String(component))
        }
    }
}
