//
//  HEICConverter.swift
//  ScreenshotFixer
//
//  Detects PNG files that are really HEIF/HEIC in disguise and rewrites
//  them as genuine PNG files, replacing the original atomically.
//

import Foundation
import ImageIO
import UniformTypeIdentifiers
import os

/// Stateless utility that inspects file *contents* (never the extension) and,
/// when a `.png` file turns out to be HEIF/HEIC, converts it to real PNG.
enum HEICConverter {

    private static let logger = Logger(subsystem: AppInfo.subsystem, category: "HEICConverter")

    /// HEIF/HEIC brands that may appear as the major brand in the `ftyp` box.
    /// macOS HDR screenshots typically use "heic"; the others are included so
    /// we also catch image-sequence and generic HEIF containers.
    private static let heifBrands: Set<String> = [
        "heic", "heix", "heim", "heis",   // HEVC-coded HEIF images
        "hevc", "hevx",                   // HEVC image sequences
        "mif1", "msf1",                   // generic HEIF / HEIF sequence
    ]

    // MARK: - Detection

    /// Returns `true` when the file at `url` is actually a HEIF/HEIC container,
    /// regardless of its file extension.
    ///
    /// Primary check is the ISO-BMFF `ftyp` box ("magic bytes"). ImageIO's
    /// reported UTType is used only as a secondary corroborating signal,
    /// because it can be inconsistent for mis-extensioned files.
    static func isHEIF(at url: URL) -> Bool {
        if isHEIFByMagicBytes(at: url) {
            return true
        }
        // Secondary signal: ask ImageIO what it thinks the type is.
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let type = CGImageSourceGetType(source) as String? {
            let lower = type.lowercased()
            if lower.contains("heic") || lower.contains("heif") {
                return true
            }
        }
        return false
    }

    /// Inspects the ISO base-media-file-format header. The layout is:
    /// `[4 bytes box size][4 bytes "ftyp"][4 bytes major brand][...compatible brands]`.
    private static func isHEIFByMagicBytes(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? handle.close() }

        // 4 (size) + 4 ("ftyp") + 4 (major brand) + up to 4 compatible brands.
        guard let header = try? handle.read(upToCount: 32), header.count >= 12 else {
            return false
        }
        let bytes = [UInt8](header)

        // Bytes 4..<8 must spell "ftyp".
        guard string(bytes, 4, 8) == "ftyp" else {
            return false
        }

        // Major brand at 8..<12.
        if heifBrands.contains(string(bytes, 8, 12)) {
            return true
        }

        // Scan the compatible-brand list that follows the major brand.
        var offset = 12
        while offset + 4 <= bytes.count {
            if heifBrands.contains(string(bytes, offset, offset + 4)) {
                return true
            }
            offset += 4
        }
        return false
    }

    /// Decodes a 4-byte ASCII tag from the byte buffer.
    private static func string(_ bytes: [UInt8], _ start: Int, _ end: Int) -> String {
        guard end <= bytes.count else { return "" }
        return String(bytes: bytes[start..<end], encoding: .ascii) ?? ""
    }

    // MARK: - Conversion

    /// Converts a HEIF-in-PNG-clothing file to a genuine PNG, replacing the
    /// original atomically (same name, same directory).
    ///
    /// Returns `true` on success. Errors are logged and reported as `false`.
    @discardableResult
    static func convertToPNG(at url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            logger.error("Failed to decode source image: \(url.path, privacy: .public)")
            return false
        }

        // Write to a sibling temp file on the same volume so the replace is atomic.
        let tempURL = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).heicfix-\(UUID().uuidString)")

        guard let destination = CGImageDestinationCreateWithURL(
            tempURL as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            logger.error("Failed to create PNG destination for: \(url.path, privacy: .public)")
            return false
        }

        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            logger.error("Failed to write PNG data for: \(url.path, privacy: .public)")
            try? FileManager.default.removeItem(at: tempURL)
            return false
        }

        // Atomically swap the freshly written PNG in for the original.
        do {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
            logger.notice("Converted HEIF→PNG: \(url.path, privacy: .public)")
            return true
        } catch {
            logger.error("Atomic replace failed for \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            try? FileManager.default.removeItem(at: tempURL)
            return false
        }
    }
}
