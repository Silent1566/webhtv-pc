package android.view.accessibility;

/**
 * Android 类型面垫片（自动生成，勿手改）：类型层次 + 构造器 + 抽象方法的如实失败实现。
 * 桌面端没有 Android UI/系统服务，真实调用一律抛 UnsupportedOperationException。
 */
public class AccessibilityEvent extends android.view.accessibility.AccessibilityRecord implements android.os.Parcelable {
    public AccessibilityEvent(int p0) { super(); }
    public AccessibilityEvent(android.view.accessibility.AccessibilityEvent p0) { super(); }
    public AccessibilityEvent() { super(); }
    public int describeContents() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AccessibilityEvent#describeContents"); }
    public void writeToParcel(android.os.Parcel p0, int p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AccessibilityEvent#writeToParcel"); }
}
