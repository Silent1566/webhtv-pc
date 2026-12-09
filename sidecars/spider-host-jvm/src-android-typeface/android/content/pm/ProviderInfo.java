package android.content.pm;

/**
 * Android 类型面垫片（自动生成，勿手改）：类型层次 + 构造器 + 抽象方法的如实失败实现。
 * 桌面端没有 Android UI/系统服务，真实调用一律抛 UnsupportedOperationException。
 */
public class ProviderInfo extends android.content.pm.ComponentInfo implements android.os.Parcelable {
    public ProviderInfo() { super(); }
    public ProviderInfo(android.content.pm.ProviderInfo p0) { super(); }
    public int describeContents() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：ProviderInfo#describeContents"); }
    public void writeToParcel(android.os.Parcel p0, int p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：ProviderInfo#writeToParcel"); }
}
