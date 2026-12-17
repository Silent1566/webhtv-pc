package com.github.catvod.net;

/**
 * com.github.catvod.net.NetSocket 的桌面垫片（JS 桥 socket 能力）。
 *
 * <p>桌面端不伪装已连通：send 返回 false，以免 JS 站源误以为数据已发送。</p>
 */
public class NetSocket {
    public static class Event {
        public String type;
        public String data;
        public boolean binary;
        public String error;
    }

    public interface Listener {
        void accept(NetSocket socket, Event event);
    }

    public boolean send(byte[] data) {
        return false;
    }
}
