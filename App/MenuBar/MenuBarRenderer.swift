// SPDX-FileCopyrightText: 2026 Nick Wolff <nick@wolff.tech>
// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import BarometryKit
import CoreGraphics
import CoreText

enum MenuBarRenderer {
    private static let widgetHeight: CGFloat = 22
    private static let horizontalPadding: CGFloat = 2
    private static let itemSpacing: CGFloat = 10
    private static let widgetElementSpacing: CGFloat = 4
    private static let readoutSpacing: CGFloat = 8
    private static let glyphColumnSpacing: CGFloat = 3
    private static let tightLineSpacing: CGFloat = -2

    private static let barWidth: CGFloat = 1.5
    private static let barSpacing: CGFloat = 0.5
    private static let plotHeight = CGFloat(MenuBarWidgetContent.graphPlotHeight)
    private static let minimumBarHeight = CGFloat(MenuBarWidgetContent.graphMinimumBarHeight)
    private static let barGraphPadding: CGFloat = 2
    private static let barGraphPlotWidth: CGFloat = {
        let count = CGFloat(MenuBarWidgetContent.graphBarCount)
        return count * barWidth + (count - 1) * barSpacing
    }()
    private static let barGraphSize = CGSize(
        width: barGraphPlotWidth + barGraphPadding * 2,
        height: plotHeight + barGraphPadding * 2
    )

    private static let fillGaugeSize = CGSize(width: 9, height: 18)
    private static let fillGaugeInset: CGFloat = 2

    private static let batterySize = CGSize(width: 24, height: 12)
    private static let batteryShell = CGRect(x: 0.5, y: 0.5, width: 20.5, height: 11)
    private static let batteryTerminal = CGRect(x: 21.8, y: 4, width: 1.6, height: 4)
    private static let batteryFillBounds = CGRect(x: 2, y: 2, width: 17.5, height: 8)

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let foregroundColor = CGColor(colorSpace: colorSpace, components: [0, 0, 0, 1])!
    private static let outlineColor = CGColor(colorSpace: colorSpace, components: [0, 0, 0, 0.55])!

    private static let stackedLabelStyle = TextStyle(
        font: NSFont.systemFont(ofSize: 7, weight: .semibold),
        tracking: nil
    )
    private static let readoutLabelStyle = TextStyle(
        font: NSFont.systemFont(ofSize: 7, weight: .semibold),
        tracking: 0.4
    )
    private static let twoLineStyle = TextStyle(
        font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium),
        tracking: nil
    )
    private static let readoutValueStyle = TextStyle(
        font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold),
        tracking: nil
    )

    private static let barGraphBorderPath = CGPath(
        roundedRect: CGRect(origin: .zero, size: barGraphSize).insetBy(dx: 0.5, dy: 0.5),
        cornerWidth: 2.5,
        cornerHeight: 2.5,
        transform: nil
    )
    private static let fillGaugeBorderPath = CGPath(
        roundedRect: CGRect(origin: .zero, size: fillGaugeSize).insetBy(dx: 0.5, dy: 0.5),
        cornerWidth: 2.5,
        cornerHeight: 2.5,
        transform: nil
    )
    private static let batteryShellPath = CGPath(
        roundedRect: batteryShell,
        cornerWidth: 3,
        cornerHeight: 3,
        transform: nil
    )
    private static let batteryTerminalPath = CGPath(
        roundedRect: batteryTerminal,
        cornerWidth: batteryTerminal.width / 2,
        cornerHeight: batteryTerminal.width / 2,
        transform: nil
    )
    private static let batteryBoltPath: CGPath = {
        let path = CGMutablePath()
        path.addLines(between: [
            CGPoint(x: 11.9, y: 1.7), CGPoint(x: 7.7, y: 6.7), CGPoint(x: 10.4, y: 6.7),
            CGPoint(x: 9.6, y: 10.3), CGPoint(x: 13.8, y: 5.3), CGPoint(x: 11.1, y: 5.3),
        ])
        path.closeSubpath()
        return path
    }()
    private static let batteryPlugPath: CGPath = {
        let path = CGMutablePath()
        path.addRect(CGRect(x: 7, y: 3.7, width: 2, height: 1.1))
        path.addRect(CGRect(x: 7, y: 7.2, width: 2, height: 1.1))
        let body = CGRect(x: 8.8, y: 2.7, width: 4.4, height: 6.6)
        let radius: CGFloat = 2
        path.move(to: CGPoint(x: body.minX, y: body.minY))
        path.addLine(to: CGPoint(x: body.maxX - radius, y: body.minY))
        path.addArc(
            tangent1End: CGPoint(x: body.maxX, y: body.minY),
            tangent2End: CGPoint(x: body.maxX, y: body.minY + radius),
            radius: radius
        )
        path.addLine(to: CGPoint(x: body.maxX, y: body.maxY - radius))
        path.addArc(
            tangent1End: CGPoint(x: body.maxX, y: body.maxY),
            tangent2End: CGPoint(x: body.maxX - radius, y: body.maxY),
            radius: radius
        )
        path.addLine(to: CGPoint(x: body.minX, y: body.maxY))
        path.closeSubpath()
        path.addRect(CGRect(x: 13, y: 5.4, width: 2.2, height: 1.2))
        return path
    }()

    private static let keepAwakeSymbol = NSImage(
        systemSymbolName: KeepAwake.systemImage,
        accessibilityDescription: nil
    )?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .regular))

    private static let pauseSymbol = NSImage(
        systemSymbolName: "pause.fill",
        accessibilityDescription: nil
    )?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9.5, weight: .medium))

    private static var symbolCache: [SymbolCacheKey: CGImage] = [:]

    private struct SymbolCacheKey: Hashable {
        let name: String
        let scale: CGFloat
    }

    private struct TextStyle {
        let attributes: [NSAttributedString.Key: Any]
        let ascent: CGFloat
        let descent: CGFloat
        let lineHeight: CGFloat

        init(font: NSFont, tracking: CGFloat?) {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.black,
            ]
            if let tracking {
                attributes[.tracking] = tracking
            }
            self.attributes = attributes
            self.ascent = CTFontGetAscent(font)
            self.descent = CTFontGetDescent(font)
            self.lineHeight = ceil(ascent + descent + CTFontGetLeading(font))
        }

        func makeLine(_ text: String, scale: CGFloat) -> MeasuredLine {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            let rawWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            let width = ceil(rawWidth * scale) / scale
            return MeasuredLine(line: line, width: width, style: self)
        }
    }

    private struct MeasuredLine {
        let line: CTLine
        let width: CGFloat
        let style: TextStyle
    }

    private enum BatteryGlyph {
        case bolt
        case plug

        init?(_ status: BatteryIndicator.Status) {
            switch status {
            case .charging: self = .bolt
            case .charged, .paused: self = .plug
            case .discharging: return nil
            }
        }

        var path: CGPath {
            switch self {
            case .bolt: MenuBarRenderer.batteryBoltPath
            case .plug: MenuBarRenderer.batteryPlugPath
            }
        }
    }

    private struct WidgetLayout {
        let stackedLabel: [MeasuredLine]?
        let stackedLabelWidth: CGFloat
        let body: BodyLayout
        let width: CGFloat
    }

    private enum BodyLayout {
        case graph([Double])
        case gauge(Double)
        case lines(LinesLayout)
        case readouts([ReadoutLayout])
        case battery(BatteryLayout)
        case keepAwake(CGSize)
    }

    private struct LinesLayout {
        let topGlyph: MeasuredLine?
        let bottomGlyph: MeasuredLine?
        let glyphWidth: CGFloat
        let top: MeasuredLine
        let bottom: MeasuredLine
        let valueWidth: CGFloat
        let width: CGFloat
    }

    private struct ReadoutLayout {
        let label: MeasuredLine
        let value: MeasuredLine
        let width: CGFloat
    }

    private enum BatteryTop {
        case rightAligned(MeasuredLine)
        case centered(MeasuredLine)
        case paused(CGSize)

        var width: CGFloat {
            switch self {
            case .rightAligned(let line), .centered(let line): line.width
            case .paused(let size): size.width
            }
        }
    }

    private struct BatteryLayout {
        let fraction: Double
        let glyph: BatteryGlyph?
        let top: BatteryTop
        let charge: MeasuredLine
        let textWidth: CGFloat
        let width: CGFloat
    }

    static func render(
        style: MenuBarStyle,
        widgets: [(module: MenuBarModule, content: MenuBarWidgetContent)],
        scale: CGFloat
    ) -> NSImage? {
        let effectiveScale = scale.isFinite && scale > 0 ? scale : 2
        let layouts = widgets.map { layoutWidget(style: style, module: $0.module, content: $0.content, scale: effectiveScale) }
        let contentWidth = layouts.reduce(CGFloat(0)) { $0 + $1.width }
            + CGFloat(max(0, layouts.count - 1)) * itemSpacing
        let size = CGSize(width: contentWidth + horizontalPadding * 2, height: widgetHeight)

        let pixelWidth = max(1, Int((size.width * effectiveScale).rounded(.up)))
        let pixelHeight = max(1, Int((size.height * effectiveScale).rounded(.up)))
        guard let context = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        ) else { return nil }

        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.setAllowsFontSmoothing(false)
        context.scaleBy(x: effectiveScale, y: effectiveScale)
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(foregroundColor)
        context.setStrokeColor(foregroundColor)

        var x = horizontalPadding
        for layout in layouts {
            drawWidget(layout, atX: x, in: context, scale: effectiveScale)
            x += layout.width + itemSpacing
        }

        guard let cgImage = context.makeImage() else { return nil }
        let image = NSImage(cgImage: cgImage, size: size)
        image.isTemplate = true
        return image
    }

    private static func layoutWidget(
        style: MenuBarStyle,
        module: MenuBarModule,
        content: MenuBarWidgetContent,
        scale: CGFloat
    ) -> WidgetLayout {
        let stackedLabel: [MeasuredLine]?
        let stackedLabelWidth: CGFloat
        if style == .graphical, module != .keepAwake {
            let lines = module.label.map { stackedLabelStyle.makeLine(String($0), scale: scale) }
            stackedLabel = lines
            stackedLabelWidth = lines.map(\.width).max() ?? 0
        } else {
            stackedLabel = nil
            stackedLabelWidth = 0
        }

        let body: BodyLayout
        let bodyWidth: CGFloat
        switch content {
        case .graph(let values):
            body = .graph(values)
            bodyWidth = barGraphSize.width
        case .gauge(let fraction):
            body = .gauge(fraction)
            bodyWidth = fillGaugeSize.width
        case .lines(let top, let bottom, let glyphs, let widthTemplate):
            let layout = layoutLines(top: top, bottom: bottom, glyphs: glyphs, widthTemplate: widthTemplate, scale: scale)
            body = .lines(layout)
            bodyWidth = layout.width
        case .readouts(let readouts):
            let layouts = readouts.map { layoutReadout($0, scale: scale) }
            body = .readouts(layouts)
            bodyWidth = layouts.reduce(CGFloat(0)) { $0 + $1.width }
                + CGFloat(max(0, layouts.count - 1)) * readoutSpacing
        case .battery(let indicator):
            let layout = layoutBattery(indicator, scale: scale)
            body = .battery(layout)
            bodyWidth = layout.width
        case .keepAwake:
            let symbolSize = keepAwakeSymbol?.size ?? CGSize(width: 18, height: 17)
            body = .keepAwake(symbolSize)
            bodyWidth = symbolSize.width
        }

        let totalWidth = stackedLabel != nil
            ? stackedLabelWidth + widgetElementSpacing + bodyWidth
            : bodyWidth
        return WidgetLayout(
            stackedLabel: stackedLabel,
            stackedLabelWidth: stackedLabelWidth,
            body: body,
            width: totalWidth
        )
    }

    private static func layoutLines(
        top: String,
        bottom: String,
        glyphs: LineGlyphs?,
        widthTemplate: String,
        scale: CGFloat
    ) -> LinesLayout {
        let topGlyph = glyphs.map { twoLineStyle.makeLine($0.top, scale: scale) }
        let bottomGlyph = glyphs.map { twoLineStyle.makeLine($0.bottom, scale: scale) }
        let glyphWidth = max(topGlyph?.width ?? 0, bottomGlyph?.width ?? 0)
        let topLine = twoLineStyle.makeLine(top, scale: scale)
        let bottomLine = twoLineStyle.makeLine(bottom, scale: scale)
        let templateLine = twoLineStyle.makeLine(widthTemplate, scale: scale)
        let valueWidth = max(templateLine.width, topLine.width, bottomLine.width)
        let totalWidth = glyphs != nil ? glyphWidth + glyphColumnSpacing + valueWidth : valueWidth
        return LinesLayout(
            topGlyph: topGlyph,
            bottomGlyph: bottomGlyph,
            glyphWidth: glyphWidth,
            top: topLine,
            bottom: bottomLine,
            valueWidth: valueWidth,
            width: totalWidth
        )
    }

    private static func layoutReadout(_ readout: Readout, scale: CGFloat) -> ReadoutLayout {
        let label = readoutLabelStyle.makeLine(readout.label, scale: scale)
        let value = readoutValueStyle.makeLine(readout.value, scale: scale)
        let template = readoutValueStyle.makeLine(readout.widthTemplate, scale: scale)
        let width = max(label.width, value.width, template.width)
        return ReadoutLayout(label: label, value: value, width: width)
    }

    private static func layoutBattery(_ indicator: BatteryIndicator, scale: CGFloat) -> BatteryLayout {
        let statusTemplate = twoLineStyle.makeLine(BatteryIndicator.widthTemplate.status, scale: scale)
        let chargeTemplate = twoLineStyle.makeLine(BatteryIndicator.widthTemplate.charge, scale: scale)
        let charge = twoLineStyle.makeLine(indicator.charge, scale: scale)
        let top: BatteryTop = switch indicator.status {
        case .charging(let time), .discharging(let time):
            .rightAligned(twoLineStyle.makeLine(time, scale: scale))
        case .charged:
            .centered(twoLineStyle.makeLine("Full", scale: scale))
        case .paused:
            .paused(pauseSymbol?.size ?? CGSize(width: 8, height: 10))
        }
        let textWidth = max(statusTemplate.width, chargeTemplate.width, top.width, charge.width)
        return BatteryLayout(
            fraction: indicator.fraction,
            glyph: BatteryGlyph(indicator.status),
            top: top,
            charge: charge,
            textWidth: textWidth,
            width: batterySize.width + widgetElementSpacing + textWidth
        )
    }

    private static func drawWidget(
        _ layout: WidgetLayout,
        atX originX: CGFloat,
        in context: CGContext,
        scale: CGFloat
    ) {
        var x = originX
        if let stackedLabel = layout.stackedLabel {
            drawStackedLabel(stackedLabel, width: layout.stackedLabelWidth, atX: x, in: context)
            x += layout.stackedLabelWidth + widgetElementSpacing
        }

        switch layout.body {
        case .graph(let values):
            drawBarGraph(values, atX: x, in: context)
        case .gauge(let fraction):
            drawFillGauge(fraction, atX: x, in: context)
        case .lines(let lines):
            drawLines(lines, atX: x, in: context)
        case .readouts(let readouts):
            var readoutX = x
            for readout in readouts {
                drawReadout(readout, atX: readoutX, in: context)
                readoutX += readout.width + readoutSpacing
            }
        case .battery(let battery):
            drawBattery(battery, atX: x, in: context, scale: scale)
        case .keepAwake(let symbolSize):
            drawKeepAwake(size: symbolSize, atX: x, in: context, scale: scale)
        }
    }

    private static func drawStackedLabel(
        _ lines: [MeasuredLine],
        width: CGFloat,
        atX originX: CGFloat,
        in context: CGContext
    ) {
        guard !lines.isEmpty else { return }
        let lineHeight = stackedLabelStyle.lineHeight
        let totalHeight = CGFloat(lines.count) * lineHeight + CGFloat(lines.count - 1) * tightLineSpacing
        var y = (widgetHeight - totalHeight) / 2
        for line in lines {
            let lineX = originX + (width - line.width) / 2
            drawLine(line, at: CGPoint(x: lineX, y: y), in: context)
            y += lineHeight + tightLineSpacing
        }
    }

    private static func drawBarGraph(_ values: [Double], atX originX: CGFloat, in context: CGContext) {
        let originY = (widgetHeight - barGraphSize.height) / 2
        context.saveGState()
        context.translateBy(x: originX, y: originY)
        context.setFillColor(foregroundColor)
        context.setStrokeColor(foregroundColor)
        context.setLineWidth(1)

        let recent = values.suffix(MenuBarWidgetContent.graphBarCount)
        let offset = MenuBarWidgetContent.graphBarCount - recent.count
        for (index, value) in recent.enumerated() {
            let clamped = value.isFinite ? min(max(value, 0), 1) : 0
            let height = max(CGFloat(clamped) * plotHeight, minimumBarHeight)
            let barX = barGraphPadding + CGFloat(offset + index) * (barWidth + barSpacing)
            let barY = barGraphPadding + plotHeight - height
            context.fill(CGRect(x: barX, y: barY, width: barWidth, height: height))
        }

        context.addPath(barGraphBorderPath)
        context.strokePath()
        context.restoreGState()
    }

    private static func drawFillGauge(_ fraction: Double, atX originX: CGFloat, in context: CGContext) {
        let originY = (widgetHeight - fillGaugeSize.height) / 2
        context.saveGState()
        context.translateBy(x: originX, y: originY)
        context.setFillColor(foregroundColor)
        context.setStrokeColor(foregroundColor)
        context.setLineWidth(1)

        context.addPath(fillGaugeBorderPath)
        context.strokePath()

        let clamped = fraction.isFinite ? min(max(fraction, 0), 1) : 0
        let fillHeight = (fillGaugeSize.height - fillGaugeInset * 2) * CGFloat(clamped)
        if fillHeight > 0 {
            let fillWidth = fillGaugeSize.width - fillGaugeInset * 2
            let fillRect = CGRect(
                x: fillGaugeInset,
                y: fillGaugeSize.height - fillGaugeInset - fillHeight,
                width: fillWidth,
                height: fillHeight
            )
            let radius = min(1, fillRect.width / 2, fillRect.height / 2)
            let fillPath = CGPath(roundedRect: fillRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.addPath(fillPath)
            context.fillPath()
        }

        context.restoreGState()
    }

    private static func drawLines(_ layout: LinesLayout, atX originX: CGFloat, in context: CGContext) {
        let lineHeight = twoLineStyle.lineHeight
        let totalHeight = lineHeight * 2 + tightLineSpacing
        let topY = (widgetHeight - totalHeight) / 2
        let bottomY = topY + lineHeight + tightLineSpacing

        var valueOriginX = originX
        if let topGlyph = layout.topGlyph, let bottomGlyph = layout.bottomGlyph {
            drawLine(topGlyph, at: CGPoint(x: originX + (layout.glyphWidth - topGlyph.width) / 2, y: topY), in: context)
            drawLine(bottomGlyph, at: CGPoint(x: originX + (layout.glyphWidth - bottomGlyph.width) / 2, y: bottomY), in: context)
            valueOriginX += layout.glyphWidth + glyphColumnSpacing
        }

        drawLine(layout.top, at: CGPoint(x: valueOriginX + layout.valueWidth - layout.top.width, y: topY), in: context)
        drawLine(layout.bottom, at: CGPoint(x: valueOriginX + layout.valueWidth - layout.bottom.width, y: bottomY), in: context)
    }

    private static func drawReadout(_ layout: ReadoutLayout, atX originX: CGFloat, in context: CGContext) {
        let totalHeight = readoutLabelStyle.lineHeight + tightLineSpacing + readoutValueStyle.lineHeight
        let topY = (widgetHeight - totalHeight) / 2
        let bottomY = topY + readoutLabelStyle.lineHeight + tightLineSpacing

        drawLine(layout.label, at: CGPoint(x: originX + (layout.width - layout.label.width) / 2, y: topY), in: context)
        drawLine(layout.value, at: CGPoint(x: originX + (layout.width - layout.value.width) / 2, y: bottomY), in: context)
    }

    private static func drawBattery(
        _ layout: BatteryLayout,
        atX originX: CGFloat,
        in context: CGContext,
        scale: CGFloat
    ) {
        drawBatteryIcon(fraction: layout.fraction, glyph: layout.glyph, atX: originX, in: context)

        let textX = originX + batterySize.width + widgetElementSpacing
        let lineHeight = twoLineStyle.lineHeight
        let totalHeight = lineHeight * 2 + tightLineSpacing
        let topY = (widgetHeight - totalHeight) / 2
        let bottomY = topY + lineHeight + tightLineSpacing

        switch layout.top {
        case .rightAligned(let line):
            drawLine(line, at: CGPoint(x: textX + layout.textWidth - line.width, y: topY), in: context)
        case .centered(let line):
            drawLine(line, at: CGPoint(x: textX + (layout.textWidth - line.width) / 2, y: topY), in: context)
        case .paused(let symbolSize):
            if let pauseSymbol, let cgImage = cachedSymbolImage(name: "pause.fill", image: pauseSymbol, scale: scale) {
                let rect = CGRect(
                    x: textX + (layout.textWidth - symbolSize.width) / 2,
                    y: topY + (lineHeight - symbolSize.height) / 2,
                    width: symbolSize.width,
                    height: symbolSize.height
                )
                drawImage(cgImage, in: rect, context: context)
            }
        }

        drawLine(layout.charge, at: CGPoint(x: textX + layout.textWidth - layout.charge.width, y: bottomY), in: context)
    }

    private static func drawBatteryIcon(
        fraction: Double,
        glyph: BatteryGlyph?,
        atX originX: CGFloat,
        in context: CGContext
    ) {
        let originY = (widgetHeight - batterySize.height) / 2
        context.saveGState()
        context.translateBy(x: originX, y: originY)

        context.setStrokeColor(outlineColor)
        context.setFillColor(outlineColor)
        context.setLineWidth(1)
        context.addPath(batteryShellPath)
        context.strokePath()
        context.addPath(batteryTerminalPath)
        context.fillPath()

        context.setFillColor(foregroundColor)
        context.setStrokeColor(foregroundColor)

        let level = fraction.isFinite ? min(max(fraction, 0), 1) : 0
        if level > 0 {
            context.beginTransparencyLayer(in: CGRect(origin: .zero, size: batterySize), auxiliaryInfo: nil)
            var fillRect = batteryFillBounds
            fillRect.size.width *= CGFloat(level)
            let radius = min(1.5, fillRect.width / 2, fillRect.height / 2)
            let fillPath = CGPath(roundedRect: fillRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.addPath(fillPath)
            context.fillPath()

            if let glyph {
                context.setBlendMode(.destinationOut)
                context.addPath(glyph.path)
                context.fillPath()
                context.setLineWidth(1.8)
                context.setLineJoin(.round)
                context.addPath(glyph.path)
                context.strokePath()
            }
            context.endTransparencyLayer()
        }

        if let glyph {
            context.addPath(glyph.path)
            context.fillPath()
        }

        context.restoreGState()
    }

    private static func drawKeepAwake(
        size: CGSize,
        atX originX: CGFloat,
        in context: CGContext,
        scale: CGFloat
    ) {
        guard let keepAwakeSymbol,
              let cgImage = cachedSymbolImage(name: KeepAwake.systemImage, image: keepAwakeSymbol, scale: scale)
        else { return }
        let rect = CGRect(
            x: originX,
            y: (widgetHeight - size.height) / 2,
            width: size.width,
            height: size.height
        )
        drawImage(cgImage, in: rect, context: context)
    }

    private static func drawLine(_ measured: MeasuredLine, at origin: CGPoint, in context: CGContext) {
        let baselineY = origin.y + measured.style.ascent
        context.saveGState()
        context.translateBy(x: origin.x, y: baselineY)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(measured.line, context)
        context.restoreGState()
    }

    private static func drawImage(_ cgImage: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(cgImage, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    private static func cachedSymbolImage(name: String, image: NSImage, scale: CGFloat) -> CGImage? {
        let key = SymbolCacheKey(name: name, scale: scale)
        if let cached = symbolCache[key] {
            return cached
        }
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(
            forProposedRect: &rect,
            context: nil,
            hints: [.ctm: AffineTransform(scale: scale)]
        ) else { return nil }
        symbolCache[key] = cgImage
        return cgImage
    }
}
