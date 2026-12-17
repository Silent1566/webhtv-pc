package com.github.catvod.spider;

import java.io.IOException;
import java.io.InputStream;

/**
 * aowu-shinidie 壳（nsr30b 等）的 com.github.catvod.spider.NativeAmns 影子实现。
 *
 * <p>壳的 Amns 代理类在构造器里调 Init.getSpider(className) → NativeAmns.getSpider(loader, name)。
 * 真机靠 awdm-v8.so 把 aowunnn.amns 解成 DexClassLoader；桌面端由 ShellUnpack 预先解出 payload.jar，
 * 这里用 host.jar 的同名类覆盖壳类（parent-first），把 getSpider 路由到 DexNative 的 payload 解析。</p>
 */
public class NativeAmns {
    private static volatile Object lastContext;

    public static void setHostContext(Object context) {
        lastContext = context;
        DexNative.setHostContext(context);
    }

    public static Object getLoader(Object context, InputStream stream) {
        if (context != null) setHostContext(context);
        if (stream != null) {
            try {
                stream.close();
            } catch (IOException ignored) {
            }
        }
        return new dalvik.system.DexClassLoader("webhtv:aowu-payload", "", "", NativeAmns.class.getClassLoader());
    }

    public static Object getSpider(Object loader, String name) {
        if (lastContext != null) DexNative.setHostContext(lastContext);
        String requested = name == null ? "" : name.trim();
        final String suffix = "Amns";
        if (requested.endsWith(suffix) && requested.length() > suffix.length()) {
            requested = requested.substring(0, requested.length() - suffix.length());
        }
        return DexNative.getSpider(loader, requested);
    }

    public static Object[] proxyInvoke(Object target, Object args) {
        return DexNative.proxyInvoke(target, args);
    }

    public static void getDanmu(Object target, String id, String url, String extra) {
        throw new UnsupportedOperationException("getDanmu 依赖安卓原生库，桌面 JVM 不支持");
    }
}
