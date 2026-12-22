-keep class io.openmuse.auth.gotrue.DouyinCallbackActivity { *; }

# Picasso 2.5.2 probes for OkHttp 2 and falls back to UrlConnectionDownloader.
-dontwarn com.squareup.okhttp.Cache
-dontwarn com.squareup.okhttp.CacheControl$Builder
-dontwarn com.squareup.okhttp.CacheControl
-dontwarn com.squareup.okhttp.Call
-dontwarn com.squareup.okhttp.OkHttpClient
-dontwarn com.squareup.okhttp.Request$Builder
-dontwarn com.squareup.okhttp.Request
-dontwarn com.squareup.okhttp.Response
-dontwarn com.squareup.okhttp.ResponseBody

# OkHttp 3.10 probes for a standalone Conscrypt provider on non-Android platforms.
-dontwarn org.conscrypt.Conscrypt
-dontwarn org.conscrypt.OpenSSLProvider
