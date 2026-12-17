package android.net.wifi;

/** 无 Android WLAN 接口或设备标识。 */
public class WifiInfo {
    public int getIpAddress() { return 0; }
    public String getMacAddress() { return null; }
    public String getSSID() { return null; }
    public String getBSSID() { return null; }
    public int getRssi() { return 0; }
    public int getLinkSpeed() { return 0; }
    public int getNetworkId() { return -1; }
    public int getFrequency() { return 0; }
    public boolean getHiddenSSID() { return false; }
    public String getSupplicantState() { return null; }
}
