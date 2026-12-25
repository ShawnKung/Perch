import AppKit
import ImageIO

@MainActor
enum SiteSilhouette {
    private static let cache = NSCache<NSString, NSImage>()
    private static let sampleSize = 64
    private static let outputSize = 36

    static func fallbackImage() -> NSImage {
        symbol("globe")
    }

    static func image(for tab: Tab, defaults: UserDefaults) -> NSImage {
        if tab.isChat { return symbol("sparkles") }
        if tab.isHome { return symbol("house") }
        if let internalGlyph = internalSymbol(for: tab.address) { return internalGlyph }
        guard let data = FaviconCache.data(for: tab.address, defaults: defaults) else { return symbol("globe") }
        let key = "\(FaviconCache.key(tab.address) ?? tab.address)#\(data.hashValue)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let generated = makeSilhouette(data: data) ?? symbol("globe")
        cache.setObject(generated, forKey: key)
        return generated
    }

    private static func internalSymbol(for address: String) -> NSImage? {
        let url = URL(string: address)
        if ChatPage.matches(url) { return symbol("sparkles") }
        if DownloadsPage.matches(url) { return symbol("arrow.down.circle") }
        if HistoryPage.matches(url) { return symbol("clock.arrow.circlepath") }
        if SettingsRoute(url) != nil { return symbol("gearshape") }
        return nil
    }

    private static func symbol(_ name: String) -> NSImage {
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil),
              let image = symbol.withSymbolConfiguration(.init(pointSize: 15, weight: .semibold)) else {
            return NSImage(size: NSSize(width: 18, height: 18))
        }
        image.isTemplate = true
        return image
    }

    private static func makeSilhouette(data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: sampleSize,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { return nil }
        let n = sampleSize
        let count = n * n
        var pixels = [UInt8](repeating: 0, count: count * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: n, height: n,
                                          bitsPerComponent: 8, bytesPerRow: n * 4, space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard ok else { return nil }
        var r = [Float](repeating: 0, count: count)
        var g = [Float](repeating: 0, count: count)
        var b = [Float](repeating: 0, count: count)
        var a = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let p = i * 4
            let alpha = Float(pixels[p + 3]) / 255
            a[i] = alpha
            if alpha > 0.01 {
                r[i] = min(1, Float(pixels[p]) / 255 / alpha)
                g[i] = min(1, Float(pixels[p + 1]) / 255 / alpha)
                b[i] = min(1, Float(pixels[p + 2]) / 255 / alpha)
            }
        }
        let nonOpaque = a.reduce(0) { $0 + ($1 < 0.98 ? 1 : 0) }
        let nonOpaqueFraction = Float(nonOpaque) / Float(count)
        var mask = [Float](repeating: 0, count: count)
        var largestOnly = false
        if nonOpaqueFraction > 0.08 {
            let opaque = a.reduce(0) { $0 + ($1 > 0.5 ? 1 : 0) }
            var light = 0
            for i in 0..<count where a[i] > 0.5 && min(r[i], g[i], b[i]) > 0.78 { light += 1 }
            let opaqueFraction = Float(opaque) / Float(count)
            let lightFraction = Float(light) / Float(count)
            if opaqueFraction > 0.55 && lightFraction > 0.12 && lightFraction < 0.55 {
                for i in 0..<count {
                    mask[i] = smoothstep(0.76, 0.90, min(r[i], g[i], b[i])) * a[i]
                }
                largestOnly = true
            } else {
                mask = a
            }
        } else {
            var border: [(Float, Float, Float)] = []
            for y in 0..<n {
                for x in 0..<n where x < 4 || x >= n - 4 || y < 4 || y >= n - 4 {
                    let i = y * n + x
                    border.append((r[i], g[i], b[i]))
                }
            }
            let bg = (median(border.map(\.0)), median(border.map(\.1)), median(border.map(\.2)))
            let bgLuma = bg.0 * 0.2126 + bg.1 * 0.7152 + bg.2 * 0.0722
            if bgLuma > 0.8 {
                var distance = [Float](repeating: 0, count: count)
                var maxDistance: Float = 0
                for i in 0..<count {
                    let dr = r[i] - bg.0, dg = g[i] - bg.1, db = b[i] - bg.2
                    let value = sqrt(dr * dr + dg * dg + db * db)
                    distance[i] = value
                    maxDistance = max(maxDistance, value)
                }
                guard maxDistance > 0.15 else { return nil }
                var bins = [Int](repeating: 0, count: 256)
                for value in distance { bins[min(255, Int(value / maxDistance * 255))] += 1 }
                var total = 0, sum = 0.0
                for (index, bin) in bins.enumerated() {
                    total += bin
                    sum += Double(bin * index)
                }
                var backgroundWeight = 0, backgroundBinSum = 0.0, best = 0.0, thresholdBin = 128
                for index in 0..<256 {
                    backgroundWeight += bins[index]
                    backgroundBinSum += Double(bins[index] * index)
                    if backgroundWeight == 0 || backgroundWeight == total { continue }
                    let backgroundMean = backgroundBinSum / Double(backgroundWeight)
                    let foregroundWeight = total - backgroundWeight
                    let foregroundMean = (sum - backgroundBinSum) / Double(foregroundWeight)
                    let between = Double(backgroundWeight) * Double(foregroundWeight) *
                        (backgroundMean - foregroundMean) * (backgroundMean - foregroundMean)
                    if between > best { best = between; thresholdBin = index }
                }
                let threshold = Float(thresholdBin) / 255 * maxDistance
                let clamped = max(0.06, min(0.35, threshold))
                for i in 0..<count {
                    mask[i] = smoothstep(clamped - 0.04, clamped + 0.08, distance[i]) * a[i]
                }
            } else {
                for i in 0..<count {
                    mask[i] = smoothstep(0.76, 0.90, min(r[i], g[i], b[i])) * a[i]
                }
                largestOnly = true
            }
        }
        var cleaned = removeSmallComponents(mask, n: n, keepLargestOnly: largestOnly)
        cleaned = smooth(cleaned, n: n)
        var coverage = 0
        for value in cleaned where value > 0.5 { coverage += 1 }
        guard coverage > 4 else { return nil }
        return renderTemplate(cleaned, n: n)
    }

    private static func smoothstep(_ lower: Float, _ upper: Float, _ value: Float) -> Float {
        let t = max(0, min(1, (value - lower) / max(0.0001, upper - lower)))
        return t * t * (3 - 2 * t)
    }

    private static func median(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    private static func removeSmallComponents(_ mask: [Float], n: Int, keepLargestOnly: Bool) -> [Float] {
        let count = n * n
        var visited = [Bool](repeating: false, count: count)
        var components: [[Int]] = []
        var queue = [Int]()
        for start in 0..<count where !visited[start] && mask[start] > 0.5 {
            visited[start] = true
            queue.removeAll(keepingCapacity: true)
            queue.append(start)
            var component = [Int]()
            var head = 0
            while head < queue.count {
                let index = queue[head]; head += 1
                component.append(index)
                let x = index % n, y = index / n
                if x > 0 { consider(index - 1) }
                if x + 1 < n { consider(index + 1) }
                if y > 0 { consider(index - n) }
                if y + 1 < n { consider(index + n) }
            }
            components.append(component)
        }
        func consider(_ next: Int) {
            if !visited[next] && mask[next] > 0.5 { visited[next] = true; queue.append(next) }
        }
        guard !components.isEmpty else { return mask }
        components.sort { $0.count > $1.count }
        let total = components.reduce(0) { $0 + $1.count }
        let minimum = max(2, Int(Float(total) * 0.004))
        var keep = Set<Int>()
        for (index, component) in components.enumerated() {
            if keepLargestOnly && index > 0 { break }
            if component.count >= minimum { keep.formUnion(component) }
        }
        guard !keep.isEmpty else { return mask }
        var near = [Bool](repeating: false, count: count)
        for index in keep {
            let x = index % n, y = index / n
            for dy in -2...2 {
                for dx in -2...2 {
                    let nx = x + dx, ny = y + dy
                    if nx >= 0, nx < n, ny >= 0, ny < n { near[ny * n + nx] = true }
                }
            }
        }
        var result = [Float](repeating: 0, count: count)
        for i in 0..<count where near[i] { result[i] = mask[i] }
        return result
    }

    private static func smooth(_ mask: [Float], n: Int) -> [Float] {
        let kernel: [Float] = [1, 2, 1]
        var horizontal = [Float](repeating: 0, count: n * n)
        for y in 0..<n {
            for x in 0..<n {
                var value: Float = 0
                for k in -1...1 {
                    let nx = min(n - 1, max(0, x + k))
                    value += mask[y * n + nx] * kernel[k + 1]
                }
                horizontal[y * n + x] = value / 4
            }
        }
        var result = [Float](repeating: 0, count: n * n)
        for y in 0..<n {
            for x in 0..<n {
                var value: Float = 0
                for k in -1...1 {
                    let ny = min(n - 1, max(0, y + k))
                    value += horizontal[ny * n + x] * kernel[k + 1]
                }
                let blurred = value / 4
                result[y * n + x] = smoothstep(0.35, 0.65, blurred)
            }
        }
        return result
    }

    private static func renderTemplate(_ mask: [Float], n: Int) -> NSImage? {
        var minX = n, minY = n, maxX = -1, maxY = -1
        for y in 0..<n {
            for x in 0..<n where mask[y * n + x] > 0.05 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let padding = 3
        let width = maxX - minX + 1 + padding * 2
        let height = maxY - minY + 1 + padding * 2
        let side = max(width, height)
        var square = [Float](repeating: 0, count: side * side)
        let offsetX = (side - width) / 2
        let offsetY = (side - height) / 2
        for y in 0..<height {
            for x in 0..<width {
                let sx = minX - padding + x, sy = minY - padding + y
                if sx >= 0, sx < n, sy >= 0, sy < n {
                    square[(y + offsetY) * side + x + offsetX] = mask[sy * n + sx]
                }
            }
        }
        var rgba = [UInt8](repeating: 0, count: outputSize * outputSize * 4)
        for oy in 0..<outputSize {
            for ox in 0..<outputSize {
                let sx = (Float(ox) + 0.5) / Float(outputSize) * Float(side) - 0.5
                let sy = (Float(oy) + 0.5) / Float(outputSize) * Float(side) - 0.5
                let x0 = max(0, min(side - 1, Int(floor(sx))))
                let y0 = max(0, min(side - 1, Int(floor(sy))))
                let x1 = min(side - 1, x0 + 1)
                let y1 = min(side - 1, y0 + 1)
                let fx = max(0, min(1, sx - Float(x0)))
                let fy = max(0, min(1, sy - Float(y0)))
                let top = square[y0 * side + x0] * (1 - fx) + square[y0 * side + x1] * fx
                let bottom = square[y1 * side + x0] * (1 - fx) + square[y1 * side + x1] * fx
                let value = top * (1 - fy) + bottom * fy
                let p = (oy * outputSize + ox) * 4
                rgba[p] = 0
                rgba[p + 1] = 0
                rgba[p + 2] = 0
                rgba[p + 3] = UInt8(max(0, min(1, value)) * 255)
            }
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let data = Data(rgba)
        guard let provider = CGDataProvider(data: data as CFData),
              let cgImage = CGImage(width: outputSize, height: outputSize, bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: outputSize * 4, space: colorSpace,
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: true,
                                    intent: .defaultIntent) else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: 18, height: 18))
        image.isTemplate = true
        return image
    }
}
