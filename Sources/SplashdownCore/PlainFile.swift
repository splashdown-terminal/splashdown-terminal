import Foundation

/// Reading files whose place someone else decides: a repository's own files, a transcript an agent names.
/// Opening a named pipe waits until somebody writes to it, which would stop the service for every
/// session, so only ordinary files are read.
public enum PlainFile {
    /// Opens an ordinary file for reading; nil for anything else, without ever waiting for it.
    public static func open(_ path: String) -> FileHandle? {
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(fd)
            return nil
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    /// The text of a small file (a pointer, a branch name); nil when it is larger than `limit` bytes.
    public static func text(_ path: String, limit: Int = 65_536) -> String? {
        data(path, limit: limit).flatMap { String(data: $0, encoding: .utf8) }
    }

    public static func data(_ path: String, limit: Int) -> Data? {
        guard let handle = open(path) else { return nil }
        defer { try? handle.close() }
        var data = Data()
        while data.count <= limit {
            do {
                // nil, and not empty data, at the end of the file.
                guard let more = try handle.read(upToCount: limit + 1 - data.count), !more.isEmpty else { return data }
                data.append(more)
            } catch { return nil }
        }
        return nil
    }
}
