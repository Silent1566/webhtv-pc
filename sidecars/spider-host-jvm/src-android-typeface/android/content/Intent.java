package android.content;

/**
 * Android 类型面垫片（自动生成，勿手改）：类型层次 + 构造器 + 抽象方法的如实失败实现。
 * 桌面端没有 Android UI/系统服务，真实调用一律抛 UnsupportedOperationException。
 */
public class Intent implements android.os.Parcelable {
    public Intent(java.lang.String p0, android.net.Uri p1, android.content.Context p2, java.lang.Class p3) {}
    public Intent(java.lang.String p0, android.net.Uri p1) {}
    public Intent(java.lang.String p0) {}
    public Intent() {}
    public Intent(android.content.Context p0, java.lang.Class p1) {}
    public Intent(android.content.Intent p0) {}
    public int describeContents() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：Intent#describeContents"); }
    public void writeToParcel(android.os.Parcel p0, int p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：Intent#writeToParcel"); }
}
