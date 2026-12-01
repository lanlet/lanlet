package dev.lanlet.app

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.os.Bundle
import android.view.View
import android.webkit.*
import android.widget.*
import java.net.HttpURLConnection
import java.net.URL

private const val ERROR_HOST_LOOKUP_CODE = -2
private const val ERROR_CONNECT_CODE = -6
private const val ERROR_TIMEOUT_CODE = -8

internal fun shouldShowLanConnectionHelp(
    isMainFrame: Boolean,
    scheme: String?,
    requestHost: String?,
    originHost: String?,
    errorCode: Int,
): Boolean {
    if (!isMainFrame || scheme !in listOf("http", "https") || requestHost != originHost) return false
    val host = originHost?.lowercase() ?: return false
    if (host in listOf("localhost", "127.0.0.1", "::1", "0:0:0:0:0:0:0:1")) return false
    return errorCode in listOf(ERROR_HOST_LOOKUP_CODE, ERROR_CONNECT_CODE, ERROR_TIMEOUT_CODE)
}

/** An ordinary browser: no JS/native bridge, no file/content access, no arbitrary intents. */
@Suppress("DEPRECATION", "SetJavaScriptEnabled")
open class WebActivity : Activity() {
    private lateinit var web: WebView
    private lateinit var networkHelp: TextView
    private lateinit var origin: Uri
    private var chooser: ValueCallback<Array<Uri>>? = null
    private var download: String? = null
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        active = java.lang.ref.WeakReference(this)
        origin = Uri.parse(intent.getStringExtra("url") ?: return finish())
        val layout = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        layout.setOnApplyWindowInsetsListener { view, insets ->
            if (android.os.Build.VERSION.SDK_INT >= 30) {
                val bars = insets.getInsets(android.view.WindowInsets.Type.systemBars())
                view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            } else {
                view.setPadding(insets.systemWindowInsetLeft, insets.systemWindowInsetTop, insets.systemWindowInsetRight, insets.systemWindowInsetBottom)
            }
            insets
        }
        val english = intent.getBooleanExtra("english", false)
        val dark = intent.getBooleanExtra("dark", false)
        window.statusBarColor = if (dark) 0xff14152d.toInt() else 0xfff6f5f2.toInt()
        window.navigationBarColor = window.statusBarColor
        val bar = LinearLayout(this).apply {
            setBackgroundColor(if (dark) 0xff14152d.toInt() else 0xfff6f5f2.toInt())
            minimumHeight = (56 * resources.displayMetrics.density).toInt()
        }
        fun action(label: String, onClick: () -> Unit) = Button(this).apply {
            text = label; isAllCaps = false; textSize = 13f
            setTextColor(if (dark) 0xffbbb4ff.toInt() else 0xff5146cc.toInt()); setBackgroundColor(android.graphics.Color.TRANSPARENT)
            setOnClickListener { onClick() }
        }
        bar.addView(action(if (english) "‹ Lanlet" else "‹ 邻站") { finish() }, LinearLayout.LayoutParams(0, -1, 1f))
        bar.addView(action(if (english) "Refresh" else "刷新") { web.reload() }, LinearLayout.LayoutParams(0, -1, 1f))
        val packId = intent.getStringExtra("packId")
        val nodeId = intent.getStringExtra("nodeId")
        if (packId != null && nodeId != null) {
            var favorite = intent.getBooleanExtra("favorite", false)
            val button = action("") {}
            fun render() { button.text = if (favorite) (if (english) "★ Saved" else "★ 已常用") else (if (english) "☆ Save" else "☆ 加入常用") }
            render()
            button.setOnClickListener {
                button.isEnabled = false
                val callback = favoriteAction
                if (callback == null) { button.isEnabled = true; return@setOnClickListener }
                callback(nodeId, packId) { saved -> runOnUiThread {
                    button.isEnabled = true
                    if (saved != null) { favorite = saved; render() }
                    else Toast.makeText(this, if (english) "Could not save" else "未能保存，请重试", Toast.LENGTH_SHORT).show()
                } }
            }
            bar.addView(button, LinearLayout.LayoutParams(0, -1, 1.3f))
        }
        layout.addView(bar)
        val helpPadding = (16 * resources.displayMetrics.density).toInt()
        networkHelp = TextView(this).apply {
            text = if (english) "Cannot connect to this Lanlet. Your Wi-Fi may block device-to-device traffic. Try the same phone hotspot, then reconnect from Lanlet." else "无法连接此设备。当前 Wi-Fi 可能禁止设备互访。请连接同一个手机热点，再返回邻站重新连接。"
            setPadding(helpPadding, helpPadding, helpPadding, helpPadding)
            setBackgroundColor(0xfffff3cd.toInt())
            setTextColor(0xff5f4300.toInt())
            visibility = View.GONE
        }
        layout.addView(networkHelp)
        web = WebView(this)
        CookieManager.getInstance().setAcceptThirdPartyCookies(web, false)
        web.settings.apply {
            javaScriptEnabled = true; domStorageEnabled = true
            allowFileAccess = false; allowContentAccess = false
            allowFileAccessFromFileURLs = false; allowUniversalAccessFromFileURLs = false
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            setSupportMultipleWindows(false)
        }
        web.webViewClient = object : WebViewClient() {
            override fun onPageStarted(view: WebView, url: String?, favicon: Bitmap?) {
                networkHelp.visibility = View.GONE
                web.visibility = View.VISIBLE
            }
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                if (allowed(request.url)) return false
                if (request.hasGesture() && request.url.scheme in listOf("http", "https") && request.url.userInfo == null) {
                    android.app.AlertDialog.Builder(this@WebActivity)
                        .setTitle(if (english) "Open this link in your browser?" else "在浏览器中打开外部链接？").setMessage(request.url.host)
                        .setNegativeButton(if (english) "Cancel" else "取消", null)
                        .setPositiveButton(if (english) "Open" else "打开") { _, _ ->
                            try { startActivity(Intent(Intent.ACTION_VIEW, request.url).addCategory(Intent.CATEGORY_BROWSABLE)) }
                            catch (_: Exception) { Toast.makeText(this@WebActivity, if (english) "No browser available" else "没有可用的浏览器", Toast.LENGTH_LONG).show() }
                        }.show()
                } else Toast.makeText(this@WebActivity, if (english) "Automatic redirect to another site blocked" else "已阻止自动跳转到其他站点", Toast.LENGTH_LONG).show()
                return true
            }
            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                if (intent.getBooleanExtra("community", false) && !allowed(request.url)) {
                    return WebResourceResponse("text/plain", "UTF-8", java.io.ByteArrayInputStream(ByteArray(0)))
                }
                return null
            }
            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                if (request.isForMainFrame && allowed(request.url)) {
                    showPageError(if (english) "Unable to connect. Check that the device is online and sharing, then tap Refresh or return to Lanlet." else "暂时无法连接。请确认设备在线并已开启共享，再点刷新重试或返回邻站。")
                }
            }
            override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, response: WebResourceResponse) {
                if (!request.isForMainFrame || !allowed(request.url)) return
                val message = if (response.statusCode == 401 || response.statusCode == 403) {
                    if (english) "Access has changed. Return to Lanlet and reopen this app to check its password or permissions." else "访问权限已改变。请返回邻站重新打开应用，确认密码或访问权限。"
                } else {
                    if (english) "This app could not be reached. Check that its device is online, then tap Refresh or return to Lanlet." else "暂时无法打开此应用。请确认对方设备在线，再点刷新重试或返回邻站。"
                }
                showPageError(message)
            }
            override fun onReceivedSslError(view: WebView, handler: android.webkit.SslErrorHandler, error: android.net.http.SslError) { handler.cancel() }
        }
        web.webChromeClient = object : WebChromeClient() {
            override fun onShowFileChooser(view: WebView, callback: ValueCallback<Array<Uri>>, params: FileChooserParams): Boolean {
                chooser?.onReceiveValue(null); chooser = callback
                startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE); type = "*/*"
                    putExtra(Intent.EXTRA_ALLOW_MULTIPLE, params.mode == FileChooserParams.MODE_OPEN_MULTIPLE)
                }, 910)
                return true
            }
        }
        web.setDownloadListener { url, _, disposition, mime, _ ->
            if (!allowed(Uri.parse(url)) || download != null) return@setDownloadListener
            download = url
            startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE); type = mime?.takeIf { it.isNotBlank() } ?: "application/octet-stream"
                putExtra(Intent.EXTRA_TITLE, contentDispositionName(disposition) ?: URLUtil.guessFileName(url, disposition, mime))
            }, 911)
        }
        layout.addView(web, LinearLayout.LayoutParams(-1, 0, 1f)); setContentView(layout)
        web.loadUrl(origin.toString())
    }
    private fun showPageError(message: String) {
        // Hide the WebView's default diagnostics, which echo request URLs.
        web.visibility = View.GONE
        networkHelp.text = message
        networkHelp.visibility = View.VISIBLE
    }
    private fun allowed(uri: Uri) = uri.scheme == origin.scheme && uri.host == origin.host && uri.port == origin.port && uri.userInfo == null
    override fun onActivityResult(request: Int, status: Int, data: Intent?) {
        super.onActivityResult(request, status, data)
        if (request == 910) {
            val files = if (status != RESULT_OK) null else data?.clipData?.let { clip -> Array(clip.itemCount) { clip.getItemAt(it).uri } } ?: data?.data?.let { arrayOf(it) }
            chooser?.onReceiveValue(files); chooser = null
        }
        if (request == 911) {
            val source = download; download = null
            val cookies = source?.let { CookieManager.getInstance().getCookie(it) }
            val target = data?.data
            if (status != RESULT_OK || source == null || target == null) return
            Thread {
                try {
                    val connection = URL(source).openConnection() as HttpURLConnection
                    if (!cookies.isNullOrBlank()) connection.setRequestProperty("Cookie", cookies)
                    connection.instanceFollowRedirects = false; connection.connectTimeout = 15000; connection.readTimeout = 30000
                    try {
                        check(connection.responseCode == 200) { "下载失败 (${connection.responseCode})" }
                        contentResolver.openOutputStream(target, "wt")!!.use { output -> connection.inputStream.use { it.copyTo(output) } }
                    } finally { connection.disconnect() }
                    runOnUiThread { Toast.makeText(this, if (intent.getBooleanExtra("english", false)) "Saved" else "已保存", Toast.LENGTH_LONG).show() }
                } catch (error: Exception) { runOnUiThread { Toast.makeText(this, if (intent.getBooleanExtra("english", false)) "Could not save the file. Check access and connectivity, then retry." else "无法保存文件，请检查文件权限与连接后重试。", Toast.LENGTH_LONG).show() } }
            }.start()
        }
    }
    override fun onBackPressed() { if (web.canGoBack()) web.goBack() else finish() }
    override fun onDestroy() {
        if (active?.get() === this) active = null
        chooser?.onReceiveValue(null)
        web.destroy()
        super.onDestroy()
    }
    companion object {
        var favoriteAction: ((String, String, (Boolean?) -> Unit) -> Unit)? = null
        private var active: java.lang.ref.WeakReference<WebActivity>? = null
        fun accessRevoked(nodeId: String?, packId: String?, status: Int) {
            val page = active?.get() ?: return
            if (nodeId == null || packId == null || page.intent.getStringExtra("nodeId") != nodeId || page.intent.getStringExtra("packId") != packId) return
            page.runOnUiThread {
                val english = page.intent.getBooleanExtra("english", false)
                page.networkHelp.text = if (status == 401) {
                    if (english) "The password is no longer valid. Return to Lanlet, reopen this app and enter its password." else "密码已失效。请返回邻站，重新打开应用并输入密码。"
                } else {
                    if (english) "Access has changed. Return to Lanlet and reconnect, or contact this device’s owner." else "访问权限已改变。请返回邻站重新连接，或联系设备主人。"
                }
                page.web.visibility = View.GONE
                page.networkHelp.visibility = View.VISIBLE
            }
        }
    }
}
