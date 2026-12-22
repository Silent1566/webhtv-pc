package com.fongmi.android.tv.webdav;

import com.google.gson.JsonObject;
import java.io.BufferedReader;
import java.io.File;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.PrintWriter;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.MessageDigest;
import java.util.Base64;
import java.util.Collections;
import java.util.SortedMap;
import java.util.TreeMap;

/** Offline pipe using copied, unchanged Android WebDAV v3 sources. */
public final class WebDavMasterInterop {
  private static final String ACTOR = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa";
  private static final String SECOND_ACTOR = "44444444-4444-4444-4444-444444444444";
  private static final String EXTERNAL_VERSION = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb";
  private static final String PACKAGE = "cccccccc-cccc-cccc-cccc-cccccccccccc";
  private static final String OPAQUE_OBJECT = "dddddddd-dddd-dddd-dddd-dddddddddddd";
  private static final String OPAQUE_VERSION = "eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee";
  private static final String TOMBSTONE_VERSION = "ffffffff-ffff-ffff-ffff-ffffffffffff";
  private static final String DELETION = "11111111-1111-1111-1111-111111111111";
  private static final String RETIRED = "22222222-2222-2222-2222-222222222222";
  private static final WebDavCrypto.Check NO_CHECK = () -> {};

  private WebDavMasterInterop() {}

  private static byte[] decode(String value) {
    return value.equals("-") ? new byte[0] : Base64.getDecoder().decode(value);
  }

  private static String encode(byte[] value) {
    return value.length == 0 ? "-" : Base64.getEncoder().encodeToString(value);
  }

  public static void main(String[] args) throws Exception {
    try (BufferedReader in = new BufferedReader(
             new InputStreamReader(System.in, StandardCharsets.UTF_8));
         PrintWriter out = new PrintWriter(System.out, true, StandardCharsets.UTF_8)) {
      for (String line; (line = in.readLine()) != null;) {
        String[] parts = line.split(" ", -1);
        try {
          switch (parts[0]) {
            case "quit":
              out.println("OK -");
              return;
            case "roundtrip": {
              WebDavJsonMaster decoded = WebDavJsonMasterCodec.decode(decode(parts[1]), NO_CHECK);
              out.println("OK " + encode(WebDavJsonMasterCodec.encode(decoded, NO_CHECK)));
              break;
            }
            case "master":
              out.println("OK " + encode(WebDavJsonMasterCodec.encode(fixture(), NO_CHECK)));
              break;
            case "reject": {
              try {
                WebDavJsonMasterCodec.decode(decode(parts[1]), NO_CHECK);
                out.println("OK ACCEPTED");
              } catch (IOException invalid) {
                out.println("OK REJECTED");
              }
              break;
            }
            case "zip-unpack":
              out.println("OK " + encode(unpack(parts[1], decode(parts[2]))));
              break;
            case "zip-pack":
              out.println("OK " + encode(pack(parts[1], decode(parts[2]))));
              break;
            default:
              out.println("ERROR");
          }
        } catch (Throwable failure) {
          out.println("ERROR " + encode(String.valueOf(failure.getMessage()).getBytes(StandardCharsets.UTF_8)));
        }
      }
    }
  }

  private static WebDavJsonMaster fixture() throws IOException {
    WebDavProtocolState state = new WebDavProtocolState();
    state.generation = 37;
    state.entries.put("db/history/item", new WebDavProtocolState.Entry(
        WebDavModule.HISTORY, Collections.singletonList(new WebDavProtocolState.Version(
            EXTERNAL_VERSION, clock(4, 2), PACKAGE, sha(externalBytes()), externalBytes().length,
            1700000000001L, false))));
    state.entries.put("pref/random/future", new WebDavProtocolState.Entry(
        WebDavModule.REMOTE_RELAY, Collections.singletonList(new WebDavProtocolState.Version(
            OPAQUE_VERSION, clock(3, 1), OPAQUE_OBJECT, sha(opaqueBytes()), opaqueBytes().length,
            1700000000002L, false, opaqueBytes()))));
    state.entries.put("db/keep/deleted", new WebDavProtocolState.Entry(
        WebDavModule.KEEP, Collections.singletonList(new WebDavProtocolState.Version(
            TOMBSTONE_VERSION, clock(5, 0), null, null, 0, 1700000000003L, false))));

    SortedMap<String, WebDavJsonMaster.PackageInfo> packages = new TreeMap<>();
    packages.put(PACKAGE, new WebDavJsonMaster.PackageInfo(
        PACKAGE, WebDavModule.HISTORY, packageHash(), 765432L, Collections.singleton(EXTERNAL_VERSION)));
    SortedMap<String, Long> retired = new TreeMap<>();
    retired.put(RETIRED, 1700000000004L);
    SortedMap<String, WebDavJsonMaster.HistoryDeletion> deletes = new TreeMap<>();
    deletes.put(DELETION, new WebDavJsonMaster.HistoryDeletion(
        DELETION, PACKAGE, 3, "site", "vod@@@episode-9", "vod", "episode-9", 1700000000005L));
    return new WebDavJsonMaster(state, packages, retired, deletes);
  }

  private static SortedMap<String, Long> clock(long first, long second) {
    SortedMap<String, Long> result = new TreeMap<>();
    result.put(ACTOR, first);
    if (second > 0) result.put(SECOND_ACTOR, second);
    return result;
  }

  private static byte[] externalBytes() { return patterned(257, 29, 5); }
  private static byte[] opaqueBytes() { return patterned(513, 73, 19); }
  private static byte[] packageHash() { return patterned(32, 13, 7); }
  private static byte[] patterned(int length, int multiplier, int offset) {
    byte[] result = new byte[length];
    for (int i = 0; i < result.length; i++) result[i] = (byte) ((i * multiplier + offset) & 0xff);
    return result;
  }

  private static byte[] sha(byte[] bytes) throws IOException {
    try { return MessageDigest.getInstance("SHA-256").digest(bytes); }
    catch (Exception failure) { throw new IOException(failure); }
  }

  private static byte[] unpack(String memberId, byte[] zipBytes) throws IOException {
    File work = Files.createTempDirectory(new File(".").toPath(), "master-zip-").toFile();
    try {
      File zip = new File(work, "input.zip");
      Files.write(zip.toPath(), zipBytes);
      File output = new File(work, "unpacked");
      if (!output.mkdir()) throw new IOException("Could not create ZIP output directory");
      SortedMap<String, File> files = WebDavBundleCodec.unpack(
          zip, Collections.singleton(memberId), output, 8L * 1024 * 1024,
          8L * 1024 * 1024, NO_CHECK);
      return Files.readAllBytes(files.get(memberId).toPath());
    } finally {
      deleteTree(work);
    }
  }

  private static byte[] pack(String memberId, byte[] content) throws IOException {
    File work = Files.createTempDirectory(new File(".").toPath(), "master-zip-").toFile();
    try {
      File input = new File(work, memberId + ".bin");
      File zip = new File(work, "output.zip");
      Files.write(input.toPath(), content);
      SortedMap<String, File> members = new TreeMap<>();
      members.put(memberId, input);
      WebDavBundleCodec.pack(members, zip, NO_CHECK);
      return Files.readAllBytes(zip.toPath());
    } finally {
      deleteTree(work);
    }
  }

  private static void deleteTree(File file) {
    File[] children = file.listFiles();
    if (children != null) for (File child : children) deleteTree(child);
    file.delete();
  }
}

/** Minimal compile-time seam for an unrelated WebDAV data identity helper. */
final class WebDavDataCodec {
  static String identity(String kind, JsonObject row, JsonObject source) {
    throw new UnsupportedOperationException("Data record identities are outside the master fixture");
  }
}

/** Preserve Android's package limit without compiling its HTTP client. */
final class WebDavTransport {
  static final int MAX_MANIFEST = 16 * 1024 * 1024;
  static final long MAX_PACKAGE_BYTES = WebDavCrypto.maxSealed(WebDavBundleCodec.MAX_PACKAGE_BYTES);
}
