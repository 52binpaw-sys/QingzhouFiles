import SwiftUI
import AppKit
import Carbon
struct AppShortcut:Codable,Equatable {
 var code:UInt16;var text:String;var flags:UInt
 var modifiers:NSEvent.ModifierFlags {NSEvent.ModifierFlags(rawValue:flags)}
 var label:String {let m=modifiers;return (m.contains(.control) ? "⌃":"")+(m.contains(.option) ? "⌥":"")+(m.contains(.shift) ? "⇧":"")+(m.contains(.command) ? "⌘":"")+text.uppercased()}
 var carbon:UInt32 {let m=modifiers;return UInt32((m.contains(.command) ? cmdKey:0)|(m.contains(.shift) ? shiftKey:0)|(m.contains(.option) ? optionKey:0)|(m.contains(.control) ? controlKey:0))}
 var eventModifiers:SwiftUI.EventModifiers {var m:SwiftUI.EventModifiers=[];if modifiers.contains(.command) {m.insert(.command)};if modifiers.contains(.shift) {m.insert(.shift)};if modifiers.contains(.control) {m.insert(.control)};if modifiers.contains(.option) {m.insert(.option)};return m}
}
@MainActor final class ShortcutStore:ObservableObject {
 static let shared=ShortcutStore()
 static let actions:[(String,String,AppShortcut)]=[
 ("file.tab","文件：新建标签",.init(code:17,text:"t",flags:NSEvent.ModifierFlags.command.rawValue)),
 ("file.close","关闭当前标签 / 图片",.init(code:13,text:"w",flags:NSEvent.ModifierFlags.command.rawValue)),
 ("file.refresh","文件：刷新",.init(code:15,text:"r",flags:NSEvent.ModifierFlags.command.rawValue)),
 ("file.folder","文件：新建文件夹",.init(code:45,text:"n",flags:NSEvent.ModifierFlags([.command,.shift]).rawValue)),
 ("screen.shot","截图：打开系统工具",.init(code:23,text:"5",flags:NSEvent.ModifierFlags([.command,.option]).rawValue)),
 ("record.toggle","录屏：面板 / 开始 / 停止（全局）",.init(code:25,text:"9",flags:NSEvent.ModifierFlags([.command,.shift]).rawValue)),
 ("record.pause","录屏：暂停 / 继续（全局）",.init(code:29,text:"0",flags:NSEvent.ModifierFlags([.command,.shift]).rawValue)),
 ("editor.crop","修图：裁剪工具",.init(code:8,text:"c",flags:0)),
 ("editor.save","修图：另存副本",.init(code:1,text:"s",flags:NSEvent.ModifierFlags.command.rawValue)),
 ("editor.overwrite","修图：覆盖原图",.init(code:1,text:"s",flags:NSEvent.ModifierFlags([.command,.option]).rawValue)),
 ("editor.batch","修图：按款批量出图",.init(code:11,text:"b",flags:NSEvent.ModifierFlags([.command,.shift]).rawValue))]
 @Published var values:[String:AppShortcut]=[:]
 init() {if let data=UserDefaults.standard.data(forKey:"unifiedShortcuts"),let saved=try? JSONDecoder().decode([String:AppShortcut].self,from:data) {values=saved}}
 func binding(_ id:String)->AppShortcut {values[id] ?? Self.actions.first {$0.0==id}!.2}
 func text(_ id:String)->String {binding(id).label}
 func key(_ id:String)->KeyEquivalent {KeyEquivalent(binding(id).text.first ?? " ")}
 func modifiers(_ id:String)->SwiftUI.EventModifiers {binding(id).eventModifiers}
 func matches(_ id:String,_ event:NSEvent)->Bool {let s=binding(id);return event.keyCode==s.code && event.modifierFlags.intersection([.command,.shift,.control,.option]).rawValue==s.flags}
 func assign(_ id:String,_ value:AppShortcut)throws {
  if value.modifiers.intersection([.command,.control,.option]).isEmpty && id != "editor.crop" {throw NSError(domain:"快捷键",code:1,userInfo:[NSLocalizedDescriptionKey:"请至少加入 Command、Control 或 Option 修饰键。"])}
  if value.flags==NSEvent.ModifierFlags.command.rawValue && value.code==12 {throw NSError(domain:"快捷键",code:2,userInfo:[NSLocalizedDescriptionKey:"⌘Q 保留用于退出轻舟。"])}
  let m=value.modifiers
  let reserved=(m == .command && [0,6,7,8,9,12,31,43].contains(Int(value.code))) || (m == [.command,.shift] && value.code==13) || (m == .control && value.code==48) || (m == [.control,.shift] && value.code==48) || (m == .option && [123,124].contains(Int(value.code)))
  if reserved {throw NSError(domain:"快捷键",code:6,userInfo:[NSLocalizedDescriptionKey:"此组合保留用于系统常用操作，请选择其他快捷键。"])}
  if let other=Self.actions.first(where:{$0.0 != id && binding($0.0).code==value.code && binding($0.0).flags==value.flags}) {throw NSError(domain:"快捷键",code:3,userInfo:[NSLocalizedDescriptionKey:"与“\(other.1)”冲突，请换一个组合。"])}
  if id.hasPrefix("record.") {guard !Recorder.shared.busy else {throw NSError(domain:"快捷键",code:4,userInfo:[NSLocalizedDescriptionKey:"请先停止录制再修改全局快捷键。"])};if binding(id) != value {var test:EventHotKeyRef?;let result=RegisterEventHotKey(UInt32(value.code),value.carbon,EventHotKeyID(signature:0x515A5243,id:99),GetApplicationEventTarget(),0,&test);if let test {UnregisterEventHotKey(test)};guard result==noErr else {throw NSError(domain:"快捷键",code:5,userInfo:[NSLocalizedDescriptionKey:"这个全局快捷键已被系统或其他软件占用。"])} }}
  values[id]=value;persist();if id.hasPrefix("record.") {Recorder.shared.installHotKey()};Recorder.shared.refreshShortcutLabels()
 }
 func persist() {if let data=try? JSONEncoder().encode(values) {UserDefaults.standard.set(data,forKey:"unifiedShortcuts")}}
 func reset() {guard !Recorder.shared.busy else {return};values=[:];persist();Recorder.shared.installHotKey();Recorder.shared.refreshShortcutLabels()}
}
@MainActor final class ShortcutCaptureButton:NSButton {
 var actionID="";var recording=false;var captureMonitor:Any?
 override var acceptsFirstResponder:Bool {true}
 override func mouseDown(with event:NSEvent) {guard !Recorder.shared.busy else {NSSound.beep();return};Recorder.shared.suspendHotKeys();recording=true;title="按下快捷键…（Esc取消）";window?.makeFirstResponder(self);if let captureMonitor {NSEvent.removeMonitor(captureMonitor)};captureMonitor=NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in guard let self,self.recording,self.window?.isKeyWindow == true else {return event};self.keyDown(with:event);return nil}}
 override func keyDown(with event:NSEvent) {
  guard recording else {super.keyDown(with:event);return}
  if event.keyCode != 53 {let raw=event.charactersIgnoringModifiers?.lowercased() ?? "";let shifted=[")":"0","!":"1","@":"2","#":"3","$":"4","%":"5","^":"6","&":"7","*":"8","(":"9"];let text=shifted[raw] ?? raw;guard !text.isEmpty else {return};do {try ShortcutStore.shared.assign(actionID,.init(code:event.keyCode,text:text,flags:event.modifierFlags.intersection([.command,.shift,.control,.option]).rawValue))} catch {let a=NSAlert(error:error);a.runModal()}}
  recording=false;title=ShortcutStore.shared.text(actionID);window?.makeFirstResponder(nil)
 }
 override func resignFirstResponder()->Bool {recording=false;Recorder.shared.installHotKey();if let captureMonitor {NSEvent.removeMonitor(captureMonitor);self.captureMonitor=nil};title=ShortcutStore.shared.text(actionID);return super.resignFirstResponder()}
}
struct ShortcutCapture:NSViewRepresentable {
 let id:String
 func makeNSView(context:Context)->ShortcutCaptureButton {let b=ShortcutCaptureButton();b.actionID=id;b.bezelStyle = .rounded;b.title=ShortcutStore.shared.text(id);return b}
 func updateNSView(_ view:ShortcutCaptureButton,context:Context) {if !view.recording {view.title=ShortcutStore.shared.text(id)}}
}
struct UnifiedShortcutsSettings:View {
 @ObservedObject private var shortcuts=ShortcutStore.shared
 var body:some View {Form {Section("点击右侧按钮后，按下新的快捷键") {ForEach(ShortcutStore.actions,id:\.0) {row in HStack {Text(row.1);Spacer();ShortcutCapture(id:row.0).frame(width:210,height:30)}}};Section("系统常用操作") {Text("⌘C / ⌘X / ⌘V：复制 / 剪切 / 粘贴\n⌘A：全选 · 空格：预览 · Enter：确认 · Esc：取消\n修图窗口内 ⌘Z：撤销。以上保留系统习惯，不自定义。").foregroundColor(.secondary)};Button("恢复默认快捷键") {shortcuts.reset()}.disabled(Recorder.shared.busy)}.formStyle(.grouped)}
}
