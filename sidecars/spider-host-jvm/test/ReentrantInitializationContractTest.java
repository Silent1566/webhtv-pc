package webhtv.spider;

import android.content.Context;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.PipedInputStream;
import java.io.PipedOutputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicInteger;

/** Offline, source-built contracts for per-instance initialization and the real IPC handshake. */
public final class ReentrantInitializationContractTest {
    private static final AtomicInteger assertions = new AtomicInteger();
    private static int failures;

    public static final class CatVodFixture {
        final AtomicInteger attempts = new AtomicInteger();
        Runnable duringInit = () -> {};
        Context receivedContext;
        String receivedExtend;
        int singleArgCalls;

        public void init(Context context) { singleArgCalls++; }

        public void init(Context context, String extend) {
            attempts.incrementAndGet();
            receivedContext = context;
            receivedExtend = extend;
            duringInit.run();
        }
    }

    public static final class SingleArgFixture {
        int attempts;
        public void init(Context context) { attempts++; }
    }

    private static final class NativeFixture extends Spider {
        int attempts;
        String receivedExtend;
        Runnable duringInit = () -> {};
        @Override public void init(String extend) {
            attempts++;
            receivedExtend = extend;
            duringInit.run();
        }
    }

    private static void check(boolean value, String reason) {
        assertions.incrementAndGet();
        if (!value) throw new AssertionError(reason);
    }

    private static void await(CountDownLatch latch) {
        try { check(latch.await(3, TimeUnit.SECONDS), "fixture latch timed out"); }
        catch (InterruptedException error) {
            Thread.currentThread().interrupt();
            throw new AssertionError(error);
        }
    }

    private static IllegalStateException initFailure(Runnable action) {
        try { action.run(); }
        catch (IllegalStateException expected) { return expected; }
        throw new AssertionError("initialization must fail rather than publish a partial instance");
    }

    private static void adapterLifecycle() {
        CatVodFixture target = new CatVodFixture();
        Context context = new android.content.WebhtvContext(null);
        CatVodSpiderAdapter adapter = new CatVodSpiderAdapter(target, context);
        check(target.attempts.get() == 0, "construction must not initialize the source");
        adapter.init("first-extend");
        adapter.init("must-not-reinitialize");
        check(target.attempts.get() == 1, "successful initialization is idempotent");
        check(target.receivedContext == context, "original Context reaches the source");
        check("first-extend".equals(target.receivedExtend), "first successful extend remains effective");
        check(target.singleArgCalls == 0, "two-argument overload remains preferred");
        CatVodFixture empty = new CatVodFixture();
        new CatVodSpiderAdapter(empty, null).init(null);
        check("".equals(empty.receivedExtend), "null extend is normalized as before");
        SingleArgFixture single = new SingleArgFixture();
        CatVodSpiderAdapter fallback = new CatVodSpiderAdapter(single, null);
        fallback.init("unused");
        fallback.init("unused-again");
        check(single.attempts == 1, "single-argument fallback remains idempotent");
    }

    private static void adapterFailureRetry() {
        for (boolean error : new boolean[]{false, true}) {
            CatVodFixture target = new CatVodFixture();
            CatVodSpiderAdapter adapter = new CatVodSpiderAdapter(target, null);
            target.duringInit = () -> {
                if (error) throw new AssertionError("expected-source-error");
                throw new IllegalStateException("expected-source-failure");
            };
            try {
                adapter.init("failed");
                throw new AssertionError("failed source init must not succeed");
            } catch (RuntimeException failure) {
                check(failure.getMessage().contains(error ? "expected-source-error" : "expected-source-failure"),
                        "source diagnostic is retained");
            }
            target.duringInit = () -> {};
            adapter.init("retry");
            adapter.init("duplicate");
            check(target.attempts.get() == 2, "failed initialization is retried exactly once");
            check("retry".equals(target.receivedExtend), "retry receives its own extend");
        }
    }

    private static void adapterDirectRecursion() {
        CatVodFixture target = new CatVodFixture();
        CatVodSpiderAdapter adapter = new CatVodSpiderAdapter(target, null);
        target.duringInit = () -> {
            // Bound the unfixed implementation without relying on stack overflow or a hang.
            if (target.attempts.get() > 1) throw new IllegalStateException("fixture-recursion-limit");
            adapter.init("recursive");
        };
        initFailure(() -> adapter.init("outer"));
        check(target.attempts.get() == 1, "recursive init must fail before invoking the source again");
        target.duringInit = () -> {};
        adapter.init("retry");
        adapter.init("duplicate");
        check(target.attempts.get() == 2, "recursive failure does not poison a later retry");
    }

    private static void adapterInstanceIsolation() {
        CatVodFixture first = new CatVodFixture();
        CatVodFixture second = new CatVodFixture();
        CatVodSpiderAdapter a = new CatVodSpiderAdapter(first, null);
        CatVodSpiderAdapter b = new CatVodSpiderAdapter(second, null);
        first.duringInit = () -> b.init("nested-instance");
        a.init("outer-instance");
        a.init("duplicate");
        b.init("duplicate");
        check(first.attempts.get() == 1 && second.attempts.get() == 1,
                "nested same-class instances initialize independently");
        check("nested-instance".equals(second.receivedExtend), "nested instance receives its own extend");
    }

    private static void adapterMutualRecursion() {
        CatVodFixture first = new CatVodFixture();
        CatVodFixture second = new CatVodFixture();
        CatVodSpiderAdapter a = new CatVodSpiderAdapter(first, null);
        CatVodSpiderAdapter b = new CatVodSpiderAdapter(second, null);
        first.duringInit = () -> {
            if (first.attempts.get() > 1) throw new IllegalStateException("fixture-recursion-limit");
            b.init("nested");
        };
        second.duringInit = () -> a.init("cycle");
        initFailure(() -> a.init("outer"));
        check(first.attempts.get() == 1 && second.attempts.get() == 1,
                "A-to-B-to-A fails before re-entering A");
        first.duringInit = () -> {};
        second.duringInit = () -> {};
        a.init("retry-a");
        b.init("retry-b");
        check(first.attempts.get() == 2 && second.attempts.get() == 2, "both failed instances remain retryable");
    }

    private static void adapterConcurrentCalls() throws Exception {
        CatVodFixture target = new CatVodFixture();
        CatVodSpiderAdapter adapter = new CatVodSpiderAdapter(target, null);
        CountDownLatch entered = new CountDownLatch(1);
        CountDownLatch release = new CountDownLatch(1);
        CountDownLatch secondStarted = new CountDownLatch(1);
        target.duringInit = () -> {
            if (target.attempts.get() == 1) { entered.countDown(); await(release); }
        };
        ExecutorService callers = Executors.newFixedThreadPool(2);
        Future<?> first = callers.submit(() -> adapter.init("first"));
        try {
            await(entered);
            Future<?> second = callers.submit(() -> { secondStarted.countDown(); adapter.init("second"); });
            await(secondStarted);
            try {
                second.get(1, TimeUnit.SECONDS);
                throw new AssertionError("concurrent caller must not publish success before the first init finishes");
            } catch (ExecutionException expected) {
                check(expected.getCause() instanceof IllegalStateException, "concurrent reentry fails explicitly");
                check(target.attempts.get() == 1, "concurrent caller must not invoke a half-initialized source");
            } catch (TimeoutException hung) {
                throw new AssertionError("reentry must fail fast, not wait for the source that can depend on it", hung);
            } finally { release.countDown(); }
            first.get(3, TimeUnit.SECONDS);
            adapter.init("duplicate-after-success");
            check(target.attempts.get() == 1, "first initialization succeeds and remains idempotent");
        } finally {
            release.countDown();
            callers.shutdown();
            if (!callers.awaitTermination(3, TimeUnit.SECONDS)) callers.shutdownNow();
        }
    }

    /** Keeps the real frame reader and worker dispatcher; never starts an HTTP listener. */
    private static final class Client implements AutoCloseable {
        final PipedOutputStream requests = new PipedOutputStream();
        final PipedInputStream responses = new PipedInputStream(65536);
        final PipedInputStream stdin = new PipedInputStream(requests, 65536);
        final PipedOutputStream stdout = new PipedOutputStream(responses);
        final ExecutorService reader = Executors.newSingleThreadExecutor();
        final Thread serving;
        int ids;

        Client(Spider spider) throws Exception {
            SidecarServer server = new SidecarServer(spider, Map.of("key", "init-fixture",
                    "capabilities", List.of(), "extend", "manifest-extend"), stdin, stdout);
            serving = new Thread(() -> check(server.serve() == 0, "server exits normally"), "init-fixture-server");
            serving.setDaemon(true);
            serving.start();
        }

        Map<?, ?> frame(Map<String, Object> params) throws Exception {
            String id = "init-" + ++ids;
            Ipc.writeFrame(requests, Map.of("jsonrpc", "2.0", "id", id, "method", "initialize", "params", params));
            requests.flush();
            Object response = reader.submit(() -> Ipc.readFrame(responses, Ipc.DEFAULT_MAX_FRAME_BYTES))
                    .get(3, TimeUnit.SECONDS);
            check(response instanceof Map<?, ?>, "handshake returns an object frame");
            Map<?, ?> frame = (Map<?, ?>) response;
            check(id.equals(frame.get("id")), "handshake retains request id");
            return frame;
        }

        Map<?, ?> initialize(String extend) throws Exception {
            Map<?, ?> frame = frame(Map.of("abi", "webhtv-ipc-v1", "extend", extend));
            check(frame.get("result") instanceof Map<?, ?>, "initialize succeeds: " + frame);
            return (Map<?, ?>) frame.get("result");
        }

        @Override public void close() throws IOException {
            requests.close();
            try { serving.join(5000); }
            catch (InterruptedException error) {
                Thread.currentThread().interrupt();
                throw new IOException("interrupted while stopping fixture", error);
            }
            reader.shutdownNow();
            responses.close();
            stdin.close();
            stdout.close();
            check(!serving.isAlive(), "server drains and stops after stdin EOF");
        }
    }

    private static void serverIdempotence() throws Exception {
        NativeFixture source = new NativeFixture();
        try (Client client = new Client(source)) {
            check(source.attempts == 0, "server construction must not initialize the source");
            Map<?, ?> first = client.initialize("frame-extend");
            Map<?, ?> second = client.initialize("must-not-reinitialize");
            check(source.attempts == 1, "duplicate initialize frames must not repeat source initialization");
            check("frame-extend".equals(source.receivedExtend), "first frame extend remains effective");
            check(first.equals(second), "duplicate initialize retains the same handshake result");
            check("webhtv-ipc-v1".equals(first.get("abi")) && "jvm".equals(first.get("runtime")),
                    "handshake ABI and runtime remain unchanged");
            check(first.keySet().equals(java.util.Set.of("abi", "abiMinor", "key", "runtime",
                    "capabilities", "permissions", "limits")), "no new IPC fields");
            Map<?, ?> invalid = client.frame(Map.of("abi", "incompatible-abi"));
            check(invalid.get("error") instanceof Map<?, ?>, "ABI validation still runs after success");
        }
    }

    private static void serverFailureRetry() throws Exception {
        for (boolean error : new boolean[]{false, true}) {
            NativeFixture source = new NativeFixture();
            source.duringInit = () -> {
                if (source.attempts == 1) {
                    if (error) throw new AssertionError("expected-init-error");
                    throw new IllegalStateException("expected-init-failure");
                }
            };
            try (Client client = new Client(source)) {
                check(client.frame(Map.of()).get("error") instanceof Map<?, ?>, "failed initialization is reported");
                client.initialize("");
                client.initialize("duplicate");
                check(source.attempts == 2, "failure remains retryable; subsequent success is idempotent");
                check("manifest-extend".equals(source.receivedExtend), "manifest extend fallback is retained");
            }
        }
    }

    private static String sourceName(Spider spider) {
        Map<String, Object> home = spider.home(Map.of(), new CallContext("fixture", 0));
        return String.valueOf(((Map<?, ?>) ((List<?>) home.get("list")).get(0)).get("vod_name"));
    }

    private static void loaderOrderAndIsolation() throws Exception {
        Path root = Files.createTempDirectory("entry-init-fixture-");
        Path sources = root.resolve("com/github/catvod/spider");
        Files.createDirectories(sources);
        Files.writeString(sources.resolve("Init.java"), String.join("\n",
                "package com.github.catvod.spider;",
                "public final class Init {",
                "  public static android.content.Context context;",
                "  public static void init(android.content.Context value) { context = value; }",
                "}"));
        Files.writeString(sources.resolve("InitOrderFixture.java"), String.join("\n",
                "package com.github.catvod.spider;",
                "public final class InitOrderFixture extends com.github.catvod.crawler.Spider {",
                "  private String name = \"new\";",
                "  public InitOrderFixture() { if (Init.context == null) throw new AssertionError(\"missing site Init\"); }",
                "  public void init(android.content.Context context, String extend) {",
                "    if (context != Init.context) throw new AssertionError(\"context order\"); name = extend;",
                "  }",
                "  public String homeContent(boolean filter) { return \"{\\\"list\\\":[{\\\"vod_id\\\":\\\"1\\\",\\\"vod_name\\\":\\\"\" + name + \"\\\"}]}\"; }",
                "}"));
        EntryLoader.Loaded first = EntryLoader.load(root, "com.github.catvod.spider.InitOrderFixture", Map.of());
        EntryLoader.Loaded second = EntryLoader.load(root, "com.github.catvod.spider.InitOrderFixture", Map.of());
        check(first.spider != second.spider, "loads do not share registry-cached Spider instances");
        check("new".equals(sourceName(first.spider)) && "new".equals(sourceName(second.spider)),
                "site hook precedes construction, but source init still waits for initialize");
        try (Client a = new Client(first.spider); Client b = new Client(second.spider)) {
            a.initialize("first");
            check("first".equals(sourceName(first.spider)) && "new".equals(sourceName(second.spider)),
                    "one instance initialization does not mark another initialized");
            b.initialize("second");
            check("second".equals(sourceName(second.spider)), "second instance initializes independently");
        }
    }

    private static Map<?, ?> processCall(Process process, ExecutorService reader, String id, String method,
            Map<String, Object> params) throws Exception {
        Ipc.writeFrame(process.getOutputStream(), Map.of("jsonrpc", "2.0", "id", id,
                "method", method, "params", params));
        process.getOutputStream().flush();
        Object raw = reader.submit(() -> Ipc.readFrame(process.getInputStream(), Ipc.DEFAULT_MAX_FRAME_BYTES))
                .get(5, TimeUnit.SECONDS);
        check(raw instanceof Map<?, ?>, "host process returns an object frame");
        Map<?, ?> response = (Map<?, ?>) raw;
        check(id.equals(response.get("id")) && response.get("result") instanceof Map<?, ?>,
                "host process keeps request id and success envelope: " + response);
        return (Map<?, ?>) response.get("result");
    }

    private static void hostProcessHandshake() throws Exception {
        Path root = Files.createTempDirectory("host-init-fixture-");
        Path entry = root.resolve("ProcessInitFixture.java");
        Files.writeString(entry, String.join("\n",
                "public final class ProcessInitFixture extends webhtv.spider.Spider {",
                "  private int attempts;",
                "  private String extend;",
                "  public void init(String value) { attempts++; extend = value; }",
                "  public java.util.Map<String,Object> home(java.util.Map<String,Object> p, webhtv.spider.CallContext c) {",
                "    return java.util.Map.of(\"attempts\", attempts, \"extend\", extend);",
                "  }",
                "}"));
        Path manifest = root.resolve("manifest.json");
        Files.writeString(manifest, "{\"key\":\"process-init\",\"runtime\":\"jvm\",\"capabilities\":[\"home\"]}");
        Process process = new ProcessBuilder(Path.of(System.getProperty("java.home"), "bin", "java").toString(),
                "-Djava.io.tmpdir=" + System.getProperty("java.io.tmpdir"), "-cp", System.getProperty("java.class.path"),
                "webhtv.spider.Host", "--entry", entry.toString(), "--manifest", manifest.toString(),
                "--class", "ProcessInitFixture")
                .redirectError(root.resolve("stderr.log").toFile()).start();
        ExecutorService reader = Executors.newSingleThreadExecutor();
        try {
            Map<?, ?> first = processCall(process, reader, "first", "initialize",
                    Map.of("abi", "webhtv-ipc-v1", "extend", "process-extend"));
            Map<?, ?> second = processCall(process, reader, "second", "initialize",
                    Map.of("abi", "webhtv-ipc-v1", "extend", "duplicate"));
            Map<?, ?> home = processCall(process, reader, "home", "home", Map.of());
            check(((Number) home.get("attempts")).intValue() == 1, "real Host initializes the entry exactly once");
            check("process-extend".equals(home.get("extend")), "Host preserves first successful frame extend");
            check(first.equals(second), "Host duplicate handshake stays wire-compatible");
            process.getOutputStream().close();
            check(process.waitFor(5, TimeUnit.SECONDS) && process.exitValue() == 0,
                    "Host drains EOF and exits successfully");
        } finally {
            if (process.isAlive()) { process.destroyForcibly(); process.waitFor(5, TimeUnit.SECONDS); }
            reader.shutdownNow();
        }
    }

    @FunctionalInterface private interface Contract { void run() throws Exception; }

    private static void run(String name, Contract contract) {
        PrintStream previous = System.err;
        ByteArrayOutputStream diagnostics = new ByteArrayOutputStream();
        try (PrintStream capture = new PrintStream(diagnostics, true, StandardCharsets.UTF_8)) {
            System.setErr(capture);
            contract.run();
            System.out.println("PASS " + name);
        } catch (Throwable error) {
            failures++;
            System.out.println("FAIL " + name + ": " + error);
        } finally { System.setErr(previous); }
    }

    public static void main(String[] args) {
        run("adapter lifecycle and overloads", ReentrantInitializationContractTest::adapterLifecycle);
        run("adapter failed init is retryable", ReentrantInitializationContractTest::adapterFailureRetry);
        run("adapter recursive init fails fast and is retryable", ReentrantInitializationContractTest::adapterDirectRecursion);
        run("adapter same-class nested instances remain independent", ReentrantInitializationContractTest::adapterInstanceIsolation);
        run("adapter mutual recursion fails fast", ReentrantInitializationContractTest::adapterMutualRecursion);
        run("adapter cross-thread reentry fails fast", ReentrantInitializationContractTest::adapterConcurrentCalls);
        run("server duplicate handshake is idempotent", ReentrantInitializationContractTest::serverIdempotence);
        run("server failure and Error remain retryable", ReentrantInitializationContractTest::serverFailureRetry);
        run("loader preserves hook order and instance isolation", ReentrantInitializationContractTest::loaderOrderAndIsolation);
        run("real Host handshake initializes once", ReentrantInitializationContractTest::hostProcessHandshake);
        System.out.println("ReentrantInitializationContractTest assertions=" + assertions.get() + " failures=" + failures);
        if (failures != 0) throw new AssertionError(failures + " initialization contracts failed");
    }
}
