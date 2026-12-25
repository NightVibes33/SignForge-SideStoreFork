//
//  ConsoleLog.swift
//  SideStore
//
//  Created by Magesh K on 25/11/24.
//  Copyright © 2024 SideStore. All rights reserved.
//
//

import Foundation

public enum SuffixFormat: String {
    case none
    case timestamp
}

public enum UpdatePolicy {
    case immediate
    case subsequent
}

public struct LogNameInfo {
    public let name: String
    public let suffix: String
    public let fileExtension: String
    
    public var fileName: String {
        return name + suffix + fileExtension
    }
}

// MARK: - Console log file (Foundation only)
enum ConsoleLogFile {
    static func open(_ url: URL, manager: FileManager = .default) -> FileHandle? {
        do {
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !manager.fileExists(atPath: url.path) {
                guard manager.createFile(atPath: url.path, contents: nil) else { return nil }
            }
            let handle = try FileHandle(forWritingTo: url)
            do { _ = try handle.seekToEnd() } catch { try? handle.close(); return nil }
            return handle
        } catch {
            // An unavailable log directory is not a launch failure.
            return nil
        }
    }
}
// MARK: - End console log file

class ConsoleLog {
    private static let CONSOLE_LOGS_DIRECTORY = "ConsoleLogs"
    private static let CONSOLE_LOG_NAME_PREFIX = "console"
    private static let CONSOLE_LOG_EXTN = ".log"
    
    private var configuredBaseName: String = ConsoleLog.CONSOLE_LOG_NAME_PREFIX
    private var configuredSuffixFormat: SuffixFormat = .timestamp
    
    private let configLock = NSLock()
    private var logInfo: LogNameInfo?
    public var activeLogInfo: LogNameInfo? {
        configLock.lock(); defer { configLock.unlock() }
        return logInfo
    }
    private func resolvedLogInfo() -> (info: LogNameInfo, existing: Bool) {
        configLock.lock(); defer { configLock.unlock() }
        if let info = logInfo { return (info, true) }
        let info = formatFileName(baseName: configuredBaseName, suffixFormat: configuredSuffixFormat)
        logInfo = info
        return (info, false)
    }
    private var compositeStream: OutputStream?
    
    private lazy var consoleLogger: ConsoleLogger = {
        let logFileHandle = createLogFileHandle()
        let fileOutputStream = FileOutputStream(
            fileHandle: logFileHandle,
            fileHandleProvider: { [weak self] in
                return self?.createLogFileHandle()
            },
            fileExistsProvider: { [weak self] in
                guard let self = self else { return false }
                return FileManager.default.fileExists(atPath: self.logFileURL.path)
            }
        )
        let syslogOutputStream = SyslogOutputStream()
        let compositeStream = CompositeOutputStream([fileOutputStream, syslogOutputStream])
        self.compositeStream = compositeStream
        
        return UnBufferedConsoleLogger(stream: compositeStream)
    }()
    
    public func formatFileName(baseName: String, suffixFormat: SuffixFormat) -> LogNameInfo {
        let (name, ext) = splitFileName(baseName, defaultExtn: ConsoleLog.CONSOLE_LOG_EXTN)
        switch suffixFormat {
        case .none:
            return LogNameInfo(name: name, suffix: "", fileExtension: ext)
        case .timestamp:
            let currentTime = Date()
            let dateTimeStamp = DateTimeUtil.getDateInTimeStamp(date: currentTime)
            return LogNameInfo(name: name, suffix: "_" + dateTimeStamp, fileExtension: ext)
        }
    }
    
    private func splitFileName(_ fileName: String, defaultExtn: String) -> (name: String, extn: String) {
        let url = URL(fileURLWithPath: fileName)
        let ext = url.pathExtension
        if ext.isEmpty {
            return (fileName, defaultExtn)
        } else {
            return (url.deletingPathExtension().lastPathComponent, "." + ext)
        }
    }
    
    public func updateConfiguration(baseName: String, suffixFormat: SuffixFormat, policy: UpdatePolicy = .subsequent) {
        configLock.lock()
        configuredBaseName = baseName
        configuredSuffixFormat = suffixFormat
        if policy == .immediate {
            logInfo = formatFileName(baseName: baseName, suffixFormat: suffixFormat)
        }
        configLock.unlock()
        // Do not call into the write path while holding the configuration lock.
        if policy == .immediate { compositeStream?.close() }
    }
    
    private func createLogFileHandle() -> FileHandle? {
        let snapshot = resolvedLogInfo()
        let isRecreation = snapshot.existing
        let url = consoleLogsDir.appendingPathComponent(snapshot.info.fileName)
        let fileExists = FileManager.default.fileExists(atPath: url.path)
        guard let handle = ConsoleLogFile.open(url) else { return nil }
        
        if !fileExists && isRecreation {
            let timestamp = DateTimeUtil.getDateInTimeStamp(date: Date())
            let header = """
            
            ===================================================
            [WARNING] Log file was deleted/missing mid-session.
            [WARNING] Recreated log file at: \(timestamp)
            ===================================================
            
            
            """
            if let data = header.data(using: .utf8) {
                try? handle.write(contentsOf: data)
            }
        }
        
        return handle
    }
    
    private var consoleLogsDir: URL {
        FileManager.default.documentsDirectory.appendingPathComponent(ConsoleLog.CONSOLE_LOGS_DIRECTORY)
    }

    public var logName: String { resolvedLogInfo().info.fileName }

    public var logFileURL: URL { consoleLogsDir.appendingPathComponent(logName) }
    
    func startCapturing() {
        consoleLogger.startCapturing()
    }
    
    func stopCapturing() {
        consoleLogger.stopCapturing()
    }
}

