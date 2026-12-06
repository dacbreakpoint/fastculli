import SwiftUI

/// What the camera wrote down about the photo on screen, in the three groups the Immich app
/// uses: the file, the camera, the lens. Slides up from the viewer on a swipe up or the info
/// button; half a screen, dark like the viewer, and gone with a pull down.
///
/// The database knows the dimensions and the time; everything else comes from the server on
/// demand and is kept for the Session. Offline, the sheet says so under what it does know.
struct PhotoDetailsSheet: View {
    let photo: PhotoRow
    let session: CullSession

    @State private var fetched: PhotoDetails?
    @State private var loaded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                if !loaded {
                    placeholderRows
                } else {
                    group(symbol: "photo", title: fileTitle, detail: fileDetail)
                    if let cameraTitle {
                        group(symbol: "camera", title: cameraTitle, detail: cameraDetail)
                    }
                    if let lensTitle {
                        group(symbol: "camera.aperture", title: lensTitle, detail: lensDetail)
                    }
                    if fetched == nil && photo.source == .immich {
                        Text("The rest is on Immich. It shows here once the server answers.")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.5))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 26)
            .padding(.bottom, 32)
        }
        .background(Theme.viewerScrim)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.viewerScrim)
        .task(id: photo.id) {
            loaded = false
            fetched = await session.details(for: photo.id)
            loaded = true
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cull.details.sheet")
    }

    // MARK: - Pieces

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Details")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
            Text(photo.localDateTime, format: .dateTime.weekday(.wide).day().month(.wide).year())
                .font(Theme.monthTitle(24))
                .foregroundStyle(.white)
            Text(photo.localDateTime, format: .dateTime.hour().minute())
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.6))
        }
    }

    private func group(symbol: String, title: String, detail: String?) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 28)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
        }
    }

    private var placeholderRows: some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(0..<3, id: \.self) { _ in
                HStack(alignment: .top, spacing: 16) {
                    Circle().fill(.white.opacity(0.15)).frame(width: 24, height: 24)
                    VStack(alignment: .leading, spacing: 6) {
                        Capsule().fill(.white.opacity(0.18)).frame(width: 180, height: 12)
                        Capsule().fill(.white.opacity(0.10)).frame(width: 120, height: 10)
                    }
                }
            }
        }
        .skeleton(true)
    }

    // MARK: - Words

    /// "IMG_8109.JPG", or the id when the library has not said.
    private var fileTitle: String {
        fetched?.fileName ?? photo.id
    }

    /// "4.8 MB · 4284 × 5712"
    private var fileDetail: String? {
        var parts: [String] = []
        if let bytes = fetched?.fileSizeInBytes ?? photo.fileBytes.map(Int64.init) {
            parts.append(ByteText.short(Int(bytes)))
        }
        let width = fetched?.width ?? photo.width
        let height = fetched?.height ?? photo.height
        if width > 0, height > 0 { parts.append("\(width) × \(height)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "Apple iPhone 15 Pro"; the make is dropped when the model already starts with it.
    private var cameraTitle: String? {
        guard let fetched else { return nil }
        switch (fetched.cameraMake?.trimmingCharacters(in: .whitespaces), fetched.cameraModel?.trimmingCharacters(in: .whitespaces)) {
        case (let make?, let model?):
            return model.lowercased().hasPrefix(make.lowercased()) ? model : "\(make) \(model)"
        case (nil, let model?): return model
        case (let make?, nil): return make
        case (nil, nil): return nil
        }
    }

    /// "1/121 s · ISO 64"
    private var cameraDetail: String? {
        guard let fetched else { return nil }
        var parts: [String] = []
        if let exposure = fetched.exposureTime, !exposure.isEmpty { parts.append("\(exposure) s") }
        if let iso = fetched.iso { parts.append("ISO \(iso)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var lensTitle: String? {
        guard let fetched else { return nil }
        if let lens = fetched.lensModel, !lens.isEmpty { return lens }
        return fetched.fNumber != nil || fetched.focalLength != nil ? "Lens" : nil
    }

    /// "ƒ/1.8 · 6.8 mm"
    private var lensDetail: String? {
        guard let fetched else { return nil }
        var parts: [String] = []
        if let f = fetched.fNumber { parts.append("ƒ/\(f.formatted(.number.precision(.fractionLength(0...1))))") }
        if let mm = fetched.focalLength { parts.append("\(mm.formatted(.number.precision(.fractionLength(0...1)))) mm") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
