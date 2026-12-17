package webhtv.spider;

import android.content.ContentValues;
import android.content.Context;
import android.content.WebhtvContext;
import android.database.Cursor;
import android.database.sqlite.SQLiteDatabase;
import android.net.ConnectivityManager;
import com.github.catvod.crawler.SpiderDebug;
import com.github.catvod.net.Net;
import com.github.catvod.spider.MyCrypto;
import com.sun.net.httpserver.HttpServer;
import java.io.ByteArrayOutputStream;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.zip.GZIPOutputStream;
import org.json.JSONObject;

/** Offline fixtures only. No site packages, native plugins or device required. */
public final class DesktopCompatContractTest {
    static void check(boolean ok, String message) {
        if (!ok) throw new AssertionError(message);
    }

    public static final class InitFixture {
        public void init(Context context, String mode) throws Exception {
            String detail = "/private/user/cache: wrong ELF class: ELFCLASS32";
            if (mode.equals("direct")) throw new UnsatisfiedLinkError(detail);
            if (!mode.equals("other")) SpiderDebug.log("加载so报错：java.lang.UnsatisfiedLinkError: " + detail);
            if (!mode.equals("optional")) throw new Exception("fixture init");
        }
    }

    private static void nativeFailure() {
        for (String mode : new String[]{"direct", "reported"}) {
            try {
                new CatVodSpiderAdapter(new InitFixture(), null).init(mode);
                throw new AssertionError("failed init returned successfully");
            } catch (UnsupportedOperationException expected) {
                String message = expected.getMessage();
                check(message.contains("ELFCLASS32") && message.contains("安卓") && !message.contains("/private"),
                        "expected actionable, path-free ABI failure");
            }
        }
        new CatVodSpiderAdapter(new InitFixture(), null).init("optional");
        try {
            new CatVodSpiderAdapter(new InitFixture(), null).init("other");
            throw new AssertionError("unrelated failure hidden");
        } catch (IllegalStateException expected) {
            check(expected.getMessage().contains("fixture init"), "previous ABI error leaked");
        }
    }

    private static void networkInfo() {
        Context ctx = new WebhtvContext(null);
        ConnectivityManager service = (ConnectivityManager)ctx.getSystemService("connectivity");
        check(service != null, "missing connectivity service");
        check(service.getActiveNetworkInfo() == null && service.getAllNetworkInfo().length == 0, "invented Android network");
        check(ctx.getSystemService("clipboard") == null && ctx.getSystemService("wifi") == null, "unexpected service");
    }

    private static void unsupported(String name, Runnable action) {
        try {
            action.run();
            throw new AssertionError("unsupported operation returned a value: " + name);
        } catch (UnsupportedOperationException expected) {
            check(expected.getMessage().contains(name) && !expected.getMessage().contains("sensitive"), name);
        }
    }

    private static void nativeCalls() {
        byte[] sample = {1, 2, 3};
        byte[] key = new byte[16];
        check(Arrays.equals(sample, MyCrypto.aesCbcDecrypt(MyCrypto.aesCbcEncrypt(sample, key, key), key, key)), "AES roundtrip");
        unsupported("v7d", () -> MyCrypto.v7d(sample, sample, "sensitive", null, null));
        unsupported("v7e", () -> MyCrypto.v7e(sample, sample, sample, "sensitive"));
        unsupported("awSign", () -> MyCrypto.awSign(sample, "sensitive"));
        unsupported("get", () -> MyCrypto.get(sample));
    }

    private static void storage() throws Exception {
        check(new JSONObject("{\"field\":123}").getString("field").equals("123"), "JSON coercion");
        SQLiteDatabase db = SQLiteDatabase.openDatabase(":memory:", null, 0);
        try (db) {
            db.execSQL("CREATE TABLE records (id INTEGER PRIMARY KEY, name TEXT)");
            ContentValues values = new ContentValues();
            values.put("name", "first");
            db.beginTransaction();
            long id = db.insertOrThrow("records", null, values);
            db.setTransactionSuccessful();
            db.endTransaction();
            String[] args = {Long.toString(id)};
            db.beginTransaction();
            values.put("name", "second");
            check(db.update("records", values, "id=?", args) == 1, "update");
            db.endTransaction();
            try (Cursor c = db.rawQuery("SELECT name FROM records WHERE id=?", args)) {
                check(c.moveToFirst() && c.getString(0).equals("first"), "rollback");
            }
            check(db.delete("records", "id=?", args) == 1, "delete");
        }
        check(!db.isOpen(), "close");
    }

    private static void gzip() throws Exception {
        String text = "{\"name\":\"测试\"}";
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        try (GZIPOutputStream gzip = new GZIPOutputStream(out)) { gzip.write(text.getBytes(StandardCharsets.UTF_8)); }
        HttpServer server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        server.createContext("/", exchange -> {
            if (exchange.getRequestURI().getPath().equals("/gzip")) {
                exchange.getResponseHeaders().set("Content-Encoding", "gzip");
            }
            exchange.sendResponseHeaders(200, out.size());
            try (exchange) { exchange.getResponseBody().write(out.toByteArray()); }
        });
        server.start();
        try {
            String url = "http://127.0.0.1:" + server.getAddress().getPort();
            for (String path : new String[]{"/gzip", "/unlabelled"}) {
                check(new Net().get(url + path).equals(text), "compressed text response " + path);
            }
        } finally { server.stop(0); }
    }

    public static void main(String[] args) throws Exception {
        int failures = 0;
        for (String name : new String[]{"storage", "networkInfo", "gzip", "nativeFailure", "nativeCalls"}) {
            try { DesktopCompatContractTest.class.getDeclaredMethod(name).invoke(null); }
            catch (java.lang.reflect.InvocationTargetException e) {
                System.err.println("FAIL " + name + ": " + e.getCause());
                failures++;
            }
        }
        check(failures == 0, "failures=" + failures);
        System.out.println("PASS DesktopCompatContractTest");
    }
}
