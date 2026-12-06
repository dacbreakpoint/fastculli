import CoreGraphics
import Foundation
import os
import UIKit

/// In-memory fake implementation of `LocalPhotoLibrary` for unit tests, engine tests, and
/// simulator UI smoke tests. Records every batch mutation (`applyFavorites`, `deleteAssets`) so
/// tests can verify batching, undo, and deletion review without touching the host photo library.
final class FakeLocalPhotoLibrary: LocalPhotoLibrary, @unchecked Sendable {
    struct State: Sendable {
        var status: LocalAuthorizationStatus
        var grantOnRequest: LocalAuthorizationStatus
        var assets: [LocalAssetMetadata]
        var favoriteBatches: [(setTrue: [String], setFalse: [String])] = []
        var deleteBatches: [[String]] = []
        var failNextMutation: String?
        var observers: [UUID: @Sendable () -> Void] = [:]
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(
        status: LocalAuthorizationStatus = .authorized,
        grantOnRequest: LocalAuthorizationStatus = .authorized,
        assets: [LocalAssetMetadata] = []
    ) {
        self.lock = OSAllocatedUnfairLock(initialState: State(
            status: status,
            grantOnRequest: grantOnRequest,
            assets: assets
        ))
    }

    var favoriteBatches: [(setTrue: [String], setFalse: [String])] {
        lock.withLock(\.favoriteBatches)
    }

    var deleteBatches: [[String]] {
        lock.withLock(\.deleteBatches)
    }

    var currentAssets: [LocalAssetMetadata] {
        lock.withLock(\.assets)
    }

    func setStatus(_ status: LocalAuthorizationStatus) {
        lock.withLock { $0.status = status }
    }

    func failNextMutation(with message: String) {
        lock.withLock { $0.failNextMutation = message }
    }

    func authorizationStatus() -> LocalAuthorizationStatus {
        lock.withLock(\.status)
    }

    func requestAuthorization() async -> LocalAuthorizationStatus {
        lock.withLock { state in
            if state.status == .notDetermined {
                state.status = state.grantOnRequest
            }
            return state.status
        }
    }

    func fetchAllImages() async -> [LocalAssetMetadata] {
        lock.withLock { state in
            guard state.status.canReadPhotos else { return [] }
            return state.assets.sorted { ($0.creationDate, $0.id) < ($1.creationDate, $1.id) }
        }
    }

    func image(for id: String, maxPixel: CGFloat) async -> UIImage? {
        let asset = lock.withLock { state in state.assets.first { $0.id == id } }
        guard let asset else { return nil }
        return Self.renderSampleImage(for: asset, maxPixel: maxPixel)
    }

    func prefetch(ids: [String], maxPixel: CGFloat) async {
        // Synthetic images render on demand in milliseconds.
    }

    func originalFilename(for id: String) async -> String? {
        let asset = lock.withLock { state in state.assets.first { $0.id == id } }
        guard let asset else { return nil }
        return "IMG_\(asset.id.suffix(4).uppercased()).HEIC"
    }

    func details(for id: String) async -> PhotoDetails? {
        let asset = lock.withLock { state in state.assets.first { $0.id == id } }
        guard let asset else { return nil }
        return PhotoDetails(
            fileName: "IMG_\(asset.id.suffix(4).uppercased()).HEIC",
            fileSizeInBytes: Int64(asset.fileBytes ?? 3_800_000),
            width: asset.width,
            height: asset.height,
            cameraMake: "Apple",
            cameraModel: "iPhone 17 Pro",
            exposureTime: "1/250",
            iso: 64,
            lensModel: "iPhone 17 Pro back triple camera 6.86mm f/1.78",
            fNumber: 1.8,
            focalLength: 6.9
        )
    }

    func applyFavorites(setTrue: [String], setFalse: [String]) async throws {
        let observers: [@Sendable () -> Void] = try lock.withLock { state in
            if let message = state.failNextMutation {
                state.failNextMutation = nil
                throw FakeError(message: message)
            }
            state.favoriteBatches.append((setTrue: setTrue.sorted(), setFalse: setFalse.sorted()))
            let trueSet = Set(setTrue)
            let falseSet = Set(setFalse)
            for idx in state.assets.indices {
                if trueSet.contains(state.assets[idx].id) {
                    state.assets[idx].isFavorite = true
                } else if falseSet.contains(state.assets[idx].id) {
                    state.assets[idx].isFavorite = false
                }
            }
            return Array(state.observers.values)
        }
        for observer in observers { observer() }
    }

    func deleteAssets(ids: [String]) async throws {
        let observers: [@Sendable () -> Void] = try lock.withLock { state in
            if let message = state.failNextMutation {
                state.failNextMutation = nil
                throw FakeError(message: message)
            }
            state.deleteBatches.append(ids.sorted())
            let remove = Set(ids)
            state.assets.removeAll { remove.contains($0.id) }
            return Array(state.observers.values)
        }
        for observer in observers { observer() }
    }

    func estimateBytes(for ids: [String]) async -> Int {
        let set = Set(ids)
        return lock.withLock { state in
            state.assets
                .filter { set.contains($0.id) }
                .reduce(0) { $0 + ($1.fileBytes ?? 3_800_000) }
        }
    }

    func observeChanges(_ handler: @escaping @Sendable () -> Void) -> AnyObject? {
        let id = UUID()
        lock.withLock { $0.observers[id] = handler }
        return Token(id: id, lock: lock)
    }

    private final class Token: @unchecked Sendable {
        let id: UUID
        let lock: OSAllocatedUnfairLock<State>
        init(id: UUID, lock: OSAllocatedUnfairLock<State>) {
            self.id = id
            self.lock = lock
        }
        deinit {
            lock.withLock { _ = $0.observers.removeValue(forKey: id) }
        }
    }

    struct FakeError: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// A realistic multi-month sample library for simulator screenshots and UI smoke tests:
    /// this month (10 photos, 2 favourites) and two earlier months (6 and 4 photos).
    static func uiTestAssets(now: Date = Date()) -> [LocalAssetMetadata] {
        let current = MonthKey(localOf: now, calendar: .current)
        let previous = current.advanced(byMonths: -1)
        let older = current.advanced(byMonths: -2)
        var result: [LocalAssetMetadata] = []

        func appendMonth(_ month: MonthKey, prefix: String, count: Int, favIndices: Set<Int>, screenshotIndices: Set<Int> = []) {
            for index in 0..<count {
                let date = month.startUTC.addingTimeInterval(Double(index) * 5_400 + 32_400)
                let landscape = index % 3 == 0 && !screenshotIndices.contains(index)
                result.append(
                    LocalAssetMetadata(
                        id: String(format: "%@-%02d", prefix, index),
                        month: month,
                        creationDate: date,
                        localDateTime: date,
                        width: landscape ? 4_032 : 3_024,
                        height: landscape ? 3_024 : 4_032,
                        isFavorite: favIndices.contains(index),
                        fileBytes: 3_200_000 + index * 450_000,
                        isScreenshot: screenshotIndices.contains(index)
                    )
                )
            }
        }

        appendMonth(current, prefix: "local-cur", count: 10, favIndices: [2, 7], screenshotIndices: [8, 9])
        appendMonth(previous, prefix: "local-prev", count: 6, favIndices: [1], screenshotIndices: [5])
        appendMonth(older, prefix: "local-old", count: 4, favIndices: [0, 3])
        return result
    }

    /// Draws a pleasant photographic gradient card so simulator previews look clean and distinct.
    private static func renderSampleImage(for asset: LocalAssetMetadata, maxPixel: CGFloat) -> UIImage {
        let aspect = asset.height > 0 ? CGFloat(asset.width) / CGFloat(asset.height) : 1
        let maxSide = min(max(maxPixel, 120), 600)
        let size = aspect >= 1
            ? CGSize(width: maxSide, height: max(80, maxSide / aspect))
            : CGSize(width: max(80, maxSide * aspect), height: maxSide)

        let hash = abs(asset.id.hashValue)
        let palettes: [(UIColor, UIColor, UIColor)] = [
            (UIColor(red: 0.19, green: 0.27, blue: 0.44, alpha: 1), UIColor(red: 0.78, green: 0.56, blue: 0.49, alpha: 1), UIColor(red: 0.96, green: 0.84, blue: 0.67, alpha: 1)),
            (UIColor(red: 0.14, green: 0.34, blue: 0.31, alpha: 1), UIColor(red: 0.43, green: 0.66, blue: 0.55, alpha: 1), UIColor(red: 0.89, green: 0.92, blue: 0.83, alpha: 1)),
            (UIColor(red: 0.31, green: 0.21, blue: 0.42, alpha: 1), UIColor(red: 0.67, green: 0.45, blue: 0.72, alpha: 1), UIColor(red: 0.95, green: 0.77, blue: 0.74, alpha: 1)),
            (UIColor(red: 0.23, green: 0.31, blue: 0.38, alpha: 1), UIColor(red: 0.52, green: 0.64, blue: 0.72, alpha: 1), UIColor(red: 0.91, green: 0.88, blue: 0.82, alpha: 1)),
            (UIColor(red: 0.45, green: 0.24, blue: 0.18, alpha: 1), UIColor(red: 0.84, green: 0.52, blue: 0.31, alpha: 1), UIColor(red: 0.98, green: 0.84, blue: 0.59, alpha: 1)),
        ]
        let palette = palettes[hash % palettes.count]

        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let rect = CGRect(origin: .zero, size: size)
            let colors = [palette.0.cgColor, palette.1.cgColor, palette.2.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.55, 1]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }
            // Soft horizon hills so each photo looks visually distinct.
            let hillY = size.height * (0.58 + CGFloat(hash % 15) * 0.012)
            cg.setFillColor(palette.0.withAlphaComponent(0.55).cgColor)
            let path = UIBezierPath()
            path.move(to: CGPoint(x: 0, y: size.height))
            path.addLine(to: CGPoint(x: 0, y: hillY))
            path.addQuadCurve(
                to: CGPoint(x: size.width, y: hillY + size.height * 0.06),
                controlPoint: CGPoint(x: size.width * (0.35 + CGFloat(hash % 3) * 0.15), y: hillY - size.height * 0.16)
            )
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.close()
            path.fill()

            // Sun / moon disc
            let discRadius = min(size.width, size.height) * 0.08
            let discX = size.width * (0.2 + CGFloat(hash % 6) * 0.12)
            let discY = size.height * 0.26
            cg.setFillColor(UIColor.white.withAlphaComponent(0.75).cgColor)
            cg.fillEllipse(in: CGRect(x: discX - discRadius, y: discY - discRadius, width: discRadius * 2, height: discRadius * 2))
        }
    }
}
