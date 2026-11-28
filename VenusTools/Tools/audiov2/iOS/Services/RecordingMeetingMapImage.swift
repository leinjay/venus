import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct RecordingMeetingMapImage {
    let image: CGImage
    let size: CGSize

    private struct Node {
        let id: MeetingMapTree.NodeID
        let bounds: CGRect
        let text: CTFramesetter
        let textHeight: CGFloat
        let color: CGColor
    }

    private static let ink = CGColor(red: 0.15, green: 0.21, blue: 0.18, alpha: 1)
    private static let accent = CGColor(red: 0.19, green: 0.34, blue: 0.27, alpha: 1)
    private static let branches = [accent,
                                   CGColor(red: 0.13, green: 0.39, blue: 0.51, alpha: 1),
                                   CGColor(red: 0.54, green: 0.29, blue: 0.17, alpha: 1),
                                   CGColor(red: 0.42, green: 0.33, blue: 0.53, alpha: 1)]

    static func render(title: String, tree: MeetingMapTree) throws -> Self {
        let width = RecordingDocumentLayout.contentWidth
        let leading: CGFloat = 16
        let trailing: CGFloat = 24
        let indentation = min(18, 250 / CGFloat(max(1, tree.steps.count)))
        let spacing: CGFloat = 8
        var nodes: [Node] = []
        var top = leading

        func addNode(_ title: String, id: MeetingMapTree.NodeID, depth: Int, color: CGColor) {
            let x = leading + CGFloat(depth) * indentation
            let nodeWidth = width - x - trailing
            let root = id == .root
            let fontSize: CGFloat = root ? 14 : 11.5
            let label = RecordingDocumentTypography.text(title, size: fontSize, emphasized: true,
                                                         color: root ? CGColor(gray: 1, alpha: 1) : ink)
            let text = CTFramesetterCreateWithAttributedString(label)
            let constraints = CGSize(width: nodeWidth - 32, height: .greatestFiniteMagnitude)
            let measured = CTFramesetterSuggestFrameSizeWithConstraints(text, CFRange(), nil, constraints, nil)
            let textHeight = max(fontSize, ceil(measured.height)) + 2
            let height = max(root ? 36 : 27, textHeight + (root ? 14 : 8))
            let bounds = CGRect(x: x, y: top, width: nodeWidth, height: height)
            nodes.append(Node(id: id, bounds: bounds, text: text, textHeight: textHeight, color: color))
            top += height + spacing
        }

        func addBranch(_ branch: MeetingMapTree.Branch, depth: Int, color: CGColor) {
            addNode(branch.step.title, id: .topic(branch.id), depth: depth, color: color)
            for child in branch.children { addBranch(child, depth: depth + 1, color: color) }
        }

        addNode(title, id: .root, depth: 0, color: accent)
        for (index, branch) in tree.branches.enumerated() {
            addBranch(branch, depth: 1, color: branches[index % branches.count])
        }

        let height = top - spacing + leading
        let scale: CGFloat = 3
        guard let context = CGContext(data: nil, width: Int(ceil(width * scale)), height: Int(ceil(height * scale)),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ModelFailure("无法创建思维导图图片。")
        }
        context.scaleBy(x: scale, y: scale)
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(canvas)
        context.setFillColor(CGColor(red: 0.96, green: 0.97, blue: 0.96, alpha: 1))
        context.addPath(CGPath(roundedRect: canvas, cornerWidth: 12, cornerHeight: 12, transform: nil))
        context.fillPath()

        let frames = Dictionary(uniqueKeysWithValues: nodes.map { node in
            let bounds = node.bounds
            return (node.id, CGRect(x: bounds.minX, y: height - bounds.maxY, width: bounds.width, height: bounds.height))
        })
        drawLinks(tree.links, frames: frames, indentation: indentation, gutter: width - 7, in: context)

        for node in nodes {
            guard let frame = frames[node.id] else { continue }
            let root = node.id == .root
            let path = CGPath(roundedRect: frame, cornerWidth: 8, cornerHeight: 8, transform: nil)
            context.setFillColor(root ? accent : CGColor(gray: 1, alpha: 1))
            context.addPath(path)
            context.fillPath()
            if !root {
                context.setStrokeColor(node.color.copy(alpha: 0.36) ?? node.color)
                context.setLineWidth(0.8)
                context.addPath(path)
                context.strokePath()
                context.setFillColor(node.color)
                context.fillEllipse(in: CGRect(x: frame.minX + 9, y: frame.midY - 2, width: 4, height: 4))
            }
            let box = CGRect(x: frame.minX + 20, y: frame.midY - node.textHeight / 2,
                             width: frame.width - 32, height: node.textHeight)
            let text = CTFramesetterCreateFrame(node.text, CFRange(), CGPath(rect: box, transform: nil), nil)
            context.textMatrix = .identity
            CTFrameDraw(text, context)
        }
        guard let image = context.makeImage() else { throw ModelFailure("无法生成思维导图图片。") }
        return Self(image: image, size: canvas.size)
    }

    private static func drawLinks(_ links: [MeetingMapTree.Link], frames: [MeetingMapTree.NodeID: CGRect],
                                  indentation: CGFloat, gutter: CGFloat, in context: CGContext) {
        context.setLineCap(.round)
        context.setLineWidth(1)
        context.setLineDash(phase: 0, lengths: [3, 3])
        context.setStrokeColor(accent.copy(alpha: 0.5) ?? accent)
        for link in links where link.secondary {
            guard let from = frames[link.from], let to = frames[link.to] else { continue }
            context.move(to: CGPoint(x: from.maxX, y: from.midY))
            context.addCurve(to: CGPoint(x: to.maxX, y: to.midY),
                             control1: CGPoint(x: gutter, y: from.midY), control2: CGPoint(x: gutter, y: to.midY))
        }
        context.strokePath()
        context.setLineDash(phase: 0, lengths: [])

        let children = Dictionary(grouping: links.filter { !$0.secondary }, by: \.from)
        for (parent, links) in children {
            guard let from = frames[parent] else { continue }
            let targets = links.compactMap { frames[$0.to] }
            guard let last = targets.map(\.midY).min() else { continue }
            let index = parent == .root ? 0 : (links.first?.branchIndex ?? 0)
            let color = branches[index % branches.count]
            let rail = from.minX + indentation / 2
            context.setStrokeColor(color.copy(alpha: 0.58) ?? color)
            context.move(to: CGPoint(x: rail, y: from.minY))
            context.addLine(to: CGPoint(x: rail, y: last))
            for target in targets {
                context.move(to: CGPoint(x: rail, y: target.midY))
                context.addLine(to: CGPoint(x: target.minX, y: target.midY))
            }
            context.strokePath()
        }
    }

    func fittedSize(maximumHeight: CGFloat) -> CGSize {
        let scale = min(1, maximumHeight / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    func pngData() throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw ModelFailure("无法编码思维导图图片。")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ModelFailure("无法保存思维导图图片。") }
        return data as Data
    }
}

enum RecordingDocumentTypography {
    static func text(_ value: String, size: CGFloat, emphasized: Bool = false, italic: Bool = false, color: CGColor,
                     attributes: [NSAttributedString.Key: Any] = [:]) -> NSAttributedString {
        let font = CTFontCreateUIFontForLanguage(emphasized ? .emphasizedSystem : .system, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        var style = attributes
        style[NSAttributedString.Key(kCTFontAttributeName as String)] = italic
            ? CTFontCreateCopyWithSymbolicTraits(font, size, nil, .traitItalic, .traitItalic) ?? font
            : font
        style[NSAttributedString.Key(kCTForegroundColorAttributeName as String)] = color
        return NSAttributedString(string: value, attributes: style)
    }
}
