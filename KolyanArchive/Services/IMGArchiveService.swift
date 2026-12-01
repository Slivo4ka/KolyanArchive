
import Foundation

enum IMGArchiveServiceError: LocalizedError {
    case destinationAlreadyExists
    case invalidDestination
    case noSelectedFiles
    case invalidFileName(String)
    case unsupportedFile(String)
    case fileTooLarge(String)
    case imageCreationFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .destinationAlreadyExists:
            return "Файл с таким именем уже существует."
        case .invalidDestination:
            return "Не удалось определить путь для IMG-образа."
        case .noSelectedFiles:
            return "Не выбраны файлы для добавления."
        case .invalidFileName(let name):
            return "Недопустимое имя файла: \(name)."
        case .unsupportedFile(let name):
            return "Неподдерживаемый тип объекта: \(name)."
        case .fileTooLarge(let name):
            return "Файл слишком большой для FAT32: \(name)."
        case .imageCreationFailed(let code):
            return "Не удалось создать FAT32-образ. Код ошибки: \(code)."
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

        for stagedURL in stagedURLs {

            let name = stagedURL.lastPathComponent
            let values = try stagedURL.resourceValues(
                forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey]
            )

            if values.isDirectory == true {
                directories.append(name)
            } else {
                let size = UInt64(max(0, values.fileSize ?? 0))

                guard size <= maximumFAT32FileSize else {
                    throw IMGArchiveServiceError.fileTooLarge(name)
                }

                files.append((
                    source: stagedURL,
                    destination: "0:/\(name)",
                    size: size
                ))

                totalSize += size
            }
        }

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
