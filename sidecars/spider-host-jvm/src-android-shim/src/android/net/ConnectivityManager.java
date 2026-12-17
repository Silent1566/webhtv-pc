package android.net;

/** 桌面可用 JVM 网络，但没有由 Android 管理的活动网络。 */
public class ConnectivityManager {
    public static final int TYPE_WIFI = 1;
    public static final int TYPE_MOBILE = 0;

    public ConnectivityManager() {}

    public NetworkInfo getActiveNetworkInfo() {
        return null;
    }

    public NetworkInfo getNetworkInfo(int type) {
        return null;
    }

    public NetworkInfo[] getAllNetworkInfo() {
        return new NetworkInfo[0];
    }

    public boolean isActiveNetworkMetered() { return false; }
    public boolean isActiveNetworkConnected() { return false; }
}
