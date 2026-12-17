package android.net.wifi;

/** WifiManager 桌面垫片：仅提供 getConnectionInfo 等常见只读查询。 */
public class WifiManager {
    public WifiManager() {}

    public WifiInfo getConnectionInfo() {
        return null;
    }

    public boolean isWifiEnabled() { return false; }
    public int getWifiState() { return 4; } // WIFI_STATE_UNKNOWN
    public boolean setWifiEnabled(boolean enabled) { return false; }
}
