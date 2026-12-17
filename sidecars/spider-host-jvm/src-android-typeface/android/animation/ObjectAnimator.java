package android.animation;

/**
 * Android 类型面垫片（自动生成，勿手改）：类型层次 + 构造器 + 抽象方法的如实失败实现。
 * 桌面端没有 Android UI/系统服务，真实调用一律抛 UnsupportedOperationException。
 */
public class ObjectAnimator extends android.animation.ValueAnimator {
    public ObjectAnimator() { super(); }
    public long getDuration() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：ObjectAnimator#getDuration"); }
    public boolean isRunning() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：ObjectAnimator#isRunning"); }
    public long getStartDelay() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：ObjectAnimator#getStartDelay"); }
    public android.animation.Animator setDuration(long p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：ObjectAnimator#setDuration"); }
    public void setInterpolator(android.animation.TimeInterpolator p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：ObjectAnimator#setInterpolator"); }
    public void setStartDelay(long p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：ObjectAnimator#setStartDelay"); }
}
