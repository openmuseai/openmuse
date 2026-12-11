// Native engine probe: real WKWebView and the production Dart loopback carrier.
// It deliberately does not claim full Flutter platform-view/IME acceptance.
import AppKit
import WebKit
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let configuration = WKWebViewConfiguration()
configuration.websiteDataStore = .nonPersistent()
configuration.userContentController.addUserScript(WKUserScript(source:"""
window.nativeProbeEvents={opened:0,messages:0,errors:0,lastRevision:-1,scriptErrors:[]};
const OriginalEventSource=window.EventSource;
window.EventSource=class extends OriginalEventSource {constructor(...args){super(...args);this.addEventListener('open',()=>window.nativeProbeEvents.opened++);this.addEventListener('error',()=>window.nativeProbeEvents.errors++);this.addEventListener('message',e=>{window.nativeProbeEvents.messages++;window.nativeProbeEvents.lastRevision=JSON.parse(e.data).revision});}};
window.addEventListener('error',e=>window.nativeProbeEvents.scriptErrors.push(e.message));
""",injectionTime:.atDocumentStart,forMainFrameOnly:true))
let view = WKWebView(frame:NSRect(x:0,y:0,width:1100,height:760),configuration:configuration)
let window = NSWindow(contentRect:view.frame,styleMask:[.titled],backing:.buffered,defer:false)
window.contentView = view
window.title = "Muse Cloud native WebKit regression"
window.orderFrontRegardless()
let launched = Date()
var sent=false, finished=false
var lastState:[String:Any]=[:]
func finish(_ result:[String:Any],_ status:Int32) {
 if finished{return};finished=true
 if let data=try? JSONSerialization.data(withJSONObject:result,options:[.sortedKeys]),let text=String(data:data,encoding:.utf8){print(text)}
 window.close();exit(status)
}
let sessionId=CommandLine.arguments[2]
view.load(URLRequest(url:URL(string:CommandLine.arguments[1])!))
let timer=Timer.scheduledTimer(withTimeInterval:0.15,repeats:true){_ in
 if Date().timeIntervalSince(launched)>35 {finish(["passed":false,"reason":"NATIVE_WEBKIT_TIMEOUT","state":lastState],1);return}
 view.evaluateJavaScript("JSON.stringify({ready:!!document.querySelector('[contenteditable=true]'),body:document.body.innerText,remote:window.__DSH_TRANSPORT__?.ownsHost===false,events:window.nativeProbeEvents})"){value,error in
  guard let text=value as? String,let data=text.data(using:.utf8),let state=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any] else{return}
  lastState=state
  if state["ready"] as? Bool == true && !sent {
   sent=true
   let js="""
   const editor=document.querySelector('[contenteditable=true]');editor.focus();document.execCommand('insertText',false,'Native WebKit draft');
   window.__DSH_TRANSPORT__.rpc.call('/api','session/prompt',{args:{request:{sessionId:'\(sessionId)',requestId:'native-webkit-request',mode:'queue',content:[{type:'text',text:'Native WebKit prompt'}]}}});void 0;
   """
   view.evaluateJavaScript(js){_,error in if error != nil {finish(["passed":false,"reason":"NATIVE_WEBKIT_SCRIPT_FAILED"],1)}}
  }
  if let body=state["body"] as? String,body.contains("Native response 1") {
   view.evaluateJavaScript("JSON.stringify({bubbles:[...document.querySelectorAll('[data-chat-flow-key]')].filter(e=>e.innerText.includes('Native WebKit prompt')).length,secret:document.body.innerText.includes('fixture-account'),remote:window.__DSH_TRANSPORT__.ownsHost===false,unknownClock:document.body.innerText.includes('1970')})"){value,error in
    guard let text=value as? String,let data=text.data(using:.utf8),let result=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any] else{return}
    let passed=result["bubbles"] as? Int == 1 && result["secret"] as? Bool == false && result["remote"] as? Bool == true && result["unknownClock"] as? Bool == false
    finish(["passed":passed,"checks":result,"engine":"WKWebView","scope":"native engine + production Dart carrier + real gateway; synthetic account/provider/model"],passed ? 0:1)
   }
  }
 }
}
app.run()
