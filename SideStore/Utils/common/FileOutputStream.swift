//
//  FileOutputStream.swift
//  SideStore
//
//  Created by Magesh K on 28/12/24.
//  Copyright © 2024 SideStore. All rights reserved.
//

import Foundation
import os.log
import QuartzCore

public class FileOutputStream: OutputStream {
    public var fileHandleProvider: (() -> FileHandle?)?
    public var fileExistsProvider: (() -> Bool)?
    
    private let streamLock = NSLock()
    private var fileHandle: FileHandle?
    private var lastFailureTime: Date?
    private var lastExistsCheckTime: Double = 0
    
    public init(fileHandle: FileHandle?, fileHandleProvider: @escaping () -> FileHandle?, fileExistsProvider: @escaping () -> Bool) {
        self.fileHandle = fileHandle
        self.fileHandleProvider = fileHandleProvider
        self.fileExistsProvider = fileExistsProvider
    }
    
    public func write(_ data: Data) {
        streamLock.lock(); defer { streamLock.unlock() }
        do {
            // Check if the file still exists on disk, but rate-limited to at most once every 1.0 second using high-perf clock
            let now = CACurrentMediaTime()
            if now - lastExistsCheckTime >= 1.0 {
                lastExistsCheckTime = now
                if let existsProvider = fileExistsProvider, !existsProvider() {
                    // File was deleted! Clear handle to trigger recreate.
                    self.fileHandle = nil
                }
            }
            
            try self.ensureFileHandle()
            
            guard let fileHandle = self.fileHandle else { return }
            
            try fileHandle.write(contentsOf: data)
            
            // A successful write resets the failure cooldown
            lastFailureTime = nil
        } catch {
            self.fileHandle = nil
            
            let now = Date()
            if let lastFail = lastFailureTime, now.timeIntervalSince(lastFail) < 10.0 {
                // Within 10-second cooldown window, skip retry
                return
            }
            
            // Try to recreate exactly once
            if let provider = fileHandleProvider, let newHandle = provider() {
                self.fileHandle = newHandle
                lastFailureTime = nil
                
                do {
                    try newHandle.write(contentsOf: data)
                } catch {
                    self.fileHandle = nil
                    lastFailureTime = Date() // Record failing point
                    self.reportWriteError("FileOutputStream: Re-created file handle but writing still failed: \(error.localizedDescription)")
                }
            } else {
                lastFailureTime = Date() // Record failing point
                self.reportWriteError("FileOutputStream: Failed to re-create file handle via provider.")
            }
        }
    }
    
    private func ensureFileHandle() throws {
        if fileHandle == nil {
            let now = Date()
            if let lastFail = lastFailureTime, now.timeIntervalSince(lastFail) < 10.0 {
                throw NSError(domain: "FileOutputStream", code: 1, userInfo: [NSLocalizedDescriptionKey: "Within 10-second cooldown window"])
            }
            
            if let provider = fileHandleProvider, let newHandle = provider() {
                self.fileHandle = newHandle
                lastFailureTime = nil
            } else {
                lastFailureTime = Date()
                throw NSError(domain: "FileOutputStream", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to recreate file handle via provider"])
            }
        }
    }
    
    private func reportWriteError(_ message: String) {
        // stderr is one of our INPUT pipes; writing there here creates a feedback loop.
        os_log("%{private}@", type: .error, message)
    }
    
    public func flush() {
        streamLock.lock(); defer { streamLock.unlock() }
        try? fileHandle?.synchronize()
    }
    
    public func close() {
        streamLock.lock(); defer { streamLock.unlock() }
        try? fileHandle?.close()
        fileHandle = nil
    }
}
