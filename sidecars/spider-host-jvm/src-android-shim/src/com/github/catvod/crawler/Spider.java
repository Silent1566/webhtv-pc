package com.github.catvod.crawler;

import android.content.Context;

import java.util.HashMap;
import java.util.List;
import java.util.concurrent.TimeUnit;

import com.github.catvod.wasm.WasmRuntime;
import com.github.catvod.net.Net;
import okhttp3.Dns;
import okhttp3.OkHttpClient;

/**
 * CatVod Spider 基类的 JVM 垫片。
 * 该类不在 android.jar 中，签名按转译产物实际调用解析需求固定，方法体全部为空实现。
 */
public class Spider {

    private WasmRuntime wasm;
    private boolean wasmClosed;

    /** 站点 key（部分站源在 init 之前/之后读取，安卓基类同名字段）。 */
    public String siteKey;

    /** JS 桥与部分站源使用的网络单例（安卓 CatVod 基类字段）。 */
    public Net net = new Net();

    private static final OkHttpClient SHARED_CLIENT = new OkHttpClient.Builder()
            .dns(safeDns())
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(15, TimeUnit.SECONDS)
            .writeTimeout(15, TimeUnit.SECONDS)
            .build();

    public Spider() {
    }

    /** Returns the lazily-created WASM runtime owned by this spider. */
    public final synchronized WasmRuntime wasm() {
        if (wasmClosed) throw new IllegalStateException("Spider WASM owner is closed");
        if (wasm == null) wasm = new WasmRuntime();
        return wasm;
    }

    /** Permanently closes this spider's WASM owner; safe to invoke repeatedly. */
    public final void closeWasm() {
        WasmRuntime owned;
        synchronized (this) {
            if (wasmClosed) return;
            wasmClosed = true;
            owned = wasm;
            wasm = null;
        }
        if (owned != null) { owned.cancel(); owned.close(); }
    }

    /** Release resources acquired by a failed, retryable init without closing the owner. */
    public final void releaseWasmForRetry() {
        WasmRuntime owned;
        synchronized (this) {
            if (wasmClosed) return;
            owned = wasm;
            wasm = null;
        }
        if (owned != null) { owned.cancel(); owned.close(); }
    }

    public static Dns safeDns() {
        return Dns.SYSTEM;
    }

    public static OkHttpClient client() {
        return SHARED_CLIENT;
    }

    public void init(Context context) {
    }

    public void init(Context context, String extend) {
        init(context);
    }

    public String homeContent(boolean filter) {
        return null;
    }

    public String homeVideoContent() {
        return null;
    }

    // 第 4 参必须是 HashMap 而非 Map：转译产物按该精确签名做反射/绑定解析
    public String categoryContent(String tid, String pg, boolean filter, HashMap<String, String> extend) {
        return null;
    }

    public String detailContent(List<String> ids) {
        return null;
    }

    public String searchContent(String key, boolean quick) {
        return null;
    }

    public String searchContent(String key, boolean quick, String pg) {
        return searchContent(key, quick);
    }

    public android.app.Activity getActivity() {
        return null;
    }

    public void initApi(SpiderApi api) {
    }

    public String playerContent(String flag, String id, List<String> vipFlags) {
        return null;
    }

    public String liveContent(String url) {
        return null;
    }

    public String action(String action) {
        return null;
    }

    public void destroy() {
        closeWasm();
    }
}
