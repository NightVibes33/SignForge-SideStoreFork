//
//  WidgetLogManager.swift
//  SideStore
//
//  Created by Magesh K on 8/13/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation

public enum WidgetLogManager {
    public static var widgetLogURL: URL? {
        FileManager.default.altstoreSharedDirectory?.appendingPathComponent("widget.log")
    }
    
    public static var widgetLogsDirectory: URL {
        let docs = FileManager.default.documentsDirectory
        let dir = docs.appendingPathComponent("WidgetLogs")
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }
    
    @discardableResult
    public static func rotateLog() throws -> URL? {
        guard let logURL = widgetLogURL, FileManager.default.fileExists(atPath: logURL.path) else {
            return nil
        }
        
        let fileHandle = try FileHandle(forUpdating: logURL)
        defer { try? fileHandle.close() }
        
        let fd = fileHandle.fileDescriptor
        while flock(fd, LOCK_EX) != 0 {
            let code = errno
            if code == EINTR { continue }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        defer { flock(fd, LOCK_UN) }
        
        let chunkSize = 64 * 1024
        guard let firstChunk = try fileHandle.read(upToCount: chunkSize), !firstChunk.isEmpty else {
            return nil
        }
        
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let timestamp = formatter.string(from: Date())
        
        // Multiple exports can finish in the same second. Never replace a previous archive.
        let rotatedFilename = "widget_\(timestamp)_\(UUID().uuidString).log"
        let destinationURL = widgetLogsDirectory.appendingPathComponent(rotatedFilename)
        
        // Bound peak memory even when verbose widget logs are very large. Copy in the same
        // destination directory, then publish the archive atomically before touching the live log.
        let stagingURL = destinationURL.appendingPathExtension("partial")
        defer { try? FileManager.default.removeItem(at: stagingURL) }
        try Data().write(to: stagingURL, options: .withoutOverwriting)
        let archive = try FileHandle(forWritingTo: stagingURL)
        do {
            try archive.write(contentsOf: firstChunk)
            while let chunk = try fileHandle.read(upToCount: chunkSize), !chunk.isEmpty {
                try archive.write(contentsOf: chunk)
            }
            try archive.synchronize()
            try archive.close()
        } catch {
            try? archive.close()
            throw error
        }
        try FileManager.default.moveItem(at: stagingURL, to: destinationURL)
        
        try fileHandle.truncate(atOffset: 0)
        try fileHandle.seek(toOffset: 0)
        
        let resetHeader = """
        
        ===================================================
        [INFO] Log file rotated at \(timestamp)
        ===================================================
        
        
        """
        if let resetData = resetHeader.data(using: .utf8) {
            try fileHandle.write(contentsOf: resetData)
        }
        
        return destinationURL
    }
}
