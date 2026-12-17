package com.github.catvod.crawler;

import com.google.gson.JsonArray;

/**
 * com.github.catvod.crawler.SpiderApi 的 JVM 垫片。
 *
 * <p>部分 Android 站源（如 sun.json 的 XBPQ）把宿主注入的 SpiderApi 存在字段里，
 * 未注入时为 null，只在调用点做类型引用与判空。这里提供完整签名，避免加载类时
 * 因缺类型而 NoClassDefFoundError。</p>
 */
public class SpiderApi {
    public void log(String msg) {
    }

    public String getAddress(boolean proxy) {
        return null;
    }

    public String getPort() {
        return null;
    }

    public String multiReq(JsonArray requests) {
        return null;
    }

    public String webParse(String url, String html) {
        return null;
    }
}
