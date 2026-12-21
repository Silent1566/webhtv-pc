package com.fongmi.android.tv.lanmesh;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.io.PrintWriter;
import java.nio.charset.StandardCharsets;
import java.util.Base64;
import java.util.HashMap;
import java.util.Map;

/** Offline pipe adapter. All session and crypto logic remains in the Android classes. */
public final class SessionInterop {
    private static final String IP = "192.168.50.2";
    private static byte[] decode(String text) {
        return text.equals("-") ? new byte[0] : Base64.getDecoder().decode(text);
    }
    private static String encode(byte[] value) {
        return value.length == 0 ? "-" : Base64.getEncoder().encodeToString(value);
    }
    private static String text(String value) {
        return encode(value.getBytes(StandardCharsets.UTF_8));
    }
    private static String string(String value) {
        return new String(decode(value), StandardCharsets.UTF_8);
    }
    public static void main(String[] args) throws Exception {
        byte[] secret = new byte[32];
        for (int i = 0; i < secret.length; i++) secret[i] = (byte) (i + 1);
        LanMeshSessions.Server server = new LanMeshSessions.Server(
                "java-actor-电视", "安卓 Java 📺", secret, System::currentTimeMillis);
        LanMeshSessions.ClientHandshake handshake = LanMeshSessions.client(
                "java-client-桌面", "Java 客户端 🖥", secret, System::currentTimeMillis);
        LanMeshSessions.ClientSession client = null;
        Map<Integer, LanMeshSessions.Frame> frames = new HashMap<>();
        int nextFrame = 1;
        PrintWriter out = new PrintWriter(System.out, true, StandardCharsets.UTF_8);
        try (BufferedReader in = new BufferedReader(new InputStreamReader(System.in, StandardCharsets.UTF_8))) {
            for (String line; (line = in.readLine()) != null;) {
                String[] p = line.split(" ", -1);
                try {
                    switch (p[0]) {
                        case "server-hello" -> out.println("B " + encode(server.hello(IP, decode(p[1]))));
                        case "server-open" -> {
                            LanMeshSessions.Packet packet = new LanMeshSessions.Packet(p[1], Long.parseLong(p[2]), decode(p[4]));
                            LanMeshSessions.Frame frame = server.open(IP, packet, string(p[3]));
                            int id = nextFrame++;
                            frames.put(id, frame);
                            out.println("F " + id + " " + text(frame.peerId()) + " " + encode(frame.plaintext()));
                        }
                        case "server-respond" -> out.println("B " + encode(server.respond(frames.remove(Integer.parseInt(p[1])), decode(p[2]))));
                        case "client-hello" -> out.println("B " + encode(handshake.request()));
                        case "client-accept" -> {
                            client = handshake.accept(decode(p[1]));
                            out.println("A " + text(client.peerId()) + " " + text(client.peerName()));
                        }
                        case "client-packet" -> {
                            LanMeshSessions.Packet packet = client.packet(string(p[1]), decode(p[2]));
                            out.println("P " + packet.sessionId() + " " + packet.sequence() + " " + encode(packet.payload()));
                        }
                        case "client-response" -> {
                            LanMeshSessions.Packet packet = new LanMeshSessions.Packet(p[1], Long.parseLong(p[2]), decode(p[3]));
                            out.println("B " + encode(client.response(packet, string(p[4]), decode(p[5]))));
                        }
                        case "quit" -> { out.println("OK"); return; }
                        default -> out.println("ERROR");
                    }
                } catch (Exception failure) {
                    // Never print wire data, private fields, or key material.
                    out.println("ERROR");
                }
            }
        } finally {
            if (client != null) client.close();
            handshake.close();
            server.close();
            java.util.Arrays.fill(secret, (byte) 0);
        }
    }
}
