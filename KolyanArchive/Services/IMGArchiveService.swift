
import Foundation

enum IMGArchiveServiceError: LocalizedError {
    case destinationAlreadyExists
    case invalidDestination
    case formattingFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .destinationAlreadyExists:
            return "Файл с таким именем уже существует."

        case .invalidDestination:
            return "Не удалось определить путь для IMG-образа."

        case .formattingFailed(let code):
            return "Не удалось создать FAT32-образ. Код ошибки: \(code)."
        }
    }
}

struct IMGArchiveService {

    private let imageSize: UInt64 = 64 * 1024 * 1024

    func createEmptyImage(at destinationURL: URL) throws -> URL {

        guard destinationURL.pathExtension.lowercased() == "img" else {
            throw IMGArchiveServiceError.invalidDestination
        }

        guard !FileManager.default.fileExists(
            atPath: destinationURL.path
        ) else {
            throw IMGArchiveServiceError.destinationAlreadyExists
        }

        let result = destinationURL.withUnsafeFileSystemRepresentation {
            path -> Int32 in

            guard let path else {
                return -1
            }

            return Int32(
                img_fatfs_format(path, imageSize)
            )
        }

        guard result == 0 else {
            try? FileManager.default.removeItem(at: destinationURL)
            throw IMGArchiveServiceError.formattingFailed(result)
        }

        return destinationURL
    }
}
