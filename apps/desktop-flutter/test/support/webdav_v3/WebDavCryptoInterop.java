package com.fongmi.android.tv.webdav;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.io.PrintWriter;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.Base64;

/** Offline test pipe around the unchanged Android WebDavCrypto class. */
public final class WebDavCryptoInterop {
  private static byte[] decode(String value) { return value.equals("-") ? new byte[0] : Base64.getDecoder().decode(value); }
  private static String encode(byte[] value) { return value.length == 0 ? "-" : Base64.getEncoder().encodeToString(value); }
  public static void main(String[] args) throws Exception {
    char[] passphrase = new String(Base64.getDecoder().decode(args[0]), StandardCharsets.UTF_8).toCharArray();
    byte[] salt = Base64.getDecoder().decode(args[1]);
    WebDavCrypto crypto = WebDavCrypto.derive(passphrase, salt, () -> {});
    Arrays.fill(passphrase, '\0');
    PrintWriter out = new PrintWriter(System.out, true, StandardCharsets.UTF_8);
    try (BufferedReader in = new BufferedReader(new InputStreamReader(System.in, StandardCharsets.UTF_8))) {
      for (String line; (line = in.readLine()) != null;) {
        String[] parts = line.split(" ", -1);
        try {
          if (parts[0].equals("quit")) { out.println("OK -"); return; }
          String context = new String(decode(parts[1]), StandardCharsets.UTF_8);
          byte[] payload = decode(parts[2]);
          ByteArrayOutputStream output = new ByteArrayOutputStream();
          if (parts[0].equals("seal")) crypto.seal(context, new ByteArrayInputStream(payload), output, 1L << 30, () -> {});
          else if (parts[0].equals("open")) crypto.open(context, new ByteArrayInputStream(payload), output, 1L << 30, () -> {});
          else { out.println("ERROR"); continue; }
          out.println("OK " + encode(output.toByteArray()));
        } catch (Throwable failure) { out.println("ERROR"); }
      }
    } finally { crypto.clear(); Arrays.fill(salt, (byte) 0); }
  }
}
