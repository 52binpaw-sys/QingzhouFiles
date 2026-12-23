import AppKit
import ImageIO
import CoreImage
import UniformTypeIdentifiers
@MainActor enum EditorImageDrop {
    static func urls(_ board:NSPasteboard)->[URL] {
        (board.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL] ?? []).filter {UTType(filenameExtension:$0.pathExtension)?.conforms(to:.image) == true}
    }
    static func operation(_ info:NSDraggingInfo)->NSDragOperation {urls(info.draggingPasteboard).isEmpty ? []:.copy}
    static func receive(_ info:NSDraggingInfo,in view:NSView)->Bool {
        let files=urls(info.draggingPasteboard)
        guard !files.isEmpty,let root=view.window?.contentView as? EditorDropView,let open=root.openImages else {return false}
        // Finish the native drag session before adding or switching document tabs.
        DispatchQueue.main.async {open(files)}
        return true
    }
}
@MainActor final class EditorCenteredImageClipView: NSClipView {
    override func draggingEntered(_ sender:NSDraggingInfo)->NSDragOperation {EditorImageDrop.operation(sender)}
    override func draggingUpdated(_ sender:NSDraggingInfo)->NSDragOperation {EditorImageDrop.operation(sender)}
    override func prepareForDragOperation(_ sender:NSDraggingInfo)->Bool {!EditorImageDrop.operation(sender).isEmpty}
    override func performDragOperation(_ sender:NSDraggingInfo)->Bool {EditorImageDrop.receive(sender,in:self)}

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var result = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView else { return result }
        let frame = document.frame
        result.origin.x = min(max(proposedBounds.minX,min(frame.minX,frame.maxX-result.width)),max(frame.minX,frame.maxX-result.width))
        result.origin.y = min(max(proposedBounds.minY,min(frame.minY,frame.maxY-result.height)),max(frame.minY,frame.maxY-result.height))
        return result
    }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        scroll(to: constrainBoundsRect(bounds).origin)
    }
}

@MainActor final class EditorImageZoomScrollView: NSScrollView {
    override func draggingEntered(_ sender:NSDraggingInfo)->NSDragOperation {EditorImageDrop.operation(sender)}
    override func draggingUpdated(_ sender:NSDraggingInfo)->NSDragOperation {EditorImageDrop.operation(sender)}
    override func prepareForDragOperation(_ sender:NSDraggingInfo)->Bool {!EditorImageDrop.operation(sender).isEmpty}
    override func performDragOperation(_ sender:NSDraggingInfo)->Bool {EditorImageDrop.receive(sender,in:self)}

    override func scrollWheel(with event: NSEvent) {
        guard !(superview?.subviews.contains(where:{$0 is ClassicCropOverlay}) ?? false) else {return}
        guard event.momentumPhase.isEmpty else {return}
        let delta=event.scrollingDeltaY
        // Symmetric relative steps: reversing direction never jumps to a
        // fixed magnification, and equal opposite steps cancel each other.
        let rawStep=event.hasPreciseScrollingDeltas ? delta*0.0015 : max(-3,min(3,delta))*0.015
        let step=max(-0.045,min(0.045,rawStep))
        let requested=magnification * exp(step)
        let next=max(minMagnification,min(maxMagnification,requested))
        let anchor = contentView.convert(event.locationInWindow, from: nil)
        zoom(to: next, around: anchor)
    }
    // Keep the image point under the mouse at the same viewport position.
    // On an axis where the image is smaller, the clip view centers it instead.
    func zoom(to scale: CGFloat, around anchor: NSPoint) {
        let before = contentView.bounds
        let fraction = NSPoint(x: (anchor.x - before.minX) / max(1, before.width), y: (anchor.y - before.minY) / max(1, before.height))
        magnification = max(minMagnification, min(maxMagnification, scale))
        let after = contentView.bounds
        let requested = NSRect(origin: NSPoint(x: anchor.x - fraction.x * after.width, y: anchor.y - fraction.y * after.height), size: after.size)
        contentView.scroll(to: contentView.constrainBoundsRect(requested).origin)
        reflectScrolledClipView(contentView)
        if let documentView { window?.invalidateCursorRects(for: documentView) }
    }
    func recenterSmallImage() {
        var requested=contentView.bounds
        if let doc=documentView {
            if doc.frame.width<requested.width {requested.origin.x=doc.frame.midX-requested.width/2}
            if doc.frame.height<requested.height {requested.origin.y=doc.frame.midY-requested.height/2}
        }
        contentView.scroll(to: contentView.constrainBoundsRect(requested).origin)
        reflectScrolledClipView(contentView)
        if let documentView { window?.invalidateCursorRects(for: documentView) }
    }
}

@MainActor final class ClassicCropOverlay:NSView {
    override func draggingEntered(_ sender:NSDraggingInfo)->NSDragOperation {EditorImageDrop.operation(sender)}
    override func draggingUpdated(_ sender:NSDraggingInfo)->NSDragOperation {EditorImageDrop.operation(sender)}
    override func prepareForDragOperation(_ sender:NSDraggingInfo)->Bool {!EditorImageDrop.operation(sender).isEmpty}
    override func performDragOperation(_ sender:NSDraggingInfo)->Bool {EditorImageDrop.receive(sender,in:self)}

    var lockedRatio:CGFloat?
    var selection=NSRect.zero
    var changed:()->Void={}
    var accept:()->Void={}
    var cancel:()->Void={}
    private var start=NSPoint.zero, original=NSRect.zero
    private var handle = -1
    private static func diagonalCursor(_ rising:Bool)->NSCursor {
        let image=NSImage(size:NSSize(width:24,height:24),flipped:false) { _ in
            let path=NSBezierPath()
            let points:[NSPoint] = rising ? [.init(x:5,y:5),.init(x:19,y:19),.init(x:12,y:19),.init(x:19,y:19),.init(x:19,y:12),.init(x:19,y:19),.init(x:5,y:5),.init(x:5,y:12),.init(x:5,y:5),.init(x:12,y:5)] : [.init(x:5,y:19),.init(x:19,y:5),.init(x:12,y:5),.init(x:19,y:5),.init(x:19,y:12),.init(x:19,y:5),.init(x:5,y:19),.init(x:5,y:12),.init(x:5,y:19),.init(x:12,y:19)]
            path.move(to:points[0]);for p in points.dropFirst() {path.line(to:p)}
            NSColor.white.setStroke();path.lineWidth=4;path.stroke();NSColor.black.setStroke();path.lineWidth=2;path.stroke();return true
        }
        return NSCursor(image:image,hotSpot:NSPoint(x:12,y:12))
    }
    private static let risingCursor=diagonalCursor(true),fallingCursor=diagonalCursor(false)
    override var acceptsFirstResponder:Bool {true}
    override func resetCursorRects() {
        addCursorRect(bounds,cursor:.crosshair)
        if selection.width>1 {addCursorRect(selection,cursor:.openHand)}
        let radius=8/max(0.05,enclosingScrollView?.magnification ?? 1)
        for (i,p) in handles.enumerated() {
            let cursor:NSCursor = [1,5].contains(i) ? .resizeUpDown : [3,7].contains(i) ? .resizeLeftRight : ([0,4].contains(i) ? Self.risingCursor:Self.fallingCursor)
            addCursorRect(NSRect(x:p.x-radius,y:p.y-radius,width:radius*2,height:radius*2),cursor:cursor)
        }
    }
    private var handles:[NSPoint] {[NSPoint(x:selection.minX,y:selection.minY),NSPoint(x:selection.midX,y:selection.minY),NSPoint(x:selection.maxX,y:selection.minY),NSPoint(x:selection.maxX,y:selection.midY),NSPoint(x:selection.maxX,y:selection.maxY),NSPoint(x:selection.midX,y:selection.maxY),NSPoint(x:selection.minX,y:selection.maxY),NSPoint(x:selection.minX,y:selection.midY)]}
    override func draw(_ dirtyRect:NSRect) {
        let cut=selection.intersection(bounds)
        NSColor.black.withAlphaComponent(0.45).setFill()
        if cut.isNull || cut.isEmpty {bounds.fill()} else {
            NSRect(x:bounds.minX,y:bounds.minY,width:bounds.width,height:max(0,cut.minY-bounds.minY)).fill()
            NSRect(x:bounds.minX,y:cut.maxY,width:bounds.width,height:max(0,bounds.maxY-cut.maxY)).fill()
            NSRect(x:bounds.minX,y:cut.minY,width:max(0,cut.minX-bounds.minX),height:cut.height).fill()
            NSRect(x:cut.maxX,y:cut.minY,width:max(0,bounds.maxX-cut.maxX),height:cut.height).fill()
        }
        guard selection.width>1,selection.height>1 else {return}
        let scale=max(0.05,enclosingScrollView?.magnification ?? 1)
        NSColor.white.setStroke();let border=NSBezierPath(rect:selection);border.lineWidth=1/scale;border.stroke()
        for point in handles {let box=NSRect(x:point.x-3/scale,y:point.y-3/scale,width:6/scale,height:6/scale);NSColor.white.setFill();NSBezierPath(rect:box).fill()}
    }
    override func mouseDown(with event:NSEvent) {
        window?.makeFirstResponder(self);start=convert(event.locationInWindow,from:nil);original=selection
        let radius=9/max(0.05,enclosingScrollView?.magnification ?? 1)
        handle=handles.firstIndex {hypot($0.x-start.x,$0.y-start.y)<radius} ?? (selection.contains(start) ? 8:-1)
        if event.clickCount==2,selection.contains(start) {accept();return}
        if handle == -1 {selection=NSRect(origin:start,size:.zero);needsDisplay=true}
    }
    override func mouseDragged(with event:NSEvent) {
        var point=convert(event.locationInWindow,from:nil)
        point.x=min(bounds.maxX,max(bounds.minX,point.x));point.y=min(bounds.maxY,max(bounds.minY,point.y))
        if handle == 8 {
            var r=original;r.origin.x=min(bounds.maxX-r.width,max(bounds.minX,r.minX+point.x-start.x));r.origin.y=min(bounds.maxY-r.height,max(bounds.minY,r.minY+point.y-start.y));selection=r
        } else if handle >= 0 {
            var x0=original.minX,x1=original.maxX,y0=original.minY,y1=original.maxY
            if [0,6,7].contains(handle) {x0=point.x};if [2,3,4].contains(handle) {x1=point.x}
            if [0,1,2].contains(handle) {y0=point.y};if [4,5,6].contains(handle) {y1=point.y}
            selection=NSRect(x:min(x0,x1),y:min(y0,y1),width:abs(x1-x0),height:abs(y1-y0))
        } else {
            if event.modifierFlags.contains(.command) {
                let side=min(abs(point.x-start.x),abs(point.y-start.y))
                point=NSPoint(x:start.x+(point.x>=start.x ? side:-side),y:start.y+(point.y>=start.y ? side:-side))
            }
            selection=NSRect(x:min(start.x,point.x),y:min(start.y,point.y),width:abs(point.x-start.x),height:abs(point.y-start.y))
        }
        // Enforce constraints for both newly drawn rectangles and all resize handles.
        let flags=event.modifierFlags.union(NSEvent.modifierFlags)
        let ratio:CGFloat? = !flags.intersection([.command,.control,.shift]).isEmpty ? 1:lockedRatio
        if let ratio,ratio>0,handle != 8 {
            let anchor:NSPoint
            if handle >= 0 {
                anchor=NSPoint(x:[0,6,7].contains(handle) ? original.maxX:original.minX,y:[0,1,2].contains(handle) ? original.maxY:original.minY)
            } else {anchor=start}
            var w=abs(point.x-anchor.x),h=abs(point.y-anchor.y)
            if [1,5].contains(handle) {w=h*ratio} else if [3,7].contains(handle) {h=w/ratio} else {w=max(w,h*ratio);h=w/ratio}
            let sx:CGFloat=point.x>=anchor.x ? 1:-1,sy:CGFloat=point.y>=anchor.y ? 1:-1
            let maxW=sx>0 ? bounds.maxX-anchor.x:anchor.x-bounds.minX
            let maxH=sy>0 ? bounds.maxY-anchor.y:anchor.y-bounds.minY
            let factor=min(1,min(maxW/max(0.001,w),maxH/max(0.001,h)));w*=factor;h*=factor
            selection=NSRect(x:sx>0 ? anchor.x:anchor.x-w,y:sy>0 ? anchor.y:anchor.y-h,width:w,height:h)
        }
        needsDisplay=true;window?.invalidateCursorRects(for:self);changed()
    }
    override func keyDown(with event:NSEvent) {if event.keyCode==53 {cancel()} else if event.keyCode==36 {accept()} else {super.keyDown(with:event)}}
}
@MainActor final class EditorPannablePreviewImageView: NSImageView {
    override func draggingEntered(_ sender:NSDraggingInfo)->NSDragOperation {EditorImageDrop.operation(sender)}
    override func draggingUpdated(_ sender:NSDraggingInfo)->NSDragOperation {EditorImageDrop.operation(sender)}
    override func prepareForDragOperation(_ sender:NSDraggingInfo)->Bool {!EditorImageDrop.operation(sender).isEmpty}
    override func performDragOperation(_ sender:NSDraggingInfo)->Bool {EditorImageDrop.receive(sender,in:self)}

    var editToolSymbol:String?
    private var previousPoint: NSPoint?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() {
        guard let scroll = enclosingScrollView else { return }
        let visible = scroll.contentView.bounds
        _ = visible
        if let symbol=editToolSymbol,let icon=NSImage(systemSymbolName:symbol,accessibilityDescription:nil) {
            let image=NSImage(size:NSSize(width:24,height:24),flipped:false) {_ in icon.draw(in:NSRect(x:2,y:2,width:20,height:20));return true}
            addCursorRect(visibleRect,cursor:NSCursor(image:image,hotSpot:NSPoint(x:12,y:12)))
        } else {addCursorRect(visibleRect, cursor: .openHand)}
    }
    override func mouseDown(with event: NSEvent) {
        previousPoint = event.locationInWindow
        NSCursor.closedHand.set()
    }
    override func mouseDragged(with event: NSEvent) {
        guard let previous = previousPoint, let scroll = enclosingScrollView else { return }
        let point = event.locationInWindow
        let scale = max(0.05, scroll.magnification)
        let bounds = scroll.contentView.bounds
        let requested = NSRect(origin: NSPoint(x: bounds.minX - (point.x - previous.x) / scale, y: bounds.minY - (point.y - previous.y) / scale), size: bounds.size)
        scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(requested).origin)
        scroll.reflectScrolledClipView(scroll.contentView)
        previousPoint = point
        NSCursor.closedHand.set()
    }
    override func mouseUp(with event: NSEvent) {
        previousPoint = nil
        NSCursor.arrow.set()
        window?.invalidateCursorRects(for: self)
    }
}

// All edits operate on an oriented, full-resolution in-memory image.
enum ImageEdits {
    static let context=CIContext(options:[.cacheIntermediates:false])
    static func filtered(_ image:CGImage,brightness:Double=0,contrast:Double=1,saturation:Double=1,warmth:Double=0,curve:[Double]=[0,0.25,0.5,0.75,1],channels:[[CGPoint]]?=nil,balance:[Double]=[0,0,0])->CGImage? {
        var output=CIImage(cgImage:image).applyingFilter("CIColorControls",parameters:[kCIInputBrightnessKey:brightness,kCIInputContrastKey:contrast,kCIInputSaturationKey:saturation])
        if balance.count==3,balance.contains(where:{$0 != 0}) {
            let luminance=balance[0]*0.2126+balance[1]*0.7152+balance[2]*0.0722
            output=output.applyingFilter("CIColorMatrix",parameters:["inputBiasVector":CIVector(x:balance[0]-luminance,y:balance[1]-luminance,z:balance[2]-luminance,w:0)])
        }
        if warmth != 0 {output=output.applyingFilter("CITemperatureAndTint",parameters:["inputNeutral":CIVector(x:6500,y:0),"inputTargetNeutral":CIVector(x:6500+warmth*2500,y:0)])}
        output=output.applyingFilter("CIToneCurve",parameters:Dictionary(uniqueKeysWithValues:curve.enumerated().map {("inputPoint\($0.offset)",CIVector(x:Double($0.offset)/4,y:$0.element))}))
        if let channels {output=ToneMapping.apply(output,channels)}
        return context.createCGImage(output,from:output.extent)
    }
    static func resized(_ image:CGImage,width:Int,height:Int)->CGImage? {
        guard width>0,height>0,width<=30000,height<=30000,width*height<=100_000_000,
              let c=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {return nil}
        c.interpolationQuality = .high;c.draw(image,in:CGRect(x:0,y:0,width:width,height:height));return c.makeImage()
    }
    static func rotated(_ image:CGImage,clockwise:Bool)->CGImage? {
        let i=CIImage(cgImage:image).oriented(clockwise ? .right:.left)
        return context.createCGImage(i,from:i.extent)
    }
    static func cropped(_ image:CGImage,rect:CGRect)->CGImage? {
        let r=CGRect(x:rect.minX.rounded(),y:rect.minY.rounded(),width:rect.width.rounded(),height:rect.height.rounded())
        guard r.width>0,r.height>0,r.width<=30000,r.height<=30000,r.width*r.height<=100_000_000,
              let c=CGContext(data:nil,width:Int(r.width),height:Int(r.height),bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {return nil}
        c.setFillColor(NSColor.white.cgColor);c.fill(CGRect(origin:.zero,size:r.size))
        c.draw(image,in:CGRect(x:-r.minX,y:r.height-CGFloat(image.height)+r.minY,width:CGFloat(image.width),height:CGFloat(image.height)));return c.makeImage()
    }
}
enum ToneMapping {
    static let identity=[CGPoint(x:0,y:0),CGPoint(x:1,y:1)]
    static func sample(_ points:[CGPoint],_ x:Double)->Double {
        guard points.count>1 else {return x}
        if x<=points[0].x {return points[0].y};if x>=points.last!.x {return points.last!.y}
        let i=(0..<points.count-1).first {x<=points[$0+1].x} ?? 0
        let p=points[i],q=points[i+1],dx=q.x-p.x,t=(x-p.x)/max(0.0001,dx)
        let m0=i==0 ? (q.y-p.y)/dx:(q.y-points[i-1].y)/(q.x-points[i-1].x)
        let m1=i+2>=points.count ? (q.y-p.y)/dx:(points[i+2].y-p.y)/(points[i+2].x-p.x)
        return max(0,min(1,(2*t*t*t-3*t*t+1)*p.y+(t*t*t-2*t*t+t)*dx*m0+(-2*t*t*t+3*t*t)*q.y+(t*t*t-t*t)*dx*m1))
    }
    static func apply(_ image:CIImage,_ channels:[[CGPoint]])->CIImage {
        let n=32;var cube=[Float]();cube.reserveCapacity(n*n*n*4)
        let tables=channels.map {points in (0..<n).map {sample(points,Double($0)/Double(n-1))}}
        for b in 0..<n {for g in 0..<n {for r in 0..<n {
            cube.append(Float(sample(channels[0],tables[1][r])));cube.append(Float(sample(channels[0],tables[2][g])));cube.append(Float(sample(channels[0],tables[3][b])));cube.append(1)
        }}}
        let data=cube.withUnsafeBytes {Data($0)}
        return image.applyingFilter("CIColorCube",parameters:["inputCubeDimension":n,"inputCubeData":data])
    }
}
@MainActor final class CurveControl:NSView {
    var channels=Array(repeating:ToneMapping.identity,count:4)
    var channel=0 {didSet {selected=nil;needsDisplay=true}}
    var selected:Int?
    var histogram=[Int](repeating:0,count:64)
    var changed:()->Void={}
    var selectedChanged:()->Void={}
    var isModified:Bool {channels.contains {$0 != ToneMapping.identity}}
    override var acceptsFirstResponder:Bool {true}
    private var points:[CGPoint] {get {channels[channel]} set {channels[channel]=newValue}}
    private var chart:NSRect {bounds.insetBy(dx:10,dy:10)}
    override func resetCursorRects() {addCursorRect(bounds,cursor:.crosshair)}
    func reset() {channels=Array(repeating:ToneMapping.identity,count:4);selected=nil;needsDisplay=true}
    func updateHistogram(_ image:CGImage) {
        guard let small=ImageEdits.resized(image,width:128,height:128),let data=small.dataProvider?.data else {return}
        let p=CFDataGetBytePtr(data)!;histogram=Array(repeating:0,count:64)
        for y in 0..<128 {for x in 0..<128 {let i=y*small.bytesPerRow+x*4;let v=(Int(p[i])+Int(p[i+1])+Int(p[i+2]))/3;histogram[min(63,v/4)]+=1}};needsDisplay=true
    }
    override func draw(_ dirtyRect:NSRect) {
        NSColor(calibratedWhite:0.18,alpha:1).setFill();bounds.fill();let r=chart
        let maxBin=max(1,histogram.max() ?? 1);NSColor(calibratedWhite:0.35,alpha:1).setFill()
        for (i,v) in histogram.enumerated() {NSRect(x:r.minX+Double(i)/64*r.width,y:r.minY,width:r.width/64+0.5,height:Double(v)/Double(maxBin)*r.height).fill()}
        NSColor.gray.setStroke();let grid=NSBezierPath();grid.lineWidth=0.5
        for i in 0...4 {let t=CGFloat(i)/4;grid.move(to:.init(x:r.minX+t*r.width,y:r.minY));grid.line(to:.init(x:r.minX+t*r.width,y:r.maxY));grid.move(to:.init(x:r.minX,y:r.minY+t*r.height));grid.line(to:.init(x:r.maxX,y:r.minY+t*r.height))};grid.stroke()
        let path=NSBezierPath();for i in 0...200 {let t=Double(i)/200,p=NSPoint(x:r.minX+t*r.width,y:r.minY+ToneMapping.sample(points,t)*r.height);if i==0 {path.move(to:p)} else {path.line(to:p)}}
        let color:[NSColor]=[.white,.systemRed,.systemGreen,.systemBlue];color[channel].setStroke();path.lineWidth=2;path.stroke()
        for (i,p) in points.enumerated() {let size:CGFloat=selected==i ? 10:7;color[channel].setFill();NSBezierPath(ovalIn:NSRect(x:r.minX+p.x*r.width-size/2,y:r.minY+p.y*r.height-size/2,width:size,height:size)).fill()}
    }
    override func mouseDown(with event:NSEvent) {
        window?.makeFirstResponder(self);let p=convert(event.locationInWindow,from:nil),r=chart
        if let i=points.indices.min(by:{hypot(points[$0].x*r.width+r.minX-p.x,points[$0].y*r.height+r.minY-p.y)<hypot(points[$1].x*r.width+r.minX-p.x,points[$1].y*r.height+r.minY-p.y)}),hypot(points[i].x*r.width+r.minX-p.x,points[i].y*r.height+r.minY-p.y)<12 {selected=i}
        else if points.count<16 {var list=points;let q=CGPoint(x:max(0.001,min(0.999,(p.x-r.minX)/r.width)),y:max(0,min(1,(p.y-r.minY)/r.height)));if let existing=list.firstIndex(where:{abs($0.x-q.x)<0.005}) {selected=existing} else {list.append(q);list.sort {$0.x<$1.x};points=list;selected=list.firstIndex(of:q)}}
        mouseDragged(with:event)
    }
    override func mouseDragged(with event:NSEvent) {
        guard let i=selected else {return};let p=convert(event.locationInWindow,from:nil),r=chart;var list=points
        if i>0 && i<list.count-1 {list[i].x=max(list[i-1].x+0.001,min(list[i+1].x-0.001,(p.x-r.minX)/r.width))}
        list[i].y=max(0,min(1,(p.y-r.minY)/r.height));points=list;needsDisplay=true;selectedChanged();changed()
    }
    func removeSelected() {guard let i=selected,i>0,i<points.count-1 else {return};var list=points;list.remove(at:i);points=list;selected=nil;needsDisplay=true;changed();selectedChanged()}
    override func keyDown(with event:NSEvent) {if [51,117].contains(event.keyCode) {removeSelected()} else {super.keyDown(with:event)}}
    func setSelected(input:Double,output:Double) {guard let i=selected else {return};var list=points;if i>0 && i<list.count-1 {list[i].x=max(list[i-1].x+0.001,min(list[i+1].x-0.001,input/255))};list[i].y=max(0,min(1,output/255));points=list;needsDisplay=true;changed()}
}
enum EditorFiles {
    static func encode(_ image:CGImage,jpeg:Bool)throws->Data {
        let data=NSMutableData();guard let writer=CGImageDestinationCreateWithData(data,(jpeg ? UTType.jpeg:UTType.png).identifier as CFString,1,nil) else {throw CocoaError(.fileWriteUnknown)}
        CGImageDestinationAddImage(writer,image,[kCGImageDestinationLossyCompressionQuality:0.95] as CFDictionary);guard CGImageDestinationFinalize(writer) else {throw CocoaError(.fileWriteUnknown)};return data as Data
    }
    static func copyName(_ source:URL,jpeg:Bool)->String {
        let stem=source.deletingPathExtension().lastPathComponent,ext=jpeg ? "jpg":"png";var n=1
        while FileManager.default.fileExists(atPath:source.deletingLastPathComponent().appendingPathComponent(stem+String(format:"%03d",n)+"."+ext).path) {n+=1}
        return stem+String(format:"%03d",n)+"."+ext
    }
    @discardableResult static func replace(_ url:URL,data:Data)throws->URL {
        var coordinationError:NSError?,writeError:Error?
        NSFileCoordinator().coordinate(writingItemAt:url,options:.forReplacing,error:&coordinationError) {target in
            do {try data.write(to:target,options:.atomic)} catch {writeError=error}
        }
        if let error=coordinationError {throw error};if let error=writeError {throw error};return url
    }
}
@MainActor final class ExportDetails:NSView {
    let format=NSPopUpButton(),info=NSTextField(labelWithString:"")
    let image:CGImage,source:URL
    weak var panel:NSSavePanel?
    var data=Data()
    init(image:CGImage,source:URL,panel:NSSavePanel,jpeg:Bool) {
        self.image=image;self.source=source;self.panel=panel;super.init(frame:NSRect(x:0,y:0,width:460,height:88))
        format.addItems(withTitles:["JPG","PNG"]);format.selectItem(at:jpeg ? 0:1);format.target=self;format.action=#selector(refresh)
        let row=NSStackView(views:[NSTextField(labelWithString:"图片格式"),format]);row.spacing=12
        let stack=NSStackView(views:[row,info]);stack.orientation = .vertical;stack.alignment = .leading;stack.spacing=10;stack.frame=NSRect(x:12,y:8,width:436,height:72);addSubview(stack);refresh()
    }
    required init?(coder:NSCoder) {fatalError()}
    @objc func refresh() {
        let jpg=format.indexOfSelectedItem==0
        do {data=try EditorFiles.encode(image,jpeg:jpg);info.stringValue="\(jpg ? "JPG":"PNG") · \(image.width) × \(image.height) px · \(ByteCountFormatter.string(fromByteCount:Int64(data.count),countStyle:.file))"}
        catch {data=Data();info.stringValue="图片编码失败，请取消保存"}
        panel?.allowedContentTypes=jpg ? [.jpeg]:[.png];panel?.nameFieldStringValue=EditorFiles.copyName(source,jpeg:jpg)
    }
}
@MainActor final class EditorDropView:NSView {
    var openImages:(([URL])->Void)?
    override init(frame:NSRect) {super.init(frame:frame);registerForDraggedTypes([.fileURL])}
    required init?(coder:NSCoder) {fatalError()}

    override func draggingEntered(_ sender:NSDraggingInfo)->NSDragOperation {EditorImageDrop.operation(sender)}
    override func draggingUpdated(_ sender:NSDraggingInfo)->NSDragOperation {EditorImageDrop.operation(sender)}
    override func prepareForDragOperation(_ sender:NSDraggingInfo)->Bool {!EditorImageDrop.operation(sender).isEmpty}
    override func performDragOperation(_ sender:NSDraggingInfo)->Bool {EditorImageDrop.receive(sender,in:self)}

}
@MainActor final class PictureEditor:NSObject,NSWindowDelegate,NSTextFieldDelegate {
    var onOpen:(([URL])->Void)?
    var onClose:((PictureEditor)->Void)?
    var sourceURL:URL? {current}
    private let cropMode=NSPopUpButton()
    private var cropTouched=false
    private var fixedCrop:Bool {cropMode.indexOfSelectedItem==1}
    private func rememberCrop() {
        guard let w=Double(widthField.stringValue),let h=Double(heightField.stringValue),w>0,h>0 else {return}
        UserDefaults.standard.set(["mode":cropMode.indexOfSelectedItem,"width":w,"height":h,"locked":lockedAspect != nil],forKey:"cropWorkflowPreset")
    }
    private func restoreCrop() {
        guard let p=UserDefaults.standard.dictionary(forKey:"cropWorkflowPreset"),let w=p["width"] as? Double,let h=p["height"] as? Double,w>0,h>0 else {widthField.stringValue="1";heightField.stringValue="1";lockedAspect=nil;return}
        cropMode.selectItem(at:p["mode"] as? Int ?? 0);widthField.stringValue=String(w);heightField.stringValue=String(h)
        lockedAspect=(p["locked"] as? Bool ?? true) || fixedCrop ? w/h:nil
    }
    @objc private func changeCropMode() {if fixedCrop,let image {widthField.stringValue=String(image.width);heightField.stringValue=String(image.height)};cropDimensions()}
    @objc private func clearCropPreset() {cropMode.selectItem(at:0);widthField.stringValue="1";heightField.stringValue="1";lockedAspect=nil;crop?.lockedRatio=nil;rememberCrop();updateLockIcon();cropInfo()}
    @objc private func openMore() {let panel=NSOpenPanel();panel.allowedContentTypes=[.image];panel.allowsMultipleSelection=true;panel.canChooseDirectories=false;if panel.runModal() == .OK {onOpen?(panel.urls)}}

    private(set) var window:NSWindow?
    private let scroll=EditorImageZoomScrollView(),picture=EditorPannablePreviewImageView()
    private let status=NSTextField(labelWithString:"")
    private let settings=NSStackView(),format=NSPopUpButton()
    private let widthField=NSTextField(string:""),heightField=NSTextField(string:"")
    private let ratioLock=NSButton()
    private var lockedAspect:Double?
    private let ratioMenu=NSPopUpButton()
    private var customRatios:[String] {get {UserDefaults.standard.stringArray(forKey:"savedCropRatios") ?? []} set {UserDefaults.standard.set(newValue,forKey:"savedCropRatios")}}
    private let proportional=NSButton(checkboxWithTitle:"保持宽高比例",target:nil,action:nil)
    private let curve=CurveControl()
    private let curveChannel=NSPopUpButton(),curvePreset=NSPopUpButton()
    private let curveInput=NSTextField(string:""),curveOutput=NSTextField(string:"")
    private var sliders:[NSSlider]=[],buttons:[NSButton]=[]
    private var crop:ClassicCropOverlay?,image:CGImage?,history:[CGImage]=[]
    private var current:URL?,tool=0,loading=0
    private var keyMonitor:Any?
    private var dirty=false,pendingWork:DispatchWorkItem?
    private let queue=DispatchQueue(label:"qingzhou.editor.render",qos:.userInitiated)
    private var renderGeneration=0
    private let names=["浏览","裁剪","旋转","图像尺寸","曲线","颜色","亮度"]
    func toggle(_ url:URL,siblings:[URL]) {
        if current == url, image != nil {window?.makeKeyAndOrderFront(nil);return}
        if !confirmDiscard() {return}
        if window == nil {setup()}
        current=url;window?.title=url.lastPathComponent+" — 轻舟图片编辑";window?.makeKeyAndOrderFront(nil)
        loading+=1;let token=loading;status.stringValue="正在加载原图…"
        queue.async { [weak self] in
            let source=CGImageSourceCreateWithURL(url as CFURL,nil)
            let props=source.flatMap {CGImageSourceCopyPropertiesAtIndex($0,0,nil) as? [CFString:Any]}
            let size=max(props?[kCGImagePropertyPixelWidth] as? Int ?? 1,props?[kCGImagePropertyPixelHeight] as? Int ?? 1)
            let cg=source.flatMap {CGImageSourceCreateThumbnailAtIndex($0,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:size] as CFDictionary)}
            DispatchQueue.main.async {guard let self,self.loading==token else {return};guard let cg else {self.status.stringValue="无法读取图片，请先下载云端文件";return};self.image=cg;self.history=[];self.dirty=false;self.tool=UserDefaults.standard.bool(forKey:"editorPreferCropTool") ? 1:0;self.show(cg,fit:true);self.rebuildSettings();if self.tool==1 {self.beginCrop()}}
        }
    }
    private func setup() {
        let w=NSWindow(contentRect:NSRect(x:0,y:0,width:1180,height:800),styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
        w.isReleasedWhenClosed=false;w.hidesOnDeactivate=false;w.minSize=NSSize(width:1180,height:620);w.delegate=self;w.tabbingIdentifier="QingzhouEditorDocuments";w.tabbingMode = .preferred;w.center();window=w
        let root=EditorDropView();root.openImages={ [weak self] urls in self?.onOpen?(urls) };w.contentView=root
        scroll.contentView=EditorCenteredImageClipView();scroll.documentView=picture;for dropView in [scroll,scroll.contentView,picture] as [NSView] {dropView.registerForDraggedTypes([.fileURL])};picture.imageScaling = .scaleProportionallyUpOrDown
        scroll.hasVerticalScroller=true;scroll.hasHorizontalScroller=true;scroll.allowsMagnification=true;scroll.minMagnification=0.02;scroll.maxMagnification=8;scroll.backgroundColor=NSColor(calibratedWhite:0.55,alpha:1)
        let tools=NSStackView();tools.spacing=6;tools.addArrangedSubview(NSButton(title:"打开图片…",target:self,action:#selector(openMore)))
        let symbols=["hand.draw","crop","rotate.right","arrow.up.left.and.arrow.down.right","point.topleft.down.curvedto.point.bottomright.up","slider.horizontal.3","sun.max"]
        for i in names.indices {let b=NSButton(image:NSImage(systemSymbolName:symbols[i],accessibilityDescription:names[i]) ?? NSImage(),target:self,action:#selector(selectTool(_:)));b.tag=i;b.toolTip=names[i];b.setButtonType(.toggle);buttons.append(b);tools.addArrangedSubview(b)}
        let undo=NSButton(image:NSImage(systemSymbolName:"arrow.uturn.backward",accessibilityDescription:"撤销")!,target:self,action:#selector(undoEdit));undo.toolTip="撤销上次应用的编辑";tools.addArrangedSubview(undo)
        let confirm=NSButton(image:NSImage(systemSymbolName:"checkmark",accessibilityDescription:"确认当前操作")!,target:self,action:#selector(confirmTool));confirm.toolTip="确认当前操作（Enter）";tools.addArrangedSubview(confirm)
        let cancel=NSButton(image:NSImage(systemSymbolName:"xmark",accessibilityDescription:"取消当前操作")!,target:self,action:#selector(cancelTool));cancel.toolTip="取消当前操作（Esc）";tools.addArrangedSubview(cancel)
        tools.addArrangedSubview(NSButton(title:"批量出图…",target:EditorWorkspace.shared,action:#selector(EditorWorkspace.batchExport)))
        let spacer=NSView();spacer.setContentHuggingPriority(.defaultLow,for:.horizontal);tools.addArrangedSubview(spacer)
        format.addItems(withTitles:["JPG","PNG"]);tools.addArrangedSubview(format)
        tools.addArrangedSubview(NSButton(title:"另存副本…",target:self,action:#selector(saveCopy)))
        tools.addArrangedSubview(NSButton(title:"覆盖原图…",target:self,action:#selector(overwrite)))
        let sidebar=NSView();sidebar.wantsLayer=true;sidebar.layer?.backgroundColor=NSColor.windowBackgroundColor.cgColor
        settings.orientation = .vertical;settings.alignment = .leading;settings.spacing=16
        for v in [tools,sidebar,scroll,status] {v.translatesAutoresizingMaskIntoConstraints=false;root.addSubview(v)}
        settings.translatesAutoresizingMaskIntoConstraints=false;sidebar.addSubview(settings);status.alignment = .center;status.font = .systemFont(ofSize:12)
        NSLayoutConstraint.activate([
            tools.topAnchor.constraint(equalTo:root.topAnchor,constant:10),tools.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:12),tools.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-12),tools.heightAnchor.constraint(equalToConstant:36),
            sidebar.topAnchor.constraint(equalTo:tools.bottomAnchor,constant:10),sidebar.leadingAnchor.constraint(equalTo:root.leadingAnchor),sidebar.widthAnchor.constraint(equalToConstant:240),sidebar.bottomAnchor.constraint(equalTo:status.topAnchor,constant:-8),
            settings.topAnchor.constraint(equalTo:sidebar.topAnchor,constant:22),settings.leadingAnchor.constraint(equalTo:sidebar.leadingAnchor,constant:18),settings.trailingAnchor.constraint(equalTo:sidebar.trailingAnchor,constant:-18),
            scroll.topAnchor.constraint(equalTo:sidebar.topAnchor),scroll.leadingAnchor.constraint(equalTo:sidebar.trailingAnchor),scroll.trailingAnchor.constraint(equalTo:root.trailingAnchor),scroll.bottomAnchor.constraint(equalTo:sidebar.bottomAnchor),
            status.leadingAnchor.constraint(equalTo:root.leadingAnchor),status.trailingAnchor.constraint(equalTo:root.trailingAnchor),status.bottomAnchor.constraint(equalTo:root.bottomAnchor,constant:-8),status.heightAnchor.constraint(equalToConstant:22)])
        widthField.delegate=self;heightField.delegate=self;proportional.state = .on
        curve.changed={ [weak self] in self?.schedulePreview() }
        curve.selectedChanged={ [weak self] in self?.curvePointInfo() }
        keyMonitor=NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard let self,NSApp.keyWindow === self.window else {return event}
            if event.modifierFlags.contains(.command),event.charactersIgnoringModifiers?.lowercased()=="o" {self.openMore();return nil}
            if self.window?.firstResponder is ShortcutCaptureButton {return event}
            if ShortcutStore.shared.matches("editor.save",event) {self.saveCopy();return nil}
            if ShortcutStore.shared.matches("editor.overwrite",event) {self.overwrite();return nil}
            if ShortcutStore.shared.matches("editor.batch",event) {EditorWorkspace.shared.batchExport();return nil}
            if self.window?.firstResponder is NSTextView {return event}
            if event.modifierFlags.contains(.command),event.charactersIgnoringModifiers?.lowercased()=="z" {self.undoEdit();return nil}
            if event.keyCode==53 {self.cancelTool();return nil}
            if event.keyCode==36 {self.confirmTool();return nil}
            if ShortcutStore.shared.matches("editor.crop",event) {self.selectTool(self.buttons[1]);return nil}
            if event.modifierFlags.intersection([.command,.control,.option]).isEmpty {
                let key=event.charactersIgnoringModifiers?.lowercased()
                if key=="h" {self.selectTool(self.buttons[0]);return nil}
            }
            return event
        }
    }
    private func label(_ text:String) {let v=NSTextField(wrappingLabelWithString:text);v.font = .systemFont(ofSize:12);v.textColor = .secondaryLabelColor;v.widthAnchor.constraint(equalToConstant:204).isActive=true;settings.addArrangedSubview(v)}
    private func button(_ text:String,_ action:Selector) {settings.addArrangedSubview(NSButton(title:text,target:self,action:action))}
    private func dimensions() {
        guard let image else {return};if tool != 1 {widthField.stringValue="\(image.width)";heightField.stringValue="\(image.height)"}
        let rows=NSStackView();rows.orientation = .vertical;rows.spacing=12
        for (title,field) in [("宽",widthField),("高",heightField)] {let row=NSStackView(views:[NSTextField(labelWithString:title),field,NSTextField(labelWithString:tool==1 && !fixedCrop ? "比例":"px")]);row.spacing=6;field.widthAnchor.constraint(equalToConstant:100).isActive=true;rows.addArrangedSubview(row)}
        ratioLock.target=self;ratioLock.action=#selector(toggleRatioLock);ratioLock.bezelStyle = .recessed;ratioLock.isBordered=false;updateLockIcon()
        let group=NSStackView(views:[rows,ratioLock]);group.spacing=4;settings.addArrangedSubview(group)
    }
    private func updateLockIcon() {
        let locked=tool==3 ? proportional.state == .on:lockedAspect != nil
        ratioLock.image=NSImage(systemSymbolName:locked ? "lock.fill":"lock.open",accessibilityDescription:locked ? "解除比例锁定":"锁定宽高比例");ratioLock.toolTip=locked ? "解除比例锁定":"锁定当前宽高比例"
    }
    @objc private func toggleRatioLock() {
        if tool==1 && fixedCrop {return}
        if tool==3 {proportional.state=proportional.state == .on ? .off:.on} else {
            if lockedAspect != nil {lockedAspect=nil;ratioMenu.selectItem(at:0)} else {let w=Double(widthField.stringValue) ?? 1,h=Double(heightField.stringValue) ?? 1;lockedAspect=w/max(1,h)}
            crop?.lockedRatio=lockedAspect.map {CGFloat($0)}
        };if tool==1 {rememberCrop()};updateLockIcon()
    }
    private func ratioOptions() {
        ratioMenu.removeAllItems();ratioMenu.addItems(withTitles:["自由比例","原图比例","1:1","3:4","4:3","2:3","3:2","4:5","5:4","9:16","16:9"]+customRatios)
        ratioMenu.target=self;ratioMenu.action=#selector(selectRatio);settings.addArrangedSubview(ratioMenu)
        button("保存当前比例",#selector(saveRatio));button("横竖互换",#selector(swapRatio))
    }
    @objc private func selectRatio() {
        let title=ratioMenu.titleOfSelectedItem ?? "自由比例"
        if title=="自由比例" {lockedAspect=nil} else if title=="原图比例",let image {lockedAspect=Double(image.width)/Double(image.height)} else {
            let pair=title.split(separator:":").compactMap {Double($0)};if pair.count==2,pair[1]>0 {lockedAspect=pair[0]/pair[1]}
        }
        if let aspect=lockedAspect {if fixedCrop {let w=Double(widthField.stringValue) ?? 1000;widthField.stringValue=String(w);heightField.stringValue=String(w/aspect)} else {widthField.stringValue=String(aspect);heightField.stringValue="1"}}
        crop?.lockedRatio=lockedAspect.map {CGFloat($0)};rememberCrop();updateLockIcon();fitCropRatio()
    }
    private func fitCropRatio() {
        guard let crop,let aspect=lockedAspect else {return};var r=crop.selection;let center=NSPoint(x:r.midX,y:r.midY)
        r.size.height=r.width/aspect
        let imageBounds=crop.convert(picture.bounds,from:picture)
        let factor=min(1,min(imageBounds.width/r.width,imageBounds.height/r.height));r.size.width*=factor;r.size.height*=factor
        r.origin=NSPoint(x:max(imageBounds.minX,min(imageBounds.maxX-r.width,center.x-r.width/2)),y:max(imageBounds.minY,min(imageBounds.maxY-r.height,center.y-r.height/2)))
        crop.selection=r;crop.needsDisplay=true;cropInfo();crop.window?.invalidateCursorRects(for:crop)
    }
    @objc private func saveRatio() {
        guard let w=Int(widthField.stringValue),let h=Int(heightField.stringValue),w>0,h>0 else {return}
        func gcd(_ a:Int,_ b:Int)->Int {b==0 ? a:gcd(b,a%b)}
        let d=gcd(w,h),name="\(w/d):\(h/d)";var list=customRatios;if !list.contains(name) {list.append(name);customRatios=list};ratioMenu.addItem(withTitle:name);ratioMenu.selectItem(withTitle:name);selectRatio()
    }
    @objc private func swapRatio() {let old=widthField.stringValue;widthField.stringValue=heightField.stringValue;heightField.stringValue=old;if let aspect=lockedAspect {lockedAspect=1/aspect;crop?.lockedRatio=lockedAspect.map {CGFloat($0)}};cropDimensions()}
    private func slider(_ title:String,_ min:Double,_ max:Double,_ value:Double) {
        settings.addArrangedSubview(NSTextField(labelWithString:title));let v=NSSlider(value:value,minValue:min,maxValue:max,target:self,action:#selector(sliderChanged));v.isContinuous=true;v.widthAnchor.constraint(equalToConstant:204).isActive=true;sliders.append(v);settings.addArrangedSubview(v)
    }
    private func rebuildSettings() {
        for v in settings.arrangedSubviews {settings.removeArrangedSubview(v);v.removeFromSuperview()}
        sliders=[];for (i,b) in buttons.enumerated() {b.state=i==tool ? .on:.off}
        let title=NSTextField(labelWithString:names[tool]);title.font = .systemFont(ofSize:16,weight:.semibold);settings.addArrangedSubview(title)
        switch tool {
        case 1:
            cropMode.removeAllItems();cropMode.addItems(withTitles:["比例","宽 × 高（像素）"]);cropMode.target=self;cropMode.action=#selector(changeCropMode);restoreCrop();settings.addArrangedSubview(cropMode)
            dimensions();ratioOptions();button("更新裁剪设置",#selector(cropDimensions));button("清除比例 / 尺寸",#selector(clearCropPreset));button("确认裁剪 ✓",#selector(applyCrop));button("重置取景框",#selector(beginCrop));label("先设置比例或输出像素，再拖动取景。Enter 确认，Esc 取消。比例只约束取景；像素模式裁剪后缩放至指定尺寸。设置自动沿用到下一张。")
        case 2: button("向左旋转 90°",#selector(rotateLeft));button("向右旋转 90°",#selector(rotateRight));label("旋转会立即应用，可使用顶部撤销。")
        case 3: dimensions();button("应用图像尺寸",#selector(resizeImage));label("以像素重新采样整张图片，不裁剪内容。")
        case 4:
            curve.reset();curve.channel=0;if let image {curve.updateHistogram(image)}
            curveChannel.removeAllItems();curveChannel.addItems(withTitles:["RGB 总通道","红色通道","绿色通道","蓝色通道"]);curveChannel.target=self;curveChannel.action=#selector(changeCurveChannel);settings.addArrangedSubview(curveChannel)
            curvePreset.removeAllItems();curvePreset.addItems(withTitles:["线性","提亮","压暗","柔和 S 对比","反相"]);curvePreset.target=self;curvePreset.action=#selector(presetCurve);settings.addArrangedSubview(curvePreset)
            curve.widthAnchor.constraint(equalToConstant:204).isActive=true;curve.heightAnchor.constraint(equalToConstant:170).isActive=true;settings.addArrangedSubview(curve)
            for (title,field) in [("输入",curveInput),("输出",curveOutput)] {field.widthAnchor.constraint(equalToConstant:75).isActive=true;field.target=self;field.action=#selector(setCurvePoint);settings.addArrangedSubview(NSStackView(views:[NSTextField(labelWithString:title),field]))}
            button("删除选中控制点",#selector(deleteCurvePoint));label("点击曲线增加点；左右、上下拖动调整。支持最多16点、RGB分通道；输入/输出范围0–255。")
            button("应用曲线",#selector(applyAdjustment));button("重置全部曲线",#selector(resetAdjustment))
        case 5: slider("饱和度",0,2,1);slider("色温 · 冷 ← → 暖",-1,1,0);slider("青色 ← → 红色",-0.25,0.25,0);slider("洋红 ← → 绿色",-0.25,0.25,0);slider("黄色 ← → 蓝色",-0.25,0.25,0);button("应用颜色",#selector(applyAdjustment));button("重置颜色",#selector(resetAdjustment))
        case 6: slider("亮度",-0.5,0.5,0);slider("对比度",0.5,1.5,1);button("应用亮度",#selector(applyAdjustment));button("重置亮度",#selector(resetAdjustment))
        default: label("从顶部选择编辑工具。\n\n滚轮缩放，拖动图片查看细节。\n\n原图在保存前保持不变。")
        }
        picture.editToolSymbol=[2:"rotate.right",3:"arrow.up.left.and.arrow.down.right",4:"point.topleft.down.curvedto.point.bottomright.up",5:"slider.horizontal.3",6:"sun.max"][tool]
        window?.invalidateCursorRects(for:picture)
    }
    @objc private func selectTool(_ sender:NSButton) {
        if sender.tag==tool {sender.state = .on;if tool==1 && crop==nil {beginCrop()};return}
        if hasPendingAdjustment || crop != nil {
            let a=NSAlert();a.messageText="应用当前操作后切换工具？";a.addButton(withTitle:"应用");a.addButton(withTitle:"放弃当前操作");a.addButton(withTitle:"继续调整")
            let answer=a.runModal();if answer == .alertThirdButtonReturn {return}
            if answer == .alertFirstButtonReturn {if crop != nil {applyCrop()} else {applyAdjustment()}}
        }
        cancelCrop();pendingWork?.cancel();renderGeneration+=1
        tool=sender.tag;UserDefaults.standard.set(tool==1,forKey:"editorPreferCropTool");if let image {show(image,fit:false)};rebuildSettings();if tool==1 {beginCrop()}
    }
    @objc private func confirmTool() {
        if crop != nil {applyCrop()} else if tool==3 {resizeImage()} else if [4,5,6].contains(tool) {applyAdjustment()}
    }
    @objc private func cancelTool() {
        pendingWork?.cancel();renderGeneration+=1;cancelCrop();tool=0;if let image {show(image,fit:false)};rebuildSettings()
    }
    private func show(_ cg:CGImage,fit:Bool) {
        let size=NSSize(width:cg.width,height:cg.height);picture.image=NSImage(cgImage:cg,size:size);picture.frame=NSRect(origin:.zero,size:size)
        if fit {scroll.superview?.layoutSubtreeIfNeeded();let v=scroll.contentSize;let scale=min(1,min(v.width*0.85/size.width,v.height*0.85/size.height));scroll.setMagnification(max(0.02,scale),centeredAt:NSPoint(x:size.width/2,y:size.height/2));scroll.recenterSmallImage()}
        status.stringValue="\(cg.width) × \(cg.height) px · \(dirty ? "未保存的编辑":"原图")"
    }
    private func commit(_ cg:CGImage,fit:Bool=false) {if let image {history.append(image);if history.count>5 {history.removeFirst()}};image=cg;dirty=true;window?.isDocumentEdited=true;cancelCrop();show(cg,fit:fit)}
    @objc private func undoEdit() {pendingWork?.cancel();renderGeneration+=1;guard let previous=history.popLast() else {NSSound.beep();return};image=previous;dirty=true;tool=0;cancelCrop();show(previous,fit:true);rebuildSettings()}
    @objc private func rotateLeft() {if let image,let result=ImageEdits.rotated(image,clockwise:false) {commit(result,fit:true)}}
    @objc private func rotateRight() {if let image,let result=ImageEdits.rotated(image,clockwise:true) {commit(result,fit:true)}}
    func controlTextDidChange(_ notification:Notification) {
        guard let image,let field=notification.object as? NSTextField else {return}
        if tool==1 {return}
        let ratio=tool==3 && proportional.state == .on ? Double(image.width)/Double(image.height):(tool==1 ? lockedAspect:nil)
        guard let ratio else {return}
        if field === widthField,let w=Double(widthField.stringValue) {heightField.stringValue=String(Int((w/ratio).rounded()))}
        if field === heightField,let h=Double(heightField.stringValue) {widthField.stringValue=String(Int((h*ratio).rounded()))}
    }
    @objc private func resizeImage() {
        guard let image,let w=Int(widthField.stringValue),let h=Int(heightField.stringValue),let result=ImageEdits.resized(image,width:w,height:h) else {invalidSize();return};commit(result,fit:true);rebuildSettings()
    }
    private func invalidSize() {let a=NSAlert();a.messageText="请输入有效像素尺寸";a.informativeText="宽高须为 1–30000，且总像素不超过 1 亿。";a.runModal()}
    @objc private func beginCrop() {
        guard image != nil,let root=scroll.superview else {return};cancelCrop()
        let overlay=ClassicCropOverlay(frame:scroll.frame);overlay.wantsLayer=true;overlay.translatesAutoresizingMaskIntoConstraints=false;root.addSubview(overlay,positioned:.above,relativeTo:scroll)
        NSLayoutConstraint.activate([overlay.leadingAnchor.constraint(equalTo:scroll.leadingAnchor),overlay.trailingAnchor.constraint(equalTo:scroll.trailingAnchor),overlay.topAnchor.constraint(equalTo:scroll.topAnchor),overlay.bottomAnchor.constraint(equalTo:scroll.bottomAnchor)]);root.layoutSubtreeIfNeeded()
        overlay.registerForDraggedTypes([.fileURL]);overlay.selection=overlay.convert(picture.bounds.insetBy(dx:picture.bounds.width*0.1,dy:picture.bounds.height*0.1),from:picture);crop=overlay;overlay.lockedRatio=lockedAspect.map {CGFloat($0)}
        overlay.changed={ [weak self] in self?.cropTouched=true;self?.cropInfo() };overlay.accept={ [weak self] in self?.applyCrop() };overlay.cancel={ [weak self] in self?.cancelTool() };window?.makeFirstResponder(overlay);if lockedAspect != nil {fitCropRatio()} else {cropInfo()};cropTouched=false
    }
    private func cancelCrop() {crop?.removeFromSuperview();crop=nil}
    private func cropRect()->CGRect? {guard let crop,let image else {return nil};let r=picture.convert(crop.selection,from:crop),v=picture.bounds;return CGRect(x:r.minX/v.width*CGFloat(image.width),y:(v.height-r.maxY)/v.height*CGFloat(image.height),width:r.width/v.width*CGFloat(image.width),height:r.height/v.height*CGFloat(image.height))}
    private func cropInfo() {guard let r=cropRect() else {return};let output=fixedCrop ? " → 输出 \(widthField.stringValue) × \(heightField.stringValue) px":"";status.stringValue="取景：\(max(1,Int(r.width.rounded()))) × \(max(1,Int(r.height.rounded()))) px"+output+" · Enter 确认 / Esc 取消"}
    @objc private func cropDimensions() {
        guard let w=Double(widthField.stringValue),let h=Double(heightField.stringValue),w.isFinite,h.isFinite,w>0,h>0,(!fixedCrop || (w<=30000 && h<=30000 && w*h<=100_000_000)) else {invalidSize();return}
        lockedAspect=w/h;crop?.lockedRatio=CGFloat(w/h);rememberCrop();updateLockIcon();fitCropRatio();cropTouched=true
    }
    func controlTextDidEndEditing(_ notification:Notification) {if tool==1 {cropDimensions()}}
    @objc private func applyCrop() {
        guard let image,let r=cropRect() else {return}
        if fixedCrop {guard let w=Double(widthField.stringValue),let h=Double(heightField.stringValue),w.isFinite,h.isFinite,w>=1,h>=1,w<=30000,h<=30000,w*h<=100_000_000 else {invalidSize();return}}
        guard let cut=ImageEdits.cropped(image,rect:r) else {invalidSize();return}
        let result:CGImage
        if fixedCrop {guard let resized=ImageEdits.resized(cut,width:Int(Double(widthField.stringValue)!),height:Int(Double(heightField.stringValue)!)) else {invalidSize();return};result=resized} else {result=cut}
        rememberCrop();commit(result,fit:true);cropTouched=false;tool=1;rebuildSettings()
    }
    private var colorBalance:[Double] {tool==5 && sliders.count>=5 ? Array(sliders[2...4]).map { $0.doubleValue }:[0,0,0]}
    private func parameters()->(Double,Double,Double,Double,[Double]) {
        (tool==6 ? sliders[0].doubleValue:0,tool==6 ? sliders[1].doubleValue:1,tool==5 ? sliders[0].doubleValue:1,tool==5 ? sliders[1].doubleValue:0,[0,0.25,0.5,0.75,1])
    }
    @objc private func changeCurveChannel() {curve.channel=curveChannel.indexOfSelectedItem;curvePointInfo()}
    private func curvePointInfo() {if let i=curve.selected {let p=curve.channels[curve.channel][i];curveInput.stringValue=String(Int((p.x*255).rounded()));curveOutput.stringValue=String(Int((p.y*255).rounded()))} else {curveInput.stringValue="";curveOutput.stringValue=""}}
    @objc private func setCurvePoint() {guard let x=Double(curveInput.stringValue),let y=Double(curveOutput.stringValue) else {return};curve.setSelected(input:x,output:y)}
    @objc private func deleteCurvePoint() {curve.removeSelected()}
    @objc private func presetCurve() {
        let presets:[[CGPoint]]=[ToneMapping.identity,[.init(x:0,y:0),.init(x:0.5,y:0.65),.init(x:1,y:1)],[.init(x:0,y:0),.init(x:0.5,y:0.35),.init(x:1,y:1)],[.init(x:0,y:0),.init(x:0.25,y:0.18),.init(x:0.75,y:0.82),.init(x:1,y:1)],[.init(x:0,y:1),.init(x:1,y:0)]]
        curve.channels[curve.channel]=presets[curvePreset.indexOfSelectedItem];curve.selected=nil;curve.needsDisplay=true;curvePointInfo();schedulePreview()
    }
    @objc private func sliderChanged() {schedulePreview()}
    private func schedulePreview() {
        pendingWork?.cancel();renderGeneration+=1;let token=renderGeneration
        guard let image else {return};let (b,c,s,t,points)=parameters();let channels=tool==4 ? curve.channels:nil;let balance=colorBalance
        let task=DispatchWorkItem { [weak self] in
            let scale=min(1,1600/Double(max(image.width,image.height)))
            let small=scale<1 ? ImageEdits.resized(image,width:max(1,Int(Double(image.width)*scale)),height:max(1,Int(Double(image.height)*scale))):image
            guard let small,let result=ImageEdits.filtered(small,brightness:b,contrast:c,saturation:s,warmth:t,curve:points,channels:channels,balance:balance) else {return}
            DispatchQueue.main.async {guard let self,self.renderGeneration==token else {return};self.picture.image=NSImage(cgImage:result,size:NSSize(width:image.width,height:image.height))}
        };pendingWork=task;queue.asyncAfter(deadline:.now()+0.06,execute:task)
    }
    @objc private func applyAdjustment() {
        guard [4,5,6].contains(tool),let image else {return};pendingWork?.cancel();renderGeneration+=1
        let (b,c,s,t,points)=parameters();guard b != 0 || c != 1 || s != 1 || t != 0 || (tool==4 && curve.isModified) || colorBalance.contains(where:{$0 != 0}) else {return}
        if let result=ImageEdits.filtered(image,brightness:b,contrast:c,saturation:s,warmth:t,curve:points,channels:tool==4 ? curve.channels:nil,balance:colorBalance) {commit(result);rebuildSettings()}
    }
    @objc private func resetAdjustment() {pendingWork?.cancel();renderGeneration+=1;if let image {show(image,fit:false)};rebuildSettings()}
    @objc private func saveCopy() {save(overwrite:false)}
    @objc private func overwrite() {save(overwrite:true)}
    @discardableResult private func save(overwrite:Bool)->Bool {
        if [4,5,6].contains(tool) {applyAdjustment()};if crop != nil {applyCrop();if crop != nil {return false}}
        guard let source=current,let image else {return false}
        var destination=source,jpg=format.indexOfSelectedItem==0,data:Data?
        if overwrite {
            guard ["jpg","jpeg","png"].contains(source.pathExtension.lowercased()) else {let a=NSAlert();a.messageText="此原图格式请使用另存副本。";a.runModal();return false}
            let a=NSAlert();a.messageText="覆盖原图？";a.informativeText="确认后将直接替换原文件，不保留原图备份。此操作无法从原图备份恢复。";a.addButton(withTitle:"取消");a.addButton(withTitle:"覆盖");a.buttons[0].keyEquivalent="\u{1b}";a.buttons[1].keyEquivalent="\r";a.window.defaultButtonCell=a.buttons[1].cell as? NSButtonCell;guard a.runModal() == .alertSecondButtonReturn else {return false};jpg=source.pathExtension.lowercased() != "png"
        } else {
            let panel=NSSavePanel();panel.title="另存图片副本";panel.nameFieldLabel="保存为：";panel.prompt="保存";panel.directoryURL=source.deletingLastPathComponent();panel.canCreateDirectories=true
            let details=ExportDetails(image:image,source:source,panel:panel,jpeg:jpg);panel.accessoryView=details
            guard panel.runModal() == .OK,let url=panel.url,!details.data.isEmpty else {return false};destination=url;jpg=details.format.indexOfSelectedItem==0;data=details.data
            guard canonicalFilePath(destination) != canonicalFilePath(source) else {let a=NSAlert();a.messageText="请使用覆盖原图按钮。";a.runModal();return false}
        }
        do {
            let encoded=try data ?? EditorFiles.encode(image,jpeg:jpg)
            if overwrite {try EditorFiles.replace(source,data:encoded)} else {try encoded.write(to:destination,options:.atomic)}
            dirty=false;window?.isDocumentEdited=false;status.stringValue="已保存：\(image.width) × \(image.height) px · \(jpg ? "JPG":"PNG") · \(ByteCountFormatter.string(fromByteCount:Int64(encoded.count),countStyle:.file)) · \(destination.lastPathComponent)";return true
        } catch {let a=NSAlert();a.messageText="图片未能保存";a.informativeText="\(error.localizedDescription)\n原图没有因保存失败而被移入废纸篓。请检查文件夹权限或使用另存副本。";a.runModal();return false}
    }
    private var hasPendingAdjustment:Bool {guard [4,5,6].contains(tool) else {return false};let (b,c,s,t,_)=parameters();return b != 0 || c != 1 || s != 1 || t != 0 || (tool==4 && curve.isModified) || colorBalance.contains(where:{$0 != 0})}
    func batchSnapshot()->CGImage? {if [4,5,6].contains(tool) {applyAdjustment()};if crop != nil {applyCrop();if crop != nil {return nil}};return image}
    var hasUnsavedChanges:Bool {dirty || hasPendingAdjustment || (crop != nil && cropTouched)}
    func saveBeforeClosing(overwrite:Bool=false)->Bool {save(overwrite:overwrite)}
    private func confirmDiscard()->Bool {
        guard hasUnsavedChanges else {return true}
        let a=NSAlert();a.messageText="“\(current?.lastPathComponent ?? "图片")”有未保存的修改";a.informativeText="请选择如何处理这张图片。保存成功后才会关闭；取消保存会保留编辑。"
        for title in ["放弃修改","继续编辑","另存为","覆盖原图"] {a.addButton(withTitle:title)}
        a.buttons[0].keyEquivalent="";a.buttons[1].keyEquivalent="\u{1b}";a.buttons[3].keyEquivalent="\r";a.window.defaultButtonCell=a.buttons[3].cell as? NSButtonCell
        switch a.runModal() {
        case .alertFirstButtonReturn:return true
        case .alertThirdButtonReturn:return saveBeforeClosing()
        case NSApplication.ModalResponse(rawValue:NSApplication.ModalResponse.alertFirstButtonReturn.rawValue+3):return saveBeforeClosing(overwrite:true)
        default:return false
        }
    }

    func windowDidBecomeKey(_ notification:Notification) {if tool==1 && crop != nil && !cropTouched {restoreCrop();crop?.lockedRatio=lockedAspect.map {CGFloat($0)};fitCropRatio();updateLockIcon()}}
    func windowShouldClose(_ sender:NSWindow)->Bool {confirmDiscard()}
    func windowWillClose(_ notification:Notification) {loading+=1;pendingWork?.cancel();renderGeneration+=1;if let keyMonitor {NSEvent.removeMonitor(keyMonitor);self.keyMonitor=nil};onClose?(self)}
}
@MainActor final class EditorWorkspace:NSObject {
    static let shared=EditorWorkspace()
    private var editors:[PictureEditor]=[]
    private var batchBusy=false
    private func migratePreferences() {
        guard !UserDefaults.standard.bool(forKey:"imageEditorPreferencesMigrated") else {return}
        let old=UserDefaults(suiteName:"com.binpaw.qingzhou.picture-editor")
        for key in ["savedCropRatios","cropWorkflowPreset","editorPreferCropTool"] {if UserDefaults.standard.object(forKey:key)==nil,let value=old?.object(forKey:key) {UserDefaults.standard.set(value,forKey:key)}}
        UserDefaults.standard.set(true,forKey:"imageEditorPreferencesMigrated")
    }
    var hasActiveWindow:Bool {editors.contains {$0.window === NSApp.keyWindow}}
    @objc private func openPanel() {let p=NSOpenPanel();p.allowedContentTypes=[.image];p.allowsMultipleSelection=true;p.canChooseDirectories=false;if p.runModal() == .OK {openURLs(p.urls)}}
    func openURLs(_ urls:[URL]) {
        migratePreferences()
        var previous=editors.first(where:{$0.window === NSApp.keyWindow})?.window ?? editors.last?.window
        for url in urls {
            guard UTType(filenameExtension:url.pathExtension)?.conforms(to:.image) == true else {continue}
            if let existing=editors.first(where:{ $0.sourceURL.map {canonicalFilePath($0)} == canonicalFilePath(url) }) {existing.window?.makeKeyAndOrderFront(nil);previous=existing.window;continue}
            let editor=PictureEditor();editor.onOpen={ [weak self] in self?.openURLs($0) };editor.onClose={ [weak self] closed in self?.editors.removeAll {$0 === closed} };editors.append(editor);editor.toggle(url,siblings:urls)
            if let parent=previous,let child=editor.window,parent !== child {parent.addTabbedWindow(child,ordered:.above);child.makeKeyAndOrderFront(nil)}
            previous=editor.window
        };NSApp.activate(ignoringOtherApps:true)
    }
    func allowQuit()->Bool {
        if batchBusy {let a=NSAlert();a.messageText="正在批量出图，请等待保存完成。";a.runModal();return false}
        let pending=editors.filter {$0.hasUnsavedChanges}
        guard !pending.isEmpty else {return true}
        if pending.count==1,let editor=pending.first,let w=editor.window {w.makeKeyAndOrderFront(nil);return editor.windowShouldClose(w)}
        let a=NSAlert();a.messageText="有 \(pending.count) 张图片尚未保存";a.informativeText=pending.compactMap {$0.sourceURL?.lastPathComponent}.joined(separator:"\n")+"\n\n选择另存为或覆盖原图时，将逐张处理，全部成功后退出。"
        for title in ["放弃修改","继续编辑","另存为","覆盖原图"] {a.addButton(withTitle:title)}
        a.buttons[0].keyEquivalent="";a.buttons[1].keyEquivalent="\u{1b}";a.buttons[3].keyEquivalent="\r";a.window.defaultButtonCell=a.buttons[3].cell as? NSButtonCell
        let answer=a.runModal()
        if answer == .alertFirstButtonReturn {return true}
        let overwrite=answer.rawValue == NSApplication.ModalResponse.alertFirstButtonReturn.rawValue+3
        guard answer == .alertThirdButtonReturn || overwrite else {return false}
        for editor in pending {editor.window?.makeKeyAndOrderFront(nil);if !editor.saveBeforeClosing(overwrite:overwrite) {return false}}
        return true
    }

}

extension EditorWorkspace {
 @objc func batchExport() {
  guard !batchBusy else {return}
  guard !editors.isEmpty else {let a=NSAlert();a.messageText="请先打开需要出图的图片";a.informativeText="可多选图片后右键“编辑图片”，逐张调整构图，再批量出图。";a.runModal();return}
  let a=NSAlert();a.messageText="按款批量出图";a.informativeText="勾选本款图片，按打开顺序编号。保留每张当前构图，不覆盖原图。统一尺寸时等比缩放、白色补边，不拉伸或自动裁切主体。"
  let style=NSTextField(string:UserDefaults.standard.string(forKey:"batchStyle") ?? "Style"),start=NSTextField(string:"1"),width=NSTextField(string:String(UserDefaults.standard.integer(forKey:"batchWidth")==0 ? 1440:UserDefaults.standard.integer(forKey:"batchWidth"))),height=NSTextField(string:String(UserDefaults.standard.integer(forKey:"batchHeight")==0 ? 1440:UserDefaults.standard.integer(forKey:"batchHeight")))
  let format=NSPopUpButton();format.addItems(withTitles:["JPG","PNG"]);format.selectItem(at:UserDefaults.standard.integer(forKey:"batchFormat"))
  let sizing=NSButton(checkboxWithTitle:"统一输出尺寸（像素）",target:nil,action:nil);sizing.state = .on
  let rows=NSStackView();rows.orientation = .vertical;rows.alignment = .leading;rows.spacing=10
  for (name,field) in [("款名 / 文件名前缀",style),("起始编号",start)] {let row=NSStackView(views:[NSTextField(labelWithString:name),field]);field.widthAnchor.constraint(equalToConstant:210).isActive=true;rows.addArrangedSubview(row)}
  rows.addArrangedSubview(NSStackView(views:[sizing,width,NSTextField(labelWithString:"×"),height,format]));width.widthAnchor.constraint(equalToConstant:70).isActive=true;height.widthAnchor.constraint(equalToConstant:70).isActive=true
  let choices=editors.map {e -> NSButton in let b=NSButton(checkboxWithTitle:e.sourceURL?.lastPathComponent ?? "图片",target:nil,action:nil);b.state = .on;return b}
  let list=NSStackView(views:choices);list.orientation = .vertical;list.alignment = .leading;list.spacing=6
  let scroll=NSScrollView(frame:NSRect(x:0,y:0,width:470,height:min(210,CGFloat(choices.count)*26)));scroll.hasVerticalScroller=true;scroll.documentView=list;list.frame=NSRect(x:0,y:0,width:450,height:CGFloat(choices.count)*26);rows.addArrangedSubview(scroll)
  rows.frame=NSRect(x:0,y:0,width:480,height:120+scroll.frame.height);a.accessoryView=rows;a.addButton(withTitle:"选择保存位置并出图…");a.addButton(withTitle:"取消")
  guard a.runModal() == .alertFirstButtonReturn else {return}
  let name=style.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
  guard !name.isEmpty,name.count<=80,!name.contains("/"),!name.contains(":"),!name.contains("\\"),!name.contains("\n"),let first=Int(start.stringValue),first>=0,first<=999999,let w=Int(width.stringValue),let h=Int(height.stringValue),w>0,h>0,w<=10000,h<=10000,w*h<=40_000_000 else {let e=NSAlert();e.messageText="请检查款名、编号与尺寸";e.informativeText="款名不能包含斜杠、冒号或换行。尺寸须为正整数，单边最多 10000 像素，总像素不超过 4000 万。";e.runModal();return}
  let selected=zip(editors,choices).filter {$0.1.state == .on}.map {$0.0}
  guard !selected.isEmpty else {return}
  let panel=NSOpenPanel();panel.title="选择出图文件夹（会新建本款子文件夹）";panel.canChooseFiles=false;panel.canChooseDirectories=true;panel.canCreateDirectories=true;panel.directoryURL=selected.first?.sourceURL?.deletingLastPathComponent()
  guard panel.runModal() == .OK,let parent=panel.url else {return}
  var pictures:[CGImage]=[]
  for editor in selected {guard let image=editor.batchSnapshot() else {let e=NSAlert();e.messageText="有图片未加载完成或裁剪尚未确认";e.informativeText=editor.sourceURL?.lastPathComponent ?? "请检查图片后重新出图。";e.runModal();return};pictures.append(image)}
  let jpeg=format.indexOfSelectedItem==0,uniform=sizing.state == .on
  UserDefaults.standard.set(name,forKey:"batchStyle");UserDefaults.standard.set(w,forKey:"batchWidth");UserDefaults.standard.set(h,forKey:"batchHeight");UserDefaults.standard.set(format.indexOfSelectedItem,forKey:"batchFormat")
  let df=DateFormatter();df.dateFormat="yyyyMMdd-HHmmss";let target=parent.appendingPathComponent(name+"-"+df.string(from:Date())+"-"+String(UUID().uuidString.prefix(4)),isDirectory:true)
  let staging=parent.appendingPathComponent(".qingzhou-batch-"+UUID().uuidString,isDirectory:true)
  let progress=NSPanel(contentRect:NSRect(x:0,y:0,width:420,height:110),styleMask:[.titled],backing:.buffered,defer:false);progress.title="正在批量出图";progress.isReleasedWhenClosed=false
  let label=NSTextField(labelWithString:"正在保存 \(pictures.count) 张图片，请稍候…");label.frame=NSRect(x:20,y:60,width:380,height:24);progress.contentView?.addSubview(label)
  let bar=NSProgressIndicator(frame:NSRect(x:20,y:25,width:380,height:18));bar.isIndeterminate=true;bar.startAnimation(nil);progress.contentView?.addSubview(bar);progress.center();progress.makeKeyAndOrderFront(nil);batchBusy=true
  Task { @MainActor in
   do {let images=pictures
    try await Task.detached(priority:.userInitiated) {
     try FileManager.default.createDirectory(at:staging,withIntermediateDirectories:false)
     do {for (index,image) in images.enumerated() {try autoreleasepool {
      var result=image
      if uniform {
       guard let context=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {throw CocoaError(.fileWriteUnknown)}
       context.setFillColor(CGColor(red:1,green:1,blue:1,alpha:1));context.fill(CGRect(x:0,y:0,width:w,height:h));context.interpolationQuality = .high
       let scale=min(CGFloat(w)/CGFloat(image.width),CGFloat(h)/CGFloat(image.height)),dw=CGFloat(image.width)*scale,dh=CGFloat(image.height)*scale
       context.draw(image,in:CGRect(x:(CGFloat(w)-dw)/2,y:(CGFloat(h)-dh)/2,width:dw,height:dh));guard let fitted=context.makeImage() else {throw CocoaError(.fileWriteUnknown)};result=fitted
      }
      let data=try EditorFiles.encode(result,jpeg:jpeg),filename=name+String(format:"_%03d",first+index)+(jpeg ? ".jpg":".png")
      try data.write(to:staging.appendingPathComponent(filename),options:.atomic)
     }};try FileManager.default.moveItem(at:staging,to:target)} catch {try? FileManager.default.removeItem(at:staging);throw error}
    }.value
    batchBusy=false;progress.close();NSWorkspace.shared.open(target)
    let done=NSAlert();done.messageText="已出图 \(pictures.count) 张";done.informativeText="保存到：\n"+target.path+"\n原图未覆盖。编辑标签仍保留，可继续调整。";done.runModal()
   } catch {batchBusy=false;progress.close();let errorAlert=NSAlert(error:error);errorAlert.messageText="批量出图未完成";errorAlert.runModal()}
  }
 }
}
