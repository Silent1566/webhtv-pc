package com.fongmi.android.tv.lanmesh;

import com.fongmi.android.tv.webdav.WebDavJsonMaster;
import com.fongmi.android.tv.webdav.WebDavModule;
import com.fongmi.android.tv.webdav.WebDavProtocolState;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.*;

/** Synthetic fixtures only; all encoding, decoding and digests use original Android classes. */
public final class AndroidMeshCodecBridge {
    private static final String ACTOR = id(1), OTHER = id(2), OBJECT = id(999);
    private static String id(long n) { return String.format(Locale.ROOT, "00000000-0000-0000-0000-%012d", n); }
    private static String repeated(char c) { return String.join("", Collections.nCopies(64, String.valueOf(c))); }
    private static byte[] body(String value) { return value.getBytes(StandardCharsets.UTF_8); }
    private static WebDavProtocolState.Entry entry(WebDavModule module, long n, String text, boolean inline) throws Exception {
        SortedMap<String, Long> clock = new TreeMap<>();
        clock.put(OTHER, 4L); clock.put(ACTOR, 2L);
        byte[] data = text == null ? null : body(text);
        WebDavProtocolState.Version version = new WebDavProtocolState.Version(id(n), clock,
                data == null ? null : OBJECT, data == null ? null : MessageDigest.getInstance("SHA-256").digest(data),
                data == null ? 0 : data.length, 1700000000000L + n, false, inline ? data : null);
        return new WebDavProtocolState.Entry(module, Collections.singletonList(version));
    }
    private static LanMeshProtocol.Index rich() throws Exception {
        Map<String, WebDavProtocolState.Entry> entries = new LinkedHashMap<>();
        entries.put("pref/" + repeated('c'), entry(WebDavModule.HISTORY, 103, "{\"kind\":\"pref\",\"value\":\"opaque\"}", true));
        entries.put("opaque/keep/🎬", entry(WebDavModule.KEEP, 104, null, false));
        entries.put("db/keep/" + repeated('b'), entry(WebDavModule.KEEP, 102, "{\"kind\":\"Keep\",\"row\":{\"key\":\"site@@vod\",\"type\":0}}", false));
        entries.put("db/history/" + repeated('a'), entry(WebDavModule.HISTORY, 101, "{\"kind\":\"History\",\"row\":{\"key\":\"站点@@影片🎬\"}}", true));
        Map<String, WebDavJsonMaster.HistoryDeletion> deletes = new LinkedHashMap<>();
        for (int n = 3; n >= 1; n--) {
            String event = id(200 + n), scope = n == 1 ? "all" : n == 2 ? "site" : "item";
            deletes.put(event, new WebDavJsonMaster.HistoryDeletion(event, OTHER, n - 2, scope,
                    "历史\0🎬", "站点", "影片", 1700000000100L + n));
        }
        return new LanMeshProtocol.Index(ACTOR, 9223372036854775807L, EnumSet.of(WebDavModule.HISTORY, WebDavModule.KEEP), entries, deletes);
    }
    private static LanMeshProtocol.Index surrogate() throws Exception {
        Map<String, WebDavProtocolState.Entry> entries = new TreeMap<>();
        entries.put("opaque/\ud800", entry(WebDavModule.HISTORY, 301, "surrogate", true));
        return new LanMeshProtocol.Index(ACTOR, 0, EnumSet.of(WebDavModule.HISTORY), entries, Collections.emptyMap());
    }
    private static void emit(String name, LanMeshProtocol.Index index) throws Exception {
        System.out.println(name + "\t" + Base64.getEncoder().encodeToString(LanMeshProtocol.encode(index)) + "\t" + LanMeshProtocol.digest(index));
    }
    public static void main(String[] args) throws Exception {
        if (args.length == 1 && args[0].equals("fixtures")) {
            emit("empty", new LanMeshProtocol.Index(ACTOR, 0, EnumSet.noneOf(WebDavModule.class), Collections.emptyMap(), Collections.emptyMap()));
            emit("rich", rich());
            emit("surrogate", surrogate());
            System.out.println("modules\t" + Base64.getEncoder().encodeToString(LanMeshWire.modules(EnumSet.allOf(WebDavModule.class))));
            return;
        }
        if (args.length == 1 && args[0].equals("verify")) {
            Scanner input = new Scanner(System.in, StandardCharsets.US_ASCII);
            while (input.hasNextLine()) {
                LanMeshProtocol.Index index = LanMeshProtocol.decode(Base64.getDecoder().decode(input.nextLine()));
                emit("verified", index);
            }
            return;
        }
        if (args.length == 1 && args[0].equals("verify-modules")) {
            Scanner input = new Scanner(System.in, StandardCharsets.US_ASCII);
            while (input.hasNextLine()) {
                byte[] encoded = Base64.getDecoder().decode(input.nextLine());
                System.out.println(Base64.getEncoder().encodeToString(LanMeshWire.modules(LanMeshWire.modules(encoded))));
            }
            return;
        }
        throw new IllegalArgumentException("Expected fixtures, verify, or verify-modules");
    }
}
