# Tor se llama desde código nativo (JNI): R8 no debe renombrar ni quitar nada.
-keep class org.torproject.jni.** { *; }
-keep class net.freehaven.tor.control.** { *; }
# IPtProxy ya trae sus reglas (go.** e IPtProxy.**).
