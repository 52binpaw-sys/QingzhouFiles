import AppKit
import AVFoundation
import Carbon
import CoreImage

// Decode sequentially and hold sparse screen frames until their next timestamp.
// This also preserves the final still frame; AVVideoComposition can drop that tail.
enum RecorderEncoder {
 static func encode(_ source:URL,_ destination:URL,segments:[URL]=[]) async throws -> (Int,Int) {
  let asset:AVAsset
  if segments.count>1 {
   let composition=AVMutableComposition();guard let video=composition.addMutableTrack(withMediaType:.video,preferredTrackID:kCMPersistentTrackID_Invalid) else {throw CocoaError(.fileWriteUnknown)}
   var audio:AVMutableCompositionTrack?,cursor=CMTime.zero
   for url in segments {let part=AVURLAsset(url:url),duration=try await part.load(.duration);guard duration.isNumeric,duration.seconds>0,let track=try await part.loadTracks(withMediaType:.video).first else {throw CocoaError(.fileReadCorruptFile)}
    let range=try await track.load(.timeRange);try video.insertTimeRange(range,of:track,at:CMTimeAdd(cursor,range.start));if cursor == .zero {video.preferredTransform=try await track.load(.preferredTransform)}
    if let sound=try await part.loadTracks(withMediaType:.audio).first {if audio==nil {audio=composition.addMutableTrack(withMediaType:.audio,preferredTrackID:kCMPersistentTrackID_Invalid)};let soundRange=try await sound.load(.timeRange);try audio?.insertTimeRange(soundRange,of:sound,at:CMTimeAdd(cursor,soundRange.start))}
    cursor=CMTimeAdd(cursor,duration)
   }
   if CMTimeCompare(composition.duration,cursor)<0 {composition.insertEmptyTimeRange(CMTimeRange(start:composition.duration,duration:CMTimeSubtract(cursor,composition.duration)))}
   asset=composition
  } else {asset=AVURLAsset(url:segments.first ?? source)}
  let videoTracks=try await asset.loadTracks(withMediaType:.video),audioTracks=try await asset.loadTracks(withMediaType:.audio)
  guard let track=videoTracks.first else {throw CocoaError(.fileReadCorruptFile)}
  let size=try await track.load(.naturalSize),transform=try await track.load(.preferredTransform),duration=try await asset.load(.duration)
  guard duration.isNumeric,duration.seconds>0,duration.seconds.isFinite else {throw CocoaError(.fileReadCorruptFile)}
  let oriented=CGRect(origin:.zero,size:size).applying(transform),scale=min(1,min(1920/abs(oriented.width),1080/abs(oriented.height)))
  let width=max(2,Int(abs(oriented.width)*scale)/2*2),height=max(2,Int(abs(oriented.height)*scale)/2*2)
  let reader=try AVAssetReader(asset:asset),writer=try AVAssetWriter(outputURL:destination,fileType:.mp4)
  let decoded=AVAssetReaderTrackOutput(track:track,outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA]);decoded.alwaysCopiesSampleData=false;reader.add(decoded)
  let video=AVAssetWriterInput(mediaType:.video,outputSettings:[AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:width,AVVideoHeightKey:height,AVVideoCompressionPropertiesKey:[AVVideoAverageBitRateKey:min(12_000_000,max(2_000_000,width*height*4)),AVVideoExpectedSourceFrameRateKey:30,AVVideoMaxKeyFrameIntervalKey:60,AVVideoProfileLevelKey:AVVideoProfileLevelH264HighAutoLevel],AVVideoColorPropertiesKey:[AVVideoColorPrimariesKey:AVVideoColorPrimaries_ITU_R_709_2,AVVideoTransferFunctionKey:AVVideoTransferFunction_ITU_R_709_2,AVVideoYCbCrMatrixKey:AVVideoYCbCrMatrix_ITU_R_709_2]])
  video.expectsMediaDataInRealTime=false;writer.add(video)
  let adapter=AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:video,sourcePixelBufferAttributes:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,kCVPixelBufferWidthKey as String:width,kCVPixelBufferHeightKey as String:height,kCVPixelBufferIOSurfacePropertiesKey as String:[:] as [String:Any]])
  var audioRead:AVAssetReaderAudioMixOutput?,audioWrite:AVAssetWriterInput?
  if !audioTracks.isEmpty {
   let r=AVAssetReaderAudioMixOutput(audioTracks:audioTracks,audioSettings:[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:48000,AVNumberOfChannelsKey:2,AVLinearPCMBitDepthKey:32,AVLinearPCMIsFloatKey:true,AVLinearPCMIsNonInterleaved:false]);reader.add(r);audioRead=r
   let w=AVAssetWriterInput(mediaType:.audio,outputSettings:[AVFormatIDKey:kAudioFormatMPEG4AAC,AVSampleRateKey:48000,AVNumberOfChannelsKey:2,AVEncoderBitRateKey:192000]);writer.add(w);audioWrite=w
  }
  guard writer.startWriting(),reader.startReading() else {throw writer.error ?? reader.error ?? CocoaError(.fileWriteUnknown)}
  writer.startSession(atSourceTime:.zero)
  let group=DispatchGroup(),queue=DispatchQueue(label:"qingzhou.record.video"),context=CIContext(options:[.cacheIntermediates:false]),space=CGColorSpace(name:CGColorSpace.itur_709)!
  var current=decoded.copyNextSampleBuffer(),next=decoded.copyNextSampleBuffer(),frame=0,videoDone=false,videoError:Error?
  let frames=Int(ceil(duration.seconds*30))
  group.enter()
  video.requestMediaDataWhenReady(on:queue) {
   while video.isReadyForMoreMediaData && !videoDone {
    if frame>=frames {videoDone=true;video.markAsFinished();group.leave();return}
    let time=CMTime(value:Int64(frame),timescale:30)
    while let following=next,CMTimeCompare(CMSampleBufferGetPresentationTimeStamp(following),time)<=0 {current=following;next=decoded.copyNextSampleBuffer()}
    let success:Bool=autoreleasepool {
     guard let sample=current,let original=CMSampleBufferGetImageBuffer(sample),let pool=adapter.pixelBufferPool else {return false}
     var buffer:CVPixelBuffer?;guard CVPixelBufferPoolCreatePixelBuffer(nil,pool,&buffer)==kCVReturnSuccess,let buffer else {return false}
     var picture=CIImage(cvPixelBuffer:original).transformed(by:transform)
     picture=picture.transformed(by:CGAffineTransform(translationX:-picture.extent.minX,y:-picture.extent.minY)).transformed(by:CGAffineTransform(scaleX:CGFloat(width)/picture.extent.width,y:CGFloat(height)/picture.extent.height))
     context.render(picture,to:buffer,bounds:CGRect(x:0,y:0,width:width,height:height),colorSpace:space)
     return adapter.append(buffer,withPresentationTime:time)
    }
    if !success {videoError=writer.error ?? reader.error ?? CocoaError(.fileWriteUnknown);videoDone=true;video.markAsFinished();group.leave();return};frame+=1
   }
  }
  var audioError:Error?
  if let r=audioRead,let w=audioWrite {
   group.enter();var done=false
   w.requestMediaDataWhenReady(on:DispatchQueue(label:"qingzhou.record.audio")) {
    while w.isReadyForMoreMediaData && !done {
     guard let sample=r.copyNextSampleBuffer() else {done=true;w.markAsFinished();group.leave();return}
     if !w.append(sample) {audioError=writer.error ?? CocoaError(.fileWriteUnknown);done=true;w.markAsFinished();group.leave();return}
    }
   }
  }
  try await withCheckedThrowingContinuation { (continuation:CheckedContinuation<Void,Error>) in
   group.notify(queue:queue) {
    if let error=videoError ?? audioError ?? reader.error {reader.cancelReading();writer.cancelWriting();continuation.resume(throwing:error);return}
    writer.endSession(atSourceTime:duration)
    writer.finishWriting {if writer.status == .completed {continuation.resume()} else {continuation.resume(throwing:writer.error ?? CocoaError(.fileWriteUnknown))}}
   }
  }
  return (width,height)
 }
}

@MainActor final class RecordingRegionWindow:NSWindow {override var canBecomeKey:Bool {true}}
@MainActor final class RecordingRegionPicker:NSObject {
 private var window:RecordingRegionWindow?,overlay:ClassicCropOverlay?,label:NSTextField?
 var completion:((CGRect?)->Void)?
 func show() {
  guard let screen=NSScreen.screens.first(where:{($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value==CGMainDisplayID()}) else {completion?(nil);return}
  let w=RecordingRegionWindow(contentRect:screen.frame,styleMask:.borderless,backing:.buffered,defer:false);w.isReleasedWhenClosed=false;w.isOpaque=false;w.backgroundColor = .clear;w.level = .screenSaver;w.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary];window=w
  let crop=ClassicCropOverlay(frame:NSRect(origin:.zero,size:screen.frame.size));crop.autoresizingMask=[.width,.height];w.contentView=crop;overlay=crop
  if let saved=UserDefaults.standard.array(forKey:"recordingRegion") as? [Double],saved.count==4 {let rect=CGRect(x:saved[0],y:saved[1],width:saved[2],height:saved[3]).intersection(crop.bounds);if !rect.isNull,rect.width>=40,rect.height>=40 {crop.selection=rect}}
  let help=NSTextField(labelWithString:"");help.textColor = .white;help.font = .systemFont(ofSize:15,weight:.medium);label=help
  let ok=NSButton(title:"确认区域并开始 ↵",target:self,action:#selector(accept)),cancel=NSButton(title:"取消 Esc",target:self,action:#selector(cancel));ok.bezelStyle = .rounded;ok.keyEquivalent="\r";cancel.bezelStyle = .rounded;cancel.keyEquivalent="\u{1b}"
  let bar=NSStackView(views:[help,ok,cancel]);bar.spacing=16;bar.wantsLayer=true;bar.layer?.backgroundColor=NSColor.black.withAlphaComponent(0.8).cgColor;bar.layer?.cornerRadius=10;bar.edgeInsets=NSEdgeInsets(top:12,left:16,bottom:12,right:16);bar.translatesAutoresizingMaskIntoConstraints=false;crop.addSubview(bar)
  NSLayoutConstraint.activate([bar.centerXAnchor.constraint(equalTo:crop.centerXAnchor),bar.topAnchor.constraint(equalTo:crop.topAnchor,constant:28)])
  crop.changed={ [weak self] in self?.update() };crop.accept={ [weak self] in self?.accept() };crop.cancel={ [weak self] in self?.cancel() };update();w.makeKeyAndOrderFront(nil);w.makeFirstResponder(crop);NSApp.activate(ignoringOtherApps:true)
 }
 func update() {guard let overlay else {return};let r=overlay.selection;label?.stringValue=r.width>=40 && r.height>=40 ? "主屏幕 · \(Int(r.width)) × \(Int(r.height)) · 拖动移动 / 边角缩放":"主屏幕 · 拖动框选区域，Enter 确认";overlay.needsDisplay=true}
 @objc func accept() {guard let overlay else {return};let r=overlay.selection.intersection(overlay.bounds).integral;guard !r.isNull,r.width>=40,r.height>=40 else {NSSound.beep();return};UserDefaults.standard.set([r.minX,r.minY,r.width,r.height],forKey:"recordingRegion");let display=CGDisplayBounds(CGMainDisplayID());let result=CGRect(x:display.minX+r.minX,y:display.minY+overlay.bounds.height-r.maxY,width:r.width,height:r.height);finish(result)}
 @objc func cancel() {finish(nil)}
 func finish(_ rect:CGRect?) {window?.orderOut(nil);window?.close();window=nil;overlay=nil;let callback=completion;completion=nil;callback?(rect)}
}

@MainActor final class Recorder:NSObject,NSWindowDelegate {
 static let shared=Recorder()
 private var prepared=false
 var window:NSWindow!,statusItem:NSStatusItem!,hotKey:EventHotKeyRef?,pauseHotKey:EventHotKeyRef?,handler:EventHandlerRef?
 let mode=NSPopUpButton(),audio=NSPopUpButton(),folderLabel=NSTextField(wrappingLabelWithString:""),stateLabel=NSTextField(labelWithString:"准备录制"),detail=NSTextField(wrappingLabelWithString:""),shortcutLabel=NSTextField(wrappingLabelWithString:""),startButton=NSButton(title:"开始录制",target:nil,action:nil),pauseButton=NSButton(title:"暂停",target:nil,action:nil),locationButton=NSButton(title:"更改保存位置…",target:nil,action:nil),progress=NSProgressIndicator()
 var capture:Process?,raw:URL?,output:URL?,last:URL?,timer:Timer?,began:Date?,countdown=0,finishing=false,cancelCountdown=false,countdownToken=UUID()
 private var paused=false,pauseRequested=false,segments:[URL]=[],elapsed:TimeInterval=0,sessionAudio=0,sessionRegion:CGRect?,picker:RecordingRegionPicker?
 var folder:URL {get {URL(fileURLWithPath:UserDefaults.standard.string(forKey:"recordingFolder") ?? FileManager.default.urls(for:.moviesDirectory,in:.userDomainMask)[0].appendingPathComponent("轻舟录屏").path)} set {UserDefaults.standard.set(newValue.path,forKey:"recordingFolder")}}
 func prepare() {
  guard !prepared else {return};prepared=true
  if !UserDefaults.standard.bool(forKey:"recordingSettingsMigrated") {let old=UserDefaults(suiteName:"com.binpaw.qingzhou.recorder");for key in ["recordingFolder","recordingMode","recordingAudio","lastRecording"] {if UserDefaults.standard.object(forKey:key)==nil,let value=old?.object(forKey:key) {UserDefaults.standard.set(value,forKey:key)}};UserDefaults.standard.set(true,forKey:"recordingSettingsMigrated")}
  build();installHotKey();statusItem=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength);statusItem.button?.title="◉ 录屏"
  let menu=NSMenu();menu.addItem(withTitle:"打开录屏面板",action:#selector(show),keyEquivalent:"");menu.addItem(withTitle:"开始 / 停止录屏",action:#selector(toggle),keyEquivalent:"");menu.addItem(withTitle:"暂停 / 继续录屏",action:#selector(togglePause),keyEquivalent:"");menu.addItem(.separator());menu.addItem(withTitle:"打开保存文件夹",action:#selector(revealFolder),keyEquivalent:"");for item in menu.items {item.target=self};statusItem.menu=menu
  if let path=UserDefaults.standard.string(forKey:"lastRecording"),FileManager.default.fileExists(atPath:path) {last=URL(fileURLWithPath:path);detail.stringValue="上次录制：\n"+path}
 }
 @objc func hotKeyAction() {if busy || window?.isVisible == true {toggle()} else {show()}}
 func refreshShortcutLabels() {shortcutLabel.stringValue=ShortcutStore.shared.text("record.toggle")+" 开始 / 停止 · "+ShortcutStore.shared.text("record.pause")+" 暂停 / 继续\n可在轻舟设置 → 快捷键中修改";if !busy {startButton.title="开始录制"}}
 func build() {
  window=NSWindow(contentRect:NSRect(x:0,y:0,width:580,height:550),styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false);window.title="录屏 — 轻舟文件";window.isReleasedWhenClosed=false;window.delegate=self;window.center()
  mode.addItems(withTitles:["整个屏幕（主显示器）","框选区域（主显示器）"]);audio.addItems(withTitles:["不录声音","麦克风"]);if #available(macOS 26.0,*) {audio.addItem(withTitle:"系统声音")}
  mode.selectItem(at:min(1,max(0,UserDefaults.standard.integer(forKey:"recordingMode"))));audio.selectItem(at:min(audio.numberOfItems-1,max(0,UserDefaults.standard.integer(forKey:"recordingAudio"))))
  stateLabel.font = .systemFont(ofSize:22,weight:.semibold);detail.font = .systemFont(ofSize:12);detail.textColor = .secondaryLabelColor;detail.maximumNumberOfLines=6;shortcutLabel.font = .systemFont(ofSize:12);folderLabel.stringValue=folder.path;folderLabel.font = .systemFont(ofSize:12)
  startButton.target=self;startButton.action=#selector(toggle);startButton.keyEquivalent="\r";startButton.bezelStyle = .rounded;pauseButton.target=self;pauseButton.action=#selector(togglePause);pauseButton.isEnabled=false;locationButton.target=self;locationButton.action=#selector(chooseFolder)
  let reveal=NSButton(title:"打开保存文件夹",target:self,action:#selector(revealFolder)),play=NSButton(title:"播放上次录制",target:self,action:#selector(playLast)),convert=NSButton(title:"转换已有录屏为 MP4…",target:self,action:#selector(convertExisting))
  progress.style = .bar;progress.isIndeterminate=true;progress.isHidden=true
  let root=NSStackView(views:[stateLabel,shortcutLabel,NSStackView(views:[NSTextField(labelWithString:"录制范围"),mode]),NSTextField(wrappingLabelWithString:"区域模式：拖动框选，边角可调整，框内可移动。Enter 确认后倒计时，Esc 取消。记住上次区域。"),NSStackView(views:[NSTextField(labelWithString:"录制声音"),audio]),NSTextField(labelWithString:"保存到（可更改，自动记住）"),folderLabel,NSStackView(views:[locationButton,reveal]),NSTextField(labelWithString:"MP4 · H.264 · 1080p 以内 · 30 fps · 声音 AAC"),NSStackView(views:[startButton,pauseButton]),progress,detail,NSStackView(views:[play,convert])]);root.orientation = .vertical;root.alignment = .leading;root.spacing=12;root.translatesAutoresizingMaskIntoConstraints=false;window.contentView!.addSubview(root)
  NSLayoutConstraint.activate([root.leadingAnchor.constraint(equalTo:window.contentView!.leadingAnchor,constant:22),root.trailingAnchor.constraint(equalTo:window.contentView!.trailingAnchor,constant:-22),root.topAnchor.constraint(equalTo:window.contentView!.topAnchor,constant:20),root.bottomAnchor.constraint(lessThanOrEqualTo:window.contentView!.bottomAnchor,constant:-18)]);refreshShortcutLabels()
 }
 func suspendHotKeys() {if let hotKey {UnregisterEventHotKey(hotKey);self.hotKey=nil};if let pauseHotKey {UnregisterEventHotKey(pauseHotKey);self.pauseHotKey=nil}}
 func installHotKey() {
  if let hotKey {UnregisterEventHotKey(hotKey);self.hotKey=nil};if let pauseHotKey {UnregisterEventHotKey(pauseHotKey);self.pauseHotKey=nil}
  if handler==nil {var type=EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed));let pointer=Unmanaged.passUnretained(self).toOpaque()
   InstallEventHandler(GetApplicationEventTarget(),{_,event,data in guard let data,let event else {return OSStatus(eventNotHandledErr)};var id=EventHotKeyID();guard GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),nil,MemoryLayout<EventHotKeyID>.size,nil,&id)==noErr else {return OSStatus(eventNotHandledErr)};let action=id.id;Task { @MainActor in let recorder=Unmanaged<Recorder>.fromOpaque(data).takeUnretainedValue();if action==2 {recorder.togglePause()} else {recorder.hotKeyAction()} };return noErr},1,&type,pointer,&handler)
  }
  let start=ShortcutStore.shared.binding("record.toggle"),pause=ShortcutStore.shared.binding("record.pause")
  let r1=RegisterEventHotKey(UInt32(start.code),start.carbon,EventHotKeyID(signature:0x515A5243,id:1),GetApplicationEventTarget(),0,&hotKey),r2=RegisterEventHotKey(UInt32(pause.code),pause.carbon,EventHotKeyID(signature:0x515A5243,id:2),GetApplicationEventTarget(),0,&pauseHotKey)
  if r1 != noErr || r2 != noErr {detail.stringValue="部分全局快捷键被占用，请在设置 → 快捷键中更换。也可用菜单栏操作。"}
 }
 @objc func show() {prepare();window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)}
 @objc func chooseFolder() {guard !busy else {return};let p=NSOpenPanel();p.canChooseDirectories=true;p.canChooseFiles=false;p.canCreateDirectories=true;p.directoryURL=folder;if p.runModal() == .OK,let url=p.url {folder=url;folderLabel.stringValue=url.path}}
 @objc func revealFolder() {if let last {NSWorkspace.shared.activateFileViewerSelecting([last])} else {try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true);NSWorkspace.shared.open(folder)}}
 @objc func playLast() {if let last {NSWorkspace.shared.open(last)} else {showError("还没有完成的录制。")}}
 var busy:Bool {capture != nil || countdown>0 || finishing || paused || picker != nil}
 @objc func toggle() {
  if finishing {show();return};if let picker {picker.cancel();return}
  if countdown>0 {cancelCountdown=true;countdownToken=UUID();countdown=0;idle("已取消开始录制");return}
  if paused {finishSession();return}
  if let capture {finishing=true;pauseRequested=false;stateLabel.stringValue="正在结束录制…";startButton.isEnabled=false;pauseButton.isEnabled=false;capture.interrupt();return}
  prepareRecording()
 }
 @objc func togglePause() {
  guard !finishing,countdown==0,picker==nil else {return}
  if paused {paused=false;pauseRequested=false;launchCapture();return}
  guard let capture,!pauseRequested else {return};pauseRequested=true;pauseButton.isEnabled=false;stateLabel.stringValue="正在暂停…";capture.interrupt()
 }
 func prepareRecording() {
  guard CGPreflightScreenCaptureAccess() else {CGRequestScreenCaptureAccess();show();let alert=NSAlert();alert.messageText="需要允许屏幕录制";alert.informativeText="请在系统设置中允许“轻舟文件”，再重新打开轻舟。首次授权前不会开始录制。";alert.addButton(withTitle:"打开权限设置");alert.addButton(withTitle:"暂不录制");if alert.runModal() == .alertFirstButtonReturn {NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)};return}
  if audio.indexOfSelectedItem==1 && AVCaptureDevice.authorizationStatus(for:.audio) != .authorized {AVCaptureDevice.requestAccess(for:.audio) { [weak self] ok in Task { @MainActor in if ok {self?.prepareRecording()} else {self?.showError("麦克风未获授权，可以选择“不录声音”后重试。")}}};return}
  sessionAudio=audio.indexOfSelectedItem;sessionRegion=nil;segments=[];elapsed=0;paused=false;pauseRequested=false
  if mode.indexOfSelectedItem==1 {let picker=RecordingRegionPicker();self.picker=picker;setControls(false);window.orderOut(nil);picker.completion={ [weak self] rect in guard let self else {return};self.picker=nil;guard let rect else {self.idle("已取消区域选择");self.show();return};self.sessionRegion=rect;self.beginCountdown() };picker.show()} else {beginCountdown()}
 }
 func beginCountdown() {
  do {try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true);let df=DateFormatter();df.dateFormat="yyyy-MM-dd HH.mm.ss";let stem="轻舟录屏 "+df.string(from:Date())+"-"+String(UUID().uuidString.prefix(4));output=folder.appendingPathComponent(stem+".mp4")} catch {idle("保存位置不可写");showError(error.localizedDescription);return}
  UserDefaults.standard.set(mode.indexOfSelectedItem,forKey:"recordingMode");UserDefaults.standard.set(sessionAudio,forKey:"recordingAudio");cancelCountdown=false;countdownToken=UUID();let token=countdownToken;countdown=3;setControls(false);show();detail.stringValue="暂停不计入视频时长，停止后自动合并为一个 MP4。\n保存到："+output!.path
  Task { @MainActor in for n in (1...3).reversed() {if cancelCountdown || countdownToken != token {return};countdown=n;stateLabel.stringValue="\(n) 秒后开始…";statusItem.button?.title="◉ \(n)";try? await Task.sleep(nanoseconds:1_000_000_000)};guard !cancelCountdown,countdownToken==token else {return};countdown=0;launchCapture() }
 }
 func setControls(_ enabled:Bool) {mode.isEnabled=enabled;audio.isEnabled=enabled;locationButton.isEnabled=enabled;startButton.isEnabled=true;startButton.title=enabled ? "开始录制":"停止并保存";pauseButton.isEnabled = !enabled && capture != nil && !finishing;pauseButton.title=paused ? "继续录制":"暂停"}
 func launchCapture() {
  guard let output else {return};let url=output.deletingPathExtension().appendingPathExtension("片段-\(segments.count+1).mov");raw=url
  let p=Process();p.executableURL=URL(fileURLWithPath:"/usr/sbin/screencapture");var args=["-v","-k"]
  if let r=sessionRegion {args += ["-R\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))"]} else {args += ["-D1"]}
  if sessionAudio==1 {args.append("-g")};if sessionAudio==2 {args.append("-A")};args.append(url.path);p.arguments=args;p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice;p.terminationHandler={ [weak self] _ in Task { @MainActor in self?.captureEnded() }}
  do {try p.run();capture=p;began=Date();window.orderOut(nil);stateLabel.stringValue="正在录制";setControls(false);timer=Timer.scheduledTimer(withTimeInterval:1,repeats:true) { [weak self] _ in Task { @MainActor in self?.tick() }};tick()} catch {capture=nil;if !segments.isEmpty {paused=true;setControls(false);pauseButton.isEnabled=true} else {idle("无法开始录制")};showError(error.localizedDescription)}
 }
 func tick() {let t=Int(elapsed+(began.map {Date().timeIntervalSince($0)} ?? 0));statusItem.button?.title=String(format:"🔴 %02d:%02d",t/60,t%60)}
 func captureEnded() {
  timer?.invalidate();timer=nil;capture=nil;if let began {elapsed+=Date().timeIntervalSince(began)};began=nil
  let valid=raw.flatMap {try? FileManager.default.attributesOfItem(atPath:$0.path)}.flatMap {$0[.size] as? NSNumber}.map {$0.intValue>0} ?? false
  if valid,let raw {segments.append(raw)}
  if pauseRequested && !finishing {pauseRequested=false;paused=true;setControls(false);pauseButton.isEnabled=true;pauseButton.title="继续录制";stateLabel.stringValue="已暂停 · 暂停时间不会录入";statusItem.button?.title="⏸ 录屏";show();if !valid {detail.stringValue="本段未生成视频，可继续录制或停止保存已有片段。"};return}
  finishSession()
 }
 func finishSession() {
  paused=false;pauseRequested=false;guard !segments.isEmpty,let output else {idle("未生成录制，请检查录屏权限或重新选择区域");show();return}
  finishing=true;setControls(false);startButton.isEnabled=false;pauseButton.isEnabled=false;stateLabel.stringValue="正在合并并生成 MP4…";statusItem.button?.title="◉ 导出中";progress.isHidden=false;progress.startAnimation(nil);show();export(source:segments[0],destination:output,removeSource:true,parts:segments)
 }
 func export(source:URL,destination:URL,removeSource:Bool,parts:[URL]=[]) {
  let temporary=destination.deletingLastPathComponent().appendingPathComponent(".qingzhou-export-"+UUID().uuidString+".mp4")
  Task { @MainActor in do {let (width,height)=try await Task.detached(priority:.userInitiated) {try await RecorderEncoder.encode(source,temporary,segments:parts)}.value
    if FileManager.default.fileExists(atPath:destination.path) {_ = try FileManager.default.replaceItemAt(destination,withItemAt:temporary)} else {try FileManager.default.moveItem(at:temporary,to:destination)}
    if removeSource {for url in parts.isEmpty ? [source]:parts {try? FileManager.default.removeItem(at:url)}}
    last=destination;UserDefaults.standard.set(destination.path,forKey:"lastRecording");idle("录制已保存 ✓");detail.stringValue="\(width) × \(height) · MP4 / H.264 · 30 fps\n"+destination.path;NSWorkspace.shared.activateFileViewerSelecting([destination]);show()
   } catch {try? FileManager.default.removeItem(at:temporary);let paths=(parts.isEmpty ? [source]:parts).map(\.path).joined(separator:"\n");idle("导出失败，原始片段已保留");detail.stringValue=paths;showError(error.localizedDescription+"\n原始文件保留在：\n"+paths)} }
 }
 @objc func convertExisting() {guard !busy else {return};let panel=NSOpenPanel();panel.allowedContentTypes=[.movie];guard panel.runModal() == .OK,let source=panel.url else {return};let save=NSSavePanel();save.allowedContentTypes=[.mpeg4Movie];save.directoryURL=source.deletingLastPathComponent();save.nameFieldStringValue=source.deletingPathExtension().lastPathComponent+"-剪辑兼容.mp4";guard save.runModal() == .OK,let destination=save.url else {return};guard source.standardizedFileURL != destination.standardizedFileURL else {showError("请保存为新文件，保留原始录屏。");return};finishing=true;setControls(false);startButton.isEnabled=false;stateLabel.stringValue="正在转换兼容 MP4…";progress.isHidden=false;progress.startAnimation(nil);export(source:source,destination:destination,removeSource:false)}
 func idle(_ text:String) {finishing=false;paused=false;pauseRequested=false;began=nil;elapsed=0;segments=[];stateLabel.stringValue=text;statusItem.button?.title="◉ 录屏";progress.stopAnimation(nil);progress.isHidden=true;setControls(true)}
 func showError(_ text:String) {show();let a=NSAlert();a.messageText="轻舟录屏";a.informativeText=text;a.runModal()}
 func windowShouldClose(_ sender:NSWindow)->Bool {sender.orderOut(nil);return false}
 func allowQuit()->Bool {guard busy else {return true};show();let a=NSAlert();a.messageText="录制、暂停或导出尚未完成";a.informativeText="请先停止录制并等待 MP4 保存完成，再退出轻舟。";a.runModal();return false}
 func shutdown() {timer?.invalidate();capture?.interrupt();if let hotKey {UnregisterEventHotKey(hotKey)};if let pauseHotKey {UnregisterEventHotKey(pauseHotKey)};if let handler {RemoveEventHandler(handler)}}
}
@MainActor final class QingzhouAppDelegate:NSObject,NSApplicationDelegate {
 func applicationDidFinishLaunching(_ notification:Notification) {Recorder.shared.prepare()}
 func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {Recorder.shared.allowQuit() && EditorWorkspace.shared.allowQuit() ? .terminateNow:.terminateCancel}
 func application(_ sender:NSApplication,openFiles filenames:[String]) {
  let urls=filenames.map {URL(fileURLWithPath:$0)}
  guard !urls.isEmpty,urls.allSatisfy({UTType(filenameExtension:$0.pathExtension)?.conforms(to:.image) == true}) else {sender.reply(toOpenOrPrint:.failure);return}
  EditorWorkspace.shared.openURLs(urls);sender.reply(toOpenOrPrint:.success)
 }
 func applicationWillTerminate(_ notification:Notification) {Recorder.shared.shutdown()}
}
