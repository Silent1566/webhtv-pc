package webhtv.spider;

import com.github.catvod.crawler.SpiderDebug;

import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * CatVod 风格站源（{@code extends com.github.catvod.crawler.Spider}，返回 **JSON 字符串**）
 * 到 {@link Spider}（宿主 Map 语义）的适配器（ADR-0002 §2）。
 *
 * <p>为什么需要适配：Android 站源的公开方法返回 {@code String}（TVBox 约定），而宿主 ABI 的
 * {@code home/category/detail/search/play} 返回 {@code Map<String,Object>}。适配层只做
 * **方法名与取值形态**的翻译，不做业务解释：反射调用 CatVod 实例 → 用 {@link Json} 解析
 * JSON 文本 → 交给 {@link Result} 整形。
 *
 * <p>初始化**不在构造器里做**：{@code SidecarServer} 收到 {@code initialize} 帧后按 ABI 调
 * {@link #init(String)}，ext 走宿主既有通道（帧参数 {@code extend}，缺省取 manifest 的
 * {@code extend}）。构造器里 init 会让 ext 与握手时序错位。
 *
 * <p>异常语义（诊断契约）：站源抛出的 {@code UnsupportedOperationException} /
 * {@code IllegalArgumentException} 原样上抛；{@code NoClassDefFoundError} 一类链接错误包成
 * {@code UnsupportedOperationException} 并保留实际错误种类与完整消息；只有明确的缺类错误
 * 才点名缺失的依赖类，不从链接错误推断 Android/UI 兼容性。
 */
public final class CatVodSpiderAdapter extends Spider {

    /** CatVod 基类全限定名；用常量字符串经 {@code Class.forName} 在**同一个 loader** 里取。 */
    private static final String CATVOD_SPIDER_CLASS = "com.github.catvod.crawler.Spider";

    private final Object target;
    private final android.content.Context context;
    private final String targetClassName;
    private boolean inited;
    private boolean initializing;
    private boolean closed;

    public CatVodSpiderAdapter(Object catVodSpider, android.content.Context context) {
        if (catVodSpider == null) {
            throw new IllegalArgumentException("CatVod 站源实例为空");
        }
        this.target = catVodSpider;
        this.context = context;
        this.targetClassName = catVodSpider.getClass().getName();
    }

    @Override
    public boolean supportsProxyHttp() {
        return com.github.catvod.spider.DexNative.supportsSpiderProxy(target);
    }

    @Override
    public void attachProxyHttp() {
        com.github.catvod.spider.DexNative.attachProxy(target.getClass());
    }

    @Override
    public Object[] proxy(Map<String, String> params, CallContext context) {
        context.checkCancelled();
        return com.github.catvod.spider.DexNative.invokeSpiderProxy(target, params);
    }

    // ------------------------------------------------------------ 生命周期

    /**
     * 调 CatVod 侧的 {@code init}。
     *
     * <p>**优先双参 {@code init(Context, String)}**：AList 等站点只调单参会去请求错误的默认
     * 地址（实测报 {@code Expected URL scheme 'http' or 'https' but no colon was found}）。
     * 单参形态只在类里确实没有双参重载时使用。
     */
    @Override
    public void init(String extend) {
        synchronized (this) {
            if (inited) return;
            // 不持锁执行站源：源可能等待另一线程回调 init，进行中的调用必须直接失败。
            if (initializing) {
                throw new IllegalStateException("CatVod init 重入：" + targetClassName);
            }
            initializing = true;
        }
        String text = extend == null ? "" : extend;
        boolean completed = false;
        Throwable initFailure = null;
        try {
            SpiderDebug.beginInit();
            Method twoArg = findOptional("init", android.content.Context.class, String.class);
            if (twoArg != null) {
                twoArg.invoke(target, context, text);
            } else {
                target.getClass()
                        .getMethod("init", android.content.Context.class)
                        .invoke(target, context);
            }
            completed = true;
        } catch (InvocationTargetException error) {
            // 反射边界先落完整栈再映射：mapFailure 会把异常**重新包一层**，
            // 打包后的栈只剩「xxx 调用失败」的摘要与其 cause，站源自己的帧极易被上层
            // 只打 message 的日志吃掉。这里落原始异常，栈里才有 at com.github.catvod...。
            logThrown("init", error.getTargetException());
            // 必须走 mapFailure 而不是自己取最内层 cause：init 阶段碰 UI 的站源
            // （如 Live）抛的是 ClassNotFoundException: android.app.Activity，
            // 只看最内层就会把它当成普通异常，用户拿不到「缺哪个 Android 类」这条信息。
            RuntimeException mapped = mapFailure("CatVod init", error.getTargetException());
            if (mapped instanceof UnsupportedOperationException unsupported) {
                initFailure = unsupported;
                throw unsupported;
            }
            String abi = SpiderDebug.initAbi();
            if (abi != null && !abi.isEmpty() && mapped instanceof IllegalStateException) {
                UnsupportedOperationException unsupported = new UnsupportedOperationException(abiMessage(abi), mapped);
                initFailure = unsupported;
                throw unsupported;
            }
            IllegalStateException failure = new IllegalStateException(
                    "CatVod init 失败：" + targetClassName + "：" + mapped.getMessage(),
                    mapped);
            initFailure = failure;
            throw failure;
        } catch (ReflectiveOperationException error) {
            IllegalStateException failure = new IllegalStateException(
                    "CatVod init 失败：" + targetClassName + "：找不到可用的 init(Context[, String])",
                    error);
            initFailure = failure;
            throw failure;
        } catch (RuntimeException | Error error) {
            initFailure = error;
            throw error;
        } finally {
            synchronized (this) {
                inited = completed;
                initializing = false;
            }
            try {
                if (!completed) releaseWasmOwners(initFailure);
            } finally {
                SpiderDebug.endInit();
            }
        }
    }

    @Override
    public void close() {
        if (closed) {
            return;
        }
        closed = true;
        try {
            Method destroy = findOptional("destroy");
            if (destroy == null) {
                return;
            }
            destroy.invoke(target);
        } catch (InvocationTargetException error) {
            Ipc.log("CatVod destroy 失败：" + targetClassName + "：" + innermost(error.getTargetException()));
        } catch (ReflectiveOperationException | RuntimeException error) {
            Ipc.log("CatVod destroy 失败：" + targetClassName + "：" + error);
        } finally {
            closeWasmOwners(null);
        }
    }

    /** Close the CatVod spider's WASM owner even when plugin lifecycle hooks skip super. */
    private void closeWasmOwners(Throwable primaryFailure) {
        Throwable cleanupFailure = null;
        if (target instanceof com.github.catvod.crawler.Spider spider) {
            try {
                spider.closeWasm();
            } catch (RuntimeException | Error error) {
                if (cleanupFailure == null) cleanupFailure = error;
                else cleanupFailure.addSuppressed(error);
            }
        }
        if (cleanupFailure != null) {
            if (primaryFailure != null) primaryFailure.addSuppressed(cleanupFailure);
            else if (cleanupFailure instanceof RuntimeException runtime) throw runtime;
            else throw (Error) cleanupFailure;
        }
    }

    private void releaseWasmOwners(Throwable primaryFailure) {
        if (!(target instanceof com.github.catvod.crawler.Spider spider)) return;
        try {
            spider.releaseWasmForRetry();
        } catch (RuntimeException | Error cleanupFailure) {
            if (primaryFailure != null) primaryFailure.addSuppressed(cleanupFailure);
            else if (cleanupFailure instanceof RuntimeException runtime) throw runtime;
            else throw (Error) cleanupFailure;
        }
    }

    // ---------------------------------------------------------------- 方法

    @Override
    public Map<String, Object> home(Map<String, Object> params, CallContext context) {
        context.checkCancelled();
        boolean filter = flag(params, "filter");
        Object raw = call("homeContent", new Class<?>[]{boolean.class}, filter);
        Map<String, Object> home = Result.normalizeHome(asJsonObject("homeContent", raw));
        PanConfigAccountActions.sanitize(home);
        return home;
    }

    @Override
    public Map<String, Object> homeVod(Map<String, Object> params, CallContext context) {
        context.checkCancelled();
        Object raw = call("homeVideoContent", new Class<?>[0]);
        Map<String, Object> homeVod = Result.normalizeList(asJsonObject("homeVideoContent", raw));
        PanConfigAccountActions.sanitize(homeVod);
        return homeVod;
    }

    @Override
    public Map<String, Object> category(Map<String, Object> params, CallContext context) {
        context.checkCancelled();
        String typeId = text(params, "id", text(params, "t", ""));
        String page = text(params, "page", "1");
        boolean filter = flag(params, "filter");
        // 第 4 参**必须**是 java.util.HashMap：CatVod 基类/转译产物按该精确签名解析方法，
        // 传 LinkedHashMap 或 Map 都会让 getMethod 找不到方法。
        HashMap<String, String> extend = new HashMap<>();
        Object rawExtend = params.get("extend");
        if (rawExtend instanceof Map<?, ?> map) {
            for (Map.Entry<?, ?> entry : map.entrySet()) {
                extend.put(String.valueOf(entry.getKey()), String.valueOf(entry.getValue()));
            }
        }
        Object raw = call(
                "categoryContent",
                new Class<?>[]{String.class, String.class, boolean.class, HashMap.class},
                typeId, page, filter, extend);
        Map<String, Object> category = Result.normalizeCategory(asJsonObject("categoryContent", raw), page);
        // 只按**站源类身份**加账号动作标记：同样的条目 ID 出现在别的站源上仍是普通媒体条目。
        PanConfigAccountActions.decorate(targetClassName, category);
        return category;
    }

    @Override
    public Map<String, Object> detail(Map<String, Object> params, CallContext context) {
        context.checkCancelled();
        List<String> ids = new ArrayList<>();
        Object raw = params.get("ids");
        if (raw instanceof Iterable<?> iterable) {
            for (Object item : iterable) {
                ids.add(String.valueOf(item));
            }
        }
        if (ids.isEmpty()) {
            String single = text(params, "id", "");
            if (!single.isEmpty()) {
                ids.add(single);
            }
        }
        if (ids.isEmpty()) {
            throw new IllegalArgumentException("缺少 id/ids");
        }
        Object result = call("detailContent", new Class<?>[]{List.class}, ids);
        Map<String, Object> detail = Result.normalizeList(asJsonObject("detailContent", result));
        PanConfigAccountActions.sanitize(detail);
        return detail;
    }

    @Override
    public Map<String, Object> search(Map<String, Object> params, CallContext context) {
        context.checkCancelled();
        String keyword = text(params, "keyword", text(params, "wd", ""));
        if (keyword.isEmpty()) {
            throw new IllegalArgumentException("缺少 keyword");
        }
        boolean quick = flag(params, "quick");
        Object raw = call("searchContent", new Class<?>[]{String.class, boolean.class}, keyword, quick);
        String page = text(params, "page", "1");
        Map<String, Object> search = Result.normalizeCategory(asJsonObject("searchContent", raw), page);
        PanConfigAccountActions.sanitize(search);
        return search;
    }

    @Override
    public Map<String, Object> play(Map<String, Object> params, CallContext context) {
        context.checkCancelled();
        String flag = text(params, "flag", "");
        String id = text(params, "id", "");
        if (id.isEmpty()) {
            throw new IllegalArgumentException("缺少 id");
        }
        List<String> vipFlags = new ArrayList<>();
        Object rawFlags = params.get("vipFlags");
        if (rawFlags instanceof Iterable<?> iterable) {
            for (Object item : iterable) {
                vipFlags.add(String.valueOf(item));
            }
        }
        long startedNanos = System.nanoTime();
        long playerContentMs = 0;
        long normalizeMs = 0;
        String status = "error";
        try {
            Object raw;
            try {
                raw = call("playerContent",
                        new Class<?>[]{String.class, String.class, List.class}, flag, id, vipFlags);
            } finally {
                playerContentMs = SidecarServer.elapsedMillis(startedNanos);
            }
            long normalizeNanos = System.nanoTime();
            try {
                Map<String, Object> result = Result.normalizePlay(asJsonObject("playerContent", raw), flag);
                status = "ok";
                return result;
            } finally {
                normalizeMs = SidecarServer.elapsedMillis(normalizeNanos);
            }
        } catch (java.util.concurrent.CancellationException error) {
            status = "cancel";
            throw error;
        } finally {
            SidecarServer.logTiming("catvod-play", "play", siteKey, context.requestId(), status,
                    SidecarServer.elapsedMillis(startedNanos),
                    Map.of("playerContentMs", playerContentMs, "normalizeMs", normalizeMs));
        }
    }

    /**
     * 声明 CatVod 实例**实际实现**的能力：某个 TVBox 钩子的声明类不是基类（即站点自己写了）
     * 才算有该能力，基类的空实现不算（§9.7 能力必须真实）。
     *
     * <p>{@code live} 也按此探测：注意宿主 ABI 的 {@link Spider} 目前没有 live 钩子，
     * 该能力只在握手/列表里可见（见 P1-2 报告「已知风险」）。
     */
    @Override
    public List<String> capabilities() {
        List<String> declared = new ArrayList<>();
        if (supportsProxyHttp()) declared.add("proxy");
        if (implementsOn("homeContent", boolean.class)) {
            declared.add("home");
        }
        if (implementsOn("homeVideoContent")) {
            declared.add("homeVod");
        }
        if (implementsOn("categoryContent", String.class, String.class, boolean.class, HashMap.class)) {
            declared.add("category");
        }
        if (implementsOn("detailContent", List.class)) {
            declared.add("detail");
        }
        if (implementsOn("searchContent", String.class, boolean.class)) {
            declared.add("search");
        }
        if (implementsOn("playerContent", String.class, String.class, List.class)) {
            declared.add("play");
        }
        if (implementsOn("liveContent", String.class)) {
            declared.add("live");
        }
        return declared;
    }

    // ---------------------------------------------------------------- 反射

    private boolean implementsOn(String name, Class<?>... types) {
        Method method;
        try {
            method = target.getClass().getMethod(name, types);
        } catch (NoSuchMethodException missing) {
            return false;
        } catch (LinkageError error) {
            // 方法在、但签名里的类解析不了：按「有该能力」声明，让请求真正走到 call()，
            // 由那里给出点名缺失类名的可诊断错误，而不是在握手时静默少报能力。
            return true;
        }
        return !CATVOD_SPIDER_CLASS.equals(method.getDeclaringClass().getName());
    }

    /** 找不到返回 null（用于「可能没有」的方法）；其余反射错误照常抛出。 */
    private Method findOptional(String name, Class<?>... types) {
        try {
            return target.getClass().getMethod(name, types);
        } catch (NoSuchMethodException missing) {
            return null;
        }
    }

    private Object call(String method, Class<?>[] types, Object... arguments) {
        Method resolved;
        try {
            resolved = target.getClass().getMethod(method, types);
        } catch (NoSuchMethodException missing) {
            throw new UnsupportedOperationException(
                    "该站源未实现 " + method + "（" + targetClassName + "）");
        } catch (LinkageError error) {
            throw new UnsupportedOperationException(unsupportedAndroidMessage(error), error);
        }
        try {
            return resolved.invoke(target, arguments);
        } catch (InvocationTargetException error) {
            logThrown(method, error.getTargetException());
            throw mapFailure(method, error.getTargetException());
        } catch (IllegalAccessException error) {
            throw new IllegalStateException(method + " 调用失败：" + error, error);
        }
    }

    /**
     * 站源方法抛出的原始异常 → stderr 完整栈（诊断契约）。
     *
     * <p>为什么在反射边界而不是 {@code SidecarServer}：映射层把异常换成
     * {@code IllegalStateException("xxx 调用失败：…")} 之后，栈里只剩宿主帧；用户要
     * 定位「是不是我方 dex 翻译产物错了」，必须看到站源方法名与行号。
     * 日志只能走 stderr（stdout 被协议独占，§9.3.1）。
     */
    private void logThrown(String method, Throwable thrown) {
        Ipc.log("[webhtv] method=" + method + " site=" + siteKey + " 站源抛出：" + thrown);
        if (thrown != null) {
            thrown.printStackTrace(System.err);
            System.err.flush();
        }
    }

    /** 把站源抛出的异常映射成宿主可诊断的形态（§9.3.1）。 */
    private RuntimeException mapFailure(String method, Throwable thrown) {
        if (thrown == null) {
            return new IllegalStateException(method + " 调用失败：站源抛出空异常");
        }
        Throwable root = innermost(thrown);
        if (root instanceof UnsupportedOperationException unsupported) {
            return unsupported;
        }
        if (root instanceof IllegalArgumentException illegal) {
            return illegal;
        }
        // 链接错误必须查**整条 cause 链**：NoClassDefFoundError 的 cause 是 ClassNotFoundException，
        // 若只看「最内层 cause」就会落到普通异常分支，丢掉实际链接错误的种类与消息。
        LinkageError linkage = findLinkageError(thrown);
        if (linkage != null) {
            return new UnsupportedOperationException(unsupportedAndroidMessage(linkage), thrown);
        }
        if (root instanceof Error error) {
            if (root instanceof VirtualMachineError) {
                // OOM/StackOverflow 不是「缺 Android 类」：照实说是站点自身/资源的错。
                return new IllegalStateException(method + " 调用失败：" + root, root);
            }
            return new UnsupportedOperationException(unsupportedAndroidMessage(error), error);
        }
        return new IllegalStateException(method + " 调用失败：" + root, root);
    }

    private static LinkageError findLinkageError(Throwable error) {
        Throwable current = error;
        while (current != null) {
            if (current instanceof LinkageError linkage) {
                return linkage;
            }
            Throwable next = current.getCause();
            current = next == current ? null : next;
        }
        return null;
    }

    /** 加载与调用共用诊断；链接错误不等同于缺失 Android 类。 */
    private static String abiMessage(String abi) {
        return "站源原生库与桌面 JVM 架构不兼容（" + abi + "）。可在配置页选择兼容的安卓设备运行。";
    }

    static String unsupportedAndroidMessage(Throwable error) {
        if (error instanceof UnsatisfiedLinkError) {
            String abi = SpiderDebug.incompatibleAbi(error.getMessage());
            if (abi != null) return abiMessage(abi);
        }
        String missing = missingClass(error);
        String detail = error.getClass().getName();
        if (error.getMessage() != null && !error.getMessage().isBlank()) {
            detail += ": " + error.getMessage();
        }
        return missing == null
                ? "该站源运行失败：" + detail
                : "该站源缺少依赖类：" + missing + "（" + detail + "）";
    }

    private static Throwable innermost(Throwable error) {
        Throwable current = error;
        while (current.getCause() != null && current.getCause() != current) {
            current = current.getCause();
        }
        return current;
    }

    /** 仅 NoClassDefFoundError 的纯类名消息能证明缺类；初始化失败等消息原样保留。 */
    private static String missingClass(Throwable error) {
        if (!(error instanceof NoClassDefFoundError)) {
            return null;
        }
        String message = error.getMessage();
        if (message == null) {
            return null;
        }
        String text = message.trim();
        if (!text.matches("[\\p{javaJavaIdentifierPart}]+(?:[./][\\p{javaJavaIdentifierPart}]+)+")) {
            return null;
        }
        return text.replace('/', '.');
    }

    // ---------------------------------------------------------------- JSON

    /**
     * 壳的「宿主准入」信封不是内容。
     *
     * <p>为什么必须在适配层拦下：FishGuard 一类加固壳在自带原生库没给这个宿主放行时，会把每个
     * 取内容的方法都答成 {@code {"hostAdmission":"pending","list":[{"vod_id":"__host_pending__",…}]}}。
     * 这份信封形状上是合法 JSON 对象，照常整形就会在首页显示一条「爬虫组件加载中，请稍候」的
     * **假影片**，用户无法区分「源坏了」和「还在加载」。抛 {@code UnsupportedOperationException}
     * 走的是既有的「站在本宿主不可用」通道（{@code SidecarServer} → {@code ERROR_UNSUPPORTED}），
     * 界面因此能如实说明原因。
     *
     * <p>放行值白名单只列 {@code ready}/{@code ok}：实测只见过 {@code pending}，而加固库放行后壳
     * 直接返回站源真实 JSON、不再带这个键；留白名单是为了将来出现「已放行但仍带键」的壳不被误拦。
     */
    private static void rejectHostAdmission(String method, Map<String, Object> parsed) {
        Object admission = parsed.get("hostAdmission");
        if (admission == null) {
            return;
        }
        String value = String.valueOf(admission).trim().toLowerCase(java.util.Locale.ROOT);
        if (value.equals("ready") || value.equals("ok")) {
            return;
        }
        throw new UnsupportedOperationException(
                "该站源需要它自带的安卓原生加固库放行才出内容（" + method + " 返回 hostAdmission="
                        + admission + "）；桌面端没有可加载的 ARM 原生库。"
                        + "请在「配置导入与管理 → 在安卓环境运行此配置」中改用已连接的安卓设备运行。");
    }

    /** JSON 文本 → Map；{@code null}/空串按「站源没有内容」返回 null（不抛异常）。 */
    private Map<String, Object> asJsonObject(String method, Object raw) {
        if (raw == null) {
            return null;
        }
        String text = String.valueOf(raw);
        if (text.isBlank()) {
            return null;
        }
        Object parsed;
        try {
            parsed = Json.parse(text);
        } catch (RuntimeException error) {
            throw new IllegalArgumentException(
                    method + " 返回的内容不是合法 JSON：" + preview(text), error);
        }
        if (parsed instanceof Map<?, ?> map) {
            @SuppressWarnings("unchecked")
            Map<String, Object> result = (Map<String, Object>) map;
            rejectHostAdmission(method, result);
            return result;
        }
        throw new IllegalArgumentException(method + " 返回的不是 JSON 对象：" + preview(text));
    }

    private static String preview(String text) {
        return text.length() <= 200 ? text : text.substring(0, 200) + "…";
    }

    // ---------------------------------------------------------------- 工具

    private static boolean flag(Map<String, Object> params, String name) {
        Object value = params == null ? null : params.get(name);
        return value != null && Boolean.parseBoolean(String.valueOf(value));
    }

    private static String text(Map<String, Object> params, String name, String fallback) {
        Object value = params == null ? null : params.get(name);
        if (value == null) {
            return fallback;
        }
        String text = String.valueOf(value);
        return text.isEmpty() ? fallback : text;
    }
}
