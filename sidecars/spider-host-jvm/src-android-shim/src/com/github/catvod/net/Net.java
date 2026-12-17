package com.github.catvod.net;

import java.io.BufferedInputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.zip.GZIPInputStream;

/**
 * com.github.catvod.net.Net 的桌面垫片（TVBox JS 桥与站源工具使用）。
 */
public class Net {
    private static final String USER_AGENT = "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 okhttp/3.14.9";

    public String get(String url) {
        return get(url, 15);
    }

    public String get(String url, int timeoutSeconds) {
        HttpURLConnection connection = null;
        try {
            connection = (HttpURLConnection) new URL(url).openConnection();
            int millis = (int)Math.min(Integer.MAX_VALUE, Math.max(1, timeoutSeconds) * 1000L);
            connection.setConnectTimeout(millis);
            connection.setReadTimeout(millis);
            connection.setInstanceFollowRedirects(true);
            connection.setRequestProperty("User-Agent", USER_AGENT);
            int code = connection.getResponseCode();
            InputStream input = code >= 400 ? connection.getErrorStream() : connection.getInputStream();
            if (input == null) return "";
            // 部分端点缺 Content-Encoding。按字节判断，避免已解压的响应再解压一次。
            try (BufferedInputStream body = new BufferedInputStream(input)) {
                body.mark(2);
                boolean gzip = body.read() == 0x1f && body.read() == 0x8b;
                body.reset();
                try (InputStream decoded = gzip ? new GZIPInputStream(body) : body) {
                    int limit = 16 * 1024 * 1024;
                    byte[] bytes = decoded.readNBytes(limit + 1);
                    if (bytes.length > limit) throw new IllegalStateException("Net.get 文本解压后超过 16 MiB");
                    return new String(bytes, StandardCharsets.UTF_8);
                }
            }
        } catch (java.io.IOException error) {
            return "";
        } finally {
            if (connection != null) connection.disconnect();
        }
    }

    public void sleep(long millis) {
        try {
            Thread.sleep(Math.max(0L, millis));
        } catch (InterruptedException interrupted) {
            Thread.currentThread().interrupt();
        }
    }
}
