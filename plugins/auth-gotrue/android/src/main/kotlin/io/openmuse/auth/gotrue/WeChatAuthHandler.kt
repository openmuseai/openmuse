package io.openmuse.auth.gotrue

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import com.tencent.mm.opensdk.modelbase.BaseReq
import com.tencent.mm.opensdk.modelbase.BaseResp
import com.tencent.mm.opensdk.modelmsg.SendAuth
import com.tencent.mm.opensdk.openapi.IWXAPIEventHandler
import com.tencent.mm.opensdk.openapi.IWXAPI
import com.tencent.mm.opensdk.openapi.WXAPIFactory
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal const val WECHAT_APP_ID = "wx53cfed01110de8cb"

internal class WeChatAuthHandler(private val activity: () -> Activity?) : MethodChannel.MethodCallHandler {
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "cancel") { WeChatPending.cancel(); result.success(null); return }
        if (call.method != "authorize") { result.notImplemented(); return }
        val host = activity()
        val state = call.argument<String>("state")
        if (host == null || state == null || !state.matches(Regex("[A-Za-z0-9_-]{43}"))) {
            result.error("unavailable", "Authorization is unavailable.", null); return
        }
        if (!WeChatPending.begin(state, result)) return
        // Never initialize the SDK during engine or application startup.
        try {
            com.tencent.mm.opensdk.utils.Log.setLogImpl(QuietWeChatLog())
            val api = WXAPIFactory.createWXAPI(host.applicationContext, WECHAT_APP_ID, true)
            WeChatPending.attach(api)
            if (!api.isWXAppInstalled) { WeChatPending.fail("app_required"); return }
            if (!api.registerApp(WECHAT_APP_ID)) { WeChatPending.fail("unavailable"); return }
            val request = SendAuth.Req().apply { this.state = state; scope = "snsapi_userinfo" }
            if (!api.sendReq(request)) WeChatPending.fail("unavailable")
        } catch (_: Exception) { WeChatPending.fail("unavailable") }
    }
}

private class QuietWeChatLog : com.tencent.mm.opensdk.utils.ILog {
    override fun v(tag: String?, message: String?) {}
    override fun d(tag: String?, message: String?) {}
    override fun i(tag: String?, message: String?) {}
    override fun w(tag: String?, message: String?) {}
    override fun e(tag: String?, message: String?) {}
}

internal object WeChatPending {
    private var result: MethodChannel.Result? = null
    private var state: String? = null
    private var api: IWXAPI? = null
    val active: Boolean get() = result != null
    private val handler = Handler(Looper.getMainLooper())
    private val timeout = Runnable { fail("canceled") }
    fun attach(value: IWXAPI) { api = value }
    fun begin(value: String, reply: MethodChannel.Result): Boolean {
        if (active) { reply.error("unavailable", "Sign-in is in progress.", null); return false }
        state = value; result = reply; handler.postDelayed(timeout, 300_000); return true
    }
    fun complete(response: SendAuth.Resp) {
        if (!active) return
        if (response.errCode != BaseResp.ErrCode.ERR_OK) {
            fail(if (response.errCode == BaseResp.ErrCode.ERR_USER_CANCEL ||
                response.errCode == BaseResp.ErrCode.ERR_AUTH_DENIED) "canceled" else "unavailable")
            return
        }
        if (response.state != state || response.code.isNullOrEmpty()) { fail("invalid_response"); return }
        val reply = result
        val value = mapOf("state" to response.state, "code" to response.code)
        clear(); reply?.success(value)
    }
    fun fail(code: String) { val reply = result; clear(); reply?.error(code, "Authorization did not complete.", null) }
    fun cancel() { fail("canceled") }
    private fun clear() {
        result = null; state = null; handler.removeCallbacks(timeout)
        try { api?.detach() } catch (_: Exception) {} finally { api = null }
    }
}

class WeChatCallbackActivity : Activity(), IWXAPIEventHandler {
    override fun onCreate(savedInstanceState: Bundle?) { super.onCreate(savedInstanceState); receive(intent) }
    override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); setIntent(intent); receive(intent) }
    private fun receive(value: Intent?) {
        if (!WeChatPending.active) { finish(); return }
        try {
            val api = WXAPIFactory.createWXAPI(this, WECHAT_APP_ID, true)
            try { if (!api.handleIntent(value, this)) { WeChatPending.fail("invalid_response"); finish() } }
            finally { api.detach() }
        } catch (_: Exception) { WeChatPending.fail("invalid_response"); finish() }
    }
    override fun onReq(request: BaseReq) { finish() }
    override fun onResp(response: BaseResp) {
        if (response is SendAuth.Resp) WeChatPending.complete(response)
        else WeChatPending.fail("invalid_response")
        finish()
    }
}
