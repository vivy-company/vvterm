import Foundation

extension SSHSession {
    func writeFile(_ data: Data, to path: String, permissions: Int32 = 0o644) async throws {
        let sftp = try await ensureSFTPSession()
        let normalizedPath = SFTPRemotePath.normalize(path)
        let handle = try await openFileHandle(
            at: normalizedPath,
            sftp: sftp,
            flags: UInt32(LIBSSH2_FXF_WRITE | LIBSSH2_FXF_TRUNC | LIBSSH2_FXF_CREAT),
            mode: permissions,
            operation: "write file"
        )
        do {
            var totalBytesWritten = 0
            while totalBytesWritten < data.count {
                try Task.checkCancellation()

                let bytesWritten = data.withUnsafeBytes { rawBuffer -> Int in
                    guard let baseAddress = rawBuffer.baseAddress else { return 0 }
                    let remainingCount = min(64 * 1024, data.count - totalBytesWritten)
                    let writeBaseAddress = baseAddress
                        .advanced(by: totalBytesWritten)
                        .assumingMemoryBound(to: CChar.self)
                    return Int(libssh2_sftp_write(handle, writeBaseAddress, remainingCount))
                }

                if bytesWritten > 0 {
                    totalBytesWritten += bytesWritten
                    continue
                }

                if bytesWritten == Int(LIBSSH2_ERROR_EAGAIN) {
                    await waitForSocket()
                    continue
                }

                throw Self.remoteFileError(from: sftp, operation: "write file", path: normalizedPath)
            }
        } catch {
            _ = await closeWrittenSFTPFile(handle)
            throw error
        }
        let closeResult = await closeWrittenSFTPFile(handle)
        guard closeResult == 0 else {
            throw SSHError.socketError("SFTP file close failed: \(closeResult)")
        }
    }

    private func closeWrittenSFTPFile(_ handle: OpaquePointer) async -> Int32 {
        guard let session = libssh2Session else { return -1 }
        return await completeActiveChannelCleanupCall(session: session) {
            libssh2_sftp_close_handle(handle)
        }
    }

    func writeFile(
        from localURL: URL,
        to path: String,
        expectedBytes: UInt64,
        permissions: Int32 = 0o644
    ) async throws {
        let descriptor = Darwin.open(localURL.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else {
            throw SFTPTransportError.resourceLimitExceeded
        }
        let localFile = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? localFile.close() }

        var localStatus = Darwin.stat()
        guard fstat(descriptor, &localStatus) == 0,
              localStatus.st_mode & S_IFMT == S_IFREG,
              localStatus.st_size >= 0,
              UInt64(localStatus.st_size) == expectedBytes else {
            throw SFTPTransportError.resourceLimitExceeded
        }

        let sftp = try await ensureSFTPSession()
        let normalizedPath = SFTPRemotePath.normalize(path)
        let remoteHandle = try await openFileHandle(
            at: normalizedPath,
            sftp: sftp,
            flags: UInt32(LIBSSH2_FXF_WRITE | LIBSSH2_FXF_TRUNC | LIBSSH2_FXF_CREAT),
            mode: permissions,
            operation: "write file"
        )
        do {
            var totalBytesWritten: UInt64 = 0
            while let chunk = try localFile.read(upToCount: 64 * 1_024), !chunk.isEmpty {
                try Task.checkCancellation()
                let chunkBytes = UInt64(chunk.count)
                guard chunkBytes <= expectedBytes - min(totalBytesWritten, expectedBytes) else {
                    throw SFTPTransportError.resourceLimitExceeded
                }

                var chunkOffset = 0
                while chunkOffset < chunk.count {
                    try Task.checkCancellation()
                    let bytesWritten = chunk.withUnsafeBytes { rawBuffer -> Int in
                        guard let baseAddress = rawBuffer.baseAddress else { return 0 }
                        let writeAddress = baseAddress
                            .advanced(by: chunkOffset)
                            .assumingMemoryBound(to: CChar.self)
                        return Int(
                            libssh2_sftp_write(
                                remoteHandle,
                                writeAddress,
                                chunk.count - chunkOffset
                            )
                        )
                    }

                    if bytesWritten > 0 {
                        chunkOffset += bytesWritten
                        totalBytesWritten += UInt64(bytesWritten)
                        continue
                    }
                    if bytesWritten == Int(LIBSSH2_ERROR_EAGAIN) {
                        await waitForSocket()
                        continue
                    }
                    throw Self.remoteFileError(
                        from: sftp,
                        operation: "write file",
                        path: normalizedPath
                    )
                }
            }

            guard totalBytesWritten == expectedBytes else {
                throw SFTPTransportError.resourceLimitExceeded
            }
        } catch {
            _ = await closeWrittenSFTPFile(remoteHandle)
            await removePartialFile(at: normalizedPath, sftp: sftp)
            throw error
        }
        let closeResult = await closeWrittenSFTPFile(remoteHandle)
        guard closeResult == 0 else {
            await removePartialFile(at: normalizedPath, sftp: sftp)
            throw SSHError.socketError("SFTP file close failed: \(closeResult)")
        }
    }

    private func removePartialFile(at path: String, sftp: OpaquePointer) async {
        let pathLength = UInt32(path.utf8.count)
        for _ in 0..<32 {
            let result = path.withCString { pathPointer in
                libssh2_sftp_unlink_ex(sftp, pathPointer, pathLength)
            }
            if result == 0 { return }
            guard result == Int32(LIBSSH2_ERROR_EAGAIN) else { return }
            await waitForSocket()
        }
    }

    func resolveHomeDirectory() async throws -> String {
        let sftp = try await ensureSFTPSession()
        let path = try await readSymlinkTarget(at: ".", linkType: Int32(LIBSSH2_SFTP_REALPATH), sftp: sftp)
        return path.isEmpty ? "/" : path
    }

    func fileSystemCapacity(at path: String) async throws -> SFTPFilesystemCapacity {
        let sftp = try await ensureSFTPSession()
        let normalizedPath = SFTPRemotePath.normalize(path)
        var status = LIBSSH2_SFTP_STATVFS()

        while true {
            try Task.checkCancellation()

            let result = normalizedPath.withCString { pathPtr in
                libssh2_sftp_statvfs(
                    sftp,
                    pathPtr,
                    normalizedPath.utf8.count,
                    &status
                )
            }

            if result == 0 {
                let fragmentSize = UInt64(status.f_frsize)
                let blockSize = fragmentSize > 0 ? fragmentSize : UInt64(status.f_bsize)
                return .known(SFTPFilesystemStatus(
                    blockSize: blockSize,
                    totalBlocks: UInt64(status.f_blocks),
                    freeBlocks: UInt64(status.f_bfree),
                    availableBlocks: UInt64(status.f_bavail)
                ))
            }

            if result == Int32(LIBSSH2_ERROR_EAGAIN) {
                await waitForSocket()
                continue
            }

            let sftpStatus = libssh2_sftp_last_error(sftp)
            if result == Int32(LIBSSH2_ERROR_METHOD_NOT_SUPPORTED)
                || (result == Int32(LIBSSH2_ERROR_SFTP_PROTOCOL)
                    && sftpStatus == LIBSSH2_FX_OP_UNSUPPORTED) {
                return .unavailable
            }

            throw Self.remoteFileError(from: sftp, operation: "read filesystem status", path: normalizedPath)
        }
    }

    func createDirectory(at path: String, permissions: Int32 = 0o755) async throws {
        let sftp = try await ensureSFTPSession()
        let normalizedPath = SFTPRemotePath.normalize(path)
        try await performSFTPMutation(
            at: normalizedPath,
            sftp: sftp,
            operation: "create directory"
        ) { sftpHandle, pathPtr, pathLength in
            Int(
                libssh2_sftp_mkdir_ex(
                    sftpHandle,
                    pathPtr,
                    pathLength,
                    Int(permissions)
                )
            )
        }
    }

    func setPermissions(at path: String, permissions: UInt32) async throws {
        let sftp = try await ensureSFTPSession()
        let normalizedPath = SFTPRemotePath.normalize(path)
        var attributes = LIBSSH2_SFTP_ATTRIBUTES()
        attributes.flags = UInt(LIBSSH2_SFTP_ATTR_PERMISSIONS)
        attributes.permissions = UInt(permissions)

        while true {
            try Task.checkCancellation()

            let result = normalizedPath.withCString { pathPtr in
                libssh2_sftp_stat_ex(
                    sftp,
                    pathPtr,
                    UInt32(normalizedPath.utf8.count),
                    Int32(LIBSSH2_SFTP_SETSTAT),
                    &attributes
                )
            }

            if result == 0 {
                return
            }

            if result == Int32(LIBSSH2_ERROR_EAGAIN) {
                await waitForSocket()
                continue
            }

            throw Self.remoteFileError(from: sftp, operation: "set permissions", path: normalizedPath)
        }
    }

    func renameItem(at sourcePath: String, to destinationPath: String) async throws {
        let sftp = try await ensureSFTPSession()
        let normalizedSource = SFTPRemotePath.normalize(sourcePath)
        let normalizedDestination = SFTPRemotePath.normalize(destinationPath)
        let renameFlagCandidates: [Int] = [
            Int(LIBSSH2_SFTP_RENAME_OVERWRITE) |
                Int(LIBSSH2_SFTP_RENAME_ATOMIC) |
                Int(LIBSSH2_SFTP_RENAME_NATIVE),
            Int(LIBSSH2_SFTP_RENAME_OVERWRITE) |
                Int(LIBSSH2_SFTP_RENAME_NATIVE),
            Int(LIBSSH2_SFTP_RENAME_OVERWRITE),
            0
        ]

        var lastError: Error?

        for flags in renameFlagCandidates {
            do {
                try await performSFTPMutation(
                    at: normalizedSource,
                    sftp: sftp,
                    operation: "rename"
                ) { sftpHandle, sourcePtr, sourceLength in
                    normalizedDestination.withCString { destinationPtr in
                        Int(
                            libssh2_sftp_rename_ex(
                                sftpHandle,
                                sourcePtr,
                                sourceLength,
                                destinationPtr,
                                UInt32(normalizedDestination.utf8.count),
                                flags
                            )
                        )
                    }
                }
                return
            } catch {
                lastError = error
            }
        }

        throw lastError ?? SFTPTransportError.failed(String(localized: "Failed to rename item."))
    }

    func deleteFile(at path: String) async throws {
        let sftp = try await ensureSFTPSession()
        let normalizedPath = SFTPRemotePath.normalize(path)
        try await performSFTPMutation(
            at: normalizedPath,
            sftp: sftp,
            operation: "delete file"
        ) { sftpHandle, pathPtr, pathLength in
            Int(
                libssh2_sftp_unlink_ex(
                    sftpHandle,
                    pathPtr,
                    pathLength
                )
            )
        }
    }

    func deleteDirectory(at path: String) async throws {
        let sftp = try await ensureSFTPSession()
        let normalizedPath = SFTPRemotePath.normalize(path)
        try await performSFTPMutation(
            at: normalizedPath,
            sftp: sftp,
            operation: "delete directory"
        ) { sftpHandle, pathPtr, pathLength in
            Int(
                libssh2_sftp_rmdir_ex(
                    sftpHandle,
                    pathPtr,
                    pathLength
                )
            )
        }
    }
}
