import ServiceManagement
import CryptoKit
import IOKit
import CommonCrypto
import SwiftUI
import AppKit
import QuickLookThumbnailing
import QuickLookUI
import ImageIO
import AVFoundation
import Darwin
import ApplicationServices
import UniformTypeIdentifiers

// Use the property-wrapper type with Command Line Tools lacking SwiftUIMacros.
private typealias ThumbnailState<Value> = SwiftUI.State<Value>

struct Entry: Identifiable {
    var id: URL { url }
    let url: URL
    let directory: Bool
    let package: Bool
    let bytes: Int64
    let modified: Date
    var labelNumber:Int=0
    var tags:[String]=[]
    var name: String { url.lastPathComponent }
}


func selectionSizeSummary(_ entries:[Entry])->String {
    guard !entries.isEmpty else {return ""}
    let files=entries.filter {!$0.directory}
    guard !files.isEmpty else {return L("文件夹大小未统计")}
    let total=files.reduce(Int64(0)) {sum,item in
        let (next,overflow)=sum.addingReportingOverflow(max(0,item.bytes))
        return overflow ? Int64.max : next
    }
    let size=ByteCountFormatter.string(fromByteCount:total,countStyle:.file)
    let description=files.count == 1 ? size : LF("合计 {0}",size)
    return entries.count == files.count ? description : description+" · "+L("文件夹大小未计入")
}


func normalizedOfficialURL(_ text:String)->URL? {
    let value=text.trimmingCharacters(in:.whitespacesAndNewlines)
    guard !value.isEmpty, !value.contains(where: {$0.isWhitespace}) else {return nil}
    let input=value.contains("://") ? value : "https://"+value
    guard let components=URLComponents(string:input), let scheme=components.scheme?.lowercased(),
          ["https","http"].contains(scheme), let host=components.host, !host.isEmpty,
          components.user==nil, components.password==nil else {return nil}
    return components.url
}
@MainActor private final class QuickToolTip {
    static let shared=QuickToolTip()
    private var panel:NSPanel?
    func hide() {panel?.orderOut(nil)}
    func show(_ text:String) {
        if panel == nil {
            let window=NSPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            window.level = .popUpMenu;window.isOpaque=false;window.backgroundColor = .clear
            window.hasShadow=true;window.ignoresMouseEvents=true;window.hidesOnDeactivate=true
            panel=window
        }
        let label=NSTextField(labelWithString:text)
        label.font = .systemFont(ofSize:11);label.textColor = .labelColor;label.sizeToFit()
        let size=NSSize(width:label.frame.width+16,height:26)
        let content=NSView(frame:NSRect(origin:.zero,size:size));content.wantsLayer=true
        content.layer?.backgroundColor=NSColor.controlBackgroundColor.cgColor;content.layer?.cornerRadius=5
        label.setFrameOrigin(NSPoint(x:8,y:6));content.addSubview(label)
        panel?.contentView=content
        let mouse=NSEvent.mouseLocation
        let screen=NSScreen.screens.first(where:{$0.frame.contains(mouse)})?.visibleFrame ?? NSRect(x:0,y:0,width:1440,height:900)
        let point=NSPoint(x:max(screen.minX+4,min(mouse.x+10,screen.maxX-size.width-4)),y:max(screen.minY+4,mouse.y-36))
        panel?.setFrame(NSRect(origin:point,size:size),display:true);panel?.orderFrontRegardless()
    }
}
private struct NavigationHover: ViewModifier {
    let title:String
    @ThumbnailState private var hovered=false
    @ThumbnailState private var showTip=false
    @ThumbnailState private var pending:Task<Void,Never>?
    func body(content:Content)->some View {
        content.padding(6)
            .background(hovered ? Color.primary.opacity(0.10):Color.clear,in:RoundedRectangle(cornerRadius:6))
            .contentShape(Rectangle())
            .zIndex(hovered ? 20:0)
            .onHover { inside in
                hovered=inside; pending?.cancel();showTip=false;QuickToolTip.shared.hide()
                if inside {
                    pending=Task { @MainActor in
                        try? await Task.sleep(nanoseconds:450_000_000)
                        if !Task.isCancelled {showTip=true;QuickToolTip.shared.show(title)}
                    }
                }
            }
            .onDisappear {pending?.cancel();QuickToolTip.shared.hide()}
            .accessibilityLabel(title)
    }
}
extension View {func navigationHover(_ title:String)->some View {modifier(NavigationHover(title:L(title)))}}
private struct HoverColorKey: EnvironmentKey { static let defaultValue = Color.primary.opacity(0.08) }
extension EnvironmentValues {
    var hoverFeedbackColor: Color {
        get {self[HoverColorKey.self]}
        set {self[HoverColorKey.self]=newValue}
    }
}
private struct HoverFeedback: ViewModifier {
    @ThumbnailState private var hovered=false
    @Environment(\.hoverFeedbackColor) private var color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content:Content)->some View {
        content.overlay(RoundedRectangle(cornerRadius:5).fill(hovered ? color : .clear).allowsHitTesting(false))
            .onHover {hovered=$0}.animation(reduceMotion ? nil : .easeOut(duration:0.1),value:hovered)
    }
}
extension View {func hoverFeedback()->some View {modifier(HoverFeedback())}}
enum AppearanceColor: String, CaseIterable {
    case activeTab, inactiveTab, tabText, sidebarBackground, sidebarSelected, sidebarText, hover
    var title: String {
        switch self {
        case .activeTab: return "当前标签背景"
        case .inactiveTab: return "其他标签背景"
        case .tabText: return "标签文字"
        case .sidebarBackground: return "侧栏背景"
        case .sidebarSelected: return "侧栏选中背景"
        case .sidebarText: return "侧栏文字"
        case .hover: return "鼠标悬停颜色"
        }
    }
    var fallback: NSColor {
        switch self {
        case .activeTab: return .textBackgroundColor
        case .inactiveTab: return .controlBackgroundColor
        case .tabText, .sidebarText: return .labelColor
        case .sidebarBackground: return .controlBackgroundColor
        case .sidebarSelected: return .selectedContentBackgroundColor.withAlphaComponent(0.18)
        case .hover: return .labelColor.withAlphaComponent(0.08)
        }
    }
}
func decodeAppearanceColor(_ hex: String) -> NSColor? {
    let value = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
    guard value.count == 8, let number = UInt32(value, radix:16) else { return nil }
    return NSColor(srgbRed:CGFloat((number >> 24) & 255)/255, green:CGFloat((number >> 16) & 255)/255, blue:CGFloat((number >> 8) & 255)/255, alpha:CGFloat(number & 255)/255)
}
func encodeAppearanceColor(_ color: NSColor) -> String? {
    guard let rgb=color.usingColorSpace(.sRGB) else { return nil }
    func channel(_ v: CGFloat)->Int { Int((min(1,max(0,v))*255).rounded()) }
    return String(format:"#%02X%02X%02X%02X", channel(rgb.redComponent), channel(rgb.greenComponent), channel(rgb.blueComponent), channel(rgb.alphaComponent))
}
let appearanceThemes = [("default","默认"),("ocean","海蓝"),("forest","森林绿"),("lavender","浅紫"),("amber","暖橙"),("night","深色"),("custom","自定义")]
let appearancePalettes: [String:[String]] = [
    "ocean":["#CFE8FFFF","#F1F7FFFF","#183654FF","#F4F8FDFF","#CFE8FFFF","#183654FF"],
    "forest":["#CDEBDDFF","#EFF8F2FF","#174631FF","#F0F7F3FF","#CDEBDDFF","#174631FF"],
    "lavender":["#E3D9FAFF","#F5F1FBFF","#443567FF","#F7F4FCFF","#E3D9FAFF","#443567FF"],
    "amber":["#FFE2BDFF","#FFF7ECFF","#704415FF","#FFFAF1FF","#FFE2BDFF","#704415FF"],
    "night":["#334155FF","#1E293BFF","#F1F5F9FF","#172033FF","#344763FF","#F1F5F9FF"]
]
let defaultToolbarOrder = ["新建文件夹", "新建文本", "剪切", "复制", "粘贴", "重命名", "撤销", "废纸篓", "预览", "属性", "计算器", "截图", "录屏", "设置", "官网"]
let toolbarDragType = "local.jiao.folderdesk.toolbar-item"
func normalizedToolbarOrder(_ saved: [String]) -> [String] {
    var result: [String] = []
    for key in saved + defaultToolbarOrder where defaultToolbarOrder.contains(key) && !result.contains(key) { result.append(key) }
    return result
}
let preferredContextOrder = ["打开", "打开方式", "在新标签打开", "在 Finder 显示", "移到废纸篓…", "编辑图片…", "共享…", "刷新", "剪切", "复制", "重命名", "压缩为 ZIP", "新建", "查看", "排序", "群晖云盘", "颜色标记", "复制路径", "设为文件夹封面", "清除手动封面", "素材完整性检查", "文件夹属性"]
private func configuredContextHidden(_ key:String)->[String] {
    let defaults=UserDefaults.standard
    if !defaults.bool(forKey:"contextMenuLayoutV2") {
        defaults.set(["快速预览","制作替身","标签…","设为桌面图片","复制到…","移动到…","属性"],forKey:"hiddenContextItems")
        defaults.set(["粘贴"],forKey:"hiddenBlankContextItems")
        defaults.set(true,forKey:"contextMenuLayoutV2")
    }
    return defaults.stringArray(forKey:key) ?? []
}
let contextMenuKeys = ["打开", "打开方式", "在新标签打开", "快速预览", "编辑图片…", "在 Finder 显示", "群晖云盘", "复制", "复制路径", "压缩为 ZIP", "制作替身", "共享…", "标签…", "颜色标记", "设为桌面图片", "设为文件夹封面", "清除手动封面", "素材完整性检查", "复制到…", "移动到…", "重命名", "属性", "移到废纸篓…"]
let blankContextMenuKeys = ["新建", "新建文件夹", "新建文本", "新建表格", "新建 Word 文档", "查看", "图标", "列表", "显示文件后缀名", "显示隐藏文件", "排序", "名称", "修改时间", "大小", "粘贴", "刷新", "复制路径", "文件夹属性"]
let supportedLanguages = [("system", "跟随系统"), ("zh-Hans", "简体中文"), ("en", "English"), ("es", "Español"), ("fr", "Français"), ("de", "Deutsch"), ("ja", "日本語")]
func effectiveLanguage(_ preference: String? = nil) -> String {
    var code = preference ?? UserDefaults.standard.string(forKey: "interfaceLanguage") ?? "system"
    if code == "system" { code = (UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String])?.first ?? Locale.preferredLanguages.first ?? "en" }
    if code.hasPrefix("zh") { return "zh-Hans" }
    return ["en", "es", "fr", "de", "ja"].first { code.hasPrefix($0) } ?? "en"
}
func L(_ key: String, language: String? = nil) -> String {
    let code = effectiveLanguage(language)
    func lookup(_ lang: String) -> String? {
        guard let root = Bundle.main.resourceURL, let bundle = Bundle(url: root.appendingPathComponent(lang + ".lproj")) else { return nil }
        return bundle.localizedString(forKey: key, value: nil, table: "Localizable")
    }
    let translated = lookup(code) ?? key
    if code == "zh-Hans" || translated != key { return translated }
    return lookup("en") ?? key
}
func LF(_ key: String, _ values: Any...) -> String {
    let template = L(key); let result = NSMutableString(string: template)
    let regex = try! NSRegularExpression(pattern: #"\{(\d+)\}"#)
    for match in regex.matches(in: template, range: NSRange(location: 0, length: result.length)).reversed() {
        let number = Int((template as NSString).substring(with: match.range(at: 1))) ?? -1
        if values.indices.contains(number) { result.replaceCharacters(in: match.range, with: String(describing: values[number])) }
    }
    return result as String
}

func chineseApplicationName(_ application: URL) -> String {
    let names = [
        "com.apple.Preview": "预览", "com.apple.QuickTimePlayerX": "QuickTime 播放器",
        "com.apple.ColorSyncUtility": "色彩同步实用工具", "com.apple.TextEdit": "文本编辑",
        "com.apple.ScriptEditor2": "脚本编辑器", "com.apple.Notes": "备忘录",
        "com.apple.Safari": "Safari 浏览器", "com.google.Chrome": "谷歌 Chrome",
        "com.google.Chrome.forTesting": "谷歌 Chrome（测试版）"
    ]
    if let id = Bundle(url: application)?.bundleIdentifier, let name = names[id] { return L(name) }
    let fallback = ["Preview": "预览", "QuickTime Player": "QuickTime 播放器", "ColorSync Utility": "色彩同步实用工具", "waxiang": "挖象浏览器", "com_kwai_gif": "快手", "LibreOfficeDev": "LibreOffice（开发版）"]
    let stem = application.deletingPathExtension().lastPathComponent
    return fallback[stem].map { L($0) } ?? FileManager.default.displayName(atPath: application.path).replacingOccurrences(of: ".app", with: "")
}

// Browser gesture tools commonly emit Cmd+[ / Cmd+] or modified arrow keys.
func folderNavigationAction(_ event: NSEvent) -> Int? {
    let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
    if event.type == .otherMouseUp {
        if event.buttonNumber == 3 { return -1 }
        if event.buttonNumber == 4 { return 1 }
        return nil
    }
    if event.type == .swipe { return event.deltaX == 0 ? nil : (event.deltaX > 0 ? -1 : 1) }
    guard event.type == .keyDown else { return nil }
    if modifiers == .command {
        if event.keyCode == 33 || event.keyCode == 123 || event.keyCode == 126 { return -1 }
        if event.keyCode == 30 || event.keyCode == 124 { return 1 }
    }
    if modifiers == .option {
        if event.keyCode == 123 { return -1 }
        if event.keyCode == 124 { return 1 }
    }
    return nil
}

func filenameSelectionRange(_ url: URL, directory: Bool, package: Bool) -> NSRange {
    let name = url.lastPathComponent
    let keepExtension = (!directory || package) && !url.pathExtension.isEmpty
    let editable = keepExtension ? url.deletingPathExtension().lastPathComponent : name
    return NSRange(location: 0, length: (editable as NSString).length)
}

final class FilenameTextField: NSTextField {
    var nameSelection: NSRange?
    private func selectNameIfNeeded() {
        guard let range = nameSelection, let editor = currentEditor() as? NSTextView,
              NSMaxRange(range) <= (editor.string as NSString).length else { return }
        editor.setSelectedRange(range)
    }
    override func selectText(_ sender: Any?) { super.selectText(sender); selectNameIfNeeded() }
    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result { selectNameIfNeeded() }
        return result
    }
}

func safeName(_ name: String) -> Bool {
    !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains(":") && !name.contains("\0")
}

// Resolve the nearest existing ancestor so not-yet-created destinations use the same canonical prefix.
func canonicalFilePath(_ url: URL) -> String {
    var existing = url.standardizedFileURL
    var suffix: [String] = []
    while !FileManager.default.fileExists(atPath: existing.path) && existing.path != "/" {
        suffix.insert(existing.lastPathComponent, at: 0)
        existing.deleteLastPathComponent()
    }
    guard let resolved = realpath(existing.path, nil) else { return url.standardizedFileURL.path }
    defer { free(resolved) }
    var result = URL(fileURLWithPath: String(cString: resolved))
    for component in suffix { result.appendPathComponent(component) }
    return result.path
}

// Progress/cancellation uses Apple's copyfile API, preserving metadata and symlinks.
final class FileOperationControl {
    private let lock = NSLock()
    private var cancelledValue = false
    private var copiedValue: Int64 = 0
    private var previousFile = ""
    private var previousBytes: Int64 = 0
    private var nameValue = ""
    func cancel() { lock.lock(); cancelledValue = true; lock.unlock() }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelledValue }
    func update(_ path: String, bytes: Int64) {
        lock.lock(); defer { lock.unlock() }
        if previousFile != path { previousFile = path; previousBytes = 0 }
        copiedValue += max(0, bytes - previousBytes); previousBytes = bytes
        nameValue = URL(fileURLWithPath:path).lastPathComponent
    }
    var snapshot: (Int64,String) { lock.lock(); defer { lock.unlock() }; return (copiedValue,nameValue) }
}
struct FileUndoStep {
    let source: URL
    let destination: URL? // nil means move the created item to Trash, never permanently erase it.
    let inode: UInt64?
    init(_ source: URL, to destination: URL? = nil) {
        self.source = source; self.destination = destination
        inode = (try? FileManager.default.attributesOfItem(atPath:source.path)[.systemFileNumber] as? NSNumber)?.uint64Value
    }
    func apply() throws {
        let fm=FileManager.default
        guard fm.fileExists(atPath:source.path) else { throw CocoaError(.fileNoSuchFile) }
        let current=(try? fm.attributesOfItem(atPath:source.path)[.systemFileNumber] as? NSNumber)?.uint64Value
        guard inode == nil || inode == current else { throw NSError(domain:"FolderDesk",code:2,userInfo:[NSLocalizedDescriptionKey:L("项目已被其它文件替换，无法安全撤销。")]) }
        if let destination {
            guard !fm.fileExists(atPath:destination.path) else { throw CocoaError(.fileWriteFileExists) }
            try fm.moveItem(at:source,to:destination)
        } else { _ = try moveToUserTrash(source) }
    }
}
final class FileOperationJournal {
    static let shared = FileOperationJournal()
    private let lock = NSLock()
    private var records: [FileUndoStep] = []
    private var controlValue: FileOperationControl?
    var control: FileOperationControl? { lock.lock(); defer {lock.unlock()};return controlValue }
    func begin(_ control:FileOperationControl, seed:[FileUndoStep]=[]) { lock.lock();records=seed;controlValue=control;lock.unlock() }
    func add(_ steps:[FileUndoStep]) { lock.lock();records.append(contentsOf:steps);lock.unlock() }
    func finish()->[FileUndoStep] { lock.lock();defer{lock.unlock()};controlValue=nil;let result=records;records=[];return result }
}
let copyProgressCallback: copyfile_callback_t = { what, stage, state, source, _, context in
    guard let context else { return COPYFILE_CONTINUE }
    let control=Unmanaged<FileOperationControl>.fromOpaque(context).takeUnretainedValue()
    if control.cancelled { return COPYFILE_QUIT }
    if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS, let state {
        var copied:off_t=0
        copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
        control.update(source.map {String(cString:$0)} ?? "", bytes:Int64(copied))
    }
    return COPYFILE_CONTINUE
}
func copyWithProgress(_ source:URL, to destination:URL) throws {
    let control=FileOperationJournal.shared.control ?? FileOperationControl()
    guard !control.cancelled else {throw CocoaError(.userCancelled)}
    guard let state=copyfile_state_alloc() else {throw CocoaError(.fileWriteUnknown)}
    defer {copyfile_state_free(state)}
    copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(copyProgressCallback,to:UnsafeRawPointer.self))
    copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(control).toOpaque())
    let flags=copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_EXCL | COPYFILE_NOFOLLOW)
    let result=withExtendedLifetime(control) { copyfile(source.path,destination.path,state,flags) }
    if result != 0 {
        let code=errno
        if control.cancelled || code==ECANCELED {throw CocoaError(.userCancelled)}
        throw NSError(domain:NSPOSIXErrorDomain,code:Int(code))
    }
    if control.cancelled {throw CocoaError(.userCancelled)}
}

// Keep File Provider items recoverable in the user's real Trash when volume trash is unavailable.
@discardableResult func moveToUserTrash(_ source: URL) throws -> URL {
    let fm = FileManager.default
    let trash = fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
    guard fm.fileExists(atPath: trash.path) else { throw NSError(domain: "FolderDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: "用户废纸篓不可访问，原文件未删除。请在 Finder 中处理。"] ) }
    var destination = trash.appendingPathComponent(source.lastPathComponent)
    if fm.fileExists(atPath: destination.path) {
        destination = trash.appendingPathComponent(source.deletingPathExtension().lastPathComponent + "-" + UUID().uuidString + (source.pathExtension.isEmpty ? "" : "." + source.pathExtension))
    }
    try fm.moveItem(at: source, to: destination)
    return destination
}

// Stage a replacement before touching the existing destination. Restore it on failure.
func performFileTransfer(source: URL, destination: URL, move: Bool, replace: Bool) throws {
    let fm=FileManager.default
    if !replace && fm.fileExists(atPath:destination.path) {throw CocoaError(.fileWriteFileExists)}
    let sourceVolume=(try? fm.attributesOfItem(atPath:source.path)[.systemNumber] as? NSNumber)
    let targetVolume=(try? fm.attributesOfItem(atPath:destination.deletingLastPathComponent().path)[.systemNumber] as? NSNumber)
    if move && !replace && sourceVolume != nil && sourceVolume == targetVolume {
        if FileOperationJournal.shared.control?.cancelled == true {throw CocoaError(.userCancelled)}
        do {
            try fm.moveItem(at:source,to:destination)
            FileOperationJournal.shared.add([FileUndoStep(destination,to:source)])
            return
        } catch let failure as NSError where failure.domain == NSPOSIXErrorDomain && failure.code == Int(EXDEV) { }
    }
    let parent=destination.deletingLastPathComponent()
    let staging=parent.appendingPathComponent(".轻舟临时-"+UUID().uuidString)
    var backup:URL?
    do {
        try copyWithProgress(source,to:staging)
        if replace && fm.fileExists(atPath:destination.path) {backup=try moveToUserTrash(destination)}
        try fm.moveItem(at:staging,to:destination)
    } catch {
        if fm.fileExists(atPath:staging.path) {try? fm.removeItem(at:staging)}
        if let backup, !fm.fileExists(atPath:destination.path) {try? fm.moveItem(at:backup,to:destination)}
        throw error
    }
    // Record rollback in forward order, undoing the newly installed destination first.
    var steps:[FileUndoStep]=[]
    if let backup {steps.append(FileUndoStep(backup,to:destination))}
    if move {
        do {try fm.removeItem(at:source)} catch {
            steps.append(FileUndoStep(destination));FileOperationJournal.shared.add(steps);throw error
        }
        steps.append(FileUndoStep(destination,to:source))
    } else {steps.append(FileUndoStep(destination))}
    FileOperationJournal.shared.add(steps)
}

@MainActor final class Pane: ObservableObject {
    @Published var path = FileManager.default.homeDirectoryForCurrentUser
    @Published var entries: [Entry] = []
    @Published var selections: Set<URL> = []
    var selectionAnchor: URL?
    var selected: URL? {
        get { visible.first(where: { selections.contains($0.url) })?.url }
        set { selections = newValue.map { [$0] } ?? [] }
    }
    var selectionURLs: [URL] { visible.filter { selections.contains($0.url) }.map(\.url) }
    var onNavigate: (() -> Void)?
    @Published var query = ""
    @Published var grid = UserDefaults.standard.object(forKey: "defaultGrid") as? Bool ?? true {didSet {saveDisplay()}}
    @Published var hidden = UserDefaults.standard.bool(forKey: "showHidden")
    @Published var sortDescending=false {didSet {saveDisplay()}}
    @Published var sort = 0 {didSet {saveDisplay()}}
    @Published var folderIconSize=UserDefaults.standard.object(forKey:"iconSize") as? Double ?? 80 {didSet {saveDisplay()}}
    @Published var folderGap=UserDefaults.standard.object(forKey:"fileItemGap") as? Double ?? 10 {didSet {saveDisplay()}}
    private var loadingDisplay=false
    private var hasLoadedDisplay=false
    private var displayKey:String {"folderDisplay."+path.standardizedFileURL.path}
    func saveDisplay() {
        guard !loadingDisplay && hasLoadedDisplay else {return}
        UserDefaults.standard.set(["grid":grid,"sort":sort,"descending":sortDescending,"icon":folderIconSize,"gap":folderGap],forKey:displayKey)
    }
    func restoreDisplay() {
        loadingDisplay=true
        let d=UserDefaults.standard.dictionary(forKey:displayKey) ?? [:]
        grid=d["grid"] as? Bool ?? (UserDefaults.standard.object(forKey:"defaultGrid") as? Bool ?? true)
        sort=d["sort"] as? Int ?? 0;sortDescending=d["descending"] as? Bool ?? false
        folderIconSize=d["icon"] as? Double ?? (UserDefaults.standard.object(forKey:"iconSize") as? Double ?? 80)
        folderGap=d["gap"] as? Double ?? (UserDefaults.standard.object(forKey:"fileItemGap") as? Double ?? 10)
        loadingDisplay=false;hasLoadedDisplay=true
    }
    @Published var notice=""
    private var noticeGeneration=0
    func notify(_ text:String) {
        notice=text;noticeGeneration += 1;let generation=noticeGeneration
        DispatchQueue.main.asyncAfter(deadline:.now()+4) {if self.noticeGeneration == generation {self.notice=""}}
    }
    @Published var status = ""
    private var history: [URL] = []
    private var position = -1
    private var returnChildren: [String: URL] = [:]
    private var generation = 0
    var backAvailable: Bool { position > 0 }
    var forwardAvailable: Bool { position + 1 < history.count }
    var visible: [Entry] {
        entries.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }.sorted {
            if $0.directory != $1.directory { return $0.directory }
            let result:Bool
            if sort == 1 && $0.modified != $1.modified {result=$0.modified < $1.modified}
            else if sort == 2 && $0.bytes != $1.bytes {result=$0.bytes < $1.bytes}
            else if sort == 3 && $0.url.pathExtension != $1.url.pathExtension {result=$0.url.pathExtension.localizedStandardCompare($1.url.pathExtension) == .orderedAscending}
            else {result=$0.name.localizedStandardCompare($1.name) == .orderedAscending}
            if $0.url == $1.url {return false}
            return sortDescending ? !result:result
        }
    }
    func navigate(_ url: URL, record: Bool = true) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { status = L("目录不存在或无法访问"); return }
        let destination = url.standardizedFileURL
        if canonicalFilePath(path.deletingLastPathComponent()) == canonicalFilePath(destination), canonicalFilePath(path) != canonicalFilePath(destination) {
            returnChildren[canonicalFilePath(destination)] = path
        }
        tagFilter=nil;saveDisplay(); path = destination; restoreDisplay(); query = ""; selected = nil; entries = []
        if record {
            history = Array(history.prefix(position + 1)); history.append(path); position = history.count - 1
        }
        refresh(); onNavigate?()
    }
    func moveSelection(_ step:Int, extend:Bool) {
        let items=visible
        guard !items.isEmpty else {return}
        let current=selectionCursor.flatMap { cursor in items.firstIndex {$0.url == cursor} }
            ?? selected.flatMap { url in items.firstIndex {$0.url == url} }
        let target=max(0,min(items.count-1,(current ?? (step>0 ? -1:items.count))+step))
        let url=items[target].url
        if extend {
            let anchor=selectionAnchor ?? selected ?? url
            let start=items.firstIndex {$0.url == anchor} ?? target
            selectionAnchor=anchor
            selections=Set(items[min(start,target)...max(start,target)].map(\.url))
        } else {selections=[url];selectionAnchor=url}
        selectionCursor=url
    }
    var gridColumns=1
    @Published var selectionCursor:URL?
    func back() { if backAvailable { position -= 1; navigate(history[position], record: false) } }
    func forward() { if forwardAvailable { position += 1; navigate(history[position], record: false) } }
    func goUp() {
        let parent = path.deletingLastPathComponent()
        guard canonicalFilePath(parent) != canonicalFilePath(path) else { return }
        navigate(parent)
    }
    func goDown() {
        if let item = visible.first(where: { selections.contains($0.url) && $0.directory && !$0.package }) {
            navigate(item.url); return
        }
        if let child = returnChildren[canonicalFilePath(path)] {
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: child.path, isDirectory: &directory), directory.boolValue else {
                returnChildren.removeValue(forKey: canonicalFilePath(path))
                status = L("刚才的子文件夹已不存在或无法访问"); return
            }
            navigate(child)
        } else if forwardAvailable { forward() }
    }
    @Published var tagFilter:Int?
    func showTagged(_ number:Int) {
        tagFilter=number;query="";selections=[];selectionCursor=nil
        loadTagged(number)
    }
    private func loadTagged(_ number:Int) {
        generation += 1;let request=generation
        status=L("正在查找标记文件…");entries=[]
        DispatchQueue.global(qos:.userInitiated).async {
            var results:[Entry]=[];var failure:String?
            do {
                let process=Process();let pipe=Pipe();let errors=Pipe()
                process.executableURL=URL(fileURLWithPath:"/usr/bin/mdfind")
                process.arguments=["-0",number == 0 ? "kMDItemFSLabel > 0 || kMDItemUserTags == '*'":"kMDItemFSLabel == \(number)"]
                process.standardOutput=pipe;process.standardError=errors
                try process.run()
                let data=pipe.fileHandleForReading.readDataToEndOfFile();process.waitUntilExit()
                guard process.terminationStatus == 0 else {throw CocoaError(.fileReadUnknown)}
                let keys:Set<URLResourceKey>=[.isDirectoryKey,.isPackageKey,.fileSizeKey,.contentModificationDateKey,.labelNumberKey,.tagNamesKey]
                results=data.split(separator:0).compactMap { raw in
                    guard let path=String(data:Data(raw),encoding:.utf8) else {return nil}
                    let u=URL(fileURLWithPath:path)
                    guard let v=try? u.resourceValues(forKeys:keys) else {return nil}
                    return Entry(url:u,directory:v.isDirectory == true,package:v.isPackage == true,bytes:Int64(v.fileSize ?? 0),modified:v.contentModificationDate ?? .distantPast,labelNumber:v.labelNumber ?? 0,tags:v.tagNames ?? [])
                }
            } catch {failure=error.localizedDescription}
            DispatchQueue.main.async {
                guard self.generation == request,self.tagFilter == number else {return}
                self.entries=results
                self.status=failure.map {L("标签查找失败：")+$0} ?? LF("标签结果：{0} 项（系统索引范围）",results.count)
                self.notify(L("正在查看标签结果；点击左侧文件夹可返回目录。未索引位置可能不显示。"))
            }
        }
    }
    func refresh() {
        if let tagFilter {loadTagged(tagFilter);return}
        generation += 1
        let request = generation, folder = path, showHidden = hidden
        status = L("正在读取…")
        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<[Entry], Error> = Result {
                let keys: Set<URLResourceKey> = [.isDirectoryKey,.isPackageKey,.fileSizeKey,.contentModificationDateKey,.labelNumberKey,.tagNamesKey]
                let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: showHidden ? [] : [.skipsHiddenFiles])
                return urls.map { url in
                    let v = try? url.resourceValues(forKeys: keys)
                    return Entry(url: url, directory: v?.isDirectory == true, package: v?.isPackage == true, bytes: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate ?? .distantPast,labelNumber:v?.labelNumber ?? 0,tags:v?.tagNames ?? [])
                }
            }
            DispatchQueue.main.async {
                guard request == self.generation else { return }
                switch result {
                case .success(let list):
                    self.entries = list
                    self.selections.formIntersection(Set(list.map(\.url)))
                    self.status = LF("{0} 个项目", list.count)
                case .failure(let error): self.entries = []; self.selected = nil; self.status = LF("无法读取：{0}", error.localizedDescription)
                }
            }
        }
    }
    func open(_ item: Entry) {
        if item.directory && !item.package { navigate(item.url) }
        else { NSWorkspace.shared.open(item.url) }
    }
}

@MainActor final class DeskTab: Identifiable {
    let id = UUID()
    let left = Pane(), right = Pane()
}
@MainActor final class FilePreview: NSObject, @preconcurrency QLPreviewPanelDataSource {
    static let shared = FilePreview()
    private var url: URL?
    func toggle(_ url: URL) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible && self.url == url { panel.orderOut(nil); return }
        self.url = url
        panel.dataSource = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { url == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { url as NSURL? }
}

@MainActor final class CenteredImageClipView: NSClipView {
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

@MainActor final class ImageZoomScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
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

@MainActor final class PannablePreviewImageView: NSImageView {
    private var previousPoint: NSPoint?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() {
        guard let scroll = enclosingScrollView else { return }
        let visible = scroll.contentView.bounds
        _ = visible
        addCursorRect(visibleRect, cursor: .openHand)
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

@MainActor final class PicturePreview: NSObject, NSWindowDelegate {
    func windowDidBecomeKey(_ notification:Notification) {UserDefaults.standard.set(true,forKey:"previewZoomActive")}
    func windowDidResignKey(_ notification:Notification) {UserDefaults.standard.set(false,forKey:"previewZoomActive")}
    static let shared = PicturePreview()
    private(set) var window: NSWindow?
    private let scroll = ImageZoomScrollView()
    private let picture = PannablePreviewImageView()
    private let status = NSTextField(labelWithString: "")
    private let cache = NSCache<NSString, NSImage>()
    private let loader = OperationQueue()
    private var urls: [URL] = []
    private var index = 0
    private var generation = 0
    let extensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "bmp", "tif", "tiff", "psd"]
    var current: URL? { urls.indices.contains(index) ? urls[index] : nil }
    override init() {
        super.init(); cache.totalCostLimit = 96 * 1024 * 1024; cache.countLimit = 12
        loader.maxConcurrentOperationCount = 1; loader.qualityOfService = .userInitiated
    }
    func toggle(_ url: URL, siblings: [URL]) {
        if window?.isVisible == true && current == url { window?.orderOut(nil); return }
        urls = siblings.filter { extensions.contains($0.pathExtension.lowercased()) }
        if !urls.contains(url) { urls = [url] }
        index = urls.firstIndex(of: url) ?? 0
        if window == nil { setup() }
        window?.makeKeyAndOrderFront(nil); load()
    }
    private func setup() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 960, height: 720), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; panel.delegate = self; panel.center()
        let root = NSView(); panel.contentView = root
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.contentView = CenteredImageClipView()
        scroll.hasHorizontalScroller = true; scroll.hasVerticalScroller = true
        scroll.allowsMagnification = true; scroll.minMagnification = 0.05; scroll.maxMagnification = 8
        scroll.backgroundColor = .underPageBackgroundColor
        picture.imageScaling = .scaleProportionallyUpOrDown; scroll.documentView = picture
        status.translatesAutoresizingMaskIntoConstraints = false; status.alignment = .center; status.font = .systemFont(ofSize: 12)
        root.addSubview(scroll); root.addSubview(status)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo:root.leadingAnchor),scroll.trailingAnchor.constraint(equalTo:root.trailingAnchor),scroll.topAnchor.constraint(equalTo:root.topAnchor),scroll.bottomAnchor.constraint(equalTo:status.topAnchor,constant:-6),
            status.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:12),status.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-12),status.bottomAnchor.constraint(equalTo:root.bottomAnchor,constant:-8),status.heightAnchor.constraint(equalToConstant:22)
        ])
        window = panel
    }
    func clearCache() {cache.removeAllObjects()}
    func step(_ delta: Int) {
        let next = index + delta
        guard urls.indices.contains(next) else { NSSound.beep(); return }
        index = next; load()
    }
    func didTrash(_ url:URL) {
        guard let removed=urls.firstIndex(of:url) else {return}
        let wasCurrent=current == url
        generation += 1;loader.cancelAllOperations();cache.removeAllObjects()
        urls.remove(at:removed)
        if urls.isEmpty {index=0;picture.image=nil;window?.orderOut(nil);return}
        if removed < index {index -= 1}
        index=min(index,urls.count-1)
        if wasCurrent || window?.isVisible == true {load()}
    }
    private func load() {
        guard let url = current else { return }
        generation += 1; let token = generation
        window?.title = url.lastPathComponent + " — " + L("图片预览")
        status.stringValue = L("正在加载…") + "  \(index + 1)/\(urls.count)"
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let key = "\(url.path)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(values?.fileSize ?? 0)" as NSString
        if let image = cache.object(forKey: key) { display(image); return }
        picture.image = nil
        loader.cancelAllOperations()
        loader.addOperation { [weak self] in
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            let source = CGImageSourceCreateWithURL(url as CFURL, options)
            let thumbnailOptions = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 2560, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
            let cg = source.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, thumbnailOptions) }
            DispatchQueue.main.async {
                guard let self, token == self.generation else { return }
                guard let cg else { self.status.stringValue = L("图片暂时无法读取；云端文件可能需要先下载"); return }
                let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                self.cache.setObject(image, forKey: key, cost: cg.width * cg.height * 4)
                self.display(image)
            }
        }
    }
    private func display(_ image: NSImage) {
        picture.image = image; picture.frame = NSRect(origin: .zero, size: image.size)
        scroll.layoutSubtreeIfNeeded()
        let viewport = scroll.contentSize
        let fit = min(1, min(viewport.width / max(1, image.size.width), viewport.height / max(1, image.size.height)))
        scroll.setMagnification(max(0.05, fit), centeredAt: NSPoint(x: image.size.width / 2, y: image.size.height / 2))
        scroll.recenterSmallImage()
        status.stringValue = LF("预览提示 {0}/{1}", index + 1, urls.count)
    }
    func windowWillClose(_ notification: Notification) { generation += 1; loader.cancelAllOperations() }
}

// Synology supplies these commands through Finder. Invoke the genuine Finder menu,
// so pinning/eviction decisions and sync safeguards remain with the provider.
enum FinderCloudTools {
    enum Command: String, CaseIterable {
        case download = "现在下载", pin = "永久锁定本地副本", unpin = "取消锁定本地副本"
        case evict = "释放空间", link = "获取链接", versions = "浏览以前的版本"
        var titles: [String] {
            switch self {
            case .download: return [rawValue, "Download Now", "Download now"]
            case .pin: return [rawValue, "Pin local copy permanently"]
            case .unpin: return [rawValue, "Unpin local copy"]
            case .evict: return [rawValue, "Free up space"]
            case .link: return [rawValue, "Get link", "Get Link"]
            case .versions: return [rawValue, "Browse previous versions"]
            }
        }
    }
    static func failure(_ message: String) -> NSError { NSError(domain: "FolderDeskCloudTools", code: 1, userInfo: [NSLocalizedDescriptionKey: L(message)]) }
    static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?; AXUIElementCopyAttributeValue(element, name as CFString, &value); return value
    }
    static func selectedItem(_ element: AXUIElement, names: Set<String>, budget: inout Int, depth: Int = 0) -> AXUIElement? {
        guard depth < 14, budget > 0 else { return nil }; budget -= 1
        let role = attribute(element, kAXRoleAttribute) as? String ?? ""
        if role == kAXMenuBarRole { return nil }
        let name = attribute(element, kAXTitleAttribute) as? String ?? attribute(element, kAXDescriptionAttribute) as? String ?? ""
        if names.contains(name) {
            var candidate = element
            for _ in 0..<4 {
                if (attribute(candidate, kAXSelectedAttribute) as? NSNumber)?.boolValue == true { return candidate }
                guard let parent = attribute(candidate, kAXParentAttribute) else { break }
                candidate = parent as! AXUIElement
            }
        }
        for child in attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            if let result = selectedItem(child, names: names, budget: &budget, depth: depth+1) { return result }
        }
        return nil
    }
    static func menuItem(_ element: AXUIElement, titles: [String], depth: Int = 0) -> AXUIElement? {
        guard depth < 12 else { return nil }
        let role = attribute(element, kAXRoleAttribute) as? String ?? ""
        if ![kAXApplicationRole, kAXWindowRole, kAXSplitGroupRole, kAXScrollAreaRole, kAXListRole, kAXTableRole, kAXOutlineRole, kAXMenuRole, kAXMenuItemRole, kAXGroupRole].contains(role) { return nil }
        if role == kAXMenuItemRole, let title = attribute(element, kAXTitleAttribute) as? String, titles.contains(title),
           (attribute(element, kAXEnabledAttribute) as? NSNumber)?.boolValue != false { return element }
        for child in attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            if let result = menuItem(child, titles: titles, depth: depth+1) { return result }
        }
        return nil
    }
    @MainActor static func perform(_ command: Command, urls: [URL]) async throws {
        guard let first = urls.first else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
        guard AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary) else {
            throw failure("已在 Finder 选中项目。直接调用群晖菜单需要允许轻舟文件的辅助功能权限：系统设置 → 隐私与安全性 → 辅助功能。允许后重试；也可直接在 Finder 右键执行。")
        }
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { throw failure("Finder 未运行。") }
        let application = AXUIElementCreateApplication(finder.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 0.4)
        let names: Set<String> = [first.lastPathComponent, FileManager.default.displayName(atPath: first.path)]
        var item: AXUIElement?
        for _ in 0..<20 {
            try await Task.sleep(nanoseconds: 150_000_000)
            var budget = 6000
            item = selectedItem(application, names: names, budget: &budget)
            if item != nil { break }
        }
        guard let item else { throw failure("未定位到 Finder 中所选项目。请在已打开的 Finder 中右键执行群晖操作。") }
        var parent = item
        for _ in 0..<14 {
            if attribute(parent, kAXRoleAttribute) as? String == kAXWindowRole { AXUIElementPerformAction(parent, kAXRaiseAction as CFString); break }
            guard let next = attribute(parent, kAXParentAttribute) else { break }; parent = next as! AXUIElement
        }
        finder.activate(options: [])
        try await Task.sleep(nanoseconds: 250_000_000)
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else { throw failure("Finder 未能切换到前台，请在 Finder 中右键执行。") }
        var position = CGPoint.zero, size = CGSize.zero
        guard let p = attribute(item, kAXPositionAttribute), let z = attribute(item, kAXSizeAttribute),
              AXValueGetValue(p as! AXValue, .cgPoint, &position), AXValueGetValue(z as! AXValue, .cgSize, &size), size.width > 0, size.height > 0 else {
            throw failure("无法定位 Finder 项目位置，请在 Finder 中右键执行。")
        }
        let previousPointer = CGEvent(source:nil)?.location
        let point = CGPoint(x:position.x+size.width/2, y:position.y+size.height/2)
        CGEvent(mouseEventSource:nil, mouseType:.rightMouseDown, mouseCursorPosition:point, mouseButton:.right)?.post(tap:.cghidEventTap)
        CGEvent(mouseEventSource:nil, mouseType:.rightMouseUp, mouseCursorPosition:point, mouseButton:.right)?.post(tap:.cghidEventTap)
        for _ in 0..<20 {
            try await Task.sleep(nanoseconds: 150_000_000)
            if let action = menuItem(application, titles: command.titles) {
                let result = AXUIElementPerformAction(action, kAXPressAction as CFString)
                if let previousPointer { CGWarpMouseCursorPosition(previousPointer) }
                guard result == .success else { throw failure("群晖菜单未能执行，请在 Finder 中重试。") }
                return
            }
        }
        // Do not substitute another command when the provider does not offer this one.
        CGEvent(keyboardEventSource:nil, virtualKey:53, keyDown:true)?.post(tap:.cghidEventTap)
        CGEvent(keyboardEventSource:nil, virtualKey:53, keyDown:false)?.post(tap:.cghidEventTap)
        if let previousPointer { CGWarpMouseCursorPosition(previousPointer) }
        throw failure("群晖未向此项目提供“\(command.rawValue)”操作，可能与当前下载或锁定状态有关。请在 Finder 中查看可用菜单。")
    }
}

// Persisted per macOS user; upgrading the app does not restart the trial.
func licenseDeviceID()->String {
    let entry=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("IOPlatformExpertDevice"))
    defer {if entry != 0 {IOObjectRelease(entry)}}
    let hardware=entry == 0 ? nil : IORegistryEntryCreateCFProperty(entry,"IOPlatformUUID" as CFString,kCFAllocatorDefault,0)?.takeRetainedValue() as? String
    let defaults=UserDefaults.standard
    let fallback=defaults.string(forKey:"license.deviceID") ?? UUID().uuidString
    if hardware == nil {defaults.set(fallback,forKey:"license.deviceID")}
    return SHA256.hash(data:Data(("qingzhou-license:"+(hardware ?? fallback)).utf8)).map {String(format:"%02x",$0)}.joined()
}
struct LicensePayload:Decodable {let product:String;let device:String;let id:String;let issued:Int}
func validLicense(_ text:String,device:String,keyData:Data)->Bool {
    let parts=text.trimmingCharacters(in:.whitespacesAndNewlines).split(separator:".")
    guard parts.count==2,let data=Data(base64Encoded:String(parts[0])),let signature=Data(base64Encoded:String(parts[1])),
          let key=try? Curve25519.Signing.PublicKey(rawRepresentation:keyData),key.isValidSignature(signature,for:data),
          let payload=try? JSONDecoder().decode(LicensePayload.self,from:data),payload.product=="local.jiao.folderdesk",payload.device==device,!payload.id.isEmpty else {return false}
    return true
}
func trialDescription(_ trial:TrialPeriod)->String {
    trial.expired ? L("试用已结束，请联系邮箱购买授权。") : LF("试用剩余 {0} 天",trial.remainingDays)
}
struct TrialPeriod {
    static let duration:TimeInterval = 15 * 24 * 60 * 60
    let started:Date
    let observed:Date
    var expires:Date {started.addingTimeInterval(Self.duration)}
    var expired:Bool {observed >= expires}
    var remainingDays:Int {max(0,Int(ceil(expires.timeIntervalSince(observed)/86400)))}
    init(started:Date,now:Date,lastSeen:Date) {
        self.started=started;self.observed=max(now,lastSeen)
    }
}
@MainActor func shelfDraggingItems(_ urls:[URL],at point:NSPoint)->[NSDraggingItem] {
    urls.enumerated().map { index,url in
        let item=NSDraggingItem(pasteboardWriter:url as NSURL)
        let offset=CGFloat(min(index,5))*2
        item.setDraggingFrame(NSRect(x:point.x+offset,y:point.y+offset,width:40,height:40),contents:NSWorkspace.shared.icon(forFile:url.path))
        return item
    }
}
@MainActor final class Desk: ObservableObject {
    @Published private(set) var trial=TrialPeriod(started:Date(),now:Date(),lastSeen:Date())
    @Published private(set) var licenseActivated=false
    let deviceID=licenseDeviceID()
    let commerceEnabled=false
    var customizationAllowed:Bool {!commerceEnabled || licenseActivated || !trial.expired}
    @Published private(set) var storeAdHiddenByOwner=UserDefaults.standard.bool(forKey:"storeAdHiddenByOwner")
    var storePromotionVisible:Bool {!storeAdHiddenByOwner}
    func changeStoreAdVisibility() {
        if storeAdHiddenByOwner {
            storeAdHiddenByOwner=false
        } else {
            guard authorizeOwnerSettings(title:L("关闭广告")) else {return}
            storeAdHiddenByOwner=true
        }
        UserDefaults.standard.set(storeAdHiddenByOwner,forKey:"storeAdHiddenByOwner")
    }
    var thumbnailSizeBinding:Binding<Double> {Binding(get:{self.iconSize},set:{self.refreshTrial();if self.customizationAllowed {self.iconSize=$0}})}
    private func acceptsLicense(_ code:String)->Bool {
        guard let url=Bundle.main.url(forResource:"LicensePublicKey",withExtension:"txt"),let text=try? String(contentsOf:url),let data=Data(base64Encoded:text.trimmingCharacters(in:.whitespacesAndNewlines)) else {return false}
        return validLicense(code,device:deviceID,keyData:data)
    }
    func enterLicense() {
        guard let code=ask(L("输入授权码"),value:"") else {return}
        guard acceptsLicense(code) else {error=L("授权码无效或不属于这台设备。");return}
        UserDefaults.standard.set(code.trimmingCharacters(in:.whitespacesAndNewlines),forKey:"license.code")
        refreshTrial()
    }
    var trialTimer:Timer?
    func refreshTrial() {
        guard commerceEnabled else {return}
        let defaults=UserDefaults.standard;let now=Date()
        licenseActivated=acceptsLicense(defaults.string(forKey:"license.code") ?? "")
        let start=defaults.object(forKey:"trial.startedAt") as? Date ?? now
        if defaults.object(forKey:"trial.startedAt") == nil {defaults.set(start,forKey:"trial.startedAt")}
        let last=defaults.object(forKey:"trial.lastSeenAt") as? Date ?? now
        trial=TrialPeriod(started:start,now:now,lastSeen:last)
        defaults.set(trial.observed,forKey:"trial.lastSeenAt")
    }
    func supportAuthor() {
        let alert=NSAlert();alert.messageText=L("支持作者")
        alert.informativeText=L("软件全部功能免费。赞助完全自愿，金额随意，不影响任何功能。可使用支付宝扫一扫支持作者；海外方式请联系邮箱。")
        if let file=Bundle.main.url(forResource:"AlipayPayment",withExtension:"jpg"),let image=NSImage(contentsOf:file) {
            let view=NSImageView(frame:NSRect(x:0,y:0,width:220,height:330));view.image=image;view.imageScaling = .scaleProportionallyUpOrDown;alert.accessoryView=view
        }
        alert.addButton(withTitle:L("好"));alert.runModal()
    }
    func showPurchaseOptions() {
        let alert=NSAlert();alert.messageText=L("一次付费，终身使用")+" · ¥99 / US$15"
        alert.informativeText=L("购买前请先邮件确认价格。打开支付宝扫一扫付款，核对收款人；付款后发送订单号和设备编号至 52binpaw@gmail.com，核实到账后发送授权码。")+"\n\n"+L("海外付款方式请先邮件联系；暂未开通在线美元支付。")
        if let url=Bundle.main.url(forResource:"AlipayPayment",withExtension:"jpg"),let image=NSImage(contentsOf:url) {
            let view=NSImageView(frame:NSRect(x:0,y:0,width:240,height:360));view.image=image;view.imageScaling = .scaleProportionallyUpOrDown;alert.accessoryView=view
        }
        alert.addButton(withTitle:L("联系邮箱购买"));alert.addButton(withTitle:L("复制设备编号"));alert.addButton(withTitle:L("取消"))
        let answer=alert.runModal()
        if answer == .alertFirstButtonReturn {contactForPurchase()}
        if answer == .alertSecondButtonReturn {NSPasteboard.general.clearContents();NSPasteboard.general.setString(deviceID,forType:.string)}
    }
    func contactForPurchase() {
        var components=URLComponents();components.scheme="mailto";components.path="52binpaw@gmail.com"
        let version=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "unknown"
        components.queryItems=[URLQueryItem(name:"subject",value:L("购买轻舟文件授权")),URLQueryItem(name:"body",value:L("你好，我想购买轻舟文件授权，请告知价格和付款方式。")+"\n\nPrice: CNY 99 / USD 15 (one-time lifetime license)\nApp: "+version+"\nDevice: "+deviceID)]
        if let url=components.url,NSWorkspace.shared.open(url) {return}
        NSPasteboard.general.clearContents();NSPasteboard.general.setString("52binpaw@gmail.com",forType:.string)
        error=L("未找到邮件应用，购买联系邮箱已复制。")
    }
    @Published var draggingTabID:UUID?
    @Published var tabDropTargetID:UUID?
    @Published var tabs: [DeskTab] = [DeskTab()]
    @Published var tabIndex = 0 { didSet { saveSession() } }
    var left: Pane { tabs[tabIndex].left }
    var right: Pane { tabs[tabIndex].right }
    func newTab(at url: URL? = nil) {
        let target = url ?? URL(fileURLWithPath:"/",isDirectory:true)
        let tab = DeskTab(); tab.left.navigate(target); tab.right.navigate(URL(fileURLWithPath:"/",isDirectory:true))
        connect(tab); tabs.append(tab); tabIndex = tabs.count - 1; active = 0; saveSession()
    }
    func closeTab(_ id: UUID) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at:index)
        if index < tabIndex { tabIndex -= 1 }
        tabIndex = min(tabIndex,tabs.count - 1); active = 0; saveSession()
    }
    func cycleTab(_ step: Int) { tabIndex = (tabIndex + step + tabs.count) % tabs.count; active = 0 }
    weak var ownerWindow:NSWindow?
    var isDetachedWindow=false
    var keyboardMonitor: Any?
    private var started = false
    func start() {
        guard !started else { return }; started = true
        GlobalMouseTools.shared.start()
        if commerceEnabled {
            refreshTrial()
            trialTimer=Timer.scheduledTimer(withTimeInterval:60,repeats:true) { [weak self] _ in
                Task { @MainActor in self?.refreshTrial() }
            }
        }
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"), let icon = NSImage(contentsOf: url) { NSApp.applicationIconImage = icon }
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .otherMouseUp, .swipe]) { [weak self] event in
            guard let self, !self.busy, NSApp.modalWindow == nil, NSApp.keyWindow?.attachedSheet == nil,
                  let window = NSApp.keyWindow ?? NSApp.mainWindow, window.title == "轻舟文件" || window is QLPreviewPanel || window === PicturePreview.shared.window else { return event }
            if window.title == "轻舟文件", window !== self.ownerWindow {return event}
            if event.type == .keyDown,event.keyCode==53,TabDragPreview.shared.isActive {TabDragPreview.shared.cancel();return nil}
            if window.firstResponder is ShortcutCaptureButton {return event}
            if event.type == .keyDown, ShortcutStore.shared.matches("file.close",event) {self.closeActiveTabOrWindow();return nil}
            if let editor = window.firstResponder as? NSTextView, editor.isEditable { return event }
            if window === PicturePreview.shared.window, event.type == .keyDown {
                let modifiers=event.modifierFlags.intersection([.command,.control,.option,.shift])
                if !event.isARepeat && ((event.keyCode == 117 && modifiers.isEmpty) || (event.keyCode == 51 && (modifiers.isEmpty || modifiers == .command))) {
                    self.trashPreviewImage();return nil
                }
                if event.keyCode == 123 { PicturePreview.shared.step(-1); return nil }
                if event.keyCode == 124 { PicturePreview.shared.step(1); return nil }
                if event.keyCode == 49 || event.keyCode == 53 { window.orderOut(nil); return nil }
            }
            if window.title == "轻舟文件", event.type == .keyDown,
               [123,124,125,126].contains(event.keyCode),
               event.modifierFlags.intersection([.command,.control,.option]).isEmpty {
                let columns=self.pane.grid ? self.pane.gridColumns:1
                let step=event.keyCode == 123 ? -1 : event.keyCode == 124 ? 1 : event.keyCode == 126 ? -columns:columns
                self.pane.moveSelection(step, extend:event.modifierFlags.contains(.shift))
                return nil
            }
            if window.title == "轻舟文件", let navigation = folderNavigationAction(event) {
                if navigation < 0 { self.pane.goUp() } else { self.pane.goDown() }
                return nil
            }
            guard event.type == .keyDown else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if event.keyCode == 117 && modifiers.isEmpty, window.title == "轻舟文件", self.pane.selected != nil {
                self.trash(); return nil
            }
            if event.keyCode == 49 && modifiers.isEmpty, self.pane.selected != nil {
                self.preview(); return nil
            }
            if modifiers == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "a": self.pane.selections = Set(self.pane.visible.map(\.url)); return nil
                case "c": self.copySelection(); return nil
                case "x": self.cutSelection(); return nil
                case "v": self.pasteFiles(); return nil
                case "z": self.undoLastFileOperation(); return nil
                default: break
                }
            }
            return event
        }
        restoring = true
        if !isDetachedWindow, restoreTabs, let saved = UserDefaults.standard.array(forKey: "openTabs") as? [[String]], !saved.isEmpty {
            tabs = saved.prefix(20).map { paths in
                let tab = DeskTab()
                let home = FileManager.default.homeDirectoryForCurrentUser
                let l = URL(fileURLWithPath: paths.first ?? home.path)
                tab.left.navigate(FileManager.default.fileExists(atPath: l.path) ? l : home)
                let r = URL(fileURLWithPath: paths.dropFirst().first ?? home.path)
                tab.right.navigate(FileManager.default.fileExists(atPath: r.path) ? r : home)
                return tab
            }
            tabIndex = min(max(0, UserDefaults.standard.integer(forKey: "activeTab")), tabs.count - 1)
        } else if !isDetachedWindow {
            left.navigate(FileManager.default.homeDirectoryForCurrentUser)
            right.navigate(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads"))
        }
        tabs.forEach(connect)
        restoring = false
        if !isDetachedWindow {DeskWindows.shared.restoreWindows(from:self)}
    }
    private var restoring = false
    @Published var languageCode = UserDefaults.standard.string(forKey: "interfaceLanguage") ?? "system" {
        didSet { UserDefaults.standard.set(languageCode, forKey: "interfaceLanguage"); for tab in tabs { tab.left.refresh(); tab.right.refresh() } }
    }
    @Published var hiddenContextItems = Set(configuredContextHidden("hiddenContextItems")) {
        didSet { UserDefaults.standard.set(Array(hiddenContextItems), forKey: "hiddenContextItems") }
    }
    @Published var hiddenBlankContextItems = Set(configuredContextHidden("hiddenBlankContextItems")) {
        didSet {UserDefaults.standard.set(Array(hiddenBlankContextItems),forKey:"hiddenBlankContextItems")}
    }
    func blankContextVisible(_ key:String)->Bool {!hiddenBlankContextItems.contains(key)}
    func contextVisible(_ key: String) -> Bool { !hiddenContextItems.contains(key) }
    @Published var appearanceTheme = UserDefaults.standard.string(forKey:"appearanceTheme") ?? "default" {
        didSet {UserDefaults.standard.set(appearanceTheme,forKey:"appearanceTheme")}
    }
    @Published var darkTheme = UserDefaults.standard.bool(forKey:"darkTheme") {
        didSet {UserDefaults.standard.set(darkTheme,forKey:"darkTheme")}
    }
    func applyAppearanceTheme(_ key:String) {
        refreshTrial();guard customizationAllowed,appearanceThemes.contains(where:{$0.0==key}) else {return}
        appearanceTheme=key
        if key=="custom" {return}
        darkTheme = key=="night"
        if let palette=appearancePalettes[key] {
            appearanceColors=Dictionary(uniqueKeysWithValues:zip(AppearanceColor.allCases.map(\.rawValue),palette + [key == "night" ? "#FFFFFF14" : "#14263314"]))
        } else {appearanceColors=[:]}
    }
    @Published var appearanceColors = UserDefaults.standard.dictionary(forKey:"appearanceColors") as? [String:String] ?? [:] {
        didSet { UserDefaults.standard.set(appearanceColors, forKey:"appearanceColors") }
    }
    func appearanceColor(_ role: AppearanceColor) -> Color {
        Color(nsColor: appearanceColors[role.rawValue].flatMap(decodeAppearanceColor) ?? role.fallback)
    }
    func setAppearanceColor(_ color: Color, for role: AppearanceColor) {
        refreshTrial();guard customizationAllowed else {return}
        if let hex=encodeAppearanceColor(role == .hover ? NSColor(color).withAlphaComponent(min(0.18,NSColor(color).alphaComponent)) : NSColor(color)) { appearanceColors[role.rawValue]=hex;appearanceTheme="custom" }
    }
    @Published var thumbnailCacheRevision=0
    func clearThumbnailCache() {
        ThumbnailStore.shared.clearCache();PicturePreview.shared.clearCache()
        thumbnailCacheRevision += 1
    }
    func hasManualCover(folderURL: URL) -> Bool {
        let covers=UserDefaults.standard.dictionary(forKey:"manualFolderCovers") as? [String:String] ?? [:]
        return covers[folderURL.standardizedFileURL.path] != nil
    }
    func setManualCover(imageURL: URL) {
        var covers=UserDefaults.standard.dictionary(forKey:"manualFolderCovers") as? [String:String] ?? [:]
        covers[imageURL.deletingLastPathComponent().standardizedFileURL.path]=imageURL.lastPathComponent
        UserDefaults.standard.set(covers,forKey:"manualFolderCovers")
        ThumbnailStore.shared.clearMemoryCache();thumbnailCacheRevision += 1
    }
    func clearManualCover(folderURL: URL) {
        var covers=UserDefaults.standard.dictionary(forKey:"manualFolderCovers") as? [String:String] ?? [:]
        covers.removeValue(forKey:folderURL.standardizedFileURL.path)
        UserDefaults.standard.set(covers,forKey:"manualFolderCovers")
        ThumbnailStore.shared.clearMemoryCache();thumbnailCacheRevision += 1
    }
    func checkMaterials(folders: [URL], currentFolder: URL) {
        var targets=folders
        if targets.isEmpty {
            let urls=(try? FileManager.default.contentsOfDirectory(at:currentFolder,includingPropertiesForKeys:[.isDirectoryKey,.isPackageKey],options:[.skipsHiddenFiles])) ?? []
            targets=urls.filter { url in
                let values=try? url.resourceValues(forKeys:[.isDirectoryKey,.isPackageKey])
                return values?.isDirectory == true && values?.isPackage != true
            }.sorted {$0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending}
            targets=Array(targets.prefix(200))
        }
        guard !targets.isEmpty else {error=L("没有可检查的文件夹。");return}
        let planned=targets
        DispatchQueue.global(qos:.utility).async {
            let report=materialCheckReport(folders:planned)
            DispatchQueue.main.async {
                let alert=NSAlert();alert.messageText=L("素材完整性检查")
                alert.informativeText=report.summary
                alert.addButton(withTitle:L("复制完整报告"));alert.addButton(withTitle:L("关闭"))
                if alert.runModal() == .alertFirstButtonReturn {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report.full,forType:.string)
                }
            }
        }
    }
    func resetSettings() {
        guard confirm("恢复默认设置？",detail:"收藏、标签页和全部设置将恢复默认，不会删除任何文件。恢复后需要退出并重新打开轻舟文件。") else {return}
        UserDefaults.standard.removePersistentDomain(forName:Bundle.main.bundleIdentifier ?? "local.jiao.folderdesk")
        UserDefaults.standard.synchronize()
        let alert=NSAlert();alert.messageText=L("设置已恢复默认")
        alert.informativeText=L("请退出并重新打开轻舟文件，设置才会完全生效。")
        alert.addButton(withTitle:L("退出轻舟文件"));alert.addButton(withTitle:L("稍后"))
        if alert.runModal() == .alertFirstButtonReturn {NSApp.terminate(nil)}
    }
    func exportDiagnostics() {
        let version=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "unknown"
        let build=Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "unknown"
        let cache=ThumbnailStore.shared.diskCacheStats()
        let synologyRunning=NSWorkspace.shared.runningApplications.contains {$0.localizedName == "Synology Drive Client"}
        let failures=ThumbnailStore.shared.recentFailures()
        var lines:[String]=[]
        lines.append("轻舟文件诊断日志")
        lines.append("版本: \(version) (\(build))")
        lines.append("macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)")
        lines.append("时间: \(ISO8601DateFormatter().string(from:Date()))")
        lines.append("showThumbnails: \(showThumbnails)")
        lines.append("showFolderCovers: \(showFolderCovers)")
        lines.append("readCloudImages: \(readCloudImages)")
        lines.append("showHidden: \(showHidden)")
        lines.append("缩略图磁盘缓存: \(cache.count) 个文件, \(ByteCountFormatter.string(fromByteCount:cache.bytes,countStyle:.file))")
        lines.append("Synology Drive Client 运行中: \(synologyRunning)")
        lines.append("当前文件夹: \(pane.path.path)")
        lines.append("")
        lines.append("最近缩略图失败记录:")
        lines.append(contentsOf:failures.isEmpty ? ["(无)"] : failures)
        let formatter=DateFormatter();formatter.locale=Locale(identifier:"en_US_POSIX");formatter.dateFormat="yyyyMMdd-HHmmss"
        let desktop=FileManager.default.urls(for:.desktopDirectory,in:.userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop",isDirectory:true)
        let file=desktop.appendingPathComponent("轻舟文件诊断-"+formatter.string(from:Date())+".txt")
        do {
            try lines.joined(separator:"\n").write(to:file,atomically:true,encoding:.utf8)
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } catch { self.error=error.localizedDescription }
    }
    @Published var officialWebsite: String = {
        let saved=UserDefaults.standard.string(forKey:"officialWebsite") ?? ""
        let trimmed=saved.trimmingCharacters(in:.whitespacesAndNewlines)
        if trimmed.isEmpty || URL(string:trimmed)?.host?.lowercased()=="binpaw.duckdns.org" {return "https://binpaw.cn"}
        return saved
    }() {
        didSet {UserDefaults.standard.set(officialWebsite,forKey:"officialWebsite")}
    }
    private var websitePasswordFailures=0
    private var websitePasswordRetryAfter=Date.distantPast
    func authorizeOwnerSettings(title:String)->Bool {
        guard Date() >= websitePasswordRetryAfter else {error=L("密码错误次数过多，请一分钟后重试。");return false}
        let alert=NSAlert();alert.messageText=title
        alert.informativeText=L("请输入管理密码。")
        let password=NSSecureTextField(frame:NSRect(x:0,y:0,width:320,height:26))
        alert.accessoryView=password;alert.addButton(withTitle:L("解锁"));alert.addButton(withTitle:L("取消"))
        alert.window.initialFirstResponder=password
        guard alert.runModal() == .alertFirstButtonReturn else {return false}
        let accepted=verifyWebsitePassword(password.stringValue);password.stringValue=""
        guard accepted else {
            websitePasswordFailures += 1
            if websitePasswordFailures >= 5 {websitePasswordRetryAfter=Date().addingTimeInterval(60);websitePasswordFailures=0}
            error=L("管理密码错误，设置未修改。");return false
        }
        websitePasswordFailures=0
        return true
    }
    func changeOfficialWebsite() {
        guard authorizeOwnerSettings(title:L("修改官网网址")) else {return}
        guard let value=ask(L("官网网址"),value:officialWebsite) else {return}
        guard let url=normalizedOfficialURL(value),url.scheme == "https" else {error=L("请输入有效的 HTTPS 官网网址。");return}
        officialWebsite=url.absoluteString
    }
    func openOfficialWebsite() {
        guard let url=normalizedOfficialURL(officialWebsite) else {error=L("官网地址尚未配置或格式无效，请在设置中填写。");return}
        if !NSWorkspace.shared.open(url) {error=L("无法打开官网，请检查网址或默认浏览器。")} 
    }
    @Published var toolbarOrder = normalizedToolbarOrder(UserDefaults.standard.stringArray(forKey: "toolbarOrder") ?? []) {
        didSet { UserDefaults.standard.set(toolbarOrder, forKey: "toolbarOrder") }
    }
    @Published var toolbarFontSize = UserDefaults.standard.object(forKey: "toolbarFontSize") as? Double ?? 10 {
        didSet { UserDefaults.standard.set(toolbarFontSize, forKey: "toolbarFontSize") }
    }
    @Published var filenameFontSize = UserDefaults.standard.object(forKey: "filenameFontSize") as? Double ?? 34 {
        didSet { UserDefaults.standard.set(filenameFontSize, forKey: "filenameFontSize") }
    }
    var draggedToolbarItem: String?
    func moveToolbarItem(_ source: String, to target: String) {
        guard source != target, let from = toolbarOrder.firstIndex(of: source), let to = toolbarOrder.firstIndex(of: target) else { return }
        var next = toolbarOrder; next.remove(at: from); next.insert(source, at: to); toolbarOrder = next
    }
    var toolbarActions: [String: (String, () -> Void)] {
        ["新建文件夹": ("folder.badge.plus", newFolder), "新建文本": ("doc.badge.plus", newTextFile),
         "剪切": ("scissors", cutSelection), "复制": ("doc.on.doc", copySelection), "粘贴": ("doc.on.clipboard", pasteFiles),
         "重命名": ("pencil", rename), "撤销": ("arrow.uturn.backward", undoLastFileOperation), "废纸篓": ("trash", trash), "预览": ("eye", preview),
         "属性": ("info.circle", showProperties), "计算器": ("plus.forwardslash.minus", openCalculator), "录屏": ("record.circle", openRecorder), "截图": ("camera.viewfinder", openScreenshot), "官网": ("globe", openOfficialWebsite)]
    }
    @discardableResult func receiveDroppedFiles(_ providers:[NSItemProvider],to destination:URL,move:Bool)->Bool {
        guard !busy else {return false}
        Task { @MainActor in
            var urls:[URL]=[]
            for provider in providers {
                let url:URL? = await withCheckedContinuation { continuation in
                    provider.loadItem(forTypeIdentifier:UTType.fileURL.identifier,options:nil) { value,_ in
                        if let data=value as? Data {continuation.resume(returning:URL(dataRepresentation:data,relativeTo:nil))}
                        else if let url=value as? URL {continuation.resume(returning:url)}
                        else {continuation.resume(returning:nil)}
                    }
                }
                if let url,url.isFileURL {urls.append(url)}
            }
            if !busy && !urls.isEmpty {transferItems(urls,to:destination,move:move)}
        }
        return true
    }
    @Published var checkingUpdate = false
    func checkForUpdates() {
        guard !checkingUpdate else {return}
        checkingUpdate=true
        Task { @MainActor in
            defer {checkingUpdate=false}
            do {
                var request=URLRequest(url:URL(string:"https://binpaw.cn/version.json")!)
                request.cachePolicy = .reloadIgnoringLocalCacheData;request.timeoutInterval=15
                let (data,response)=try await URLSession.shared.data(for:request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {throw URLError(.badServerResponse)}
                let release=try JSONDecoder().decode(PublicRelease.self,from:data)
                let installed=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "0"
                let alert=NSAlert();alert.messageText=L("检查更新")
                if release.version.compare(installed,options:.numeric) == .orderedDescending {
                    alert.informativeText="v"+release.version+"\n\n"+(effectiveLanguage(languageCode).hasPrefix("zh") ? release.notesZH : release.notesEN)
                    alert.addButton(withTitle:L("前往官网下载"));alert.addButton(withTitle:L("取消"))
                    if alert.runModal() == .alertFirstButtonReturn {NSWorkspace.shared.open(URL(string:"https://binpaw.cn/#release")!)}
                } else {
                    alert.informativeText=L("当前已是最新版本")+" · "+installed
                    alert.addButton(withTitle:L("好"));alert.runModal()
                }
            } catch {self.error=L("无法检查更新，请稍后重试或访问官网。")} 
        }
    }
    func sendFeedback() {
        guard let description = ask(L("发送反馈"), value: "") , !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let body = description + "\n\n---\nApp: " + version + "\nmacOS: " + ProcessInfo.processInfo.operatingSystemVersionString + "\nArchitecture: " + (sysctlArchitecture())
        let address = feedbackMailURL(description: description)
        if let address, !NSWorkspace.shared.open(address) {
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString("52binpaw@gmail.com\n\n" + body, forType: .string)
            error = L("未找到邮件应用，反馈内容和邮箱已复制，可粘贴到网页邮箱发送。")
        }
    }
    @Published var operationControl: FileOperationControl?
    @Published var undoBatches: [[FileUndoStep]] = []
    func undoLastFileOperation() {
        guard !busy, var batch=undoBatches.popLast() else {return}
        busy=true
        DispatchQueue.global(qos:.userInitiated).async {
            var failure:String?
            while let step=batch.last {
                do {try step.apply();batch.removeLast()} catch {failure=error.localizedDescription;break}
            }
            let remaining=batch
            DispatchQueue.main.async {
                self.busy=false;self.error=failure
                if !remaining.isEmpty {self.undoBatches.append(remaining)}
                self.left.refresh();self.right.refresh()
            }
        }
    }
    @Published var iconSize: Double = UserDefaults.standard.object(forKey: "iconSize") as? Double ?? 80 {
        didSet { UserDefaults.standard.set(iconSize, forKey: "iconSize") }
    }
    @Published var showExtensions = UserDefaults.standard.object(forKey: "showExtensions") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showExtensions, forKey: "showExtensions") }
    }
    @Published var showHidden = UserDefaults.standard.bool(forKey: "showHidden") {
        didSet {
            UserDefaults.standard.set(showHidden, forKey: "showHidden")
            for tab in tabs { for pane in [tab.left, tab.right] { pane.hidden = showHidden; pane.refresh() } }
        }
    }
    @Published var showThumbnails = UserDefaults.standard.object(forKey: "showThumbnails") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showThumbnails, forKey: "showThumbnails") }
    }
    @Published var readCloudImages = UserDefaults.standard.object(forKey: "readCloudImages") as? Bool ?? true {
        didSet { UserDefaults.standard.set(readCloudImages, forKey: "readCloudImages") }
    }
    @Published var showFolderCovers = UserDefaults.standard.object(forKey: "showFolderCovers") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showFolderCovers, forKey: "showFolderCovers") }
    }
    @Published var defaultGrid = UserDefaults.standard.object(forKey: "defaultGrid") as? Bool ?? true {
        didSet { UserDefaults.standard.set(defaultGrid, forKey: "defaultGrid") }
    }
    func cloudAction(_ command: FinderCloudTools.Command) {
        let urls = pane.selectionURLs
        guard !urls.isEmpty, !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false; left.refresh(); right.refresh() }
            do {
                try await FinderCloudTools.perform(command, urls: urls)
                if command == .evict { ThumbnailStore.shared.setCloudReadAllowed(false, for: urls) }
                if command == .download || command == .pin { ThumbnailStore.shared.setCloudReadAllowed(true, for: urls) }
            }
            catch { self.error = error.localizedDescription }
        }
    }
    func openCalculator() { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calculator.app")) }
    func openRecorder() {Recorder.shared.show()}
    func openScreenshot() { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Screenshot.app")) }
    func showFolderProperties(_ url:URL) {
        let alert=NSAlert();alert.messageText=L("文件夹属性")
        let values=try? url.resourceValues(forKeys:[.contentModificationDateKey])
        alert.informativeText = L("名称")+": "+url.lastPathComponent+"\n"+L("路径")+": "+url.path+"\n"+L("修改时间")+": "+(values?.contentModificationDate?.formatted() ?? "—")
        alert.addButton(withTitle:L("好"));alert.runModal()
    }
    func newSpreadsheet() {newOfficeFile(title:"新建表格",extension:"xlsx")}
    func newWordDocument() {newOfficeFile(title:"新建 Word 文档",extension:"docx")}
    func newOfficeFile(title:String,extension ext:String) {
        guard !busy, let name=ask(L(title),value:L(title)+"."+ext), safeName(name) else {return}
        let filename=name.lowercased().hasSuffix("."+ext) ? name : name+"."+ext
        let url=pane.path.appendingPathComponent(filename)
        guard !FileManager.default.fileExists(atPath:url.path) else {error=L("同名项目已存在，请更换名称。");return}
        guard let template=Bundle.main.url(forResource:"Blank",withExtension:ext) else {error=L("无法读取文档模板");return}
        run {
            try Data(contentsOf:template).write(to:url,options:.withoutOverwriting)
            FileOperationJournal.shared.add([FileUndoStep(url)])
        }
    }
    func newTextFile() {
        guard let name = ask("新建文本文件", value: "新建文本文档.txt"), safeName(name) else { return }
        let url = pane.path.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: url.path) else { error = L("同名项目已存在，请更换名称。"); return }
        run { try Data().write(to: url, options: .withoutOverwriting) }
    }
    @Published var promptBeforeTrash = UserDefaults.standard.object(forKey: "promptBeforeTrash") as? Bool ?? true {
        didSet { UserDefaults.standard.set(promptBeforeTrash, forKey: "promptBeforeTrash") }
    }
    @Published var promptBeforeDuplicate = UserDefaults.standard.object(forKey: "promptBeforeDuplicate") as? Bool ?? true {
        didSet { UserDefaults.standard.set(promptBeforeDuplicate, forKey: "promptBeforeDuplicate") }
    }
    private var sharingPicker: NSSharingServicePicker?
    func copySelectedPaths() {
        let paths = pane.selectionURLs.map(\.path)
        guard !paths.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
        pane.status = LF("已复制 {0} 个完整路径", paths.count)
        pane.notify(pane.status)
    }
    func applications(for url: URL) -> [URL] {
        var seen=Set<String>()
        let installed=NSWorkspace.shared.urlsForApplications(toOpen:url).sorted {a,b in
            let ai=a.path.hasPrefix("/Applications/"),bi=b.path.hasPrefix("/Applications/")
            return ai != bi ? ai:a.path<b.path
        }.filter {app in seen.insert(Bundle(url:app)?.bundleIdentifier ?? app.standardizedFileURL.path).inserted}
        return installed.sorted {
            $0.deletingPathExtension().lastPathComponent.localizedStandardCompare($1.deletingPathExtension().lastPathComponent) == .orderedAscending
        }
    }
    func openWith(_ application: URL) {
        let urls = pane.selectionURLs
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.open(urls, withApplicationAt: application, configuration: .init()) { _, failure in
            if let failure { DispatchQueue.main.async { self.error = failure.localizedDescription } }
        }
    }
    func unusedURL(_ name: String, in folder: URL) -> URL {
        let base = folder.appendingPathComponent(name)
        var result = base; var index = 2
        while FileManager.default.fileExists(atPath: result.path) {
            let ext = base.pathExtension
            result = folder.appendingPathComponent(base.deletingPathExtension().lastPathComponent + " \(index)" + (ext.isEmpty ? "" : "." + ext))
            index += 1
        }
        return result
    }
    func compressSelection() {
        let urls = pane.selectionURLs
        guard !urls.isEmpty else { return }
        let folder = pane.path
        let output = unusedURL(urls.count == 1 ? urls[0].lastPathComponent + ".zip" : "归档.zip", in: folder)
        run {
            // Reserve the destination before invoking zip; never update an existing archive.
            try Data().write(to: output, options: .withoutOverwriting)
            let staging = folder.appendingPathComponent(".轻舟压缩-" + UUID().uuidString + ".zip")
            do {
                let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
                process.currentDirectoryURL = folder
                process.arguments = ["-q", "-r", "-y", staging.path, "--"] + urls.map { "./" + $0.lastPathComponent }
                let log = Pipe(); process.standardError = log; process.standardOutput = FileHandle.nullDevice
                try process.run()
                let data = log.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
                guard process.terminationStatus == 0 else { throw NSError(domain: "FolderDesk", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "压缩失败：" + (String(data: data, encoding: .utf8) ?? "未知错误")]) }
                try FileManager.default.removeItem(at: output)
                try FileManager.default.moveItem(at: staging, to: output)
            } catch {
                try? FileManager.default.removeItem(at: staging)
                try? FileManager.default.removeItem(at: output)
                throw error
            }
        }
    }
    func makeAliases() {
        let urls = pane.selectionURLs; let folder = pane.path
        guard !urls.isEmpty else { return }
        // Generate unique names on the main actor; write standard Finder bookmark files.
        let jobs = urls.map { ($0, unusedURL($0.lastPathComponent + " 替身", in: folder)) }
        run {
            for (source, destination) in jobs {
                let data = try source.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
                guard !FileManager.default.fileExists(atPath: destination.path) else { throw CocoaError(.fileWriteFileExists) }
                try URL.writeBookmarkData(data, to: destination)
            }
        }
    }
    func shareSelection() {
        let urls = pane.selectionURLs
        guard !urls.isEmpty, let view = NSApp.keyWindow?.contentView else { return }
        let picker = NSSharingServicePicker(items: urls)
        sharingPicker = picker
        picker.show(relativeTo: NSRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1), of: view, preferredEdge: .minY)
    }
    func editTags() {
        let urls = pane.selectionURLs
        guard let first = urls.first else { return }
        let existing = (try? first.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
        guard let text = ask("标签（逗号分隔，留空清除所选项目标签）", value: existing.joined(separator: ", ")) else { return }
        let tags = Array(Set(text.replacingOccurrences(of: "，", with: ",").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })).sorted()
        run { for url in urls { try (url as NSURL).setResourceValue(tags, forKey: .tagNamesKey) } }
    }
    func setLabel(_ number: Int) {
        let urls = pane.selectionURLs
        run { for url in urls { try (url as NSURL).setResourceValue(NSNumber(value: number), forKey: .labelNumberKey) } }
    }
    func setDesktopPicture(_ url: URL) {
        guard let screen = NSApp.keyWindow?.screen ?? NSScreen.main else { return }
        do { try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [:]) }
        catch { self.error = error.localizedDescription }
    }
    @Published var restoreTabs = UserDefaults.standard.object(forKey: "restoreTabs") as? Bool ?? true {
        didSet { UserDefaults.standard.set(restoreTabs, forKey: "restoreTabs") }
    }
    func connect(_ tab: DeskTab) {
        tab.left.onNavigate = { [weak self] in self?.saveSession() }
        tab.right.onNavigate = { [weak self] in self?.saveSession() }
    }
    func saveSession() {
        guard started, !restoring else { return }
        DeskWindows.shared.saveWindows()
        guard !isDetachedWindow else {return}
        UserDefaults.standard.set(tabs.map { [$0.left.path.path, $0.right.path.path] }, forKey: "openTabs")
        UserDefaults.standard.set(tabIndex, forKey: "activeTab")
    }

    @Published var active = 0
    @Published var dual = false
    @Published var busy = false
    @Published var favorites: [String] = UserDefaults.standard.stringArray(forKey: "favorites") ?? []
    @Published var favoriteNames: [String: String] = UserDefaults.standard.dictionary(forKey: "favoriteNames") as? [String: String] ?? [:]
    @Published var error: String?
    var pane: Pane { active == 0 ? left : right }
    func saveFavorite() {
        let p = pane.path.path
        if !favorites.contains(p) { favorites.append(p); persist() }
    }
    func persist() { UserDefaults.standard.set(favorites, forKey: "favorites"); UserDefaults.standard.set(favoriteNames, forKey: "favoriteNames") }
    func renameFavorite(_ path: String) {
        let current = favoriteNames[path] ?? URL(fileURLWithPath: path).lastPathComponent
        guard let name = ask("重命名收藏（不会修改文件夹或路径）", value: current), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        favoriteNames[path] = name; persist()
    }
    func closeActiveTabOrWindow() {
        if EditorWorkspace.shared.hasActiveWindow || NSApp.keyWindow?.title == "录屏 — 轻舟文件" {NSApp.keyWindow?.performClose(nil);return}
        if NSApp.keyWindow === PicturePreview.shared.window || NSApp.keyWindow is QLPreviewPanel { NSApp.keyWindow?.orderOut(nil); return }
        if tabs.count > 1 { closeTab(tabs[tabIndex].id) } else { NSApp.keyWindow?.performClose(nil) }
    }
    func chooseFolder() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.prompt = L("打开文件夹")
        if panel.runModal() == .OK, let url = panel.url { pane.navigate(url) }
    }
    func ask(_ title: String, value: String, selection: NSRange? = nil) -> String? {
        let alert = NSAlert(); alert.messageText = L(title)
        let field = FilenameTextField(string: value); field.nameSelection = selection; field.frame = NSRect(x:0,y:0,width:320,height:26)
        alert.accessoryView = field; alert.addButton(withTitle: L("确定")); alert.addButton(withTitle: L("取消"))
        alert.window.initialFirstResponder = field
        alert.icon = NSApp.applicationIconImage
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }
    func confirm(_ title: String, detail: String) -> Bool {
        let a = NSAlert(); a.messageText = L(title); a.informativeText = L(detail)
        a.addButton(withTitle:L("取消")); a.addButton(withTitle:L("确认"))
        return a.runModal() == .alertSecondButtonReturn
    }
    func run(initialUndo: [FileUndoStep] = [], completion: @escaping () -> Void = {}, _ job: @escaping () throws -> Void) {
        guard FileOperationJournal.shared.control == nil else {error="另一个窗口正在处理文件，请等待完成。";return}
        busy = true
        let control=FileOperationControl(); operationControl=control
        FileOperationJournal.shared.begin(control,seed:initialUndo)
        DispatchQueue.global(qos: .userInitiated).async {
            var message: String?
            do { try job() } catch { message = error.localizedDescription }
            let undo=FileOperationJournal.shared.finish()
            DispatchQueue.main.async {
                self.operationControl=nil
                if !undo.isEmpty {self.undoBatches.append(undo);if self.undoBatches.count > 30 {self.undoBatches.removeFirst()}}
                self.busy = false; self.error = message
                self.left.refresh(); self.right.refresh(); self.pane.notify(message == nil ? L("操作完成"):L("操作未完成，请查看错误提示")); completion()
            }
        }
    }
    func newFolder() {
        guard let name = ask("新建文件夹", value:"新建文件夹") else { return }
        guard safeName(name) else { error = L("名称不能为空，也不能含 /、: 或使用 .、.."); return }
        let dst = pane.path.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: dst.path) else { error = L("同名项目已存在，不会覆盖。"); return }
        run { try FileManager.default.createDirectory(at:dst, withIntermediateDirectories:false) }
    }
    func renameItem(_ src:URL,to name:String) {
        guard name != src.lastPathComponent else {return}
        guard safeName(name) else {error=L("名称无效");return}
        let dst=src.deletingLastPathComponent().appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath:dst.path) else {error=L("同名项目已存在，不会覆盖。");return}
        run {try FileManager.default.moveItem(at:src,to:dst);FileOperationJournal.shared.add([FileUndoStep(dst,to:src)])}
    }
    func rename() {
        if pane.selections.count > 1 {batchRename();return}
        guard pane.selections.count == 1 else { error = L("请只选择一个项目进行重命名"); return }
        guard let src = pane.selected else { return }
        let info = try? src.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        let selection = filenameSelectionRange(src, directory: info?.isDirectory == true, package: info?.isPackage == true)
        guard let name = ask("重命名", value: src.lastPathComponent, selection: selection), name != src.lastPathComponent else { return }
        guard safeName(name) else { error = L("名称无效"); return }
        let dst = src.deletingLastPathComponent().appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: dst.path) else { error = L("同名项目已存在，不会覆盖。"); return }
        run { try FileManager.default.moveItem(at:src,to:dst); FileOperationJournal.shared.add([FileUndoStep(dst,to:src)]) }
    }
    func batchRename() {
        let urls=pane.selectionURLs
        guard urls.count>1 else {return}
        guard let prefix=ask("批量重命名：统一名称（自动加编号，保留后缀）",value:"图片"),safeName(prefix) else {return}
        guard let numberText=ask("起始编号",value:"1"),let first=Int(numberText),first>=0,first<=Int.max-urls.count else {return}
        var jobs:[(URL,URL)]=[];var targets=Set<String>()
        for (offset,src) in urls.enumerated() {
            let info=try? src.resourceValues(forKeys:[.isDirectoryKey,.isPackageKey])
            let ext=(info?.isDirectory == true && info?.isPackage != true) ? "":src.pathExtension
            let name=prefix+"_"+String(format:"%03ld",first+offset)+(ext.isEmpty ? "":"."+ext)
            let dst=src.deletingLastPathComponent().appendingPathComponent(name)
            guard targets.insert(dst.path.lowercased()).inserted else {error=L("生成的名称重复，请修改统一名称或编号。");return}
            if dst == src {continue}
            guard !FileManager.default.fileExists(atPath:dst.path) else {error=L("目标名称已存在，不会覆盖：")+name;return}
            jobs.append((src,dst))
        }
        guard !jobs.isEmpty else {return}
        let preview=jobs.prefix(8).map {$0.0.lastPathComponent+" → "+$0.1.lastPathComponent}.joined(separator:"\n")
        guard confirm("确认批量重命名？",detail:LF("共 {0} 项，按当前显示顺序编号；保留文件后缀。\n\n{1}",jobs.count,preview)) else {return}
        let planned=jobs
        run {
            var completed:[(URL,URL)]=[]
            do {
                for (src,dst) in planned {
                    if FileOperationJournal.shared.control?.cancelled == true {throw CocoaError(.userCancelled)}
                    try FileManager.default.moveItem(at:src,to:dst);completed.append((src,dst))
                }
            } catch {
                for (src,dst) in completed.reversed() {
                    do {try FileManager.default.moveItem(at:dst,to:src)}
                    catch {FileOperationJournal.shared.add([FileUndoStep(dst,to:src)])}
                }
                throw error
            }
            FileOperationJournal.shared.add(completed.map {FileUndoStep($0.1,to:$0.0)})
        }
    }
    private var cutClipboardChange: Int?
    private var cutURLs: [URL] = []
    func copySelection() {
        cutClipboardChange = nil; cutURLs = []
        let urls = pane.selectionURLs
        guard !urls.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(urls.map { $0 as NSURL })
        pane.status = LF("已复制 {0} 个项目，可前往目标文件夹粘贴", urls.count)
        pane.notify(pane.status)
    }
    func cutSelection() {
        let urls = pane.selectionURLs
        guard !urls.isEmpty else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects(urls.map { $0 as NSURL })
        cutURLs = urls; cutClipboardChange = NSPasteboard.general.changeCount
        pane.status = LF("已剪切 {0} 项；粘贴并确认后才会移动", urls.count)
        pane.notify(LF("已剪切 {0} 项，等待粘贴；原文件暂未移动", urls.count))
    }
    func showProperties() {
        let urls = pane.selectionURLs
        guard !urls.isEmpty else { return }
        let alert = NSAlert(); alert.messageText = L("文件属性")
        if urls.count == 1, let url = urls.first {
            let info = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey])
            let size = info?.isDirectory == true ? "文件夹（未统计内部大小）" : ByteCountFormatter.string(fromByteCount: Int64(info?.fileSize ?? 0), countStyle: .file)
            alert.informativeText = "名称：\(url.lastPathComponent)\n大小：\(size)\n修改时间：\(info?.contentModificationDate?.formatted() ?? "未知")\n路径：\(url.path)"
        } else { alert.informativeText = "选中 \(urls.count) 个项目\n" + urls.map(\.lastPathComponent).prefix(20).joined(separator: "\n") }
        alert.addButton(withTitle: L("好")); alert.runModal()
    }
    func pasteFiles() {
        let urls = (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else { error = L("剪贴板里没有可粘贴的文件"); return }
        let shouldMove = cutClipboardChange == NSPasteboard.general.changeCount && urls == cutURLs
        transferItems(urls, to: pane.path, move: shouldMove)
        if shouldMove && busy { cutClipboardChange = nil; cutURLs = [] }
    }
    func transfer(move: Bool) {
        let urls = pane.selectionURLs
        guard !urls.isEmpty else { return }
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.prompt = move ? "移动到这里" : "复制到这里"
        panel.directoryURL = (active == 0 ? right : left).path
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        transferItems(urls, to: folder, move: move)
    }
    func transferItems(_ urls: [URL], to folder: URL, move: Bool) {
        var targets = Set<String>()
        var duplicates = false
        var batchChoice:Int?
        var jobs: [(source: URL, destination: URL, replace: Bool)] = []
        func duplicateURL(_ src: URL) -> URL {
            let values = try? src.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            let isFolder = values?.isDirectory == true && values?.isPackage != true
            let ext = isFolder ? "" : src.pathExtension
            let stem = isFolder || ext.isEmpty ? src.lastPathComponent : src.deletingPathExtension().lastPathComponent
            var number = 1
            while true {
                let suffix = number == 1 ? " 副本" : " 副本 \(number)"
                let name = stem + suffix + (ext.isEmpty ? "" : "." + ext)
                let candidate = folder.appendingPathComponent(name)
                if !FileManager.default.fileExists(atPath: candidate.path), !targets.contains(name.lowercased()) { return candidate }
                number += 1
            }
        }
        for src in urls {
            var dst = folder.appendingPathComponent(src.lastPathComponent)
            let source = canonicalFilePath(src)
            let destination = canonicalFilePath(dst)
            var replace = false
            if destination == source {
                if move { continue }
                dst = duplicateURL(src); duplicates = true
            } else if destination.hasPrefix(source + "/") {
                error = L("不能把文件夹复制或移动到它自己的内部，请选择其他位置。"); return
            } else {
                let exists = FileManager.default.fileExists(atPath: dst.path)
                let reserved = targets.contains(dst.lastPathComponent.lowercased())
                if exists || reserved {
                    let canReplace=exists && !reserved && !source.hasPrefix(destination + "/")
                    let decision:(choice:Int,applyAll:Bool)
                    if let saved=batchChoice, saved == 1 || canReplace {decision=(saved,true)}
                    else {decision=chooseConflict(src,destination:dst,canReplace:canReplace)}
                    let choice=decision.choice
                    if decision.applyAll && choice != 0 {batchChoice=choice}
                    if choice == 0 { return }
                    if choice == 1 { dst = duplicateURL(src); duplicates = true }
                    else { replace = true }
                }
            }
            targets.insert(dst.lastPathComponent.lowercased())
            jobs.append((src, dst, replace))
        }
        guard !jobs.isEmpty else { pane.status = L("所选项目已经在此文件夹，无需移动"); return }
        let conflictNote = batchChoice.map { $0 == 2 ? "\n本批次后续重名项目全部覆盖。":"\n本批次后续重名项目全部生成副本。" } ?? ""
        let examples = jobs.prefix(5).map { $0.destination.lastPathComponent + ($0.replace ? "（覆盖）" : "") }.joined(separator: "\n")
        let duplicateOnly = duplicates && !move && !jobs.contains { $0.replace }
        if !duplicateOnly || promptBeforeDuplicate {
        guard confirm(duplicateOnly ? "已有同名项目，将生成副本" : (move ? "移动所选项目？" : "复制所选项目？"), detail: LF("共 {0} 个项目\n→ {1}\n\n生成名称：\n{2}\n\n大文件可能需要等待。", jobs.count, folder.path, examples) + conflictNote) else { return }
        if duplicateOnly { promptBeforeDuplicate = false }
        }
        let plannedJobs = jobs
        run {
            for job in plannedJobs {
                try performFileTransfer(source: job.source, destination: job.destination, move: move, replace: job.replace)
            }
        }
    }
    func chooseConflict(_ source: URL, destination: URL, canReplace: Bool) -> (choice:Int,applyAll:Bool) {
        let alert = NSAlert(); alert.messageText = L("目标已有同名项目")
        alert.informativeText = LF("名称：{0}\n目标：{1}\n\n生成副本会自动增加名称后缀。", destination.lastPathComponent, destination.deletingLastPathComponent().path) + (canReplace ? L("\n覆盖会替换目标同名项目；文件夹为整体替换，不合并。旧项目将尝试移入废纸篓。") : L("\n此名称已被本批次其他项目使用，或目标包含源项目，不能覆盖，请生成副本。"))
        alert.addButton(withTitle: L("取消"))
        alert.addButton(withTitle: L("生成副本"))
        if canReplace { alert.addButton(withTitle: L("覆盖")) }
        alert.showsSuppressionButton=true
        alert.suppressionButton?.title=L("本批次后续重名项目全部按此选择处理")
        alert.suppressionButton?.state = .on
        let response = alert.runModal()
        let all=alert.suppressionButton?.state == .on
        if response == .alertSecondButtonReturn { return (1,all) }
        if response == .alertThirdButtonReturn && canReplace { return (2,all) }
        return (0,false)
    }
    func trash() {trashURLs(pane.selectionURLs)}
    func trashPreviewImage() {
        guard let url=PicturePreview.shared.current else {return}
        trashURLs([url]) {
            if !FileManager.default.fileExists(atPath:url.path) {PicturePreview.shared.didTrash(url)}
        }
    }
    func trashURLs(_ urls:[URL], completion:@escaping ()->Void = {}) {
        guard !urls.isEmpty, !busy else { return }
        let home=FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let hardBlocked:Set<String>=[home,home+"/Library",home+"/Library/CloudStorage",home+"/.Trash","/System","/Library","/"]
        if urls.contains(where:{hardBlocked.contains($0.standardizedFileURL.path)}) {
            let alert=NSAlert();alert.messageText=L("不能删除此项目")
            alert.informativeText=L("主目录、资源库、云盘目录、废纸篓和系统目录不能移到废纸篓，已取消，未删除任何项目。")
            alert.addButton(withTitle:L("好"));alert.runModal();return
        }
        let protectedNames:Set<String>=[".Trash",".DS_Store",".SynologyDrive",".CloudStorage"]
        let protected=urls.filter { url in
            let name=url.lastPathComponent
            if name.hasPrefix(".") || protectedNames.contains(name) || url.path.contains("/Library/") {return true}
            let values=try? url.resourceValues(forKeys:[.isHiddenKey])
            return values?.isHidden == true
        }
        if !protected.isEmpty {
            let names=protected.prefix(10).map(\.lastPathComponent).joined(separator:"\n")
            let detail="共 \(urls.count) 个项目，其中 \(protected.count) 个是隐藏、系统或同步配置文件：\n"+names+"\n\n删除这类文件可能导致群晖同步或应用异常。项目会移到废纸篓，可在废纸篓中恢复。确定继续吗？"
            guard confirm("删除隐藏或系统文件？",detail:detail) else {return}
        } else if promptBeforeTrash {
            guard confirm("移到废纸篓？", detail: LF("共 {0} 个项目，可在废纸篓中找回。\n确认后，之后删除将直接移到废纸篓；可在设置中重新开启提示。", urls.count)) else { return }
            promptBeforeTrash = false
        }
        busy = true
        NSWorkspace.shared.recycle(urls) { mapping, failure in
            DispatchQueue.main.async {
                let remaining = urls.filter { mapping[$0] == nil && FileManager.default.fileExists(atPath: $0.path) }
                let nativeUndo=mapping.map { FileUndoStep($0.value,to:$0.key) }
                if remaining.isEmpty {
                    if !nativeUndo.isEmpty {self.undoBatches.append(nativeUndo)}
                    self.busy = false; self.left.refresh(); self.right.refresh(); completion()
                } else {
                    self.run(initialUndo: nativeUndo, completion:completion) { for url in remaining { let trash=try moveToUserTrash(url);FileOperationJournal.shared.add([FileUndoStep(trash,to:url)]) } }
                }
            }
        }
    }
    func preview() {
        guard let url = pane.selected else { return }
        if PicturePreview.shared.extensions.contains(url.pathExtension.lowercased()) {
            PicturePreview.shared.toggle(url, siblings: pane.visible.filter { !$0.directory }.map(\.url))
        } else { FilePreview.shared.toggle(url) }
    }
}

// Read-only thumbnail pipeline. Never writes icons, xattrs, or source files.
final class ThumbnailStore {
    static let shared = ThumbnailStore()
    private let queue: OperationQueue = {
        let q = OperationQueue(); q.maxConcurrentOperationCount = 3; q.qualityOfService = .utility; return q
    }()
    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>(); c.countLimit = 256; c.totalCostLimit = 96 * 1024 * 1024; return c
    }()
    private final class CoverChoice: NSObject {
        let url: URL?
        init(_ url: URL?) { self.url = url }
    }
    private let covers: NSCache<NSString, CoverChoice> = {
        let c = NSCache<NSString, CoverChoice>(); c.countLimit = 256; return c
    }()
    private var coverChecked: [String: Date] = [:]
    private let coverLock = NSLock()
    private let cloudPolicyLock = NSLock()
    private var cloudReadPolicy: [String: Bool] = UserDefaults.standard.dictionary(forKey: "cloudReadPolicy") as? [String: Bool] ?? [:]
    func setCloudReadAllowed(_ allowed: Bool, for urls: [URL]) {
        cloudPolicyLock.lock()
        for url in urls { cloudReadPolicy[url.standardizedFileURL.path] = allowed }
        let snapshot = cloudReadPolicy
        cloudPolicyLock.unlock()
        UserDefaults.standard.set(snapshot, forKey: "cloudReadPolicy")
    }
    private func cloudReadBlocked(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        cloudPolicyLock.lock(); defer { cloudPolicyLock.unlock() }
        let match = cloudReadPolicy.filter { path == $0.key || path.hasPrefix($0.key + "/") }.max { $0.key.count < $1.key.count }
        return match?.value == false
    }
    private let videoExtensions: Set<String> = ["mp4","mov","m4v","avi","mkv"]
    enum ThumbState {case ok,noImage,cloudUnavailable,failed}
    private let stateLock=NSLock()
    private var states:[String:ThumbState]=[:]
    private var failures:[String]=[]
    private var diskPruneStarted=false
    func lastState(for path:String)->ThumbState? {
        stateLock.lock();defer {stateLock.unlock()}
        return states[path]
    }
    func recentFailures()->[String] {
        stateLock.lock();defer {stateLock.unlock()}
        return failures
    }
    private func recordState(_ state:ThumbState,for path:String,failure:String?=nil) {
        stateLock.lock()
        states[path]=state
        if states.count > 1024 {states.removeAll(keepingCapacity:true);states[path]=state}
        if let failure {
            failures.append("\(ISO8601DateFormatter().string(from:Date())) \(path) — \(failure)")
            if failures.count > 50 {failures.removeFirst(failures.count-50)}
        }
        stateLock.unlock()
    }
    func isCloudDataless(_ url:URL)->Bool {
        var fileState=stat()
        return lstat(url.path,&fileState) == 0 && fileState.st_flags & UInt32(SF_DATALESS) != 0
    }
    var diskCacheDirectory:URL? {
        FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask).first?
            .appendingPathComponent("local.jiao.folderdesk",isDirectory:true)
            .appendingPathComponent("Thumbnails",isDirectory:true)
    }
    private func diskFile(forKey key:String)->URL? {
        guard let dir=diskCacheDirectory else {return nil}
        let hash=SHA256.hash(data:Data(key.utf8)).map {String(format:"%02x",$0)}.joined()
        return dir.appendingPathComponent(hash+".jpg")
    }
    func diskCacheStats()->(count:Int,bytes:Int64) {
        guard let dir=diskCacheDirectory,
              let urls=try? FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:[.fileSizeKey],options:[.skipsHiddenFiles]) else {return (0,0)}
        var bytes:Int64=0
        for url in urls {bytes += Int64((try? url.resourceValues(forKeys:[.fileSizeKey]))?.fileSize ?? 0)}
        return (urls.count,bytes)
    }
    private func pruneDiskCacheOnce() {
        stateLock.lock()
        if diskPruneStarted {stateLock.unlock();return}
        diskPruneStarted=true;stateLock.unlock()
        guard let dir=diskCacheDirectory else {return}
        DispatchQueue.global(qos:.utility).async {
            guard let urls=try? FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:[.fileSizeKey,.contentModificationDateKey],options:[.skipsHiddenFiles]) else {return}
            var items:[(url:URL,size:Int64,date:Date)]=urls.map { url in
                let values=try? url.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey])
                return (url,Int64(values?.fileSize ?? 0),values?.contentModificationDate ?? .distantPast)
            }
            var total=items.reduce(Int64(0)) {$0+$1.size}
            guard items.count > 2000 || total > 500*1024*1024 else {return}
            items.sort {$0.date < $1.date}
            var remaining=items.count
            for item in items {
                if remaining <= 2000 && total <= 500*1024*1024 {break}
                if (try? FileManager.default.removeItem(at:item.url)) != nil {
                    total -= item.size;remaining -= 1
                }
            }
        }
    }
    private func writeDiskCache(_ image:NSImage,forKey key:String) {
        guard let file=diskFile(forKey:key),let dir=diskCacheDirectory else {return}
        DispatchQueue.global(qos:.utility).async {
            guard let tiff=image.tiffRepresentation,let rep=NSBitmapImageRep(data:tiff),
                  let data=rep.representation(using:.jpeg,properties:[.compressionFactor:0.82]) else {return}
            try? FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            try? data.write(to:file,options:.atomic)
        }
    }
    func clearMemoryCache() {
        cache.removeAllObjects();covers.removeAllObjects()
        coverLock.lock();coverChecked.removeAll();coverLock.unlock()
    }
    func clearCache() {
        cache.removeAllObjects();covers.removeAllObjects()
        coverLock.lock();coverChecked.removeAll();coverLock.unlock()
        stateLock.lock();states.removeAll();stateLock.unlock()
        if let dir=diskCacheDirectory {try? FileManager.default.removeItem(at:dir)}
    }
    private let imageExtensions: Set<String> = ["jpg","jpeg","png","heic","heif","tif","tiff","webp","gif","bmp","psd"]
    private func coverScore(_ url:URL)->Int {
        let stem=url.deletingPathExtension().lastPathComponent.lowercased()
        let name=url.lastPathComponent.lowercased()
        var score=0
        if stem == "f" {score += 1000}
        if name.contains("主图") || name.contains("cover") || name.contains("front") {score += 300}
        if name.contains("详情") {score -= 300}
        if name.contains("尺码") {score -= 250}
        if name.contains("表格") {score -= 250}
        if name.contains("包装") {score -= 200}
        if name.contains("吊牌") {score -= 200}
        if name.contains("说明") {score -= 200}
        switch url.pathExtension.lowercased() {
        case "jpg","jpeg","png": score += 50
        case "heic","heif","webp": score += 20
        case "psd","tif","tiff": score -= 100
        default: break
        }
        return score
    }
    private func isCoverImage(_ url:URL)->Bool {
        guard imageExtensions.contains(url.pathExtension.lowercased()),
              let values=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]) else {return false}
        return values.isRegularFile == true && values.isSymbolicLink != true
    }
    private func source(for item: Entry) -> URL? {
        if !item.directory { return item.url }
        guard !item.package else { return nil }
        var folderURL = item.url
        folderURL.removeAllCachedResourceValues()
        let folderValues = try? folderURL.resourceValues(forKeys: [.contentModificationDateKey,.isSymbolicLinkKey])
        guard folderValues?.isSymbolicLink != true else { return nil }
        let manualCovers=UserDefaults.standard.dictionary(forKey:"manualFolderCovers") as? [String:String] ?? [:]
        if let manualName=manualCovers[item.url.standardizedFileURL.path] {
            let manual=item.url.appendingPathComponent(manualName)
            if isCoverImage(manual) {return manual}
        }
        let folderKey = folderValues?.contentModificationDate.map { "\(item.url.path)|\($0.timeIntervalSince1970)" as NSString }
        coverLock.lock(); let checked = coverChecked[item.url.path] ?? .distantPast; coverLock.unlock()
        if Date().timeIntervalSince(checked) < 3, let key = folderKey, let cached = covers.object(forKey:key) { return cached.url }
        coverLock.lock(); coverChecked[item.url.path] = Date(); if coverChecked.count > 512 { coverChecked.removeAll(keepingCapacity: true) }; coverLock.unlock()
        guard let urls = try? FileManager.default.contentsOfDirectory(at: item.url,
                includingPropertiesForKeys: [.isRegularFileKey,.isSymbolicLinkKey,.isDirectoryKey], options: [.skipsHiddenFiles]) else { return nil }
        var scored:[(url:URL,score:Int)]=[]
        var mainSubfolders:[URL]=[]
        var checkedCount=0
        for url in urls {
            let isF=url.deletingPathExtension().lastPathComponent.lowercased() == "f"
            if checkedCount >= 400 && !isF {continue}
            checkedCount += 1
            if isCoverImage(url) {scored.append((url,coverScore(url)));continue}
            let values=try? url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            if values?.isDirectory == true && values?.isSymbolicLink != true &&
               ["主图","成品-主图","成品主图"].contains(url.lastPathComponent) {mainSubfolders.append(url)}
        }
        let hasTopF=scored.contains {$0.url.deletingPathExtension().lastPathComponent.lowercased() == "f"}
        if !hasTopF {
            for subfolder in mainSubfolders {
                let subURLs=(try? FileManager.default.contentsOfDirectory(at:subfolder,
                    includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey],options:[.skipsHiddenFiles])) ?? []
                for url in subURLs.prefix(200) where isCoverImage(url) {
                    scored.append((url,600+coverScore(url)))
                }
            }
        }
        scored.sort { a,b in
            if a.score != b.score {return a.score > b.score}
            let order=a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent)
            return order == .orderedSame ? a.url.lastPathComponent < b.url.lastPathComponent : order == .orderedAscending
        }
        if let key = folderKey { covers.setObject(CoverChoice(scored.first?.url),forKey:key) }
        return scored.first?.url
    }
    // A lock protects the completion against the timeout's late callback.
    private final class ResultBox {
        let lock = NSLock(); var image: NSImage?; var finished = false
    }
    private final class CancellationFlag {
        private let lock = NSLock(); private var value = false
        private var coordinator: NSFileCoordinator?
        func attach(_ next: NSFileCoordinator) {
            lock.lock(); coordinator = next; let shouldCancel = value; lock.unlock()
            if shouldCancel { next.cancel() }
        }
        func cancel() {
            lock.lock(); value = true; let active = coordinator; lock.unlock()
            active?.cancel()
        }
        var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    }
    func image(for item: Entry, allowCloudContent: Bool = true) async -> NSImage? {
        let flag = CancellationFlag()
        return await withTaskCancellationHandler(operation: {
          await withCheckedContinuation { continuation in
            queue.addOperation {
                self.pruneDiskCacheOnce()
                guard !flag.cancelled, var url = self.source(for: item) else {
                    if !flag.cancelled {self.recordState(.noImage,for:item.url.path,failure:"无可用封面图片")}
                    continuation.resume(returning:nil); return
                }
                url.removeAllCachedResourceValues()
                guard let v = try? url.resourceValues(forKeys: [.fileSizeKey,.contentModificationDateKey,.isRegularFileKey,.isSymbolicLinkKey]),
                      v.isRegularFile == true, v.isSymbolicLink != true else {
                    self.recordState(.failed,for:item.url.path,failure:"封面文件不可读")
                    continuation.resume(returning:nil); return
                }
                let key = "\(url.path)|\(v.fileSize ?? 0)|\(v.contentModificationDate?.timeIntervalSince1970 ?? 0)" as NSString
                if let image = self.cache.object(forKey:key) {
                    self.recordState(.ok,for:item.url.path)
                    continuation.resume(returning:flag.cancelled ? nil : image); return
                }
                // Disk cache first: a saved cover still shows when cloud sync is down.
                if let file=self.diskFile(forKey:key as String),let image=NSImage(contentsOf:file) {
                    self.cache.setObject(image,forKey:key,cost:Int(image.size.width * image.size.height * 4))
                    self.recordState(.ok,for:item.url.path)
                    continuation.resume(returning:flag.cancelled ? nil : image); return
                }
                // Explicit Free Up Space wins over automatic thumbnail downloading.
                if (!allowCloudContent || self.cloudReadBlocked(url)) && self.isCloudDataless(url) {
                    self.recordState(.cloudUnavailable,for:item.url.path,failure:"云端文件未下载，已阻止读取")
                    continuation.resume(returning:nil); return
                }
                var result: NSImage?
                if self.imageExtensions.contains(url.pathExtension.lowercased()) {
                    // Coordinate File Provider reads; this can cache a requested cloud image locally.
                    // Downsample directly; avoid relying on Quick Look's cloud placeholder thumbnail.
                    let coordinator = NSFileCoordinator(); flag.attach(coordinator)
                    var readError: NSError?
                    if !flag.cancelled {
                        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &readError) { readable in
                            guard !flag.cancelled else { return }
                            let options = [kCGImageSourceShouldCache: false] as CFDictionary
                            if let source = CGImageSourceCreateWithURL(readable as CFURL, options),
                               let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                                  kCGImageSourceCreateThumbnailWithTransform: true,
                                  kCGImageSourceThumbnailMaxPixelSize: 512,
                                  kCGImageSourceShouldCacheImmediately: true
                               ] as CFDictionary) {
                                result = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                            }
                        }
                    }
                }
                if result == nil && self.videoExtensions.contains(url.pathExtension.lowercased()) && !flag.cancelled {
                    let coordinator=NSFileCoordinator();flag.attach(coordinator)
                    var readError:NSError?
                    coordinator.coordinate(readingItemAt:url,options:.withoutChanges,error:&readError) { readable in
                        guard !flag.cancelled else {return}
                        let generator=AVAssetImageGenerator(asset:AVURLAsset(url:readable))
                        generator.appliesPreferredTrackTransform=true
                        generator.maximumSize=CGSize(width:512,height:512)
                        // Try a frame beyond the opening title, then the first frame for very short clips.
                        for seconds in [1.0,0.0] {
                            guard result == nil && !flag.cancelled else {break}
                            let box=ResultBox(),done=DispatchSemaphore(value:0)
                            generator.generateCGImagesAsynchronously(forTimes:[NSValue(time:CMTime(seconds:seconds,preferredTimescale:600))]) { _,cg,_,_,_ in
                                box.lock.lock()
                                if !box.finished,let cg {box.image=NSImage(cgImage:cg,size:NSSize(width:cg.width,height:cg.height))}
                                box.lock.unlock();done.signal()
                            }
                            let deadline=Date().addingTimeInterval(20)
                            var completed=false
                            while !flag.cancelled && Date()<deadline {
                                if done.wait(timeout:.now()+0.1) == .success {completed=true;break}
                            }
                            box.lock.lock();box.finished=true;result=box.image;box.lock.unlock()
                            if !completed || flag.cancelled {generator.cancelAllCGImageGeneration()}
                        }
                    }
                }
                var qlTimedOut=false
                if result == nil && !flag.cancelled {
                    let request = QLThumbnailGenerator.Request(fileAt:url, size:CGSize(width:512,height:512), scale:1, representationTypes:.thumbnail)
                    let box = ResultBox(), done = DispatchSemaphore(value:0)
                    QLThumbnailGenerator.shared.generateBestRepresentation(for:request) { representation, _ in
                        box.lock.lock()
                        if !box.finished, let cg = representation?.cgImage {
                            box.image = NSImage(cgImage:cg,size:NSSize(width:cg.width,height:cg.height))
                        }
                        box.lock.unlock(); done.signal()
                    }
                    let timeout = done.wait(timeout:.now() + 8) == .timedOut
                    qlTimedOut=timeout
                    box.lock.lock(); box.finished = true; result = box.image; box.lock.unlock()
                    if timeout || flag.cancelled { QLThumbnailGenerator.shared.cancel(request) }
                }
                if let result, !flag.cancelled {
                    self.cache.setObject(result,forKey:key,cost:Int(result.size.width * result.size.height * 4))
                    self.writeDiskCache(result,forKey:key as String)
                    self.recordState(.ok,for:item.url.path)
                } else if !flag.cancelled {
                    if self.isCloudDataless(url) || url.path.contains("/Library/CloudStorage/") {
                        self.recordState(.cloudUnavailable,for:item.url.path,failure:"云端文件读取失败，同步可能已停用")
                    } else {
                        self.recordState(.failed,for:item.url.path,failure:qlTimedOut ? "Quick Look 缩略图超时" : "缩略图生成失败")
                    }
                }
                continuation.resume(returning:flag.cancelled ? nil : result)
            }
          }
        }, onCancel: { flag.cancel() })
    }

}

// E-commerce material completeness check. Lists directories and reads image
// headers of local files only; never triggers cloud downloads.
func materialCheckReport(folders:[URL])->(summary:String,full:String) {
    let imageExtensions:Set<String>=["jpg","jpeg","png","heic","heif","tif","tiff","webp","gif","bmp","psd"]
    func images(in folder:URL)->[URL] {
        let urls=(try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.isRegularFileKey],options:[.skipsHiddenFiles])) ?? []
        return urls.filter { url in
            imageExtensions.contains(url.pathExtension.lowercased()) &&
            (try? url.resourceValues(forKeys:[.isRegularFileKey]))?.isRegularFile == true
        }
    }
    var problemLines:[String]=[]
    var okCount=0
    for folder in folders {
        var problems:[String]=[]
        guard let urls=try? FileManager.default.contentsOfDirectory(at:folder,
                includingPropertiesForKeys:[.isDirectoryKey,.isPackageKey,.isRegularFileKey],options:[.skipsHiddenFiles]) else {
            problemLines.append(folder.lastPathComponent+"：无法读取文件夹")
            continue
        }
        let topImages=urls.filter { url in
            imageExtensions.contains(url.pathExtension.lowercased()) &&
            (try? url.resourceValues(forKeys:[.isRegularFileKey]))?.isRegularFile == true
        }
        let subfolders=urls.filter { url in
            let values=try? url.resourceValues(forKeys:[.isDirectoryKey,.isPackageKey])
            return values?.isDirectory == true && values?.isPackage != true
        }
        let fImages=topImages.filter {$0.deletingPathExtension().lastPathComponent.lowercased() == "f"}
        if fImages.isEmpty {problems.append("缺 f 图")}
        if topImages.isEmpty {problems.append("顶层没有图片")}
        let mainSubfolders=subfolders.filter {$0.lastPathComponent.contains("主图")}
        let mainNamed=topImages.filter {$0.lastPathComponent.contains("主图")}
        var mainImages=fImages+mainNamed
        for subfolder in mainSubfolders {mainImages += images(in:subfolder)}
        if mainSubfolders.isEmpty && mainNamed.count < 3 {problems.append("缺主图（无主图文件夹，主图命名图片少于 3 张）")}
        if !mainSubfolders.isEmpty && mainSubfolders.allSatisfy({images(in:$0).isEmpty}) {problems.append("主图文件夹为空")}
        let detailSubfolders=subfolders.filter {$0.lastPathComponent.contains("详情")}
        let detailNamed=topImages.filter {$0.lastPathComponent.contains("详情")}
        if detailSubfolders.isEmpty && detailNamed.isEmpty {problems.append("缺详情图")}
        var sizes:Set<String>=[]
        var cloudSkipped=false
        var seenMain:Set<String>=[]
        for url in mainImages where seenMain.insert(url.path).inserted {
            if ThumbnailStore.shared.isCloudDataless(url) {cloudSkipped=true;continue}
            guard let source=CGImageSourceCreateWithURL(url as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary),
                  let props=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [String:Any],
                  let width=props[kCGImagePropertyPixelWidth as String] as? NSNumber,
                  let height=props[kCGImagePropertyPixelHeight as String] as? NSNumber else {continue}
            sizes.insert("\(width.intValue)x\(height.intValue)")
        }
        if sizes.count > 1 {problems.append("主图尺寸不一致（"+sizes.sorted().joined(separator:"、")+"）")}
        if cloudSkipped {problems.append("云端未下载，未检查尺寸")}
        var extensionsByStem:[String:Set<String>]=[:]
        for url in topImages {
            extensionsByStem[url.deletingPathExtension().lastPathComponent.lowercased(),default:[]].insert(url.pathExtension.lowercased())
        }
        let duplicates=extensionsByStem.filter {$0.value.count > 1}.map(\.key).sorted()
        if !duplicates.isEmpty {problems.append("同名不同格式："+duplicates.joined(separator:"、"))}
        if problems.isEmpty {okCount += 1}
        else {problemLines.append(folder.lastPathComponent+"："+problems.joined(separator:"；"))}
    }
    let header="共 \(folders.count) 个文件夹，\(okCount) 个完整，\(problemLines.count) 个有问题"
    let shown=problemLines.prefix(20)
    var summary=header
    if !shown.isEmpty {summary += "\n\n"+shown.joined(separator:"\n")}
    if problemLines.count > shown.count {summary += "\n…其余 \(problemLines.count-shown.count) 个见完整报告"}
    let full=header+(problemLines.isEmpty ? "" : "\n\n"+problemLines.joined(separator:"\n"))
    return (summary,full)
}

func isVideoEntry(_ item: Entry) -> Bool {
    guard !item.directory else { return false }
    let ext=item.url.pathExtension.lowercased()
    return ["mp4","mov","m4v","avi","mkv","webm","mpeg","mpg","mts","m2ts","3gp"].contains(ext) || UTType(filenameExtension:ext)?.conforms(to:.movie) == true
}
@MainActor struct VideoBadge: View {
    let size: CGFloat
    var body: some View {
        HStack(spacing:4) {
            Image(systemName:"play.fill")
            if size >= 48 {Text(L("视频"))}
        }.font(.system(size:max(8,min(13,size*0.09)),weight:.semibold))
            .foregroundColor(.white)
            .padding(.horizontal,size >= 48 ? 7 : 3).padding(.vertical,size >= 48 ? 4 : 2)
            .background(Color.black.opacity(0.78)).clipShape(Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.7),lineWidth:0.7))
            .padding(size >= 48 ? 4 : 1)
            .accessibilityLabel(L("视频"))
    }
}
@MainActor struct FolderCoverIcon:View {
    let cover:NSImage
    let size:CGFloat
    var body:some View {
        ZStack {
            Image(nsImage:NSWorkspace.shared.icon(for:.folder)).resizable().scaledToFit()
                .frame(width:size,height:size)
            Image(nsImage:cover).resizable()
                .aspectRatio(contentMode:cover.size.width/max(1,cover.size.height)<0.9 ? .fit : .fill)
                .frame(width:size*0.81,height:size*0.51).clipped()
                .frame(width:size*0.83,height:size*0.53)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius:size*0.025))
                .overlay(RoundedRectangle(cornerRadius:size*0.025).stroke(Color.white.opacity(0.8),lineWidth:1))
                .offset(y:size*0.060)
        }.frame(width:size,height:size)
    }
}
@MainActor struct CloudBadge: View {
    let size: CGFloat
    var body: some View {
        HStack(spacing:4) {
            Image(systemName:"icloud.and.arrow.down")
            if size >= 48 {Text(L("云端"))}
        }.font(.system(size:max(8,min(13,size*0.09)),weight:.semibold))
            .foregroundColor(.white)
            .padding(.horizontal,size >= 48 ? 7 : 3).padding(.vertical,size >= 48 ? 4 : 2)
            .background(Color.black.opacity(0.78)).clipShape(Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.7),lineWidth:0.7))
            .padding(size >= 48 ? 4 : 1)
            .accessibilityLabel(L("云端文件未下载"))
    }
}
@MainActor struct FileIcon: View {
    let item: Entry
    let size: CGFloat
    var showThumbnails = true
    var showFolderCovers = true
    var readCloudImages = true
    @ThumbnailState private var thumbnail: NSImage? = nil
    @ThumbnailState private var loading=false
    @ThumbnailState private var cloudBadge=false
    @ThumbnailState private var attempted=false
    var body: some View {
        Group {
            if item.directory && !item.package, let cover = thumbnail {
                FolderCoverIcon(cover:cover,size:size)
            } else if ["xls","xlsx","xlsm","xlsb","xlt","xltx","xltm","csv","ods"].contains(item.url.pathExtension.lowercased()) {
                ZStack(alignment:.bottomTrailing) {
                    Image(nsImage:NSWorkspace.shared.icon(forFile:item.url.path)).resizable().scaledToFit()
                    Text("XLS").font(.system(size:max(9,size*0.13),weight:.bold)).foregroundColor(.white)
                        .padding(4).background(Color(red:0.1,green:0.45,blue:0.25)).cornerRadius(3)
                }.frame(width:size,height:size)
            } else if let thumbnail, !item.directory,
                      !["jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "bmp", "tif", "tiff", "psd", "mov", "mp4", "m4v", "avi", "mkv"].contains(item.url.pathExtension.lowercased()) {
                Image(nsImage: thumbnail).resizable().scaledToFit()
                    .padding(size * 0.08)
                    .frame(width: size * 0.78, height: size)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: max(2, size * 0.04)))
                    .overlay(RoundedRectangle(cornerRadius: max(2, size * 0.04)).stroke(Color.gray.opacity(0.5), lineWidth: 1))
                    .shadow(color: .black.opacity(0.16), radius: 2, x: 0, y: 1)
                    .frame(width: size, height: size)
            } else {
                Image(nsImage: thumbnail ?? NSWorkspace.shared.icon(forFile: item.url.path))
                    .resizable().scaledToFit().frame(width: size, height: size)
            }
        }
            .overlay(alignment:.bottomTrailing) {
                if loading && thumbnail == nil {
                    ProgressView().controlSize(.small)
                        .padding(4).background(Color.black.opacity(0.35)).clipShape(Circle())
                        .padding(size >= 48 ? 4 : 1).allowsHitTesting(false)
                } else if cloudBadge && thumbnail == nil {
                    CloudBadge(size:size).allowsHitTesting(false)
                }
            }
            .overlay {
                if isVideoEntry(item) {
                    let imageSize=thumbnail?.size ?? NSSize(width:size,height:size)
                    let factor=min(size/max(1,imageSize.width),size/max(1,imageSize.height))
                    VideoBadge(size:size)
                        .frame(width:imageSize.width*factor,height:imageSize.height*factor,alignment:.bottomTrailing)
                        .allowsHitTesting(false)
                }
            }
            .task(id: "\(item.url.path)|\(showThumbnails)|\(showFolderCovers)|\(readCloudImages)") {
                thumbnail = nil;cloudBadge=false;attempted=false
                guard showThumbnails, !item.directory || showFolderCovers else { loading=false;return }
                while !Task.isCancelled {
                    if thumbnail == nil && !attempted {loading=true}
                    // Re-resolve the cover and stat the source; deletion/replacement invalidates the key.
                    let next = await ThumbnailStore.shared.image(for:item, allowCloudContent: readCloudImages)
                    guard !Task.isCancelled else { return }
                    thumbnail = next;loading=false;attempted=true
                    cloudBadge = next == nil && ThumbnailStore.shared.lastState(for:item.url.path) == .cloudUnavailable
                    do { try await Task.sleep(nanoseconds:4_000_000_000) } catch { return }
                }
            }
    }
}
@MainActor final class FileItemClickView: NSView, NSDraggingSource, NSTextFieldDelegate {
    var fileURL: URL?
    var selectAction: () -> Void = {}
    var openAction: () -> Void = {}
    var requestInlineRename:()->Void = {}
    var renameAction: (String) -> Void = {_ in}
    private static var clickHistory:[URL:TimeInterval]=[:]
    private var lastNameClick:TimeInterval=0
    private var renameOnRelease=false
    private var nameEditor:NSTextField?
    var nameStart:CGFloat=40
    var nameWidth:CGFloat=300
    var dragURLs: () -> [URL] = { [] }
    private var dragStart: NSPoint?
    private var draggingFiles = false
    private var pendingSelection = false
    var isSelected: () -> Bool = { false }
    var receiveFiles: ([URL], Bool) -> Bool = { _,_ in false }
    override init(frame frameRect:NSRect) { super.init(frame:frameRect); registerForDraggedTypes([.fileURL]) }
    required init?(coder:NSCoder) { super.init(coder:coder); registerForDraggedTypes([.fileURL]) }
    override func draggingEntered(_ sender:NSDraggingInfo)->NSDragOperation {
        sender.draggingPasteboard.canReadObject(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) ? (NSEvent.modifierFlags.contains(.command) ? .copy:.move) : []
    }
    override func draggingUpdated(_ sender:NSDraggingInfo)->NSDragOperation { draggingEntered(sender) }
    override func prepareForDragOperation(_ sender:NSDraggingInfo)->Bool { !draggingEntered(sender).isEmpty }
    override func performDragOperation(_ sender:NSDraggingInfo)->Bool {
        let urls=(sender.draggingPasteboard.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL]) ?? []
        return !urls.isEmpty && receiveFiles(urls,NSEvent.modifierFlags.contains(.command))
    }
    var grid = true
    var nameAreaHeight: CGFloat = 54
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let type = NSApp.currentEvent?.type, type == .rightMouseDown || type == .rightMouseUp { return nil }
        if let field=nameEditor,field.frame.contains(point) {return field.hitTest(convert(point,to:field))}
        return super.hitTest(point)
    }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1 {
            dragStart = convert(event.locationInWindow, from:nil)
            let point=dragStart!
            let onName=grid ? point.y<max(26,nameAreaHeight) : point.x>nameStart && point.x<nameWidth
            let elapsed=event.timestamp-(fileURL.flatMap {Self.clickHistory[$0]} ?? 0)
            renameOnRelease=onName && isSelected() && ((elapsed>=0.7 && elapsed<=5) || (grid && elapsed>0 && elapsed<=NSEvent.doubleClickInterval))
            lastNameClick=event.timestamp
            if let url=fileURL {Self.clickHistory[url]=event.timestamp}
            let modifiers=event.modifierFlags.intersection([.command,.shift])
            pendingSelection = isSelected() && modifiers.isEmpty
            if !pendingSelection { selectAction() }
            return
        }
        pendingSelection=false
        guard event.clickCount == 2 else { return }
        renameOnRelease=false;lastNameClick=0
        let point=convert(event.locationInWindow,from:nil)
        if grid && point.y<nameAreaHeight {
            renameOnRelease=true
        } else {openAction()}
    }
    private func beginInlineRename() {
        let request=requestInlineRename
        DispatchQueue.main.async {request()}
    }
    func controlTextDidEndEditing(_ notification:Notification) {
        guard let field=nameEditor else {return}
        let name=field.stringValue
        let cancelled=(notification.userInfo?["NSTextMovement"] as? Int)==NSCancelTextMovement
        field.removeFromSuperview();nameEditor=nil
        if !cancelled {renameAction(name)}
    }
    override func mouseDragged(with event: NSEvent) {
        guard !draggingFiles, let start=dragStart else {return}
        let point=convert(event.locationInWindow,from:nil)
        guard hypot(point.x-start.x,point.y-start.y)>5 else {return}
        let urls=dragURLs();guard !urls.isEmpty else {return}
        draggingFiles=true; pendingSelection=false;renameOnRelease=false
        let items=urls.map {url -> NSDraggingItem in
            let item=NSDraggingItem(pasteboardWriter:url as NSURL)
            item.setDraggingFrame(NSRect(x:point.x,y:point.y,width:48,height:48),contents:NSWorkspace.shared.icon(forFile:url.path));return item
        }
        beginDraggingSession(with:items,event:event,source:self)
    }
    override func mouseUp(with event:NSEvent) {
        if renameOnRelease && !draggingFiles {DispatchQueue.main.async { [weak self] in self?.beginInlineRename() }} else if pendingSelection && !draggingFiles { selectAction() }
        renameOnRelease=false
        pendingSelection=false; dragStart=nil
    }
    func draggingSession(_ session:NSDraggingSession,sourceOperationMaskFor context:NSDraggingContext)->NSDragOperation { [.copy,.move] }
    func draggingSession(_ session:NSDraggingSession,endedAt screenPoint:NSPoint,operation:NSDragOperation) {draggingFiles=false;pendingSelection=false;dragStart=nil}

}
@MainActor struct FileClickSurface: NSViewRepresentable {
    let grid: Bool
    let fileURL: URL
    var isSelected: () -> Bool = { false }
    var receiveFiles: ([URL], Bool) -> Bool = { _,_ in false }
    var dragURLs: () -> [URL] = { [] }
    var nameAreaHeight: CGFloat = 54
    let select: () -> Void
    let open: () -> Void
    var nameStart:CGFloat=40
    var nameWidth:CGFloat=300
    var requestInlineRename:()->Void = {}
    let rename: (String) -> Void
    func makeNSView(context: Context) -> FileItemClickView { let view = FileItemClickView(); view.setAccessibilityElement(false); return view }
    func updateNSView(_ view: FileItemClickView, context: Context) {
        view.requestInlineRename=requestInlineRename;view.nameStart=nameStart;view.nameWidth=nameWidth;view.fileURL = fileURL; view.isSelected = isSelected; view.receiveFiles = receiveFiles; view.dragURLs = dragURLs; view.grid = grid; view.nameAreaHeight = nameAreaHeight; view.selectAction = select; view.openAction = open; view.renameAction = rename
    }
}

@MainActor struct FolderOperationNotice:View {
    @ObservedObject var pane:Pane
    var body:some View {
        if !pane.notice.isEmpty {
            Text(pane.notice).font(.callout).padding(8).frame(maxWidth:.infinity)
                .background(Color.accentColor.opacity(0.12)).accessibilityAddTraits(.updatesFrequently)
        }
    }
}
private struct FileTagMark:View {
    let item:Entry
    var color:Color? {
        switch item.labelNumber {
        case 1:return .gray;case 2:return .green;case 3:return .purple;case 4:return .blue
        case 5:return .yellow;case 6:return .red;case 7:return .orange;default:return nil
        }
    }
    var body:some View {
        if color != nil || !item.tags.isEmpty {
            HStack(spacing:3) {
                if let color {Circle().fill(color).frame(width:10,height:10).overlay(Circle().stroke(Color.white,lineWidth:1))}
                if color == nil && !item.tags.isEmpty {Circle().fill(Color.gray).frame(width:8,height:8)}
            }
                .help(item.tags.isEmpty ? L("颜色标记"):item.tags.joined(separator:", "))
                .accessibilityLabel(item.tags.isEmpty ? L("颜色标记"):item.tags.joined(separator:", "))
        }
    }
}
@MainActor struct FileTile: View {
    let item: Entry
    let selected: Bool
    let grid: Bool
    let iconSize: CGFloat
    var columnName:CGFloat=340
    var columnSize:CGFloat=100
    var columnType:CGFloat=120
    var columnDate:CGFloat=180
    var showExtensions = true
    var showThumbnails = true
    var showFolderCovers = true
    var readCloudImages = true
    var filenameFontSize: CGFloat = 12
    var displayName: String {
        if showExtensions || (item.directory && !item.package) || item.url.pathExtension.isEmpty { return item.name }
        return item.url.deletingPathExtension().lastPathComponent
    }
    var body: some View {
        Group {
            if grid {
                VStack(spacing:0) {
                    FileIcon(item:item,size:iconSize,showThumbnails:showThumbnails,showFolderCovers:showFolderCovers,readCloudImages:readCloudImages)
                        .clipShape(RoundedRectangle(cornerRadius:item.directory ? 0:5))
                        .shadow(color:Color.black.opacity(item.directory ? 0:0.16),radius:2,x:0,y:1)
                        .padding(5)
                        .background(selected ? Color(nsColor:.unemphasizedSelectedContentBackgroundColor):Color.clear,in:RoundedRectangle(cornerRadius:9))
                    HStack(spacing:5) {
                        FileTagMark(item:item)
                        Text(displayName).font(.system(size:filenameFontSize)).lineLimit(2).multilineTextAlignment(.center)
                            .padding(.horizontal,4)
                        .foregroundColor(selected ? .white:.primary)
                        .background(selected ? Color.accentColor:Color.clear,in:RoundedRectangle(cornerRadius:4))
                        .frame(height:max(20, filenameFontSize * 1.2)).help(L("缩略图：双击名称重命名，双击图标打开；列表：双击打开"))
                    }
                }.frame(width:max(100,iconSize+20)).padding(.horizontal,6).padding(.vertical,2)
            } else {
                HStack(spacing:0) {
                    HStack(spacing:8) {
                        FileIcon(item:item,size:item.directory ? iconSize:24,showThumbnails:showThumbnails,showFolderCovers:showFolderCovers,readCloudImages:readCloudImages)
                        FileTagMark(item:item);Text(displayName).font(.system(size:filenameFontSize)).lineLimit(1);Spacer(minLength:0)
                    }.frame(width:columnName,alignment:.leading)
                    Text(item.directory ? "—":ByteCountFormatter.string(fromByteCount:item.bytes,countStyle:.file)).frame(width:columnSize,alignment:.leading).clipped()
                    Text(item.directory ? "文件夹":(item.url.pathExtension.uppercased().isEmpty ? "文件":item.url.pathExtension.uppercased())).frame(width:columnType,alignment:.leading).clipped()
                    Text(item.modified,format:.dateTime.year().month(.twoDigits).day(.twoDigits)).lineLimit(1).frame(width:columnDate,alignment:.leading).clipped()
                }.font(.system(size:filenameFontSize)).padding(.vertical,4)

            }
        }.background(!grid && selected ? Color.accentColor.opacity(0.18) : Color.clear).cornerRadius(4).hoverFeedback()
    }
}
private struct FileGridPositionsKey:PreferenceKey {
    static var defaultValue:[URL:CGPoint]=[:]
    static func reduce(value:inout [URL:CGPoint],nextValue:()->[URL:CGPoint]) {value.merge(nextValue(),uniquingKeysWith:{$1})}
}
@MainActor struct PaneView: View {
    @ThumbnailState private var renamingURL:URL?
    @AppStorage("listColumnName") private var columnName=340.0
    @AppStorage("listColumnSize") private var columnSize=100.0
    @AppStorage("listColumnType") private var columnType=120.0
    @AppStorage("listColumnDate") private var columnDate=180.0
    private var fileGap:Double {pane.folderGap}
    @ObservedObject var pane: Pane
    @ObservedObject var desk: Desk
    let index: Int
    @ThumbnailState private var showFullPath = false
    var breadcrumbs: [(String, URL)] {
        var url = URL(fileURLWithPath: "/")
        return pane.path.pathComponents.map { part in
            if part != "/" { url.appendPathComponent(part) }
            return (part == "/" ? "Macintosh HD" : part, url)
        }
    }
    func copyPath(_ url: URL) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url.path, forType: .string); pane.notify(L("路径已复制")) }
    var synologyBannerVisible: Bool {
        pane.path.path.contains("/Library/CloudStorage/SynologyDrive") &&
        !NSWorkspace.shared.runningApplications.contains {$0.localizedName == "Synology Drive Client"}
    }
    func activate(_ item: Entry) {
        desk.active = index
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if pane.selections.contains(item.url) { pane.selections.remove(item.url) } else { pane.selections.insert(item.url) }
        } else if flags.contains(.shift), let anchor = pane.selectionAnchor,
                  let start = pane.visible.firstIndex(where: { $0.url == anchor }), let end = pane.visible.firstIndex(where: { $0.url == item.url }) {
            pane.selections = Set(pane.visible[min(start, end)...max(start, end)].map(\.url))
        } else { pane.selected = item.url }
        pane.selectionAnchor = item.url
        pane.selectionCursor = item.url
        NSApp.keyWindow?.makeFirstResponder(nil)
    }
    func contextSelect(_ item: Entry) {
        desk.active = index
        if !pane.selections.contains(item.url) { pane.selected = item.url }
    }
    var blankCommands:[BlankMenuCommand] {
        let selectedEntries=pane.visible.filter {pane.selections.contains($0.url)}
        let hasSelection = !selectedEntries.isEmpty
        let imageURLs=selectedEntries.map(\.url)
        let canEditImages=hasSelection && selectedEntries.allSatisfy {!$0.directory && !$0.package && PicturePreview.shared.extensions.contains($0.url.pathExtension.lowercased())}
        let singleEntry=selectedEntries.count == 1 ? selectedEntries.first : nil
        let canSetCover=singleEntry != nil && !singleEntry!.directory && !singleEntry!.package && PicturePreview.shared.extensions.contains(singleEntry!.url.pathExtension.lowercased())
        let canClearCover=singleEntry != nil && singleEntry!.directory && !singleEntry!.package && desk.hasManualCover(folderURL:singleEntry!.url)
        let commands:[BlankMenuCommand] = [
            .init(key:"打开",enabled:hasSelection,action:{for item in pane.visible where pane.selections.contains(item.url) {pane.open(item)}}),
            .init(key:"打开方式",children:pane.selected.map {url in desk.applications(for:url).map {app in BlankMenuCommand(key:chineseApplicationName(app),action:{desk.openWith(app)})}} ?? [],enabled:hasSelection),
            .init(key:"在新标签打开",enabled:pane.visible.contains {$0.directory && pane.selections.contains($0.url)},action:{if let url=pane.selected {desk.newTab(at:url)}}),
            .init(key:"快速预览",enabled:hasSelection,action:{desk.preview()}),
            .init(key:"编辑图片…",enabled:canEditImages,action:{
                guard canEditImages else {return}
                EditorWorkspace.shared.openURLs(imageURLs)
            }),
            .init(key:"在 Finder 显示",enabled:hasSelection,action:{NSWorkspace.shared.activateFileViewerSelecting(pane.selectionURLs)}),
            .init(key:"剪切",enabled:hasSelection,action:{desk.cutSelection()}),
            .init(key:"复制",enabled:hasSelection,action:{desk.copySelection()}),
            .init(key:"重命名",enabled:hasSelection,action:{desk.rename()}),
            .init(key:"压缩为 ZIP",enabled:hasSelection,action:{desk.compressSelection()}),
            .init(key:"制作替身",enabled:hasSelection,action:{desk.makeAliases()}),
            .init(key:"共享…",enabled:hasSelection,action:{desk.shareSelection()}),
            .init(key:"标签…",enabled:hasSelection,action:{desk.editTags()}),
            .init(key:"颜色标记",children:["清除颜色","灰色","绿色","紫色","蓝色","黄色","红色","橙色"].enumerated().map {index,title in BlankMenuCommand(key:title,action:{desk.setLabel(index)})},enabled:hasSelection),
            .init(key:"群晖云盘",children:FinderCloudTools.Command.allCases.map {command in BlankMenuCommand(key:command.rawValue,action:{desk.cloudAction(command)})},enabled:hasSelection),
            .init(key:"复制到…",enabled:hasSelection,action:{desk.transfer(move:false)}),
            .init(key:"移动到…",enabled:hasSelection,action:{desk.transfer(move:true)}),
            .init(key:"设为桌面图片",enabled:pane.selected != nil,action:{if let url=pane.selected {desk.setDesktopPicture(url)}}),
            .init(key:"设为文件夹封面",enabled:canSetCover,action:{if let entry=singleEntry {desk.setManualCover(imageURL:entry.url)}}),
            .init(key:"清除手动封面",enabled:canClearCover,action:{if let entry=singleEntry {desk.clearManualCover(folderURL:entry.url)}}),
            .init(key:"素材完整性检查",action:{
                let folders=selectedEntries.filter {$0.directory && !$0.package}.map(\.url)
                desk.checkMaterials(folders:folders,currentFolder:pane.path)
            }),
            .init(key:"属性",enabled:hasSelection,action:{desk.showProperties()}),
            .init(key:"移到废纸篓…",enabled:hasSelection,action:{desk.trash()}),
            .init(key:"新建",children:[
                .init(key:"新建文件夹",action:{desk.newFolder()}),
                .init(key:"新建文本",action:{desk.newTextFile()}),
                .init(key:"新建表格",action:{desk.newSpreadsheet()}),
                .init(key:"新建 Word 文档",action:{desk.newWordDocument()})]),
            .init(key:"查看",children:[
                .init(key:"图标",checked:pane.grid,action:{pane.grid=true}),
                .init(key:"列表",checked:!pane.grid,action:{pane.grid=false}),
                .init(key:"显示文件后缀名",checked:desk.showExtensions,action:{desk.showExtensions.toggle()}),
                .init(key:"显示隐藏文件",checked:desk.showHidden,action:{desk.showHidden.toggle()})]),
            .init(key:"排序",children:[
                .init(key:"名称",checked:pane.sort==0,action:{pane.sort=0;pane.sortDescending=false}),
                .init(key:"修改时间",checked:pane.sort==1,action:{pane.sort=1;pane.sortDescending=false}),
                .init(key:"大小",checked:pane.sort==2,action:{pane.sort=2;pane.sortDescending=false}),
                .init(key:"类型",checked:pane.sort==3,action:{pane.sort=3;pane.sortDescending=false}),
                .init(key:"升序",checked:!pane.sortDescending,action:{pane.sortDescending=false}),
                .init(key:"降序",checked:pane.sortDescending,action:{pane.sortDescending=true})]),
            .init(key:"粘贴",enabled:NSPasteboard.general.canReadObject(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]),action:{desk.pasteFiles()}),
            .init(key:"刷新",action:{pane.refresh()}),
            .init(key:"复制路径",action:{if hasSelection {desk.copySelectedPaths()} else {copyPath(pane.path)}}),
            .init(key:"文件夹属性",action:{desk.showFolderProperties(pane.path)})
        ]
        func filtered(_ commands:[BlankMenuCommand])->[BlankMenuCommand] {
            commands.compactMap {command in
                guard !desk.hiddenBlankContextItems.contains(command.key) && !desk.hiddenContextItems.contains(command.key) else {return nil}
                var result=command
                if !result.children.isEmpty {result.children=filtered(result.children);if result.children.isEmpty {return nil}}
                return result
            }
        }
        let ranks=Dictionary(uniqueKeysWithValues:preferredContextOrder.enumerated().map {($0.element,$0.offset)})
        return filtered(commands).enumerated().sorted {a,b in
            let ra=ranks[a.element.key] ?? 100,rb=ranks[b.element.key] ?? 100
            return ra==rb ? a.offset<b.offset:ra<rb
        }.map(\.element)
    }
    private func updateColumns(_ width:CGFloat) {
        let cell:CGFloat=max(124,pane.folderIconSize+40)
        pane.gridColumns=max(1,Int((width-24+fileGap)/(cell+fileGap)))
    }
    var body: some View {
        VStack(spacing: 0) {
            if desk.dual {
            HStack(spacing: 7) {
                Button(action:pane.back) { Image(systemName:"chevron.left") }.disabled(!pane.backAvailable).help(L("后退")).hoverFeedback()
                Button(action:pane.forward) { Image(systemName:"chevron.right") }.disabled(!pane.forwardAvailable).help(L("前进")).hoverFeedback()
                Button { pane.goUp() } label: { Image(systemName:"arrow.up") }.hoverFeedback()
                Button(action:pane.refresh) { Image(systemName:"arrow.clockwise") }.help(L("刷新")).hoverFeedback()
                Divider().frame(height: 20)
                ScrollViewReader { reader in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(breadcrumbs, id: \.1.path) { name, url in
                                Button(name) { pane.navigate(url) }.buttonStyle(.plain).help(url.path).hoverFeedback()
                                    .contextMenu { Button(L("复制到此处的路径")) { copyPath(url) } }
                                Image(systemName: "chevron.right").font(.system(size: 9)).foregroundColor(.secondary)
                            }
                            Color.clear.frame(width: 1, height: 1).id("path-end")
                        }.font(.system(size: 12)).padding(.vertical, 4)
                    }
                    .onAppear { reader.scrollTo("path-end", anchor: .trailing) }
                    .onChange(of: pane.path) { _ in reader.scrollTo("path-end", anchor: .trailing) }
                }
                Button { copyPath(pane.path) } label: { Image(systemName: "doc.on.doc") }.help(L("复制完整路径"))
                Button(L("路径")) { showFullPath.toggle() }
                    .popover(isPresented: $showFullPath) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(L("完整路径")).font(.headline)
                            Text(pane.path.path).textSelection(.enabled).frame(width: 460, alignment: .leading)
                            Button(L("复制路径")) { copyPath(pane.path) }
                        }.padding(18)
                    }
                TextField(L("搜索当前文件夹"), text: $pane.query).textFieldStyle(.roundedBorder).frame(width: desk.dual ? 130 : 190)
                    .onChange(of: pane.query) { _ in pane.selected = nil }
            }.buttonStyle(.borderless).controlSize(.small).padding(.horizontal, 10).padding(.vertical, 7)
            }
            Divider()
            if synologyBannerVisible {
                HStack(spacing:8) {
                    Image(systemName:"exclamationmark.triangle.fill").foregroundColor(.orange)
                    Text(L("群晖同步未运行，云端图片缩略图可能无法生成"))
                    Spacer()
                    Button(L("打开群晖客户端")) {
                        let app=URL(fileURLWithPath:"/Applications/Synology Drive Client.app")
                        if FileManager.default.fileExists(atPath:app.path) {NSWorkspace.shared.open(app)}
                    }
                }.font(.callout).padding(.horizontal,10).padding(.vertical,6)
                    .background(Color.orange.opacity(0.15))
            }
            GeometryReader { viewport in
            ScrollViewReader { fileReader in
            ScrollView(pane.grid ? [.vertical]:[.vertical,.horizontal]) {
              VStack(spacing:0) {
                if pane.tagFilter != nil {
                    HStack {
                        Image(systemName:"tag.fill");Text(L("标签查找 · 系统索引范围"))
                        Spacer()
                        Button(L("返回文件夹")) {pane.navigate(pane.path)}
                    }.font(.callout).padding(10).background(Color.accentColor.opacity(0.08)).background(PaneHeaderMarker())
                }
                if pane.visible.isEmpty { Text(pane.entries.isEmpty ? "没有可显示的项目" : "没有匹配的名称").foregroundColor(.secondary).padding(35) }
                if !pane.grid {
                    FileListHeader(widths:[columnName,columnSize,columnType,columnDate],sort:pane.sort,descending:pane.sortDescending,
                        resize:{index,value in
                            switch index {case 0:columnName=value;case 1:columnSize=value;case 2:columnType=value;default:columnDate=value}
                        },sortColumn:{column in
                            let key=[0,2,3,1][column]
                            if pane.sort == key {pane.sortDescending.toggle()} else {pane.sort=key;pane.sortDescending=false}
                        }).frame(width:columnName+columnSize+columnType+columnDate,height:28).padding(.horizontal,18)

                }
                LazyVGrid(columns:pane.grid ? [GridItem(.adaptive(minimum:max(124, pane.folderIconSize + 40)),spacing:fileGap)] : [GridItem(.fixed(columnName+columnSize+columnType+columnDate+12))],spacing:pane.grid ? fileGap:0) {
                    ForEach(pane.visible) { item in
                        FileTile(item:item,selected:pane.selections.contains(item.url),grid:pane.grid,iconSize:pane.grid ? pane.folderIconSize:24,columnName:columnName,columnSize:columnSize,columnType:columnType,columnDate:columnDate,showExtensions:desk.showExtensions,showThumbnails:desk.showThumbnails,showFolderCovers:desk.showFolderCovers,readCloudImages:desk.readCloudImages,filenameFontSize:desk.filenameFontSize)
                            .id(item.url)
                            .background(GeometryReader { geometry in
                                Color.clear.preference(key:FileGridPositionsKey.self,value:[item.url:geometry.frame(in:.named("fileGrid")).origin])
                            })
                            .contentShape(Rectangle())
                            .onDrop(of:[UTType.fileURL.identifier],delegate: FileCopyDrop { providers in
                                desk.receiveDroppedFiles(providers,to:item.directory && !item.package ? item.url : pane.path,move:!NSEvent.modifierFlags.contains(.command))
                            })
                            .overlay(FileClickSurface(grid: pane.grid, fileURL:item.url, isSelected: { pane.selections.contains(item.url) }, receiveFiles: { urls, copy in
                                guard !desk.busy else {return false}
                                let destination = item.directory && !item.package ? item.url : pane.path
                                desk.active=index; desk.transferItems(urls,to:destination,move:!copy); return true
                            }, dragURLs: { pane.selectionURLs }, nameAreaHeight: max(26, desk.filenameFontSize * 1.2 + 8), select: { activate(item) }, open: { contextSelect(item); pane.open(item) }, nameStart:44,nameWidth:columnName,requestInlineRename:{renamingURL=item.url},rename: {name in desk.renameItem(item.url,to:name)}))

                            .overlay(alignment:.bottomLeading) {
                                if renamingURL == item.url {
                                    InlineFileNameEditor(url:item.url,commit:{name in renamingURL=nil;desk.renameItem(item.url,to:name)},cancel:{renamingURL=nil})
                                        .frame(width:pane.grid ? max(100,pane.folderIconSize+20):max(100,columnName-44))
                                        .padding(.leading,pane.grid ? 0:44)
                                }
                            }
                            .padding(.horizontal,6).padding(.vertical,pane.grid ? 4:0)
                    }
                }.padding(12)
                .coordinateSpace(name:"fileGrid")
                .onPreferenceChange(FileGridPositionsKey.self) { positions in
                    guard pane.grid, let firstY=positions.values.map(\.y).min() else {return}
                    let count=positions.values.filter {abs($0.y-firstY)<2}.count
                    if count>0 {pane.gridColumns=count}
                }
                Spacer(minLength:0)
              }.frame(maxWidth:.infinity,minHeight:viewport.size.height,alignment:.top)
                .contentShape(Rectangle())
                .overlay(PaneBlankSurface(activate:{desk.active=index}, selection:{pane.selections}, select:{pane.selections=$0}, busy:desk.busy, actions:{blankCommands}, receive:{urls in
                    guard !desk.busy else {return false}
                    desk.active=index;desk.transferItems(urls,to:pane.path,move:!NSEvent.modifierFlags.contains(.command));return true
                }))
            }
            .onChange(of:pane.selectionCursor) { url in
                if let url {fileReader.scrollTo(url)}
            }
            }
            .onAppear {updateColumns(viewport.size.width)}
            .onChange(of:viewport.size.width) {width in updateColumns(width)}
            .onChange(of:pane.folderIconSize) {size in updateColumns(viewport.size.width)}
            .onChange(of:fileGap) {_ in updateColumns(viewport.size.width)}
            .onChange(of:pane.grid) {_ in updateColumns(viewport.size.width)}
            .onChange(of:pane.path) {_ in updateColumns(viewport.size.width)}
            }.disabled(desk.busy)
            Divider()
            HStack(spacing: 8) {
                Text(pane.status + (pane.selections.isEmpty ? "" : LF(" · 已选 {0} 项", pane.selections.count))).font(.caption).lineLimit(1)
                if !pane.selections.isEmpty {
                    Text(selectionSizeSummary(pane.visible.filter {pane.selections.contains($0.url)}))
                        .font(.caption).lineLimit(1).help(L("所选文件大小；文件夹内部大小未统计"))
                }
                Spacer()
                Picker(L("排序"),selection:$pane.sort) { Text(L("名称")).tag(0); Text(L("修改时间")).tag(1); Text(L("大小")).tag(2) }.labelsHidden().frame(width: 100)
                Picker(L("视图"),selection:$pane.grid) { Image(systemName:"square.grid.2x2").tag(true); Image(systemName:"list.bullet").tag(false) }.labelsHidden().pickerStyle(.segmented).frame(width: 66)
            }.controlSize(.small).padding(.horizontal, 10).padding(.vertical, 5)
        }.onDrop(of: [UTType.fileURL.identifier], delegate: FileCopyDrop { providers in
            desk.receiveDroppedFiles(providers,to:pane.path,move:!NSEvent.modifierFlags.contains(.command))
        }).background(Color(nsColor:.textBackgroundColor))
            .onTapGesture { desk.active = index }
    }
}
@MainActor struct BlankMenuCommand {
    let key:String
    var children:[BlankMenuCommand] = []
    var checked=false
    var enabled=true
    var action:(()->Void)? = nil
}
@MainActor final class PaneHeaderMarkerView:NSView {
    override func hitTest(_ point:NSPoint)->NSView? {nil}
}
@MainActor struct PaneHeaderMarker:NSViewRepresentable {
    func makeNSView(context:Context)->PaneHeaderMarkerView {PaneHeaderMarkerView()}
    func updateNSView(_ view:PaneHeaderMarkerView,context:Context) {}
}
@MainActor final class PaneBlankView:NSView {
    var activate:()->Void = {}
    var actions:()->[BlankMenuCommand] = {[]}
    private var menuCallbacks:[()->Void] = []
    var selection:()->Set<URL> = { [] }
    var select:(Set<URL>)->Void = {_ in}
    private var contextStart:NSPoint?
    private var contextDragged=false
    private var selectionStart:NSPoint?
    private var selectionBox:NSRect?
    private var initialSelection:Set<URL> = []
    private var selectionModifiers:NSEvent.ModifierFlags = []
    private func fileViews()->[FileItemClickView] {
        // The blank surface and the file tiles share this pane's hosting subtree.
        var root:NSView = self
        while let parent=root.superview {
            root=parent
            if root is NSHostingView<AnyView> {break}
            if root is NSClipView {break}
        }
        var result:[FileItemClickView]=[]
        func collect(_ view:NSView) {
            if let tile=view as? FileItemClickView,
               bounds.intersects(convert(tile.bounds,from:tile)) {result.append(tile)}
            for child in view.subviews {collect(child)}
        }
        collect(root)
        return result
    }
    override func draw(_ dirtyRect:NSRect) {
        super.draw(dirtyRect)
        guard let box=selectionBox else {return}
        NSColor.controlAccentColor.withAlphaComponent(0.16).setFill()
        box.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.8).setStroke()
        let path=NSBezierPath(rect:box.insetBy(dx:0.5,dy:0.5));path.lineWidth=1;path.stroke()
    }
    override func mouseDragged(with event:NSEvent) {
        guard !busy,let start=selectionStart else {return}
        let point=convert(event.locationInWindow,from:nil)
        guard selectionBox != nil || hypot(point.x-start.x,point.y-start.y)>4 else {return}
        let box=NSRect(x:min(start.x,point.x),y:min(start.y,point.y),width:abs(point.x-start.x),height:abs(point.y-start.y))
        selectionBox=box;needsDisplay=true
        let hits=Set(fileViews().compactMap {tile -> URL? in
            box.intersects(convert(tile.bounds,from:tile)) ? tile.fileURL : nil
        })
        let next:Set<URL>
        if selectionModifiers.contains(.command) {next=initialSelection.symmetricDifference(hits)}
        else if selectionModifiers.contains(.shift) {next=initialSelection.union(hits)}
        else {next=hits}
        if next != selection() {select(next)}
        autoscroll(with:event)
    }
    override func mouseUp(with event:NSEvent) {
        if selectionBox != nil {mouseDragged(with:event)}
        selectionStart=nil;selectionBox=nil;initialSelection=[];needsDisplay=true
    }
    var receive:([URL])->Bool = {_ in false}
    var busy=false
    override init(frame:NSRect) {super.init(frame:frame);registerForDraggedTypes([.fileURL])}
    required init?(coder:NSCoder) {super.init(coder:coder);registerForDraggedTypes([.fileURL])}
    override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
    override func hitTest(_ point:NSPoint)->NSView? {
        guard bounds.contains(point) else {return nil}
        if NSApp.currentEvent?.type == .scrollWheel {return nil}
        // Let file tiles handle their own clicks, context menus and folder drops.
        func containsFile(_ view:NSView)->Bool {
            if let marker=view as? PaneHeaderMarkerView {return marker.bounds.contains(convert(point,to:marker))}
            if let header=view as? FileListHeaderView {return header.bounds.contains(convert(point,to:header))}
            if let tile=view as? FileItemClickView {return tile.bounds.contains(convert(point,to:tile))}
            return view.subviews.contains(where:containsFile)
        }
        if let root=window?.contentView, containsFile(root) {
            let right=NSApp.currentEvent?.type == .rightMouseDown || NSApp.currentEvent?.type == .rightMouseUp
            if right, fileViews().contains(where:{$0.bounds.contains(convert(point,to:$0))}) {return self}
            return nil
        }
        return self
    }
    override func mouseDown(with event:NSEvent) {
        activate();guard !busy else {return}
        selectionStart=convert(event.locationInWindow,from:nil)
        selectionModifiers=event.modifierFlags.intersection([.command,.shift])
        initialSelection=selection()
        if selectionModifiers.isEmpty {select([])}
    }
    // Do not enter AppKit's menu tracking loop while an external gesture tool
    // is still tracking the right button. A completed drag must not open a menu.
    override func rightMouseDown(with event:NSEvent) {
        activate();contextStart=convert(event.locationInWindow,from:nil);contextDragged=false
        let point=contextStart!
        if let tile=fileViews().first(where:{$0.bounds.contains(convert(point,to:$0))}),let url=tile.fileURL,
           !selection().contains(url) {select([url])}
    }
    override func rightMouseDragged(with event:NSEvent) {
        guard let start=contextStart else {return}
        let point=convert(event.locationInWindow,from:nil)
        if hypot(point.x-start.x,point.y-start.y)>6 {contextDragged=true}
    }
    override func rightMouseUp(with event:NSEvent) {
        let start=contextStart,dragged=contextDragged
        contextStart=nil;contextDragged=false
        guard !busy,let start,let window,window.isVisible,!window.isMiniaturized else {return}
        let point=convert(event.locationInWindow,from:nil)
        guard !dragged,hypot(point.x-start.x,point.y-start.y)<=6 else {return}
        activate();menuCallbacks=[]
        let menu=makeMenu(actions())
        guard !menu.items.isEmpty else {return}
        menu.popUp(positioning:nil,at:point,in:self)
    }
    func makeMenu(_ commands:[BlankMenuCommand])->NSMenu {
        let menu=NSMenu();menu.autoenablesItems=false
        for command in commands {
            let item=NSMenuItem(title:L(command.key),action:nil,keyEquivalent:"")
            let enabled = command.key == "粘贴" ? NSPasteboard.general.canReadObject(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) : command.enabled
            item.isEnabled = !busy && enabled;item.state=command.checked ? .on : .off
            if !command.children.isEmpty {item.submenu=makeMenu(command.children)}
            else if let action=command.action {
                item.target=self;item.action=#selector(invokeMenu(_:));item.tag=menuCallbacks.count;menuCallbacks.append(action)
            }
            menu.addItem(item)
        }
        return menu
    }
    @objc func invokeMenu(_ item:NSMenuItem) {guard menuCallbacks.indices.contains(item.tag), !busy else {return};activate();let action=menuCallbacks[item.tag];DispatchQueue.main.async {action()}}
    private weak var dropFolder:FileItemClickView?
    private func folderAtDrop(_ sender:NSDraggingInfo)->FileItemClickView? {
        fileViews().first { tile in
            guard let url=tile.fileURL, (try? url.resourceValues(forKeys:[.isDirectoryKey,.isPackageKey])).map({$0.isDirectory == true && $0.isPackage != true}) == true else {return false}
            return tile.bounds.contains(tile.convert(sender.draggingLocation,from:nil))
        }
    }
    private func clearDropHighlight() {
        dropFolder?.layer?.borderWidth=0;dropFolder=nil
    }
    override func draggingExited(_ sender:NSDraggingInfo?) {clearDropHighlight()}
    override func draggingEnded(_ sender:NSDraggingInfo) {clearDropHighlight()}
    override func draggingEntered(_ sender:NSDraggingInfo)->NSDragOperation {
        let target=folderAtDrop(sender)
        if target !== dropFolder {
            clearDropHighlight();dropFolder=target
            target?.wantsLayer=true;target?.layer?.cornerRadius=8
            target?.layer?.borderColor=NSColor.controlAccentColor.cgColor;target?.layer?.borderWidth=2
        }
        return
        !busy && sender.draggingPasteboard.canReadObject(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) ? (NSEvent.modifierFlags.contains(.command) ? .copy:.move) : []
    }
    override func draggingUpdated(_ sender:NSDraggingInfo)->NSDragOperation {draggingEntered(sender)}
    override func prepareForDragOperation(_ sender:NSDraggingInfo)->Bool {!draggingEntered(sender).isEmpty}
    override func performDragOperation(_ sender:NSDraggingInfo)->Bool {
        let urls=(sender.draggingPasteboard.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL]) ?? []
        guard !urls.isEmpty && !busy else {clearDropHighlight();return false}
        let folder=folderAtDrop(sender)
        let action=folder?.receiveFiles
        clearDropHighlight()
        let copy=NSEvent.modifierFlags.contains(.command)
        if let action {DispatchQueue.main.async {_ = action(urls,copy)};return true}
        let fallback=receive
        DispatchQueue.main.async {_ = fallback(urls)}
        return true
    }
}
@MainActor struct PaneBlankSurface:NSViewRepresentable {
    let activate:()->Void
    let selection:()->Set<URL>
    let select:(Set<URL>)->Void
    let busy:Bool
    let actions:()->[BlankMenuCommand]
    let receive:([URL])->Bool
    func makeNSView(context:Context)->PaneBlankView {PaneBlankView(frame:.zero)}
    func updateNSView(_ view:PaneBlankView,context:Context) {view.activate=activate;view.selection=selection;view.select=select;view.busy=busy;view.actions=actions;view.receive=receive}
}
@MainActor struct FileCopyDrop: DropDelegate {
    let receive: ([NSItemProvider]) -> Bool
    func validateDrop(info:DropInfo)->Bool { info.hasItemsConforming(to:[UTType.fileURL.identifier]) }
    func dropUpdated(info:DropInfo)->DropProposal? { DropProposal(operation:NSEvent.modifierFlags.contains(.command) ? .copy:.move) }
    func performDrop(info:DropInfo)->Bool { receive(info.itemProviders(for:[UTType.fileURL.identifier])) }
}
@MainActor final class TabCardClickView:NSView {
    weak var desk:Desk?
    var tabID=UUID()
    var down:NSPoint?,dragged=false
    private var dragStripX:CGFloat=0,dragWidth:CGFloat=142
    private var dragOriginalFrame=NSRect.zero
    private var callbacks:[()->Void]=[]
    override var mouseDownCanMoveWindow:Bool {false}
    override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
    override func hitTest(_ point:NSPoint)->NSView? {let p=convert(point,from:superview);return bounds.contains(p) && p.x<bounds.width-25 ? self:nil}
    override func mouseDown(with event:NSEvent) {guard let desk,!desk.busy,let i=desk.tabs.firstIndex(where:{$0.id==tabID}) else {return};desk.tabIndex=i;desk.active=0;down=event.locationInWindow;dragged=false}
    override func mouseDragged(with event:NSEvent) {
        guard let down,let desk,!desk.busy,let window,let source=desk.tabs.firstIndex(where:{$0.id==tabID}) else {return}
        guard dragged || hypot(event.locationInWindow.x-down.x,event.locationInWindow.y-down.y)>6 else {return}
        let screen=window.convertPoint(toScreen:event.locationInWindow)
        if !dragged {
            dragged=true;dragOriginalFrame=window.convertToScreen(convert(bounds,to:nil));dragWidth=max(1,bounds.width);dragStripX=dragOriginalFrame.minX-CGFloat(source)*dragWidth
            TabDragPreview.shared.begin(view:self,desk:desk,tabID:tabID,frame:dragOriginalFrame,grab:window.convertPoint(toScreen:down))
            TabDragPreview.shared.onCancel={ [weak self,weak desk] in self?.down=nil;self?.dragged=false;desk?.draggingTabID=nil;desk?.tabDropTargetID=nil;NSCursor.arrow.set()}
            desk.draggingTabID=tabID
        }
        let outside=screen.y>dragOriginalFrame.maxY+24 || screen.y<dragOriginalFrame.minY-24
        let index=min(desk.tabs.count-1,max(0,Int(floor((screen.x-dragStripX)/dragWidth))))
        let target=outside ? nil:desk.tabs[index].id
        if desk.tabDropTargetID != target {withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil:.spring(response:0.24,dampingFraction:0.85)) {desk.tabDropTargetID=target}}
        TabDragPreview.shared.update(screen,outside:outside);NSCursor.closedHand.set()
    }
    override func mouseUp(with event:NSEvent) {
        defer {down=nil;dragged=false;NSCursor.arrow.set();TabDragPreview.shared.end();if let desk {withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil:.spring(response:0.25,dampingFraction:0.88)) {desk.draggingTabID=nil;desk.tabDropTargetID=nil}}}
        guard dragged,let desk,!desk.busy,let window else {return}
        let screen=window.convertPoint(toScreen:event.locationInWindow)
        if screen.y>dragOriginalFrame.maxY+24 || screen.y<dragOriginalFrame.minY-24 {DeskWindows.shared.detach(tabID,from:desk,at:screen);return}
        if let id=desk.tabDropTargetID,let a=desk.tabs.firstIndex(where:{$0.id==tabID}),let b=desk.tabs.firstIndex(where:{$0.id==id}),a != b {
            withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil:.spring(response:0.25,dampingFraction:0.88)) {let tab=desk.tabs.remove(at:a);desk.tabs.insert(tab,at:b);desk.tabIndex=b}
            desk.saveSession()
        }
    }
    override func rightMouseDown(with event:NSEvent) {down=event.locationInWindow;dragged=false}
    override func rightMouseDragged(with event:NSEvent) {guard let down else {return};if hypot(event.locationInWindow.x-down.x,event.locationInWindow.y-down.y)>6 {dragged=true}}
    override func rightMouseUp(with event:NSEvent) {
        defer {down=nil;dragged=false}
        guard let down,!dragged,hypot(event.locationInWindow.x-down.x,event.locationInWindow.y-down.y)<=6,let desk,!desk.busy,let index=desk.tabs.firstIndex(where:{$0.id==tabID}) else {return}
        let tab=desk.tabs[index],menu=NSMenu();callbacks=[]
        func add(_ title:String,_ enabled:Bool=true,_ action:@escaping ()->Void) {let item=NSMenuItem(title:L(title),action:#selector(invoke(_:)),keyEquivalent:"");item.target=self;item.tag=callbacks.count;item.isEnabled=enabled;callbacks.append(action);menu.addItem(item)}
        add("新建标签") {desk.newTab()}
        add("复制标签") {let copy=DeskTab();copy.left.navigate(tab.left.path);copy.right.navigate(tab.right.path);desk.connect(copy);desk.tabs.insert(copy,at:index+1);desk.tabIndex=index+1;desk.saveSession()}
        add("刷新") {tab.left.refresh();tab.right.refresh()}
        add("移到新窗口",desk.tabs.count>1) {DeskWindows.shared.detach(tab.id,from:desk,at:NSEvent.mouseLocation)}
        menu.addItem(.separator())
        add("复制路径") {NSPasteboard.general.clearContents();NSPasteboard.general.setString(tab.left.path.path,forType:.string)}
        add("在 Finder 显示") {NSWorkspace.shared.selectFile(nil,inFileViewerRootedAtPath:tab.left.path.path)}
        menu.addItem(.separator())
        add("关闭其他标签",desk.tabs.count>1) {desk.tabs=[tab];desk.tabIndex=0;desk.saveSession()}
        add("关闭右侧标签",index<desk.tabs.count-1) {let active=desk.tabs[desk.tabIndex].id;desk.tabs=Array(desk.tabs.prefix(index+1));desk.tabIndex=desk.tabs.firstIndex(where:{$0.id==active}) ?? index;desk.saveSession()}
        add("关闭标签或窗口") {if desk.tabs.count==1 {desk.ownerWindow?.performClose(nil)} else {desk.closeTab(tab.id)}}
        menu.popUp(positioning:nil,at:convert(event.locationInWindow,from:nil),in:self)
    }
    @objc private func invoke(_ sender:NSMenuItem) {guard callbacks.indices.contains(sender.tag) else {return};callbacks[sender.tag]()}
}
@MainActor struct TabCardClickSurface:NSViewRepresentable {
    let desk:Desk;let tabID:UUID
    func makeNSView(context:Context)->TabCardClickView {let v=TabCardClickView();v.desk=desk;v.tabID=tabID;return v}
    func updateNSView(_ view:TabCardClickView,context:Context) {view.desk=desk;view.tabID=tabID}
}
@MainActor struct TabLabel: View {
    @ObservedObject var pane: Pane
    var body: some View { Label(pane.path.lastPathComponent.isEmpty ? "/" : pane.path.lastPathComponent,systemImage:"folder").lineLimit(1).frame(maxWidth:150) }
}
@MainActor struct ToolbarReorderDrop: DropDelegate {
    let desk: Desk
    let target: String
    func validateDrop(info: DropInfo) -> Bool { desk.draggedToolbarItem != nil && info.hasItemsConforming(to: [toolbarDragType]) }
    func dropEntered(info: DropInfo) { if let source = desk.draggedToolbarItem { desk.moveToolbarItem(source, to: target) } }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { desk.draggedToolbarItem = nil; return true }
}
func verifyWebsitePassword(_ password:String)->Bool {
    guard let file=Bundle.main.url(forResource:"OwnerSettings",withExtension:"plist"),
          let data=try? Data(contentsOf:file),
          let values=try? PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any],
          let salt=values["salt"] as? Data,let expected=values["digest"] as? Data,
          let iterations=values["iterations"] as? Int,iterations >= 100000,iterations <= 2000000,expected.count == 32 else {return false}
    let input=Array(password.utf8)
    var derived=[UInt8](repeating:0,count:32)
    let result=input.withUnsafeBytes {pw in
        salt.withUnsafeBytes {saltBytes in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),pw.baseAddress?.assumingMemoryBound(to:CChar.self),input.count,saltBytes.baseAddress?.assumingMemoryBound(to:UInt8.self),salt.count,CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),UInt32(iterations),&derived,derived.count)
        }
    }
    guard result == kCCSuccess else {return false}
    var difference:UInt8=0
    for (a,b) in zip(derived,expected) {difference |= a ^ b}
    return difference == 0
}
func feedbackMailURL(description:String)->URL? {
    let version=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "unknown"
    var url=URLComponents();url.scheme="mailto";url.path="52binpaw@gmail.com"
    let body=description + "\n\n---\nApp: " + version + "\nmacOS: " + ProcessInfo.processInfo.operatingSystemVersionString + "\nArchitecture: " + sysctlArchitecture()
    url.queryItems=[URLQueryItem(name:"subject",value:"轻舟文件 " + version + " Feedback"),URLQueryItem(name:"body",value:body)]
    return url.url
}
func sysctlArchitecture() -> String {
    #if arch(arm64)
    return "arm64"
    #else
    return "x86_64"
    #endif
}
@MainActor struct CompactTool: View {
    let title: String
    let icon: String
    let action: () -> Void
    var fontSize: CGFloat = 10
    var body: some View {
        Button(action: action) {
            Image(systemName: title == "重命名" ? "rectangle.and.pencil.and.ellipsis" : title == "粘贴" ? "clipboard" : title == "计算器" ? "plus.forwardslash.minus" : icon)
                .font(.system(size:16,weight:.regular)).frame(width:28,height:28)
        }.buttonStyle(.borderless).navigationHover(title).accessibilityLabel(L(title))
    }
}

@MainActor final class FolderTreeNode: ObservableObject {
    let url: URL
    @Published var children: [URL] = []
    @Published var loading = false
    @Published var error: String?
    init(url: URL) { self.url = url }
    func load() {
        guard !loading else { return }; loading = true
        let folder = url
        DispatchQueue.global(qos: .utility).async {
            let result = Result { () throws -> [URL] in
                let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
                return urls.filter { url in
                    guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]) else { return false }
                    return values.isDirectory == true && values.isPackage != true && values.isSymbolicLink != true
                }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            }
            DispatchQueue.main.async {
                self.loading = false
                switch result { case .success(let urls): self.children = urls; self.error = nil
                case .failure(let error): self.children = []; self.error = error.localizedDescription }
            }
        }
    }
}

@MainActor struct FolderTreeRow: View {
    @StateObject private var node: FolderTreeNode
    @ObservedObject var pane: Pane
    @ObservedObject var desk: Desk
    let title: String
    let depth: Int
    @ThumbnailState private var expanded = false
    init(url: URL, title: String? = nil, pane: Pane, depth: Int = 0, desk: Desk) {
        _node = StateObject(wrappedValue: FolderTreeNode(url: url)); self.pane = pane; self.title = title ?? url.lastPathComponent; self.depth = depth; self.desk = desk
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Button { expanded.toggle(); if expanded { node.load() } } label: { Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 8)).frame(width: 12) }.buttonStyle(.plain)
                Button { pane.navigate(node.url) } label: { Label(title, systemImage: "folder").lineLimit(1).frame(maxWidth: .infinity, alignment: .leading) }.buttonStyle(.plain).help(node.url.path)
            }.font(.system(size: 12)).padding(.leading, CGFloat(depth * 13 + 8)).padding(.trailing, 6).padding(.vertical, 5)
                .background(pane.path.standardizedFileURL == node.url.standardizedFileURL ? desk.appearanceColor(.sidebarSelected) : .clear).hoverFeedback()
            if expanded {
                if node.loading { ProgressView().controlSize(.small).padding(.leading, CGFloat(depth * 13 + 28)) }
                ForEach(node.children, id: \.path) { url in AnyView(FolderTreeRow(url: url, pane: pane, depth: depth + 1, desk: desk)) }
                if node.error != nil { Text(L("暂时无法读取")).font(.caption).foregroundColor(.secondary).padding(.leading, CGFloat(depth * 13 + 28)) }
            }
        }
    }
}

struct SidebarCampaign:Codable {
    let enabled:Bool
    let title:String
    let subtitle:String
    let url:String
    let imageURL:String?
    let qrHint:String?
    var valid:Bool {
        guard title.count<=48,subtitle.count<=100,let target=URL(string:url),target.scheme=="https",target.host != nil else {return false}
        if let imageURL {guard let image=URL(string:imageURL),image.scheme=="https",image.host=="binpaw.cn" else {return false}}
        return true
    }
}
@MainActor final class SidebarPromotionStore:ObservableObject {
    static let shared=SidebarPromotionStore()
    @Published private(set) var campaign:SidebarCampaign?
    @Published private(set) var image:NSImage?
    init() {
        let saved=UserDefaults.standard.data(forKey:"sidebar.campaign")
        let bundled=Bundle.main.url(forResource:"PromotionDefault",withExtension:"json").flatMap {try? Data(contentsOf:$0)}
        if let data=saved ?? bundled,let value=try? JSONDecoder().decode(SidebarCampaign.self,from:data),value.valid,value.enabled {
            campaign=value
            if value.imageURL?.hasSuffix("/pdd-store-qr.png")==true,let file=Bundle.main.url(forResource:"PDDStoreQRCode",withExtension:"png") {image=NSImage(contentsOf:file)}
        }
    }
    func refresh() async {
        do {
            var request=URLRequest(url:URL(string:"https://binpaw.cn/promotion.json")!)
            request.timeoutInterval=12;request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data,response)=try await URLSession.shared.data(for:request)
            guard !Task.isCancelled,(response as? HTTPURLResponse)?.statusCode==200,data.count<=16384 else {return}
            let value=try JSONDecoder().decode(SidebarCampaign.self,from:data)
            guard value.valid else {return}
            UserDefaults.standard.set(data,forKey:"sidebar.campaign")
            campaign=value.enabled ? value : nil;image=nil
            if value.enabled,let text=value.imageURL,let url=URL(string:text) {
                var imageRequest=URLRequest(url:url);imageRequest.timeoutInterval=12
                let (bytes,res)=try await URLSession.shared.data(for:imageRequest)
                guard !Task.isCancelled,(res as? HTTPURLResponse)?.statusCode==200,bytes.count<=2*1024*1024,
                      res.mimeType?.hasPrefix("image/")==true,let loaded=NSImage(data:bytes),loaded.size.width<=4096,loaded.size.height<=4096 else {return}
                image=loaded
            }
        } catch { /* Keep the last usable campaign; store promotion remains available offline. */ }
    }
}
@MainActor struct SidebarAdvertisementCard:View {
    let title:String
    let subtitle:String
    let targetURL:String
    let image:NSImage?
    let qrHint:String?
    let actionTitle:String
    @ThumbnailState private var showQR=false
    private func openTarget() {if let url=URL(string:targetURL) {NSWorkspace.shared.open(url)}}
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            Text(L("广告")).font(.system(size:9)).foregroundColor(.secondary)
            HStack(alignment:.center,spacing:8) {
                Button(action:openTarget) {
                    VStack(alignment:.leading,spacing:4) {
                        Text(title).font(.system(size:14,weight:.semibold)).lineLimit(2)
                        Text(L(subtitle)).font(.system(size:11)).foregroundColor(.secondary).lineLimit(2)
                    }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain).hoverFeedback()
                if let image=image {
                    Button {
                        if qrHint != nil {showQR.toggle()} else {openTarget()}
                    } label: {
                        Image(nsImage:image).resizable().interpolation(qrHint == nil ? .medium : .none)
                            .scaledToFit().frame(width:60,height:60).padding(3).background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius:5))
                    }.buttonStyle(.plain).help(L(qrHint == nil ? actionTitle : "点击放大二维码"))
                        .popover(isPresented:$showQR) {
                            VStack(spacing:12) {
                                Text(title).font(.headline)
                                Image(nsImage:image).resizable().interpolation(.none).scaledToFit().frame(width:240,height:240)
                                    .padding(12).background(Color.white).clipShape(RoundedRectangle(cornerRadius:10))
                                if let hint=qrHint {Text(L(hint)).font(.callout)}
                            }.padding(18)
                        }
                }
            }.frame(minHeight:66)
            if let hint=qrHint {
                Text(L(hint)).font(.system(size:10)).foregroundColor(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            Button(L(actionTitle),action:openTarget).buttonStyle(.borderless).font(.system(size:12)).hoverFeedback()
        }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
            .background(Color(nsColor:.controlBackgroundColor))
    }
}
@MainActor struct OnlineSidebarPromotion:View {
    @ObservedObject var store=SidebarPromotionStore.shared
    var body:some View {
        if let campaign=store.campaign {
            SidebarAdvertisementCard(title:campaign.title,subtitle:campaign.subtitle,targetURL:campaign.url,
                                     image:store.image,qrHint:campaign.qrHint,actionTitle:campaign.qrHint == nil ? "查看详情 ↗" : "逛逛店铺 ↗")
        } else {
            SidebarAdvertisementCard(title:L("广告合作"),subtitle:"欢迎品牌合作",
                                     targetURL:"mailto:52binpaw@gmail.com?subject=Qingzhou%20Files%20Sponsorship",
                                     image:nil,qrHint:nil,actionTitle:"联系作者")
        }
    }
}
@MainActor struct StorePromotion:View {
    private var qrImage:NSImage? {
        guard let file=Bundle.main.url(forResource:"StoreQRCode",withExtension:"png") else {return nil}
        return NSImage(contentsOf:file)
    }
    var body:some View {
        SidebarAdvertisementCard(title:"BINPAW",subtitle:"男装 · 童装",targetURL:"https://binpaw.tmall.com/",
                                 image:qrImage,qrHint:"使用手机淘宝扫一扫",actionTitle:"逛逛店铺 ↗")
    }
}

@MainActor struct CompactSidebar: View {
    @ObservedObject private var promotion=SidebarPromotionStore.shared
    @ObservedObject var desk: Desk
    @ObservedObject var pane: Pane
    private func tagName(_ n:Int)->String { [0:"所有标签",1:"灰色",2:"绿色",3:"紫色",4:"蓝色",5:"黄色",6:"红色",7:"橙色"][n] ?? "" }
    private func tagColor(_ n:Int)->Color {[1:Color.gray,2:.green,3:.purple,4:.blue,5:.yellow,6:.red,7:.orange][n] ?? .gray}
    let home = FileManager.default.homeDirectoryForCurrentUser
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack { Text(L("收藏")).font(.caption).foregroundColor(.secondary); Spacer(); Button { desk.saveFavorite() } label: { Image(systemName: "plus") }.buttonStyle(.plain).help(L("收藏当前文件夹")) }.padding(10)
                ForEach(desk.favorites, id: \.self) { path in
                    FolderTreeRow(url: URL(fileURLWithPath: path), title: desk.favoriteNames[path] ?? URL(fileURLWithPath: path).lastPathComponent, pane: pane, desk: desk)
                        .contextMenu { Button(L("重命名收藏…")) { desk.renameFavorite(path) }; Button(L("移除收藏（不删除文件）")) { desk.favorites.removeAll { $0 == path }; desk.persist() } }
                }
                Divider().padding(.vertical, 6)
                Text(L("常用文件夹")).font(.caption).foregroundColor(.secondary).padding(.horizontal, 10).padding(.vertical, 5)
                FolderTreeRow(url: home, title: L("个人文件夹"), pane: pane, desk: desk)
                FolderTreeRow(url: home.appendingPathComponent("Desktop"), title: L("桌面"), pane: pane, desk: desk)
                FolderTreeRow(url: home.appendingPathComponent("Downloads"), title: L("下载"), pane: pane, desk: desk)
                FolderTreeRow(url: home.appendingPathComponent("Documents"), title: L("文稿"), pane: pane, desk: desk)
                FolderTreeRow(url: home.appendingPathComponent("Pictures"), title: L("图片"), pane: pane, desk: desk)
                FolderTreeRow(url: URL(fileURLWithPath: "/Applications"), title: L("应用程序"), pane: pane, desk: desk)
                FolderTreeRow(url: URL(fileURLWithPath: "/Volumes"), title: L("磁盘与外置盘"), pane: pane, desk: desk)
                Divider().padding(.vertical,6)
                Text(L("标签")).font(.caption).foregroundColor(.secondary).padding(.horizontal,10).padding(.vertical,5)
                ForEach([6,7,5,2,4,3,1,0],id:\.self) { number in
                    Button {pane.showTagged(number)} label: {
                        HStack(spacing:9) {
                            if number == 0 {Image(systemName:"tag").foregroundColor(.secondary).frame(width:12)}
                            else {Circle().fill(tagColor(number)).frame(width:10,height:10)}
                            Text(L(tagName(number))).lineLimit(1);Spacer(minLength:0)
                        }.padding(.horizontal,14).padding(.vertical,7).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .background(pane.tagFilter == number ? desk.appearanceColor(.sidebarSelected):.clear)
                        .hoverFeedback().help(L("在系统索引中查找标记文件"))
                }

            }.padding(.bottom, 10)
        }.frame(minWidth: 170, idealWidth: 200, maxWidth: 260).background(desk.appearanceColor(.sidebarBackground)).foregroundColor(desk.appearanceColor(.sidebarText))
             .safeAreaInset(edge:.bottom,spacing:0) {
                if desk.storePromotionVisible {VStack(spacing:0) {
                    Divider();StorePromotion()
                }}
            }
            .task {
                while !Task.isCancelled {
                    await SidebarPromotionStore.shared.refresh()
                    do {try await Task.sleep(nanoseconds:300_000_000_000)} catch {return}
                }
            }
    }
}

private struct BrowserTabShape:Shape {
    func path(in rect:CGRect)->Path {
        let r:CGFloat=11
        let foot:CGFloat=12
        var p=Path()
        p.move(to:CGPoint(x:-foot,y:rect.maxY))
        p.addQuadCurve(to:CGPoint(x:0,y:rect.maxY-foot),control:CGPoint(x:0,y:rect.maxY))
        p.addLine(to:CGPoint(x:0,y:r))
        p.addQuadCurve(to:CGPoint(x:r,y:0),control:.zero)
        p.addLine(to:CGPoint(x:rect.maxX-r,y:0))
        p.addQuadCurve(to:CGPoint(x:rect.maxX,y:r),control:CGPoint(x:rect.maxX,y:0))
        p.addLine(to:CGPoint(x:rect.maxX,y:rect.maxY-foot))
        p.addQuadCurve(to:CGPoint(x:rect.maxX+foot,y:rect.maxY),control:CGPoint(x:rect.maxX,y:rect.maxY))
        p.closeSubpath();return p
    }
}
@MainActor struct ContentView: View {
    @AppStorage("fileItemGap") private var fileGap=10.0
    @ObservedObject var desk: Desk
    @ThumbnailState private var hoveredTab: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(Array(desk.tabs.enumerated()), id: \.element.id) { index, tab in
                            HStack(spacing: 6) {
                                Button { desk.tabIndex = index; desk.active = 0 } label: { TabLabel(pane: tab.left) }.buttonStyle(.plain)
                                Button { desk.closeTab(tab.id) } label: { Image(systemName: "xmark").font(.system(size: 9)) }.buttonStyle(.plain).disabled(desk.tabs.count == 1)
                            }.frame(width:118,height:38).padding(.horizontal, 12)
                                .overlay(TabCardClickSurface(desk:desk,tabID:tab.id))
                                .onDrop(of:[UTType.fileURL.identifier],delegate:TabFileHoverDrop(desk:desk,tabID:tab.id))
                                .foregroundColor(desk.appearanceColor(.tabText))
                                .background {
                                    if desk.tabIndex == index {
                                        BrowserTabShape().fill(Color(nsColor:.textBackgroundColor))
                                    } else if hoveredTab == tab.id {
                                        RoundedRectangle(cornerRadius:9)
                                            .fill(Color.blue.opacity(0.22))
                                            .padding(.horizontal,3).padding(.vertical,4)
                                    }
                                }
                                .overlay(alignment:.trailing) {
                                    if desk.tabIndex != index && desk.tabIndex != index+1 && index < desk.tabs.count-1 && hoveredTab != tab.id && hoveredTab != desk.tabs[index+1].id {
                                        Rectangle().fill(Color.primary.opacity(0.18)).frame(width:1,height:16).allowsHitTesting(false)
                                    }
                                }
                                .opacity(desk.draggingTabID == tab.id ? 0.12:1)
                                .offset(x:desk.tabDragOffset(tab.id))
                                .overlay {
                                    if desk.draggingTabID == tab.id,let target=desk.tabDropTargetID,let targetIndex=desk.tabs.firstIndex(where:{$0.id==target}) {
                                        RoundedRectangle(cornerRadius:9).stroke(Color.blue.opacity(0.7),style:StrokeStyle(lineWidth:1.5,dash:[4,3])).padding(3).offset(x:CGFloat(targetIndex-index)*142).allowsHitTesting(false)
                                    }
                                }
                                .zIndex(desk.draggingTabID == tab.id ? 5:desk.tabIndex == index ? 2:0)
                                .animation(reduceMotion ? nil:.spring(response:0.25,dampingFraction:0.88),value:desk.tabs.map(\.id))
                                .onHover { hovering in
                                    if hovering {hoveredTab=tab.id} else if hoveredTab == tab.id {hoveredTab=nil}
                                }
                                .animation(reduceMotion ? nil : .easeOut(duration:0.12),value:hoveredTab)
                        }
                        Button { desk.newTab() } label: { Image(systemName:"plus").font(.system(size:14,weight:.medium)).foregroundColor(.primary).frame(width:28,height:28) }.buttonStyle(.borderless).navigationHover("新建标签").padding(.leading,8)
                    }.padding(.leading,78).padding(.trailing,6).padding(.top,6)
                }
                Image(nsImage:NSApp.applicationIconImage).resizable().scaledToFit().frame(width:26,height:26).padding(.horizontal,16).accessibilityLabel("轻舟文件")
            }.frame(height:44).background(Color(nsColor:.windowBackgroundColor).overlay(Color.blue.opacity(0.12)))
            BrowserAddressBar(pane:desk.pane,desk:desk).id(ObjectIdentifier(desk.pane)).background(Color(nsColor:.textBackgroundColor))
            Divider()
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(desk.toolbarOrder, id: \.self) { key in
                            Group {
                                if key == "设置" {
                                    if #available(macOS 14.0, *) {
                                        SettingsLink { Image(systemName:"gearshape").font(.system(size:16)).frame(width:28,height:28) }.buttonStyle(.borderless).accessibilityLabel(L("设置")).navigationHover("设置")
                                    } else {
                                        CompactTool(title: "设置", icon: "gearshape", action: { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) }, fontSize: desk.toolbarFontSize)
                                    }
                                } else if let tool = desk.toolbarActions[key] {
                                    CompactTool(title: key, icon: tool.0, action: tool.1, fontSize: desk.toolbarFontSize)
                                }
                            }
                            .onDrag {
                                desk.draggedToolbarItem = key
                                let provider = NSItemProvider()
                                provider.registerDataRepresentation(forTypeIdentifier: toolbarDragType, visibility: .all) { completion in completion(Data(key.utf8), nil); return nil }
                                return provider
                            }
                            .onDrop(of: [toolbarDragType], delegate: ToolbarReorderDrop(desk: desk, target: key))
                        }
                        MouseQuickSwitches().toggleStyle(.switch).controlSize(.small)
                    }
                }
                Image(systemName:"arrow.left.and.right").font(.system(size:12)).help("文件间距")
                Slider(value:Binding(get:{desk.pane.folderGap},set:{desk.pane.folderGap=$0}),in:-10...96).frame(width:80).help("文件间距：\(Int(desk.pane.folderGap))")
                Image(systemName: "photo").font(.system(size: 12))
                Slider(value: Binding(get:{desk.pane.folderIconSize},set:{desk.pane.folderIconSize=$0}), in: 24...384).disabled(!desk.customizationAllowed).frame(width: 88).help(L("缩略图大小"))
                Picker(selection:$desk.languageCode) {
                    ForEach(supportedLanguages,id:\.0) {code,name in Text(code == "system" ? L(name):name).tag(code)}
                } label: {Image(systemName:"globe")}.frame(width:125).help(L("界面语言"))
                Toggle(L("双栏"), isOn: $desk.dual).toggleStyle(.switch).controlSize(.small).onChange(of: desk.dual) { on in if !on { desk.active = 0 } }
            }.padding(.horizontal, 10).padding(.vertical, 2)
            Divider()
            HStack(spacing:0) {
                CompactSidebar(desk: desk, pane: desk.pane).frame(width:180)
                Divider()
                HSplitView {
                    PaneView(pane: desk.left, desk: desk, index: 0).id(ObjectIdentifier(desk.left)).frame(minWidth: 360)
                    if desk.dual { PaneView(pane: desk.right, desk: desk, index: 1).id(ObjectIdentifier(desk.right)).frame(minWidth: 360) }
                }
            }
            FolderOperationNotice(pane:desk.pane)
            if !desk.customizationAllowed {
                HStack {
                    Text(L("试用已结束，请联系邮箱购买授权。")+" · "+L("一次付费，终身使用")).font(.caption)
                    Spacer();Button(L("购买授权")) {desk.showPurchaseOptions()}
                    Button(L("输入授权码")) {desk.enterLicense()}
                }.padding(8)
            }
            if desk.busy { HStack { ProgressView().controlSize(.small); Text(L("处理中，请勿退出…")).font(.caption); Spacer() }.padding(6) }
        }.frame(minWidth: 880, minHeight: 560).disabled(desk.busy)
            .overlay(alignment:.bottom) {
                if desk.busy, let control=desk.operationControl {
                    TimelineView(.periodic(from:.now,by:0.2)) { _ in
                        let progress=control.snapshot
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(ByteCountFormatter.string(fromByteCount:progress.0,countStyle:.file) + " · " + progress.1).lineLimit(1)
                            Button(L("取消")) {control.cancel()}
                        }.padding(12).background(.regularMaterial).cornerRadius(8).padding(8)
                    }
                }
            }
            .background(DeskWindowLink(desk:desk).frame(width:0,height:0))
            .onAppear { desk.start() }
            .alert(L("操作提示"), isPresented: Binding(get: { desk.error != nil }, set: { if !$0 { desk.error = nil } })) { Button(L("好")) { desk.error = nil } } message: { Text(L(desk.error ?? "")) }
    }
}

struct PublicRelease:Decodable {let version:String;let notesZH:String;let notesEN:String}
@MainActor struct FirstUseGuide:View {
    let done:()->Void
    var body:some View {
        VStack(alignment:.leading,spacing:18) {
            Text(L("轻舟文件使用指南")).font(.title2.bold())
            Label(L("空格预览，左右键切换图片"),systemImage:"eye")
            Label(L("滚轮缩放，按住左键拖动预览图片"),systemImage:"magnifyingglass")
            Label(L("开启双栏，拖动文件到另一栏即可复制"),systemImage:"rectangle.split.2x1")
            Label(L("文件夹内图片命名为 f（保留后缀），自动优先作为文件夹封面"),systemImage:"folder")
            Label(L("从空白处按住左键拖动，框选多个文件"),systemImage:"selection.pin.in.out")
            Label(L("设置中可管理右键菜单、语言与主题"),systemImage:"gearshape")
            HStack {Spacer();Button(L("开始使用"),action:done).keyboardShortcut(.defaultAction)}
        }.padding(28).frame(width:490)
    }
}
@main @MainActor struct FolderDeskApp: App {
    @NSApplicationDelegateAdaptor(QingzhouAppDelegate.self) private var applicationDelegate
    @StateObject private var primaryDesk = Desk()
    @StateObject private var windows = DeskWindows.shared
    private var desk:Desk {windows.activeDesk ?? primaryDesk}
    @StateObject private var shortcuts = ShortcutStore.shared
    @AppStorage("firstUseGuideCompleted") private var guideCompleted=false
    @ThumbnailState private var showingGuide=false
    var body: some Scene {
        Window("轻舟文件",id:"main") { ContentView(desk:primaryDesk).ignoresSafeArea(.container,edges:.top).environment(\.hoverFeedbackColor,desk.appearanceColor(.hover)).preferredColorScheme(desk.darkTheme ? .dark : nil).environment(\.locale, Locale(identifier: effectiveLanguage(desk.languageCode))).id(desk.languageCode + "|" + String(desk.thumbnailCacheRevision)).onAppear {if !guideCompleted {showingGuide=true}}.sheet(isPresented:$showingGuide) {FirstUseGuide {guideCompleted=true;showingGuide=false}.interactiveDismissDisabled()} }.windowStyle(.hiddenTitleBar).defaultSize(width:1120,height:740)
            .commands {
                CommandGroup(after:.appInfo) {
                    Button(L("检查更新")) {desk.checkForUpdates()}.disabled(desk.checkingUpdate)
                    Button(L("使用指南")) {showingGuide=true}
                    Button(L("版本更新记录")) {NSWorkspace.shared.open(URL(string:"https://binpaw.cn/changelog.html")!)}
                }
                CommandGroup(replacing:.newItem) {
                    Button(L("新建标签")) { desk.newTab() }.keyboardShortcut(shortcuts.key("file.tab"),modifiers:shortcuts.modifiers("file.tab")).disabled(desk.busy)
                    Button(L("关闭标签或窗口")) { desk.closeActiveTabOrWindow() }.keyboardShortcut(shortcuts.key("file.close"),modifiers:shortcuts.modifiers("file.close")).disabled(desk.busy)
                    Button(L("关闭窗口")) { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut("w", modifiers: [.command, .shift]).disabled(desk.busy)
                }
                CommandMenu(L("录屏")) {
                    Button("开始 / 停止录屏") {Recorder.shared.hotKeyAction()}
                    Button("暂停 / 继续录屏") {Recorder.shared.togglePause()}
                    Button("打开录屏面板") {desk.openRecorder()}
                    Button("系统截图工具") {desk.openScreenshot()}.keyboardShortcut(shortcuts.key("screen.shot"),modifiers:shortcuts.modifiers("screen.shot"))
                }
                CommandMenu("图片编辑") {
                    Button("按款批量出图…") {EditorWorkspace.shared.batchExport()}.keyboardShortcut(shortcuts.key("editor.batch"),modifiers:shortcuts.modifiers("editor.batch"))
                }
                CommandMenu(L("文件夹")) {
                    Button(L("下一个标签")) { desk.cycleTab(1) }.keyboardShortcut(.tab,modifiers:.control).disabled(desk.busy)
                    Button(L("上一个标签")) { desk.cycleTab(-1) }.keyboardShortcut(.tab,modifiers:[.control,.shift]).disabled(desk.busy)
                    Divider()
                    Button(L("返回上一级")) { desk.pane.goUp() }.keyboardShortcut(.leftArrow,modifiers:.option).disabled(desk.busy)
                    Button(L("返回下一级")) { desk.pane.goDown() }.keyboardShortcut(.rightArrow,modifiers:.option).disabled(desk.busy)
                    Button(L("刷新")) { desk.pane.refresh() }.keyboardShortcut(shortcuts.key("file.refresh"),modifiers:shortcuts.modifiers("file.refresh")).disabled(desk.busy)
                    Button(L("新建文件夹")) { desk.newFolder() }.keyboardShortcut(shortcuts.key("file.folder"),modifiers:shortcuts.modifiers("file.folder")).disabled(desk.busy)
                }
            }
        Settings { DeskSettings(desk: desk).environment(\.hoverFeedbackColor,desk.appearanceColor(.hover)).preferredColorScheme(desk.darkTheme ? .dark : nil).environment(\.locale, Locale(identifier: effectiveLanguage(desk.languageCode))) }
    }
}

@MainActor struct ExpandableSettingsGroup<Content:View>:View {
    let title:String
    let content:Content
    @ThumbnailState private var expanded=false
    init(_ title:String,@ViewBuilder content:()->Content) {self.title=title;self.content=content()}
    var body:some View {
        Section {
            Button {expanded.toggle()} label: {
                HStack(spacing:9) {
                    Image(systemName:expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size:14,weight:.semibold)).frame(width:20)
                    Text(title).font(.headline)
                    Spacer()
                }.padding(.vertical,6).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain).hoverFeedback()
                .accessibilityValue(L(expanded ? "收起详情" : "展开详情"))
            if expanded {content}
        }
    }
}

@MainActor struct DeskSettings: View {
    @ObservedObject var desk: Desk
    @ThumbnailState private var purchaseDetailsExpanded=false
    @ThumbnailState private var displayOptionsExpanded=false
    @ThumbnailState private var selectedPage=0
    var body: some View {
        TabView(selection:$selectedPage) {
            Form {MouseToolsSettings(mode:0)
Section(L("语言")) {
                Picker(L("界面语言"), selection: $desk.languageCode) {
                    ForEach(supportedLanguages, id: \.0) { code, name in Text(code == "system" ? L(name) : name).tag(code) }
                }
                Text(L("切换后立即更新界面；系统对话框的语言由 macOS 决定。")).font(.caption).foregroundColor(.secondary)
            }
Section(L("缓存管理")) {
                Text(L("缩略图会缓存在磁盘上，重启软件后仍可显示；云端同步异常时也能看到已缓存的封面。清理后，正在浏览的内容会重新生成缩略图。")).font(.caption).foregroundColor(.secondary)
                Button(L("清理缩略图缓存")) {desk.clearThumbnailCache()}
                Button(L("释放所选云盘文件空间…")) {desk.cloudAction(.evict)}
                    .disabled(desk.pane.selectionURLs.isEmpty || !desk.pane.selectionURLs.allSatisfy {$0.path.contains("/Library/CloudStorage/SynologyDrive")})
                Text(L("群晖文件内容缓存在云盘原路径中，由群晖管理。释放磁盘空间请选中文件，右键选择群晖云盘→释放空间。")).font(.caption).foregroundColor(.secondary)
            }
Section(L("维护")) {
                Button(L("恢复默认设置…")) {desk.resetSettings()}
                Button(L("导出诊断日志")) {desk.exportDiagnostics()}
                Text(L("恢复默认设置会重置收藏、标签页和全部设置，不会删除任何文件。诊断日志会保存到桌面。")).font(.caption).foregroundColor(.secondary)
            }
Section(L("快捷操作")) {
                Text(L("空格预览；滚轮以鼠标位置缩放，按住左键拖动，左右键切图。\n⌘ / Shift 单击多选；⌘A 全选；⌘C 复制；⌘X 剪切；⌘V 粘贴。\nDel 移到废纸篓；输入文字时仍为文字删除。\n⌘T 新建标签；⌘W 关闭标签；⇧⌘W 关闭窗口。\n左滑 / ⌘[ 返回父文件夹；右滑 / ⌘] 返回刚才的子文件夹。"))
                    .font(.callout).foregroundColor(.secondary)
            }
}.formStyle(.grouped).tabItem {Label("通用与权限",systemImage:"gearshape")}.tag(0)
            Form {MouseToolsSettings(mode:1)}.formStyle(.grouped).tabItem {Label("滚轮",systemImage:"computermouse")}.tag(1)
            UnifiedShortcutsSettings().tabItem {Label("快捷键",systemImage:"keyboard")}.tag(5)
            otherSettings.tabItem {Label("文件与外观",systemImage:"folder")}.tag(3)
            Form {Section(L("广告")) {
                Text(L("侧栏保留一个 BINPAW 男装 · 童装广告位，关闭需要管理密码。")).font(.caption).foregroundColor(.secondary)
                Button(L(desk.storeAdHiddenByOwner ? "显示广告" : "关闭广告")) {desk.changeStoreAdVisibility()}
            }
Section(L("官网")) {
                Text(desk.officialWebsite).textSelection(.enabled)
                Button(L("修改官网网址")) {desk.changeOfficialWebsite()}
                Text(L("官网网址已锁定，修改需要管理密码。")).font(.caption).foregroundColor(.secondary)
                Button(L("检查更新")) {desk.checkForUpdates()}.disabled(desk.checkingUpdate)
                Button(L("版本更新记录")) {NSWorkspace.shared.open(URL(string:"https://binpaw.cn/changelog.html")!)}
                Button(L("打开官网")) {desk.openOfficialWebsite()}.disabled(normalizedOfficialURL(desk.officialWebsite)==nil)
                Text("52binpaw@gmail.com").textSelection(.enabled)
                Button(L("发送反馈")) { desk.sendFeedback() }
                Button(L("自愿赞助")) {desk.supportAuthor()}
                Text(L("软件全部功能免费，赞助完全自愿，不影响使用。")).font(.caption).foregroundColor(.secondary)
            }}
                .formStyle(.grouped).tabItem {Label("联系作者",systemImage:"envelope")}.tag(4)
        }.padding(12).frame(width:650,height:700)
        .onAppear {selectedPage=0}
        .onReceive(NotificationCenter.default.publisher(for:NSWindow.willCloseNotification)) { note in
            if let window=note.object as? NSWindow, window.identifier?.rawValue == "com_apple_SwiftUI_Settings_window" {selectedPage=0}
        }
    }
    private var otherSettings:some View {
        Form {
            
            
            Section(L("颜色外观")) {
                HStack { Text(L("文件名文字大小")); Slider(value: $desk.filenameFontSize, in: 10...24, step: 1); Text("\(Int(desk.filenameFontSize))") }
                HStack { Text(L("缩略图大小")); Slider(value: Binding(get:{desk.pane.folderIconSize},set:{desk.pane.folderIconSize=$0}), in: 24...384).disabled(!desk.customizationAllowed) }
                    Text(L("颜色外观")).font(.headline)
                Text(L("标签、地址栏、文字和悬停效果采用统一配色，仅保留侧栏的颜色调整。")).font(.caption).foregroundColor(.secondary)
                ForEach([AppearanceColor.sidebarBackground, .sidebarSelected], id: \.rawValue) { role in
                    ColorPicker(L(role.title), selection: Binding(get: {desk.appearanceColor(role)}, set: {desk.setAppearanceColor($0,for:role)}), supportsOpacity:false)
                }
                Button(L("恢复侧栏默认颜色")) {
                    desk.appearanceColors.removeValue(forKey:AppearanceColor.sidebarBackground.rawValue)
                    desk.appearanceColors.removeValue(forKey:AppearanceColor.sidebarSelected.rawValue)
                }
                    Text(L("工具栏与文字")).font(.headline)
                Text(L("拖动工具栏图标可调整顺序，重启后保留。")).font(.caption).foregroundColor(.secondary)
                Button(L("恢复默认工具栏顺序")) { desk.toolbarOrder = defaultToolbarOrder }
                    Text(L("文件与文件夹显示")).font(.headline)
                Toggle(L("显示文件后缀名（不修改实际文件名）"), isOn: $desk.showExtensions)
                Toggle(L("显示隐藏文件和文件夹"), isOn: $desk.showHidden)
                Toggle(L("浏览时按需读取云端图片，生成缩略图"), isOn: $desk.readCloudImages)
                Text(L("按需读取会缓存相应文件到本地，占用磁盘空间。")).font(.caption).foregroundColor(.secondary)
                Toggle(L("显示图片、视频和文档缩略图"), isOn: $desk.showThumbnails)
                Toggle(L("用文件夹内图片显示封面（f 图片优先）"), isOn: $desk.showFolderCovers).disabled(!desk.showThumbnails)
                    Text(L("窗口与标签")).font(.headline)
                Toggle(L("启动时恢复上次打开的标签"), isOn: $desk.restoreTabs)
                Picker(L("新标签默认视图"), selection: $desk.defaultGrid) { Text(L("图标")).tag(true); Text(L("列表")).tag(false) }
                    Text(L("操作提示")).font(.headline)
                Toggle(L("删除前提示（确认一次后自动关闭）"), isOn: $desk.promptBeforeTrash)
                Toggle(L("生成副本前提示（确认一次后自动关闭）"), isOn: $desk.promptBeforeDuplicate)
                Text(L("跨文件夹重名仍可选择覆盖或生成副本，覆盖不会自动执行。")).font(.caption).foregroundColor(.secondary)
            }
            Section(L("右键菜单管理")) {
                Text(L("关闭开关可隐藏对应右键菜单项，不影响文件。")).font(.caption).foregroundColor(.secondary)
                Text(L("文件右键菜单")).font(.headline)
                ForEach(contextMenuKeys, id: \.self) { key in
                    Toggle(L(key), isOn: Binding(get: { desk.contextVisible(key) }, set: { visible in
                        if visible { desk.hiddenContextItems.remove(key) } else { desk.hiddenContextItems.insert(key) }
                    }))
                }
                Text(L("空白区右键菜单")).font(.headline)
                ForEach(blankContextMenuKeys,id:\.self) {key in
                    Toggle(L(key),isOn:Binding(get:{desk.blankContextVisible(key)},set:{visible in
                        if visible {desk.hiddenBlankContextItems.remove(key)} else {desk.hiddenBlankContextItems.insert(key)}
                    }))
                }
                Button(L("恢复全部右键菜单")) { desk.hiddenContextItems = [];desk.hiddenBlankContextItems=[] }
            }
            
            
            
            
        }.formStyle(.grouped)
    }
}

// A single event tap owns global mouse interception; tagged synthetic events bypass it.
final class GlobalMouseTools: ObservableObject {
    static let shared = GlobalMouseTools()
    @Published var status="尚未启动"
    @Published var received=0
    private var activationObserver: NSObjectProtocol?
    private var launchObserver:NSObjectProtocol?
    private var safetyInitialized=false
    func requestSwitch(_ key:String,enabled:Bool) {
        if enabled {
            let tools=conflictingTools()
            if !tools.isEmpty {
                disableForSafety("无法开启：检测到 "+tools.joined(separator:"、")+" 仍在运行。请从其菜单选择退出；仅关闭设置窗口无效。")
                let reason=status
                DispatchQueue.main.async {let alert=NSAlert();alert.messageText="鼠标工具冲突";alert.informativeText=reason;alert.addButton(withTitle:"知道了");alert.runModal()}
                return
            }
        }
        UserDefaults.standard.set(enabled,forKey:key)
        restart()
        if enabled {
            let result=status
            DispatchQueue.main.async {let alert=NSAlert();alert.messageText="全局鼠标工具";alert.informativeText=result;alert.addButton(withTitle:"知道了");alert.runModal()}
        }
    }
    func showEnableResult() {
        let alert=NSAlert();alert.messageText="全局鼠标工具"
        alert.informativeText=status+"\n请勿与 iScroll、Mos 等滚轮增强工具同时启用。出现异常请保持轻舟鼠标功能关闭。"
        alert.addButton(withTitle:"知道了");alert.runModal()
    }
    private func conflictingTools()->[String] {
        NSWorkspace.shared.runningApplications.compactMap {app in
            let value=((app.bundleIdentifier ?? "")+" "+(app.localizedName ?? "")+" "+(app.executableURL?.path ?? "")).lowercased()
            return ["iscroll","mos.app","com.caldis.mos","mac-mouse-fix","linearmouse","betterandbetter"].contains(where:value.contains) ? app.localizedName:nil
        }
    }
    private func disableForSafety(_ reason:String) {
        UserDefaults.standard.set(false,forKey:"globalSmooth")
        UserDefaults.standard.set(false,forKey:"globalGestures")
        restart();status=reason
    }
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var timer: Timer?
    private var pendingX: Double = 0
    private var pendingY: Double = 0
    private var origin: CGPoint?
    private var directions: [Int] = []
    private var last: CGPoint?
    private var scrollTarget: pid_t = 0
    private var fractionX=0.0, fractionY=0.0
    private var lastTick=ProcessInfo.processInfo.systemUptime
    private let tag: Int64 = 0x514D4F555345
    func start() {
        if !safetyInitialized {
            safetyInitialized=true
            // Recovery build deliberately requires a fresh opt-in after a system freeze.
            UserDefaults.standard.set(false,forKey:"globalSmooth")
            UserDefaults.standard.set(false,forKey:"globalGestures")
            launchObserver=NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didLaunchApplicationNotification,object:nil,queue:.main) { [weak self] _ in
                guard let self else {return}
                let tools=self.conflictingTools()
                if !tools.isEmpty {self.disableForSafety("检测到其他鼠标工具："+tools.joined(separator:"、")+"。轻舟鼠标增强已关闭，请使用原工具。")}
            }
        }
        if activationObserver == nil {
            activationObserver=NotificationCenter.default.addObserver(forName:NSApplication.didBecomeActiveNotification,object:nil,queue:.main) { [weak self] _ in
                guard let self, self.tap == nil else {return};self.start()
            }
        }
        guard tap == nil else { return }
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey:"globalSmooth") else { status="鼠标功能均已关闭";return }
        let tools=conflictingTools()
        guard tools.isEmpty else {
            defaults.set(false,forKey:"globalSmooth");defaults.set(false,forKey:"globalGestures")
            status="检测到其他鼠标工具："+tools.joined(separator:"、")+"。已阻止轻舟鼠标增强启动，请使用原工具。";return
        }
        guard AXIsProcessTrusted() else {status="系统尚未授予当前版本权限。请在系统设置关闭再打开轻舟文件权限，然后回到这里重试。";return}
        let mask = [CGEventType.scrollWheel].reduce(UInt64(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap:.cgSessionEventTap,place:.headInsertEventTap,options:.defaultTap,eventsOfInterest:mask,callback:{ _, type, event, _ in
            GlobalMouseTools.shared.handle(type,event)
        },userInfo:nil) else { status="鼠标监听启动失败，请退出其他滚轮工具，再退出并重新打开轻舟文件。";return }
        tap = port
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault,port,0)
        CFRunLoopAddSource(CFRunLoopGetMain(),source,.commonModes)
        CGEvent.tapEnable(tap:port,enable:true)
        status="鼠标监听已启动，等待鼠标操作"
    }
    func restart() {
        timer?.invalidate(); timer=nil; pendingX=0; pendingY=0; fractionX=0;fractionY=0;origin=nil; last=nil; directions=[]
        if let tap { CFMachPortInvalidate(tap) }; tap=nil
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(),source,.commonModes) }; source=nil
        start()
    }
    private func handle(_ type:CGEventType,_ event:CGEvent)->Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap:tap,enable:true) }
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == tag { return Unmanaged.passUnretained(event) }
        // Publish outside the event-tap callback to avoid view work delaying input.
        DispatchQueue.main.async {self.received += 1;self.status="鼠标监听正常，已收到 \(self.received) 次输入"}
        let defaults=UserDefaults.standard
        let app=NSWorkspace.shared.frontmostApplication
        let blocked=defaults.string(forKey:"mouseExcludedApps")?.split(separator:",").map {$0.trimmingCharacters(in:.whitespacesAndNewlines)} ?? []
        if type != .scrollWheel, blocked.contains(app?.bundleIdentifier ?? "") {return Unmanaged.passUnretained(event)}
        if type == .scrollWheel, app?.processIdentifier == ProcessInfo.processInfo.processIdentifier,
           defaults.bool(forKey:"previewZoomActive") {pendingX=0;pendingY=0;return Unmanaged.passUnretained(event)}
        if type == .scrollWheel, event.flags.contains(.maskControl) {return Unmanaged.passUnretained(event)}
        if type == .scrollWheel, defaults.bool(forKey:"globalSmooth"), event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 {
            let gain=max(0.2,defaults.object(forKey:"mouseGain") as? Double ?? 2.4)
            let sign=defaults.bool(forKey:"mouseReverse") ? -1.0 : 1.0
            let target=app?.processIdentifier ?? 0
            if scrollTarget != target {pendingX=0;pendingY=0};scrollTarget=target
            let step=defaults.object(forKey:"mouseStep") as? Double ?? 34
            let boost=event.flags.contains(.maskAlternate) ? 3.0:1.0
            var y=event.getDoubleValueField(.scrollWheelEventDeltaAxis1)*step*gain*sign*boost
            var x=event.getDoubleValueField(.scrollWheelEventDeltaAxis2)*step*gain*sign*boost
            if event.flags.contains(.maskShift) {swap(&x,&y)}
            if pendingY*y<0 {pendingY=0;fractionY=0}
            if pendingX*x<0 {pendingX=0;fractionX=0}
            pendingY += y; pendingX += x
            if timer == nil {
                lastTick=ProcessInfo.processInfo.systemUptime
                let t=Timer(timeInterval:1/120,repeats:true) { [weak self] _ in self?.tick() }
                timer=t; RunLoop.main.add(t,forMode:.common)
            }
            return nil
        }

        return Unmanaged.passUnretained(event)
    }
    private func tick() {
        if UserDefaults.standard.bool(forKey:"previewZoomActive"),NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            pendingX=0;pendingY=0;fractionX=0;fractionY=0;timer?.invalidate();timer=nil;return
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == scrollTarget else {
            pendingX=0;pendingY=0;timer?.invalidate();timer=nil;return
        }
        let duration=UserDefaults.standard.object(forKey:"mouseDuration") as? Double ?? 0.35
        let now=ProcessInfo.processInfo.systemUptime
        let dt=min(0.05,max(0.001,now-lastTick));lastTick=now
        let factor=1-exp(-dt/max(0.015,duration/4.6))
        let finish=abs(pendingX)+abs(pendingY)<0.05
        let dx=finish ? pendingX:pendingX*factor,dy=finish ? pendingY:pendingY*factor
        pendingX -= dx;pendingY -= dy
        fractionX += dx;fractionY += dy
        let x=Int32(fractionX.rounded(.towardZero)),y=Int32(fractionY.rounded(.towardZero))
        fractionX -= Double(x);fractionY -= Double(y)
        if finish {pendingX=0;pendingY=0;timer?.invalidate();timer=nil}
        guard x != 0 || y != 0 else {return}
        if let e=CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,wheel1:y,wheel2:x,wheel3:0) {
            e.setIntegerValueField(.scrollWheelEventIsContinuous,value:1)
            e.setIntegerValueField(.eventSourceUserData,value:tag);e.post(tap:.cgSessionEventTap)
        }
    }
}

private struct MouseToolsSettings: View {
    var mode:Int = 0
    @ObservedObject private var mouse=GlobalMouseTools.shared
    @AppStorage("globalSmooth") private var smooth=false
    @AppStorage("mouseReverse") private var reverse=false
    @AppStorage("mouseGain") private var gain=2.4
    @AppStorage("mouseStep") private var step=34.0
    @AppStorage("mouseDuration") private var duration=0.35
    @ThumbnailState private var settingsRevision=0
    @ThumbnailState private var login=SMAppService.mainApp.status == .enabled
    @ThumbnailState private var message=""
    var body: some View {
        if mode == 0 {
        Toggle("开机启动",isOn:Binding(get:{login},set:{ value in
            do {
                if value {try SMAppService.mainApp.register()} else {try SMAppService.mainApp.unregister()}
                login=SMAppService.mainApp.status == .enabled
                message=SMAppService.mainApp.status == .requiresApproval ? "请在系统设置 → 通用 → 登录项中允许轻舟文件。" : ""
            } catch {message="开机启动设置失败：\(error.localizedDescription)";login=SMAppService.mainApp.status == .enabled}
        }))
        }
        if mode == 1 {
        Toggle("全局平滑滚轮",isOn:Binding(get:{smooth},set:{GlobalMouseTools.shared.requestSwitch("globalSmooth",enabled:$0)}))
        if smooth {
            Toggle("反向滚动（仅鼠标滚轮）",isOn:$reverse)
            HStack {Text("平滑时长");Slider(value:$duration,in:0.05...0.6,step:0.05);Text(String(format:"%.2f 秒",duration))}
            HStack {Text("单次步长");Slider(value:$step,in:4...40,step:1);Text("\(Int(step))")}
            Text("Shift + 滚轮：横向滚动；Option + 滚轮：3 倍加速；Control + 滚轮：临时使用原始滚动。").font(.caption)
            HStack { Text("滚轮速度");Slider(value:$gain,in:0.2...4,step:0.1);Text(String(format:"%.1f",gain)) }
        }
        Button("恢复舒适默认值") {duration=0.35;step=34;gain=2.4;reverse=false}
        }


        if mode == 1 {
            Section("鼠标工具权限与状态") {
        Text(mouse.status).font(.callout).foregroundColor(.secondary)
        Text("授权步骤：① 打开系统设置 → 隐私与安全性 → 设备控制和数据访问（或辅助功能）；② 打开轻舟文件开关；③ 回到这里点击重新启用。若开关已开但无效，请关闭后重新打开，再重启轻舟文件。").font(.caption)
        Button("打开辅助功能权限设置") {
            NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        }
        Button("授权后重新启用鼠标工具") {GlobalMouseTools.shared.restart()}
        Text("全局功能需要辅助功能权限；触控板保持系统滚动方式。请避免同时开启其他软件的滚轮增强。").font(.caption).foregroundColor(.secondary)
            }
        }
    }
    private func updateMouse() {
        if smooth {
            let options=[kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        GlobalMouseTools.shared.restart()
        GlobalMouseTools.shared.showEnableResult()
    }
}

private struct MouseQuickSwitches:View {
    @AppStorage("globalSmooth") private var smooth=false
    var body:some View {
        Toggle("全局平滑滚轮",isOn:Binding(get:{smooth},set:{GlobalMouseTools.shared.requestSwitch("globalSmooth",enabled:$0)}))
    }
}

@MainActor private struct BrowserAddressBar:View {
    @ObservedObject var pane:Pane
    @ObservedObject var desk:Desk
    @ThumbnailState private var hoveredPart:Int?
    @ThumbnailState private var searching=false
    @ThumbnailState private var searchMonitor:Any?
    @FocusState private var searchFocused:Bool
    private func closeSearch() {searching=false;searchFocused=false;pane.query=""}
    var body:some View {
        HStack(spacing:12) {
            Button(action:pane.back) {Image(systemName:"chevron.left")}.disabled(!pane.backAvailable).navigationHover("后退")
            Button(action:pane.forward) {Image(systemName:"chevron.right")}.disabled(!pane.forwardAvailable).navigationHover("前进")
            Button(action:pane.goUp) {Image(systemName:"arrow.up")}.navigationHover("返回上一级")
            Button(action:pane.refresh) {Image(systemName:"arrow.clockwise")}.navigationHover("刷新")
            HStack(spacing:8) {
                Button(action:desk.chooseFolder) {Image(systemName:"folder")}.navigationHover("打开文件夹…")
                    GeometryReader { geometry in
                    ScrollView(.horizontal,showsIndicators:false) {
                        HStack(spacing:1) {
                            ForEach(Array(pane.path.pathComponents.enumerated()),id:\.offset) {index,part in
                                if pane.path.pathComponents.count <= 4 || geometry.size.width > CGFloat(pane.path.pathComponents.joined().count)*8+CGFloat(pane.path.pathComponents.count)*20 || index == 0 || index >= pane.path.pathComponents.count-3 {
                                Button(part == "/" ? "Macintosh HD":part) {
                                    let path=NSString.path(withComponents:Array(pane.path.pathComponents.prefix(index+1)))
                                    pane.navigate(URL(fileURLWithPath:path))
                                }.buttonStyle(.plain)
                                .padding(.horizontal,2).padding(.vertical,3)
                                .background(hoveredPart == index ? Color.primary.opacity(0.12):Color.clear,in:RoundedRectangle(cornerRadius:5))
                                .onHover {hoveredPart = $0 ? index:nil}
                                if index < pane.path.pathComponents.count-1 {Image(systemName:"chevron.right").font(.system(size:9)).foregroundColor(.secondary)}
                                } else if index == 1 {
                                    Menu("…") {
                                        ForEach(1..<max(2,pane.path.pathComponents.count-3),id:\.self) { hidden in
                                            Button(pane.path.pathComponents[hidden]) {
                                                pane.navigate(URL(fileURLWithPath:NSString.path(withComponents:Array(pane.path.pathComponents.prefix(hidden+1)))))
                                            }
                                        }
                                    }.menuStyle(.borderlessButton).fixedSize().help(L("显示上级路径"))
                                    Image(systemName:"chevron.right").font(.system(size:9)).foregroundColor(.secondary)
                                }
                            }
                            Color.clear.frame(minWidth:24,maxWidth:.infinity,minHeight:24)
                                .allowsHitTesting(false)
                        }.frame(minWidth:geometry.size.width,alignment:.leading)
                    }
                    }.frame(height:26)
                Button {NSPasteboard.general.clearContents();NSPasteboard.general.setString(pane.path.path,forType:.string);pane.notify(L("路径已复制"))} label:{Image(systemName:"doc.on.doc")}.navigationHover("复制路径")
            }.padding(.horizontal,10).padding(.vertical,2)
                .background {
                    Capsule().fill(Color.primary.opacity(0.055))
                }
            HStack(spacing:5) {
                Button {searching=true;searchFocused=true} label:{Image(systemName:"magnifyingglass")}
                    .navigationHover("搜索当前文件夹")
                if searching {
                    TextField(L("搜索当前文件夹"),text:$pane.query).textFieldStyle(.plain)
                        .focused($searchFocused).onExitCommand {closeSearch()}
                        .frame(width:180)
                    Button {closeSearch()} label:{Image(systemName:"xmark.circle.fill").foregroundColor(.secondary)}
                }
            }.padding(.horizontal,searching ? 8:0).padding(.vertical,4)
                .background(searching ? Color(nsColor:.controlBackgroundColor):.clear,in:Capsule())
                .animation(.easeOut(duration:0.15),value:searching)
        }.buttonStyle(.borderless).padding(.horizontal,14).frame(height:44)
            .onAppear {
                searchMonitor=NSEvent.addLocalMonitorForEvents(matching:.leftMouseDown) {event in
                    guard searching,let content=event.window?.contentView else {return event}
                    let hit=content.hitTest(content.convert(event.locationInWindow,from:nil))
                    if hit is PaneBlankView {closeSearch()}
                    return event
                }
            }
            .onDisappear {if let searchMonitor {NSEvent.removeMonitor(searchMonitor)}}
            .onChange(of:pane.path) {_ in closeSearch()}
    }
}


private struct ResizableFileColumn:View {
    let title:String
    @Binding var width:Double
    var minimum:Double=70
    @ThumbnailState private var original:Double?
    var body:some View {
        HStack(spacing:0) {
            Text(title).font(.caption.bold());Spacer(minLength:0)
            Rectangle().fill(Color.secondary.opacity(0.4)).frame(width:5,height:24)
                .contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged {value in
                    if original == nil {original=width}
                    width=max(minimum,min(1400,(original ?? width)+value.translation.width))
                }.onEnded {_ in original=nil})
        }.frame(width:width).help("拖动右侧分隔线调整列宽")
    }
}

@MainActor final class FileListHeaderView:NSView {
    var widths:[Double]=[]
    var resize:(Int,Double)->Void={_,_ in}
    var sortColumn:(Int)->Void={_ in}
    var sort=0, descending=false
    private var dragColumn:Int?
    private var startX=0.0, startWidth=0.0
    override func resetCursorRects() {
        var edge=0.0
        for width in widths {edge+=width;addCursorRect(NSRect(x:edge-8,y:0,width:16,height:bounds.height),cursor:.resizeLeftRight)}
    }
    override func draw(_ rect:NSRect) {
        NSColor(calibratedWhite:0.90,alpha:1).setFill();bounds.fill()
        var x=0.0
        for (i,width) in widths.enumerated() {
            if width == 0 {continue}
            let active=[0,2,3,1][i] == sort
            let text=["名称","大小","类型","日期"][i]+(active ? (descending ? " ▾":" ▴"):"")
            (text as NSString).draw(at:NSPoint(x:x+5,y:8),withAttributes:[.font:NSFont.systemFont(ofSize:12,weight:.medium),.foregroundColor:NSColor.labelColor])
            x+=width;NSColor.separatorColor.setFill();NSRect(x:x-2,y:0,width:3,height:bounds.height).fill()
        }
    }
    override func mouseDown(with event:NSEvent) {
        let x=convert(event.locationInWindow,from:nil).x
        var edge=0.0;dragColumn=nil
        for (i,width) in widths.enumerated() {edge+=width;if abs(x-edge)<9 {dragColumn=i;startX=x;startWidth=width;return}}
        edge=0
        for (i,width) in widths.enumerated() {edge+=width;if x<edge {sortColumn(i);return}}
    }
    override func mouseDragged(with event:NSEvent) {
        guard let i=dragColumn else {return}
        let x=convert(event.locationInWindow,from:nil).x
        resize(i,max(i == 0 ? 160:70,min(1400,startWidth+x-startX)))
    }
    override func mouseUp(with event:NSEvent) {dragColumn=nil}
    @objc private func resetWidths() {for (i,w) in [340.0,100,120,180].enumerated() {resize(i,w)}}
    @objc private func compactWidths() {for (i,w) in [240.0,80,90,140].enumerated() {resize(i,w)}}
    @objc private func toggleColumn(_ sender:NSMenuItem) {
        let i=sender.tag
        resize(i,widths[i]>0 ? 0:[340.0,100,120,180][i])
    }
    override func menu(for event:NSEvent)->NSMenu? {
        let menu=NSMenu()
        for i in 1...3 {
            let item=NSMenuItem(title:["名称","大小","类型","日期"][i],action:#selector(toggleColumn(_:)),keyEquivalent:"")
            item.tag=i;item.target=self;item.state=widths[i]>0 ? .on:.off;menu.addItem(item)
        }
        menu.addItem(.separator())
        for (title,action) in [("恢复默认列宽",#selector(resetWidths)),("紧凑列宽",#selector(compactWidths))] {
            let item=NSMenuItem(title:title,action:action,keyEquivalent:"");item.target=self;menu.addItem(item)
        }
        return menu
    }
}
private struct FileListHeader:NSViewRepresentable {
    let widths:[Double]
    let sort:Int
    let descending:Bool
    let resize:(Int,Double)->Void
    let sortColumn:(Int)->Void
    func makeNSView(context:Context)->FileListHeaderView {FileListHeaderView()}
    func updateNSView(_ view:FileListHeaderView,context:Context) {
        view.widths=widths;view.sort=sort;view.descending=descending;view.resize=resize;view.sortColumn=sortColumn;view.needsDisplay=true;view.window?.invalidateCursorRects(for:view)
    }
}

private struct InlineFileNameEditor:View {
    let url:URL
    let commit:(String)->Void
    let cancel:()->Void
    @ThumbnailState private var name=""
    @FocusState private var focused:Bool
    @ThumbnailState private var completed=false
    @ThumbnailState private var clickMonitor:Any?
    private func save() {
        guard !completed else {return}
        if name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {completed=true;cancel();return}
        guard safeName(name) else {return}
        completed=true
        commit(retainedExtension.isEmpty ? name:name+"."+retainedExtension)
    }
    private var retainedExtension:String {
        let values=try? url.resourceValues(forKeys:[.isDirectoryKey,.isPackageKey])
        if values?.isDirectory == true && values?.isPackage != true {return ""}
        return url.pathExtension
    }
    var body:some View {
        TextField("文件名",text:$name).textFieldStyle(.roundedBorder).focused($focused)
            .onAppear {name=retainedExtension.isEmpty ? url.lastPathComponent:url.deletingPathExtension().lastPathComponent;focused=true
                clickMonitor=NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown]) {event in
                    if let editor=NSApp.keyWindow?.firstResponder as? NSTextView,editor.isFieldEditor,
                       event.window === editor.window,
                       editor.convert(editor.bounds,to:nil).contains(event.locationInWindow) {return event}
                    save();return event
                }
            }
            .onSubmit {save()}
            .onExitCommand {completed=true;cancel()}
            .onChange(of:focused) {value in if !value {save()}}
            .onDisappear {if let clickMonitor {NSEvent.removeMonitor(clickMonitor)}}
            .accessibilityLabel("正在重命名文件")
    }
}
