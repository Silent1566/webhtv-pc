package android.app;

import android.content.Context;
import android.content.ContextWrapper;
import android.view.Window;

/**
 * android.app.Activity 的**类型垫片**：只保证类型可解析与类型层次正确，不提供任何 UI/生命周期语义。
 *
 * <p>为什么必须存在：加固壳载荷的 {@code com.github.catvod.spider.InitOrigin} 有字段
 * {@code public android.app.Activity d}。JVM 在**解析该类的字段**时要把所有字段类型都
 * resolve 一次，缺 Activity 就是 {@code NoClassDefFoundError: android/app/Activity}——
 * 于是连 {@code InitOrigin.context()} 的上下文注入都做不了（实测：
 * {@code getDeclaredField("c")} 直接抛这个错）。这不是「要跑 UI」，而是**类型系统**要求。
 *
 * <p>继承关系**必须与 AOSP 一致**：{@code Activity extends ContextWrapper extends Context}。
 * 早期垫片让 Activity 直接 extends Context，站源把 Activity 当 ContextWrapper 传参时
 * 校验器直接判 {@code VerifyError}（实测 {@code merge.u.s#run}）。
 *
 * <p>边界（逐条生效）：
 * - 不模拟 Activity 生命周期：{@code onCreate/onResume/...} 一律没有，回调不会发生；
 * - 不提供 Window/View 体系：{@link #getWindow()} 返回 null；
 * - 存储类访问器在没有 base Context 时如实抛 {@link UnsupportedOperationException}；
 * - 站源若真的依赖 Activity 交互，桌面端应当**如实失败**，而不是被这个类蒙混过关。
 */
public class Activity extends ContextWrapper {

    /** 桌面端没有 ActivityThread；这里只保留一个可返回的 Application（可能为 null）。 */
    private Application application;

    public Activity() {
        super(null);
    }

    /** 类型垫片专用：绑定一个 Application（通常就是宿主注入的那个），同时把它当作 base Context。 */
    public void attachApplication(Application application) {
        this.application = application;
        attachBaseContext(application);
    }

    public Application getApplication() {
        return application;
    }

    /** AOSP 里它来自 ContextWrapper；桌面端没有 base 时退回 this（类型上仍是 Context）。 */
    @Override
    public Context getApplicationContext() {
        return application != null ? application.getApplicationContext() : this;
    }

    /** 真机上切到主线程；桌面端已经在宿主线程上，直接同步执行并说明。 */
    public void runOnUiThread(Runnable action) {
        if (action != null) action.run();
    }

    /** 桌面端没有可关闭的窗口：返回 false（“未在关闭中”是诚实的默认）。 */
    public boolean isFinishing() {
        return false;
    }

    /** 没有窗口/任务栈可结束：no-op 并说明，避免伪装成“已关闭”。 */
    public void finish() {
        System.err.println("[webhtv-shim] android.app.Activity#finish: no-op —— 桌面 sidecar 没有 Activity/任务栈");
    }

    /** 没有 Window 体系（见类注释的边界）；签名照 AOSP 返回 {@link Window}，便于站源字节码正常链接。 */
    public Window getWindow() {
        return null;
    }
}
