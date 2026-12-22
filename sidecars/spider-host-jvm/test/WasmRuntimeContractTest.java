package webhtv.spider;

import com.github.catvod.wasm.WasmRuntime;

import java.util.List;
import java.util.Map;
import java.util.concurrent.*;

public final class WasmRuntimeContractTest {
    private static final byte[] ADD = {
        0,97,115,109,1,0,0,0,
        1,7,1,96,2,127,127,1,127,
        3,2,1,0,7,7,1,3,97,100,100,0,0,
        10,9,1,7,0,32,0,32,1,106,11
    };
    private static final byte[] IMPORT = {
        0,97,115,109,1,0,0,0,1,6,1,96,1,127,1,127,
        2,17,1,3,101,110,118,9,105,110,99,114,101,109,101,110,116,0,0,
        3,2,1,0,7,7,1,3,114,117,110,0,1,
        10,8,1,6,0,32,0,16,0,11
    };
    private static final byte[] MEMORY = {
        0,97,115,109,1,0,0,0,5,4,1,1,1,2,
        7,10,1,6,109,101,109,111,114,121,2,0
    };
    private static final byte[] SPIN = {
        0,97,115,109,1,0,0,0,1,4,1,96,0,0,3,2,1,0,
        7,8,1,4,115,112,105,110,0,0,10,9,1,7,0,3,64,12,0,11,11
    };

    private static void executesRealWasmArithmeticAndHostFunctionImport() throws Exception {
        try (WasmRuntime runtime = new WasmRuntime();
             WasmRuntime.Module module = runtime.compile(ADD);
             WasmRuntime.Instance instance = runtime.instantiate(module)) {
            assertArrayEquals(new Object[]{42}, instance.call("add", 19, 23));
            WasmRuntime.Signature signature = new WasmRuntime.Signature(
                List.of(WasmRuntime.Type.I32), List.of(WasmRuntime.Type.I32));
            WasmRuntime.Function increment = runtime.function(signature,
                (owner, args) -> new Object[]{(Integer) args[0] + 1});
            try (WasmRuntime.Module importedModule = runtime.compile(IMPORT);
                 WasmRuntime.Instance imported = runtime.instantiate(
                     importedModule, Map.of("env", Map.of("increment", increment)))) {
                assertArrayEquals(new Object[]{42}, imported.call("run", 41));
            }
        }
    }

    private static void exportedLinearMemoryCopiesBytesAndEnforcesGrowAndBounds() throws Exception {
        try (WasmRuntime runtime = new WasmRuntime();
             WasmRuntime.Module module = runtime.compile(MEMORY);
             WasmRuntime.Instance instance = runtime.instantiate(module);
             WasmRuntime.Memory memory = instance.memory("memory")) {
            memory.write(65532, new byte[]{7,8,9,10});
            assertArrayEquals(new byte[]{7,8,9,10}, memory.read(65532,4));
            assertEquals(1, memory.grow(1));
            assertEquals(2, memory.pages());
            assertEquals(-1, memory.grow(1));
            try { memory.read(131071,2); fail("OOB read succeeded"); }
            catch (WasmRuntime.TrapException expected) {
                assertTrue(expected.getMessage().contains("out of bounds"));
            }
        }
    }

    private static void malformedModulesAndForeignRuntimeHandlesFailExplicitly() throws Exception {
        try (WasmRuntime first = new WasmRuntime(); WasmRuntime second = new WasmRuntime()) {
            try { first.compile(new byte[]{0,1,2}); fail("Malformed WASM compiled"); }
            catch (WasmRuntime.CompileException expected) { assertFalse(expected.getMessage().isBlank()); }
            try (WasmRuntime.Module module = first.compile(ADD)) {
                try { second.instantiate(module); fail("Foreign module accepted"); }
                catch (WasmRuntime.LinkException expected) {
                    assertTrue(expected.getMessage().contains("another runtime"));
                }
            }
        }
    }

    private static void moduleMemoryAndHandleBudgetsRejectWorkWithClearErrors() throws Exception {
        try (WasmRuntime runtime = new WasmRuntime()) {
            try { runtime.compile(new byte[16*1024*1024+1]); fail("Oversized module accepted"); }
            catch (WasmRuntime.LimitException expected) { assertTrue(expected.getMessage().contains("module budget")); }
            try { runtime.memory(1025,1025); fail("Oversized memory accepted"); }
            catch (WasmRuntime.LimitException expected) { assertTrue(expected.getMessage().contains("memory budget")); }
            java.util.ArrayList<WasmRuntime.Module> modules=new java.util.ArrayList<>();
            for(int i=0;i<4096;i++) modules.add(runtime.compile(ADD));
            try { runtime.compile(ADD); fail("Handle budget not enforced"); }
            catch (WasmRuntime.LimitException expected) { assertTrue(expected.getMessage().contains("handle budget")); }
            modules.get(0).close();
            try (WasmRuntime.Module extra=runtime.compile(ADD)) { assertEquals("add",extra.exports().get(0).name()); }
        }
    }

    private static void trappingInstructionAndMissingImportCannotSucceed() throws Exception {
        byte[] trap = {0,97,115,109,1,0,0,0,1,4,1,96,0,0,3,2,1,0,7,8,1,4,116,114,97,112,0,0,10,5,1,3,0,0,11};
        try (WasmRuntime runtime=new WasmRuntime(); WasmRuntime.Module module=runtime.compile(trap);
             WasmRuntime.Instance instance=runtime.instantiate(module)) {
            try { instance.call("trap"); fail("WASM trap succeeded"); }
            catch (WasmRuntime.TrapException expected) { assertFalse(expected.getMessage().isBlank()); }
            try (WasmRuntime.Module imported=runtime.compile(IMPORT)) {
                try { runtime.instantiate(imported); fail("Missing import accepted"); }
                catch (WasmRuntime.LinkException expected) { assertTrue(expected.getMessage().contains("env.increment")); }
            }
        }
    }

    private static void sharedMemoryIsRejectedDuringCompileWithoutLoadingNativeCode() throws Exception {
        byte[] shared = {0,97,115,109,1,0,0,0,5,4,1,3,1,2};
        try (WasmRuntime runtime = new WasmRuntime()) {
            try { runtime.compile(shared); fail("Shared memory compiled"); }
            catch (WasmRuntime.CompileException expected) {
                assertTrue(expected.getMessage().contains("Shared WASM memory"));
            }
        }
    }

    private static void cancellationStopsActiveCallAndDoesNotPoisonLaterCalls() throws Exception {
        try (WasmRuntime runtime = new WasmRuntime();
             WasmRuntime.Module module = runtime.compile(IMPORT)) {
            CountDownLatch entered = new CountDownLatch(1);
            CountDownLatch release = new CountDownLatch(1);
            WasmRuntime.Function host = runtime.function(new WasmRuntime.Signature(
                List.of(WasmRuntime.Type.I32), List.of(WasmRuntime.Type.I32)), (owner,args) -> {
                entered.countDown();
                if (!release.await(3,TimeUnit.SECONDS)) throw new TimeoutException("host wait");
                return new Object[]{42};
            });
            try (WasmRuntime.Instance instance = runtime.instantiate(module,Map.of("env",Map.of("increment",host)))) {
                ExecutorService worker = Executors.newSingleThreadExecutor();
                try {
                    Future<Object[]> call = worker.submit(() -> instance.call("run",41));
                    assertTrue(entered.await(2,TimeUnit.SECONDS));
                    instance.cancel();
                    release.countDown();
                    try { call.get(2,TimeUnit.SECONDS); fail("Cancelled call succeeded"); }
                    catch (ExecutionException expected) { assertTrue(expected.getCause() instanceof CancellationException); }
                    assertArrayEquals(new Object[]{42},instance.call("run",41));
                } finally {
                    release.countDown();
                    worker.shutdownNow();
                    assertTrue(worker.awaitTermination(2,TimeUnit.SECONDS));
                }
            }
        }
    }

    private static void closedObjectsRejectWorkAndIndependentSessionHasFreshMemory() throws Exception {
        WasmRuntime first = new WasmRuntime();
        WasmRuntime.Module old = first.compile(MEMORY);
        WasmRuntime.Instance instance = first.instantiate(old);
        WasmRuntime.Memory memory = instance.memory();
        memory.write(0,new byte[]{99});
        first.close();
        first.close();
        try { memory.read(0,1); fail("Closed memory read"); } catch (IllegalStateException expected) {}
        try { instance.call("anything"); fail("Closed instance call"); } catch (IllegalStateException expected) {}
        try { first.compile(ADD); fail("Closed runtime compile"); } catch (IllegalStateException expected) {}
        try (WasmRuntime next = new WasmRuntime();
             WasmRuntime.Module module = next.compile(MEMORY);
             WasmRuntime.Instance fresh = next.instantiate(module)) {
            assertArrayEquals(new byte[]{0},fresh.memory().read(0,1));
        }
    }

    private static void timeoutStopsInfiniteLoopAndLeavesRuntimeReusable() throws Exception {
        try (WasmRuntime runtime = new WasmRuntime();
             WasmRuntime.Module module = runtime.compile(SPIN);
             WasmRuntime.Instance instance = runtime.instantiate(module)) {
            try { instance.callTimed(20,"spin"); fail("Missing timeout"); }
            catch (TimeoutException expected) { assertTrue(expected.getMessage().contains("deadline")); }
            try (WasmRuntime.Module add = runtime.compile(ADD);
                 WasmRuntime.Instance next = runtime.instantiate(add)) {
                assertArrayEquals(new Object[]{42}, next.call("add",19,23));
            }
        }
    }

    public static final class OwnedSpider extends com.github.catvod.crawler.Spider {
        WasmRuntime runtime = wasm();
        WasmRuntime.Memory memory;
        final RuntimeException original = new IllegalStateException("original-owner-failure");
        boolean failInit;
        boolean failDestroy;
        int destroyCalls;
        public OwnedSpider() throws Exception { memory = runtime.memory(1, 2); }
        @Override public void init(android.content.Context context, String extend) {
            runtime = wasm();
            try { memory = runtime.memory(1, 2); }
            catch (Exception error) { throw new IllegalStateException(error); }
            if (failInit) throw original;
        }
        @Override public void destroy() {
            destroyCalls++;
            // Deliberately omit super.destroy(): adapter cleanup must not trust plugins.
            if (failDestroy) throw original;
        }
    }

    private static void ownerCleanupSurvivesOverriddenAndThrowingDestroy() throws Exception {
        for (boolean throwing : new boolean[]{false, true}) {
            OwnedSpider target = new OwnedSpider();
            target.failDestroy = throwing;
            CatVodSpiderAdapter adapter = new CatVodSpiderAdapter(target, null);
            adapter.init("");
            assertEquals(1, target.memory.pages());
            adapter.close();
            adapter.close();
            assertEquals(1, target.destroyCalls);
            expectClosed(() -> target.memory.read(0, 1));
            expectClosed(() -> target.runtime.compile(ADD));
            expectClosed(target::wasm);
        }
        com.github.catvod.crawler.Spider base = new com.github.catvod.crawler.Spider();
        WasmRuntime owned = base.wasm();
        assertTrue(owned == base.wasm());
        base.destroy();
        base.closeWasm();
        expectClosed(() -> owned.compile(ADD));
        expectClosed(base::wasm);
        com.github.catvod.crawler.Spider unused = new com.github.catvod.crawler.Spider();
        unused.closeWasm();
        expectClosed(unused::wasm);
    }

    private static void initFailureClosesOwnerAndPreservesOriginalException() throws Exception {
        OwnedSpider target = new OwnedSpider();
        target.failInit = true;
        CatVodSpiderAdapter adapter = new CatVodSpiderAdapter(target, null);
        try {
            adapter.init("failure");
            fail("Source init unexpectedly succeeded");
        } catch (IllegalStateException expected) {
            Throwable cause = expected;
            while (cause != null && cause != target.original) cause = cause.getCause();
            assertTrue(cause == target.original);
        }
        WasmRuntime failedRuntime = target.runtime;
        WasmRuntime.Memory failedMemory = target.memory;
        expectClosed(() -> failedMemory.read(0, 1));
        expectClosed(() -> failedRuntime.compile(ADD));
        assertTrue(target.wasm() != failedRuntime);
        adapter.close();
        assertEquals(1, target.destroyCalls);
    }

    private static void failedInitCanRetryWithFreshOwnerAndClosePermanently() throws Exception {
        OwnedSpider target = new OwnedSpider();
        CatVodSpiderAdapter adapter = new CatVodSpiderAdapter(target, null);
        target.failInit = true;
        WasmRuntime failedRuntime = target.runtime;
        WasmRuntime.Memory failedMemory = target.memory;
        try {
            adapter.init("first-attempt");
            fail("First init unexpectedly succeeded");
        } catch (IllegalStateException expected) {
            Throwable cause = expected;
            while (cause != null && cause != target.original) cause = cause.getCause();
            assertTrue(cause == target.original);
        }
        expectClosed(() -> failedRuntime.compile(ADD));
        expectClosed(() -> failedMemory.read(0, 1));
        target.failInit = false;
        adapter.init("retry");
        WasmRuntime retryRuntime = target.runtime;
        assertTrue(retryRuntime != failedRuntime);
        assertArrayEquals(new byte[]{0}, target.memory.read(0, 1));
        try (WasmRuntime.Module module = retryRuntime.compile(ADD);
             WasmRuntime.Instance instance = retryRuntime.instantiate(module)) {
            assertArrayEquals(new Object[]{42}, instance.call("add", 19, 23));
        }
        adapter.close();
        expectClosed(() -> retryRuntime.compile(ADD));
        expectClosed(target::wasm);
    }

    @FunctionalInterface private interface Checked { void run() throws Exception; }
    private static int assertions;
    private static void assertTrue(boolean condition) {
        assertions++;
        if (!condition) throw new AssertionError("condition was false");
    }
    private static void assertFalse(boolean condition) { assertTrue(!condition); }
    private static void assertEquals(Object expected, Object actual) {
        assertions++;
        if (!java.util.Objects.equals(expected, actual))
            throw new AssertionError("expected " + expected + ", got " + actual);
    }
    private static void assertArrayEquals(Object[] expected, Object[] actual) {
        assertTrue(java.util.Arrays.equals(expected, actual));
    }
    private static void assertArrayEquals(byte[] expected, byte[] actual) {
        assertTrue(java.util.Arrays.equals(expected, actual));
    }
    private static void fail(String reason) { throw new AssertionError(reason); }
    private static void expectClosed(Checked action) throws Exception {
        try { action.run(); fail("Closed resource accepted work"); }
        catch (IllegalStateException expected) { assertTrue(expected.getMessage().contains("closed")); }
    }
    private static void run(String name, Checked action) throws Exception {
        action.run();
        System.out.println("PASS " + name);
    }
    public static void main(String[] args) throws Exception {
        run("executesRealWasmArithmeticAndHostFunctionImport", WasmRuntimeContractTest::executesRealWasmArithmeticAndHostFunctionImport);
        run("exportedLinearMemoryCopiesBytesAndEnforcesGrowAndBounds", WasmRuntimeContractTest::exportedLinearMemoryCopiesBytesAndEnforcesGrowAndBounds);
        run("malformedModulesAndForeignRuntimeHandlesFailExplicitly", WasmRuntimeContractTest::malformedModulesAndForeignRuntimeHandlesFailExplicitly);
        run("moduleMemoryAndHandleBudgetsRejectWorkWithClearErrors", WasmRuntimeContractTest::moduleMemoryAndHandleBudgetsRejectWorkWithClearErrors);
        run("trappingInstructionAndMissingImportCannotSucceed", WasmRuntimeContractTest::trappingInstructionAndMissingImportCannotSucceed);
        run("sharedMemoryIsRejectedDuringCompileWithoutLoadingNativeCode", WasmRuntimeContractTest::sharedMemoryIsRejectedDuringCompileWithoutLoadingNativeCode);
        run("cancellationStopsActiveCallAndDoesNotPoisonLaterCalls", WasmRuntimeContractTest::cancellationStopsActiveCallAndDoesNotPoisonLaterCalls);
        run("closedObjectsRejectWorkAndIndependentSessionHasFreshMemory", WasmRuntimeContractTest::closedObjectsRejectWorkAndIndependentSessionHasFreshMemory);
        run("timeoutStopsInfiniteLoopAndLeavesRuntimeReusable", WasmRuntimeContractTest::timeoutStopsInfiniteLoopAndLeavesRuntimeReusable);
        run("ownerCleanupSurvivesOverriddenAndThrowingDestroy", WasmRuntimeContractTest::ownerCleanupSurvivesOverriddenAndThrowingDestroy);
        run("initFailureClosesOwnerAndPreservesOriginalException", WasmRuntimeContractTest::initFailureClosesOwnerAndPreservesOriginalException);
        run("failedInitCanRetryWithFreshOwnerAndClosePermanently", WasmRuntimeContractTest::failedInitCanRetryWithFreshOwnerAndClosePermanently);
        System.out.println("WasmRuntimeContractTest: " + 12 + " tests, " + assertions + " assertions, 0 failures");
    }
}
