package android.graphics.drawable;

/**
 * Android 类型面垫片（自动生成，勿手改）：类型层次 + 构造器 + 抽象方法的如实失败实现。
 * 桌面端没有 Android UI/系统服务，真实调用一律抛 UnsupportedOperationException。
 */
public class DrawableContainer extends android.graphics.drawable.Drawable implements android.graphics.drawable.Drawable$Callback {
    public DrawableContainer() { super(); }
    public int getOpacity() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：DrawableContainer#getOpacity"); }
    public void setColorFilter(android.graphics.ColorFilter p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：DrawableContainer#setColorFilter"); }
    public void draw(android.graphics.Canvas p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：DrawableContainer#draw"); }
    public void setAlpha(int p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：DrawableContainer#setAlpha"); }
    public void invalidateDrawable(android.graphics.drawable.Drawable p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：DrawableContainer#invalidateDrawable"); }
    public void scheduleDrawable(android.graphics.drawable.Drawable p0, java.lang.Runnable p1, long p2) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：DrawableContainer#scheduleDrawable"); }
    public void unscheduleDrawable(android.graphics.drawable.Drawable p0, java.lang.Runnable p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：DrawableContainer#unscheduleDrawable"); }
}
