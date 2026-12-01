package dev.lanlet.app

import android.os.Build
import android.os.Bundle
import android.webkit.WebView
import android.widget.Toast

/** Separate process AND storage partition: no local-app cookies or browser data. */
class CommunityActivity : WebActivity() {
    override fun onCreate(state: Bundle?) {
        if (Build.VERSION.SDK_INT < 28) {
            super.onCreate(null)
            Toast.makeText(this, "独立社区窗口需要 Android 9 或更高版本", Toast.LENGTH_LONG).show()
            finish()
            return
        }
        if (!configured) {
            WebView.setDataDirectorySuffix("community")
            configured = true
        }
        intent.putExtra("community", true)
        super.onCreate(state)
    }
    companion object { private var configured = false }
}
