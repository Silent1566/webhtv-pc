package android.content;

/**
 * Android 类型面垫片（自动生成，勿手改）：类型层次 + 构造器 + 抽象方法的如实失败实现。
 * 桌面端没有 Android UI/系统服务，真实调用一律抛 UnsupportedOperationException。
 */
public class ComponentName implements android.os.Parcelable {
    public ComponentName(java.lang.String p0, java.lang.String p1) {}
    public ComponentName(android.os.Parcel p0) {}
    public ComponentName(android.content.Context p0, java.lang.String p1) {}
    public ComponentName(android.content.Context p0, java.lang.Class p1) {}
    public int compareTo(java.lang.Object p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：ComponentName#compareTo"); }
    public int describeContents() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：ComponentName#describeContents"); }
    public void writeToParcel(android.os.Parcel p0, int p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：ComponentName#writeToParcel"); }
}
