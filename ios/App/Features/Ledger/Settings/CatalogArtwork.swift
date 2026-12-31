import SwiftUI
import PhotosUI
import ImageIO

// 图标在快照解码时校验并解码一次，流水与图表共享同一张缩略图。
struct CatalogArtwork: Codable, Equatable {
    static let symbols = [
        ("fork.knife", "餐饮"), ("cup.and.saucer.fill", "咖啡"), ("birthday.cake.fill", "蛋糕"),
        ("car.fill", "汽车"), ("tram.fill", "轨道交通"), ("airplane", "旅行"),
        ("house.fill", "居家"), ("bag.fill", "购物"), ("cart.fill", "采购"),
        ("cross.case.fill", "医疗"), ("figure.run", "运动"), ("pawprint.fill", "宠物"),
        ("book.fill", "阅读"), ("graduationcap.fill", "学习"), ("gamecontroller.fill", "游戏"),
        ("gift.fill", "礼物"), ("heart.fill", "爱心"), ("star.fill", "星标"),
        ("wallet.pass.fill", "钱包"), ("banknote.fill", "现金"), ("creditcard.fill", "卡片"),
        ("building.columns.fill", "银行"), ("chart.line.uptrend.xyaxis", "投资"), ("briefcase.fill", "工作"),
        ("medal.fill", "奖金"), ("phone.fill", "通讯"), ("lightbulb.fill", "生活"), ("leaf.fill", "自然")
    ]
    let raw: String
    let image: UIImage?

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.raw == rhs.raw }

    init(_ value: String) throws {
        raw = value
        if value.hasPrefix("jpeg:") {
            guard value.utf8.count <= 12_293, let data = Data(base64Encoded: String(value.dropFirst(5))),
                  data.starts(with: [255, 216]), data.suffix(2) == Data([255, 217]),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  info[kCGImagePropertyPixelWidth] as? Int == 96, info[kCGImagePropertyPixelHeight] as? Int == 96,
                  let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure.invalidResponse }
            image = UIImage(cgImage: decoded)
        } else {
            guard value.range(of: #"\A[a-z0-9][a-z0-9.-]{0,63}\z"#, options: .regularExpression) != nil else {
                throw Failure.invalidResponse
            }
            image = nil
        }
    }

    init(from decoder: Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(raw)
    }

    // 只处理用户选中的一张照片。按方向缩采样后居中裁切，重新编码时不携带原始元数据。
    @concurrent static func photo(_ data: Data) async throws -> Self {
        let failure = Failure("照片无法处理，请换一张图片")
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 384
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let context = CGContext(data: nil, width: 96, height: 96, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw failure }
        try Task.checkCancellation()
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 96, height: 96))
        let scale = 96 / CGFloat(min(image.width, image.height))
        let width = CGFloat(image.width) * scale
        let height = CGFloat(image.height) * scale
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: (96 - width) / 2, y: (96 - height) / 2, width: width, height: height))
        guard let crop = context.makeImage() else { throw failure }
        for quality in [0.85, 0.65, 0.45] {
            if let jpeg = UIImage(cgImage: crop).jpegData(compressionQuality: quality), jpeg.count <= 9216 {
                return try Self("jpeg:" + jpeg.base64EncodedString())
            }
        }
        throw failure
    }
}

struct CatalogMark: View {
    let artwork: CatalogArtwork?
    let fallback: String
    var size: CGFloat = 36

    var body: some View {
        if let image = artwork?.image {
            Image(uiImage: image).resizable().scaledToFill().frame(width: size, height: size).clipShape(Circle())
        } else {
            // 较旧系统可能没有新版本选择的符号。
            let symbol = artwork.flatMap { UIImage(systemName: $0.raw) == nil ? nil : $0.raw }
            Image(systemName: symbol ?? fallback)
        }
    }
}

struct ArtworkPicker: View {
    @Binding var artwork: CatalogArtwork?
    @Binding var processing: Bool
    let fallback: String
    let inherited: CatalogArtwork?
    @State private var photo: PhotosPickerItem?
    @State private var issue: String?

    var body: some View {
        Section {
            HStack(spacing: 12) {
                CatalogMark(artwork: artwork ?? inherited, fallback: fallback, size: 48)
                    .font(.title2).frame(width: 52, height: 52).ledgerDisc(tone: LedgerStyle.teal)
                PhotosPicker(selection: Binding(get: { photo }, set: { selection in
                    photo = selection
                    processing = selection != nil
                }), matching: .images) {
                    Label("从相册选择", systemImage: "photo")
                        .frame(minHeight: 44)
                }
                .disabled(processing)
                .accessibilityIdentifier("catalog.photo")
                Spacer()
                if processing { ProgressView() }
                else if artwork != nil {
                    Button("还原默认") { artwork = nil; issue = nil }
                        .font(.footnote).frame(minHeight: 44)
                        .accessibilityIdentifier("catalog.resetIcon")
                }
            }
            .buttonStyle(.borderless)
            if let issue { Text(issue).font(.footnote).foregroundStyle(LedgerStyle.coral) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 6)], spacing: 8) {
                ForEach(CatalogArtwork.symbols, id: \.0) { symbol, label in
                    let selected = artwork?.raw == symbol
                    Button {
                        artwork = try? CatalogArtwork(symbol)
                        issue = nil
                    } label: {
                        Image(systemName: symbol)
                            .font(.headline)
                            .foregroundStyle(selected ? LedgerStyle.onAccent : LedgerStyle.ink)
                            .frame(width: 44, height: 44)
                            .ledgerDisc(tone: LedgerStyle.teal, selected: selected)
                    }
                    .ledgerPress()
                    .accessibilityLabel(label)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("catalog.icon." + symbol)
                }
            }
            .disabled(processing)
        } header: {
            Text("图标")
        } footer: {
            Text("照片居中裁成正方形，保存后只同步缩略图。家庭空间内的成员都可以看到。")
        }
        .listRowBackground(LedgerRowBackground())
        .task(id: photo) {
            guard let selected = photo else { return }
            defer {
                if photo == selected { processing = false; photo = nil }
            }
            do {
                guard let data = try await selected.loadTransferable(type: Data.self) else { throw Failure.invalidResponse }
                let next = try await CatalogArtwork.photo(data)
                guard !Task.isCancelled, photo == selected else { return }
                artwork = next
                issue = nil
            } catch {
                if !Task.isCancelled && photo == selected { issue = "照片读取失败，已保留原图标，请重新选择。" }
            }
        }
    }
}
