package webhtv.spider;

import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * 壳的宿主准入信封必须变成「站在本宿主不可用」，而不是一条假影片。
 *
 * <p>为什么值得一个契约测试：{@code hostAdmission} 是**载荷自己**的字段，任何一次解析层重构都
 * 可能悄悄把它当普通内容整形掉，用户就会看到「爬虫组件加载中，请稍候」这条不存在的影片，
 * 而且分辨不出是源坏了还是还在加载。
 */
public final class HostAdmissionContractTest {
    private static int assertions;
    private static int failures;

    /** 只回固定 JSON 的站源替身；真正被测的是适配层的解析边界。 */
    public static final class Fixture {
        private final String body;

        Fixture(String body) {
            this.body = body;
        }

        public String homeContent(boolean filter) {
            return body;
        }

        public String homeVideoContent() {
            return body;
        }

        public String categoryContent(String id, String page, boolean filter, HashMap<String, String> extend) {
            return body;
        }

        public String searchContent(String key, boolean quick) {
            return body;
        }

        public String detailContent(List<String> ids) {
            return body;
        }
    }

    private static final String PENDING = "{\"hostAdmission\":\"pending\",\"list\":[{\"vod_id\":\"__host_pending__\","
            + "\"vod_name\":\"爬虫组件加载中，请稍候\"}]}";

    private static void check(boolean value, String reason) {
        assertions++;
        if (!value) {
            throw new AssertionError(reason);
        }
    }

    private static RuntimeException call(String method, String body) {
        CatVodSpiderAdapter adapter = new CatVodSpiderAdapter(new Fixture(body), null);
        CallContext context = new CallContext("fixture", 0);
        try {
            switch (method) {
                case "home" -> adapter.home(Map.of(), context);
                case "homeVod" -> adapter.homeVod(Map.of(), context);
                case "category" -> adapter.category(Map.of("id", "1"), context);
                case "search" -> adapter.search(Map.of("keyword", "测试"), context);
                default -> adapter.detail(Map.of("id", "1"), context);
            }
            return null;
        } catch (RuntimeException failure) {
            return failure;
        }
    }

    private static void run(String name, Runnable test) {
        try {
            test.run();
            System.out.println("PASS " + name);
        } catch (AssertionError failure) {
            failures++;
            System.out.println("FAIL " + name + ": " + failure.getMessage());
        }
    }

    public static void main(String[] args) {
        for (String method : List.of("home", "homeVod", "category", "search", "detail")) {
            run("pending admission rejected on " + method, () -> {
                RuntimeException failure = call(method, PENDING);
                check(failure instanceof UnsupportedOperationException,
                        method + " must map to unsupported, got " + failure);
                check(failure.getMessage().contains("hostAdmission=pending"),
                        method + " must name the observed marker: " + failure.getMessage());
                check(failure.getMessage().contains("安卓"), "message names the Android requirement");
            });
        }
        run("ready admission passes through", () -> {
            String body = "{\"hostAdmission\":\"ready\",\"list\":[{\"vod_id\":\"1\",\"vod_name\":\"真实条目\"}]}";
            RuntimeException failure = call("home", body);
            check(failure == null, "ready must not be rejected: " + failure);
        });
        run("absent marker passes through", () -> {
            RuntimeException failure = call("home", "{\"list\":[{\"vod_id\":\"1\",\"vod_name\":\"真实条目\"}]}");
            check(failure == null, "absent marker must not be rejected: " + failure);
        });
        run("malformed JSON is still bad request", () -> {
            RuntimeException failure = call("home", "{not json");
            check(failure instanceof IllegalArgumentException, "malformed JSON stays IllegalArgumentException");
        });
        System.out.println("HostAdmissionContractTest assertions=" + assertions + " failures=" + failures);
        if (failures != 0) throw new AssertionError(failures + " contract cases failed");
    }
}
