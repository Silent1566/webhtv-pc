package android.view;

/**
 * Android 类型面垫片（自动生成，勿手改）：类型层次 + 构造器 + 抽象方法的如实失败实现。
 * 桌面端没有 Android UI/系统服务，真实调用一律抛 UnsupportedOperationException。
 */
public class MotionEvent extends android.view.InputEvent implements android.os.Parcelable {
    protected MotionEvent() {}
    public int getSource() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：MotionEvent#getSource"); }
    public int getDeviceId() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：MotionEvent#getDeviceId"); }
    public long getEventTime() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：MotionEvent#getEventTime"); }
    public int describeContents() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：MotionEvent#describeContents"); }
    public void writeToParcel(android.os.Parcel p0, int p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：MotionEvent#writeToParcel"); }
}
