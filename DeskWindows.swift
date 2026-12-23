import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor final class DeskWindowLinkView:NSView {
    weak var desk:Desk?
    override func viewDidMoveToWindow() {super.viewDidMoveToWindow();guard let desk,let window else {return};desk.ownerWindow=window;DeskWindows.shared.register(desk)}
}
@MainActor struct DeskWindowLink:NSViewRepresentable {
    let desk:Desk
    func makeNSView(context:Context)->DeskWindowLinkView {let v=DeskWindowLinkView();v.desk=desk;return v}
    func updateNSView(_ view:DeskWindowLinkView,context:Context) {view.desk=desk;if let window=view.window {desk.ownerWindow=window;DeskWindows.shared.register(desk)}}
}
@MainActor final class DetachedDeskController:NSWindowController,NSWindowDelegate {
    let desk:Desk
    init(tab:DeskTab,dual:Bool,active:Int,point:NSPoint?) {
        let d=Desk();desk=d;d.isDetachedWindow=true;d.tabs=[tab];d.tabIndex=0;d.dual=dual;d.active=active;d.connect(tab)
        let w=NSWindow(contentRect:NSRect(x:0,y:0,width:1120,height:740),styleMask:[.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView],backing:.buffered,defer:false)
        super.init(window:w);w.title="轻舟文件";w.titleVisibility = .hidden;w.titlebarAppearsTransparent=true;w.isReleasedWhenClosed=false;w.tabbingMode = .disallowed;w.minSize=NSSize(width:760,height:500);w.delegate=self;d.ownerWindow=w
        w.contentView=NSHostingView(rootView:ContentView(desk:d).ignoresSafeArea(.container,edges:.top).environment(\.hoverFeedbackColor,d.appearanceColor(.hover)).preferredColorScheme(d.darkTheme ? .dark:nil).environment(\.locale,Locale(identifier:effectiveLanguage(d.languageCode))))
        w.center();if let point {let screen=NSScreen.screens.first {$0.frame.contains(point)} ?? NSScreen.main;let visible=screen?.visibleFrame ?? w.frame;w.setFrameOrigin(NSPoint(x:min(max(visible.minX,point.x-200),max(visible.minX,visible.maxX-w.frame.width)),y:min(max(visible.minY,point.y-w.frame.height+25),max(visible.minY,visible.maxY-w.frame.height))))}
    }
    required init?(coder:NSCoder) {fatalError("init(coder:) unsupported")}
    func windowShouldClose(_ sender:NSWindow)->Bool {if desk.busy {NSSound.beep();return false};return true}
    func windowWillClose(_ notification:Notification) {desk.stopWindowMonitoring();DeskWindows.shared.closed(self)}
}
@MainActor final class DeskWindows:ObservableObject {
    static let shared=DeskWindows()
    @Published var activeDesk:Desk?
    private var controllers:[DetachedDeskController]=[]
    private weak var mainDesk:Desk?
    private var restoring=false,didRestore=false
    private var observer:NSObjectProtocol?
    init() {observer=NotificationCenter.default.addObserver(forName:NSWindow.didBecomeKeyNotification,object:nil,queue:.main) { [weak self] note in guard let window=note.object as? NSWindow else {return};Task { @MainActor in guard let self else {return};if self.mainDesk?.ownerWindow === window {self.activeDesk=self.mainDesk} else if let c=self.controllers.first(where:{$0.window === window}) {self.activeDesk=c.desk}}}}
    func register(_ desk:Desk) {if !desk.isDetachedWindow {mainDesk=desk};if desk.ownerWindow?.isKeyWindow == true,activeDesk !== desk {activeDesk=desk}}
    func detach(_ id:UUID,from source:Desk,at point:NSPoint) {
        guard !source.busy,let index=source.tabs.firstIndex(where:{$0.id==id}) else {return}
        if source.tabs.count==1 {if let w=source.ownerWindow {w.setFrameOrigin(NSPoint(x:point.x-200,y:point.y-w.frame.height+20));w.makeKeyAndOrderFront(nil)};return}
        restoring=true
        let tab=source.tabs[index],c=DetachedDeskController(tab:tab,dual:source.dual,active:source.active,point:point)
        controllers.append(c);source.closeTab(id);c.showWindow(nil);c.window?.makeKeyAndOrderFront(nil);activeDesk=c.desk
        restoring=false;source.saveSession();saveWindows()
    }
    func closed(_ controller:DetachedDeskController) {controllers.removeAll {$0 === controller};if activeDesk === controller.desk {activeDesk=mainDesk};saveWindows()}
    func saveWindows() {
        guard !restoring else {return}
        let values:[[String:Any]]=controllers.map {c in ["tabs":c.desk.tabs.map {[$0.left.path.path,$0.right.path.path]},"index":c.desk.tabIndex,"dual":c.desk.dual,"active":c.desk.active]}
        UserDefaults.standard.set(values,forKey:"detachedFileWindows")
    }
    func restoreWindows(from desk:Desk) {
        guard !didRestore else {return};didRestore=true;mainDesk=desk
        guard desk.restoreTabs,let saved=UserDefaults.standard.array(forKey:"detachedFileWindows") as? [[String:Any]] else {return}
        restoring=true
        for value in saved.prefix(12) {
            guard let paths=value["tabs"] as? [[String]],!paths.isEmpty else {continue}
            let tabs=paths.prefix(20).map {pair -> DeskTab in let tab=DeskTab();for (pane,path) in zip([tab.left,tab.right],pair) {let u=URL(fileURLWithPath:path);pane.navigate(FileManager.default.fileExists(atPath:path) ? u:URL(fileURLWithPath:"/"))};return tab}
            let c=DetachedDeskController(tab:tabs[0],dual:value["dual"] as? Bool ?? false,active:value["active"] as? Int ?? 0,point:nil)
            c.desk.tabs=tabs;tabs.forEach(c.desk.connect);c.desk.tabIndex=min(max(0,value["index"] as? Int ?? 0),tabs.count-1);controllers.append(c);c.showWindow(nil)
        }
        restoring=false
    }
}
extension Desk {
    func stopWindowMonitoring() {if let keyboardMonitor {NSEvent.removeMonitor(keyboardMonitor);self.keyboardMonitor=nil};trialTimer?.invalidate();trialTimer=nil}
}

@MainActor final class TabFileHoverController {
    static let shared=TabFileHoverController()
    private var timer:Timer?
    private weak var owner:Desk?
    private var target:UUID?
    func schedule(_ desk:Desk,_ id:UUID) {
        cancel();owner=desk;target=id
        timer=Timer.scheduledTimer(withTimeInterval:0.35,repeats:false) { [weak self,weak desk] _ in
            Task { @MainActor in guard let self,let desk,!desk.busy,self.owner === desk,self.target==id,let index=desk.tabs.firstIndex(where:{$0.id==id}) else {return};desk.tabIndex=index;desk.active=0;self.timer=nil }
        }
    }
    func cancel(_ desk:Desk?=nil,_ id:UUID?=nil) {
        if let desk,owner !== desk {return};if let id,target != id {return}
        timer?.invalidate();timer=nil;owner=nil;target=nil
    }
}
@MainActor struct TabFileHoverDrop:DropDelegate {
    let desk:Desk;let tabID:UUID
    func validateDrop(info:DropInfo)->Bool {!desk.busy && info.hasItemsConforming(to:[UTType.fileURL.identifier])}
    func dropEntered(info:DropInfo) {guard validateDrop(info:info) else {return};TabFileHoverController.shared.schedule(desk,tabID)}
    func dropExited(info:DropInfo) {TabFileHoverController.shared.cancel(desk,tabID)}
    func dropUpdated(info:DropInfo)->DropProposal? {guard !desk.busy else {return DropProposal(operation:.forbidden)};return DropProposal(operation:NSEvent.modifierFlags.contains(.command) ? .copy:.move)}
    func performDrop(info:DropInfo)->Bool {
        TabFileHoverController.shared.cancel(desk,tabID)
        guard !desk.busy,let index=desk.tabs.firstIndex(where:{$0.id==tabID}) else {return false}
        desk.tabIndex=index;desk.active=0
        return desk.receiveDroppedFiles(info.itemProviders(for:[UTType.fileURL.identifier]),to:desk.tabs[index].left.path,move:!NSEvent.modifierFlags.contains(.command))
    }
}

extension Desk {
    func tabDragOffset(_ id:UUID)->CGFloat {
        guard let draggingTabID,let tabDropTargetID,let a=tabs.firstIndex(where:{$0.id==draggingTabID}),let b=tabs.firstIndex(where:{$0.id==tabDropTargetID}),let i=tabs.firstIndex(where:{$0.id==id}),id != draggingTabID else {return 0}
        if b>a && i>a && i<=b {return -142}
        if b<a && i>=b && i<a {return 142}
        return 0
    }
}
@MainActor final class TabDragPreview {
    static let shared=TabDragPreview()
    var onCancel:(()->Void)?
    var isActive:Bool {panel != nil}
    func cancel() {let callback=onCancel;end();callback?()}
    private var panel:NSPanel?,hint:NSTextField?,grabOffset=NSPoint.zero
    func begin(view:NSView,desk:Desk,tabID:UUID,frame:NSRect,grab:NSPoint) {
        end(animated:false)
        let panel=NSPanel(contentRect:NSRect(x:frame.minX,y:frame.minY-20,width:frame.width,height:frame.height+20),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed=false;panel.isOpaque=false;panel.backgroundColor = .clear;panel.hasShadow=true;panel.ignoresMouseEvents=true;panel.level = .floating;panel.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary]
        let root=NSView(frame:NSRect(x:0,y:0,width:frame.width,height:frame.height+20));root.wantsLayer=true;root.layer?.cornerRadius=10;root.layer?.backgroundColor=NSColor.windowBackgroundColor.cgColor;root.layer?.borderColor=NSColor.controlAccentColor.withAlphaComponent(0.5).cgColor;root.layer?.borderWidth=1
        if let content=view.window?.contentView {
            let rect=view.convert(view.bounds,to:content)
            if let rep=content.bitmapImageRepForCachingDisplay(in:rect) {
                content.cacheDisplay(in:rect,to:rep);let image=NSImage(size:view.bounds.size);image.addRepresentation(rep)
                let imageView=NSImageView(frame:NSRect(x:0,y:20,width:frame.width,height:frame.height));imageView.image=image;imageView.imageScaling = .scaleProportionallyUpOrDown;root.addSubview(imageView)
            }
        }
        let label=NSTextField(labelWithString:"");label.frame=NSRect(x:6,y:3,width:frame.width-12,height:15);label.font = .systemFont(ofSize:10);label.textColor = .secondaryLabelColor;label.alignment = .center;root.addSubview(label);hint=label;panel.contentView=root
        grabOffset=NSPoint(x:grab.x-frame.minX,y:grab.y-frame.minY+20);self.panel=panel;panel.alphaValue=0.96;panel.orderFrontRegardless()
    }
    func update(_ point:NSPoint,outside:Bool) {panel?.setFrameOrigin(NSPoint(x:point.x-grabOffset.x,y:point.y-grabOffset.y+5));hint?.stringValue=L(outside ? "松开以新窗口打开":"拖动调整标签位置")}
    func end(animated:Bool=true) {
        onCancel=nil
        guard let old=panel else {return};panel=nil;hint=nil
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {NSAnimationContext.runAnimationGroup({context in context.duration=0.12;old.animator().alphaValue=0},completionHandler:{old.orderOut(nil)})} else {old.orderOut(nil)}
    }
}
