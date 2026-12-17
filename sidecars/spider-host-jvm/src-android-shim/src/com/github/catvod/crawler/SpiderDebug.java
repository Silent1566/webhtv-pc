package com.github.catvod.crawler;

/**
 * CatVod 调试日志垫片：宿主是 JVM 侧，日志统一走 stderr，避免污染 stdout 的数据通道。
 */
public class SpiderDebug {
    // 有的站源捕获链接错误后仅记录日志，再抛出不带 cause 的通用初始化异常。
    private static final ThreadLocal<String> INIT_ABI = new ThreadLocal<>();

    public static void beginInit() { INIT_ABI.set(""); }
    public static void endInit() { INIT_ABI.remove(); }
    public static String initAbi() { return INIT_ABI.get(); }

    public static String incompatibleAbi(String message) {
        if (message == null) return null;
        if (message.contains("ELFCLASS32")) return "ELFCLASS32";
        if (message.contains("ELFCLASS64")) return "ELFCLASS64";
        return null;
    }

    public static void log(String msg) {
        if (msg != null && msg.contains("UnsatisfiedLinkError")) {
            String abi = incompatibleAbi(msg);
            if (abi != null) {
                if (INIT_ABI.get() != null) INIT_ABI.set(abi);
                System.err.println("[catvod] UnsatisfiedLinkError: " + abi);
                return;
            }
        }
        System.err.println("[catvod] " + msg);
    }

    public static void log(Throwable tr) {
        if (tr instanceof UnsatisfiedLinkError && incompatibleAbi(tr.getMessage()) != null) {
            log(tr.toString());
            return;
        }
        System.err.println("[catvod] " + (tr == null ? "null" : tr.toString()));
        if (tr != null) {
            tr.printStackTrace(System.err);
        }
    }
}
