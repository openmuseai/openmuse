# Keep Java ServiceLoader interfaces and providers distinct. R8 class
# merging can otherwise turn a service descriptor into e.g. "u3.a".
-keep interface kotlinx.coroutines.CoroutineExceptionHandler { *; }
-keep interface kotlinx.coroutines.internal.MainDispatcherFactory { *; }
-keep class kotlinx.coroutines.android.AndroidDispatcherFactory { *; }
-keep class kotlinx.coroutines.android.AndroidExceptionPreHandler { *; }
