-keep class dev.pocketjs.pocket_native_bridge.PocketNativeBridgeDirectBridge { *; }
-keepclasseswithmembers class dev.pocketjs.pocket_native_bridge.PocketNativeBridgeDirectBridge {
    native <methods>;
    public static byte[] invokeDirectUtf8(byte[], byte[], byte[]);
    public static java.lang.String invokeDirect(java.lang.String, java.lang.String, java.lang.String);
    public static void onDirectEventListenerAttached();
}
