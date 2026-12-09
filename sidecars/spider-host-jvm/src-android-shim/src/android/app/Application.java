package android.app;

import android.content.Context;
import android.content.ContextWrapper;
import android.content.WebhtvContext;

/**
 * android.app.Application 的垫片：保证类型可解析与类型层次正确，行为一律如实 no-op/抛出。
 *
 * <p>为什么需要它：站源 {@code com.github.catvod.spider.InitOrigin} 有字段
 * {@code android.app.Application}、静态方法 {@code context()}，并在 {@code init(Context)}
 * 里把收到的 Context {@code checkcast} 成 Application 后调用
 * {@code registerActivityLifecycleCallbacks}。桌面 sidecar 里没有系统创建的 Application
 * 实例，但**这些名字必须解析得到**，否则实现 {@code Application$ActivityLifecycleCallbacks}
 * 的站源类（InitOrigin$1 等）连加载都过不去（NoClassDefFoundError）。
 *
 * <p>代价必须说清：**能加载 ≠ 行为完整**。真机上 Application 由 ActivityThread 构造、携带
 * 全进程的状态；这里没有任何实例被创建，注册回调是 no-op，生命周期回调**永远不会发生**。
 * 站源若把「Activity 出现后再继续」当成功前提，桌面端不会得到任何回调——调用方应如实上报
 * 「桌面端无 Activity 生命周期」，不要把它当成成功。
 *
 * <p>继承关系：AOSP 是 {@code Application extends ContextWrapper extends Context}，本垫片
 * 与之一致（早期版本直接 extends Context，站源把 Application 当 ContextWrapper 传参时
 * 校验器会判 VerifyError）。
 *
 * <p>刻意不提供：Activity/Window/View 相关能力、{@code onCreate/onTerminate}、
 * {@code onConfigurationChanged}、{@code registerOnProvideAssistDataListener} 等其余 AOSP 成员
 * （站源零引用，且桌面端给不出诚实语义）。
 */
public class Application extends ContextWrapper {

    /** 桌面载体的固定包名：与 {@link WebhtvContext#PACKAGE_NAME} 同源，避免多处取值漂移。 */
    public static final String PACKAGE_NAME = WebhtvContext.PACKAGE_NAME;

    private static final String TAG = "[webhtv-shim] android.app.Application";

    public Application() {
        // AOSP 有公开无参构造器；真机上 Application 由 ActivityThread 创建，桌面端不会被实例化。
        super(null);
    }

    /**
     * 桌面载体专用：包一个真实可用的 base Context（宿主注入的 {@code WebhtvContext}）。
     *
     * <p>为什么需要：壳载荷里的 {@code InitOrigin.context()} 返回的 Application 会被站源直接拿去
     * {@code getSharedPreferences(...)}（实测 wex 系在 {@code playerContent} 里就这么做）。
     * 没有 base 时那个调用只能抛 {@link UnsupportedOperationException}，等于“站点能出首页、播不了”；
     * 包上 base 之后这些存储访问走宿主的站点目录，行为是真实的，而不是假成功。
     */
    public Application(Context base) {
        super(base);
    }

    /**
     * AOSP 返回 {@code Context}（Application 自身）。这里返回 this：类型上与真机一致，
     * 且桌面端它就是站点目录的根 Context。
     */
    @Override
    public Context getApplicationContext() {
        return this;
    }

    @Override
    public String getPackageName() {
        return PACKAGE_NAME;
    }

    /**
     * 真机上把这套回调挂到进程的 Activity 生命周期上；桌面端没有 Activity，注册只能是 no-op，
     * 因此这里**打一条 stderr**：静默 no-op 会让上层以为回调已经生效。
     */
    public void registerActivityLifecycleCallbacks(Application$ActivityLifecycleCallbacks callback) {
        System.err.println(TAG + "#registerActivityLifecycleCallbacks: no-op —— 桌面 sidecar 无 Activity 生命周期，"
                + "该回调不会被调用（callback=" + (callback == null ? "null" : callback.getClass().getName()) + "）");
    }

    /** 对称的 no-op：注册本来就没生效，注销无需额外告警。 */
    public void unregisterActivityLifecycleCallbacks(Application$ActivityLifecycleCallbacks callback) {
        // 无状态：见 registerActivityLifecycleCallbacks 的说明。
    }
}
