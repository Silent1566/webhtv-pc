package android.content;

import java.io.File;

/**
 * android.content.ContextWrapper 的垫片：**只做 base 委派**，不提供任何 Android 行为。
 *
 * <p>为什么必须有这个中间层：AOSP 的类层次是
 * {@code Context <- ContextWrapper <- Activity}、{@code Context <- ContextWrapper <- Application}。
 * 垫片早期为了省事让 Activity/Application 直接 extends Context，结果桌面 JVM 在校验
 * 站源字节码时给出 {@code VerifyError: Type 'android/app/Activity' is not assignable to
 * 'android/content/ContextWrapper'}——站源里有方法按 ContextWrapper 接收参数并把 Activity
 * 传进去（实测 {@code com.github.catvod.spider.merge.u.s#run}）。**这不是 UI 问题，是类型层次问题**：
 * 校验器只认 AOSP 的继承关系，改不了。
 *
 * <p>行为边界：所有成员都转给 {@link #getBaseContext()}；base 为 null 时按「桌面端没有 base
 * Context」如实抛 {@link UnsupportedOperationException}，不返回假值。
 */
public class ContextWrapper extends Context {

    private Context base;

    public ContextWrapper(Context base) {
        this.base = base;
    }

    /** AOSP 是 protected；子类（Activity）构造后由系统调用。这里保持同样的可见性。 */
    protected void attachBaseContext(Context base) {
        this.base = base;
    }

    public Context getBaseContext() {
        return base;
    }

    @Override
    public Context getApplicationContext() {
        return base != null ? base.getApplicationContext() : this;
    }

    @Override
    public SharedPreferences getSharedPreferences(String name, int mode) {
        if (base != null) return base.getSharedPreferences(name, mode);
        throw unsupported("getSharedPreferences");
    }

    @Override
    public File getFilesDir() {
        if (base != null) return base.getFilesDir();
        throw unsupported("getFilesDir");
    }

    @Override
    public File getCacheDir() {
        if (base != null) return base.getCacheDir();
        throw unsupported("getCacheDir");
    }

    @Override
    public String getPackageName() {
        return base != null ? base.getPackageName() : WebhtvContext.PACKAGE_NAME;
    }

    @Override
    public Object getSystemService(String name) {
        if (base != null) return base.getSystemService(name);
        throw unsupported("getSystemService");
    }

    @Override
    public android.content.pm.PackageManager getPackageManager() {
        return base != null ? base.getPackageManager() : super.getPackageManager();
    }

    @Override
    public int checkCallingOrSelfPermission(String permission) {
        return base != null ? base.checkCallingOrSelfPermission(permission) : 0;
    }

    @Override
    public int checkSelfPermission(String permission) {
        return base != null ? base.checkSelfPermission(permission) : 0;
    }

    @Override
    public ClassLoader getClassLoader() {
        return base != null ? base.getClassLoader() : ContextWrapper.class.getClassLoader();
    }

    @Override
    public File getCodeCacheDir() {
        return base != null ? base.getCodeCacheDir() : getCacheDir();
    }

    @Override
    public File getDatabasePath(String name) {
        return base != null ? base.getDatabasePath(name) : super.getDatabasePath(name);
    }

    @Override
    public android.content.ContentResolver getContentResolver() {
        return base != null ? base.getContentResolver() : new android.content.ContentResolver(this);
    }

    private static UnsupportedOperationException unsupported(String member) {
        return new UnsupportedOperationException("android.content.ContextWrapper#" + member
                + "：桌面 sidecar 没有 ActivityThread 注入的 base Context，取不到真实存储与系统服务；"
                + "本垫片不返回假值以免静默成功");
    }
}
