package io.openmuse.auth.gotrue

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.SparseArray
import com.bytedance.sdk.open.aweme.adapter.image.picasso.PicassoOpenImageServiceImpl
import com.bytedance.sdk.open.aweme.adapter.okhttp.OpenNetworkOkHttpServiceImpl
import com.bytedance.sdk.open.aweme.authorize.model.Authorization
import com.bytedance.sdk.open.aweme.common.handler.IApiEventHandler
import com.bytedance.sdk.open.aweme.common.model.BaseReq
import com.bytedance.sdk.open.aweme.common.model.BaseResp
import com.bytedance.sdk.open.aweme.core.OpenHostInfoService
import com.bytedance.sdk.open.aweme.core.OpenLogService
import com.bytedance.sdk.open.aweme.init.DouYinOpenSDKConfig
import com.bytedance.sdk.open.douyin.DouYinOpenApiFactory
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class DouyinAuthPlugin : FlutterPlugin, MethodChannel.MethodCallHandler, ActivityAware {
    private var activity: Activity? = null
    private var channel: MethodChannel? = null
    private var wechatChannel: MethodChannel? = null
    private val wechat = WeChatAuthHandler { activity }
    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(binding.binaryMessenger, "io.openmuse/auth/douyin")
        channel!!.setMethodCallHandler(this)
        wechatChannel = MethodChannel(binding.binaryMessenger, "io.openmuse/auth/wechat")
        wechatChannel!!.setMethodCallHandler(wechat)
    }
    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        DouyinPending.cancel()
        channel?.setMethodCallHandler(null)
        channel = null
        WeChatPending.cancel()
        wechatChannel?.setMethodCallHandler(null)
        wechatChannel = null
    }
    override fun onAttachedToActivity(binding: ActivityPluginBinding) { activity = binding.activity }
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) { activity = binding.activity }
    override fun onDetachedFromActivityForConfigChanges() { activity = null }
    override fun onDetachedFromActivity() { activity = null; DouyinPending.cancel(); WeChatPending.cancel() }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "cancel") { DouyinPending.cancel(); result.success(null); return }
        if (call.method != "authorize") { result.notImplemented(); return }
        val host = activity
        val state = call.argument<String>("state")
        val scope = call.argument<String>("scope")
        if (host == null || state == null || !state.matches(Regex("[A-Za-z0-9_-]{43}")) ||
            scope !in setOf("user_info", "user_info,trial.whitelist")) {
            result.error("unavailable", "Authorization is unavailable.", null); return
        }
        if (!DouyinPending.begin(state, result)) return
        try {
            // No initialization in Application/onAttachedToEngine: this is called
            // only after the consent gate and an explicit sign-in action.
            val config = DouYinOpenSDKConfig.Builder()
                .context(host.applicationContext).clientKey(CLIENT_KEY)
                .networkService(OpenNetworkOkHttpServiceImpl())
                .imageService(PicassoOpenImageServiceImpl())
                .logService(QuietLog()).hostInfoService(HostInfo(host))
                .autoStartTracker(false).debug(false).build()
            DouYinOpenApiFactory.initConfig(config)
            val request = Authorization.Request()
            request.state = state
            request.scope = scope
            request.callerLocalEntry = DouyinCallbackActivity::class.java.name
            val api = DouYinOpenApiFactory.create(host)
            if (!api.isAppInstalled || !api.isAppSupportAuthorization) {
                DouyinPending.fail("app_required")
                return
            }
            if (!api.authorize(request)) DouyinPending.fail("unavailable")
        } catch (_: Exception) { DouyinPending.fail("unavailable") }
    }
    companion object { const val CLIENT_KEY = "awo7yber0l4m9pcy" }
}

internal object DouyinPending {
    private var pending: MethodChannel.Result? = null
    private var state: String? = null
    val isActive: Boolean get() = pending != null
    private val handler = Handler(Looper.getMainLooper())
    private val timeout = Runnable { fail("canceled") }
    fun begin(value: String, result: MethodChannel.Result): Boolean {
        if (pending != null) { result.error("unavailable", "Sign-in is in progress.", null); return false }
        pending = result; state = value
        handler.postDelayed(timeout, 300_000)
        return true
    }
    fun complete(response: Authorization.Response) {
        if (pending == null) return
        if (response.state != state) { fail("invalid_response"); return }
        if (!response.isSuccess) {
            val result = pending
            clear()
            result?.error(if (response.errorCode == -2) "canceled" else "unavailable",
                "Authorization did not complete.", mapOf("sdkErrorCode" to response.errorCode))
            return
        }
        val result = pending
        val value = mapOf("state" to response.state, "code" to (response.authCode ?: ""))
        clear(); result?.success(value)
    }
    fun fail(code: String) { val result = pending; clear(); result?.error(code, "Authorization did not complete.", null) }
    fun cancel() { fail("canceled") }
    private fun clear() { pending = null; state = null; handler.removeCallbacks(timeout) }
}

class DouyinCallbackActivity : Activity(), IApiEventHandler {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        receive(intent)
    }
    override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); setIntent(intent); receive(intent) }
    private fun receive(value: Intent?) {
        if (!DouyinPending.isActive) { finish(); return }
        try { DouYinOpenApiFactory.create(this).handleIntent(value, this) }
        catch (_: Exception) { DouyinPending.fail("invalid_response"); finish() }
    }
    override fun onReq(request: BaseReq) { finish() }
    override fun onResp(response: BaseResp) {
        finish()
        if (response is Authorization.Response) DouyinPending.complete(response)
        else DouyinPending.fail("invalid_response")
    }
    override fun onErrorIntent(intent: Intent?) { DouyinPending.fail("invalid_response"); finish() }
}

private class QuietLog : OpenLogService {
    override fun d(tag: String?, message: String?) {}
    override fun i(tag: String?, message: String?) {}
    override fun w(tag: String?, message: String?) {}
    override fun e(tag: String?, message: String?) {}
}
private class HostInfo(private val host: Activity) : OpenHostInfoService {
    override fun getDeviceId() = ""
    override fun getInstallId() = ""
    override fun getChannel() = "openmuse"
    override fun getAppId() = DouyinAuthPlugin.CLIENT_KEY
    override fun getAppName() = "OpenMuse"
    override fun getUpdateVersionCode() = ""
    override fun getVersionCode() = ""
    override fun getVersionName() = ""
    override fun extraInfo(): SparseArray<String>? = null
}
