package android.content;

import java.io.File;

/**
 * android.content.Context 的垫片（javap 确认是 abstract class，不是接口）。
 *
 * <p>站源只把 Context 当参数类型接收（Spider#init、View/Window 构造器），从不实例化，
 * 所以这里保持 abstract，只声明站源可能真正调用的存储相关方法。
 *
 * <p>方法一律声明成 abstract 而不是给默认实现：Context 的真实存放位置由宿主决定，
 * 垫片给不出有意义的默认值；一个返回 null 的默认实现会让站源以为「读到了空配置」，
 * 而把「没人实现」变成抽象方法，问题会在编译期/实例化时暴露。
 */
public abstract class Context {

    // 取值照 javap -constants，站源会拿 MODE_PRIVATE 直接传给 getSharedPreferences。
    public static final String CONNECTIVITY_SERVICE = "connectivity";
    public static final int MODE_PRIVATE = 0;
    public static final int MODE_WORLD_READABLE = 1;
    public static final int MODE_WORLD_WRITEABLE = 2;
    public static final int MODE_MULTI_PROCESS = 4;
    public static final int MODE_APPEND = 32768;

    public Context() {
        // 真机构造器是包级私有的，由系统创建；这里公开无参构造器，子类 extends 时不必再造桥接构造器。
    }

    public abstract SharedPreferences getSharedPreferences(String name, int mode);

    public abstract File getFilesDir();

    public abstract File getCacheDir();

    public abstract String getPackageName();

    public abstract Object getSystemService(String name);

    // 不声明成 abstract：真机器里 Context 的存放位置由宿主决定，但 getApplicationInfo() 的返回值
    // 语义已被站源固定为「读 packageName」，与 getPackageName() 同源，垫片给得出正确默认值；
    // 声明成 abstract 只会强迫每个 Context 子类补一个空实现，扩大改动面。
    public android.content.pm.ApplicationInfo getApplicationInfo() {
        android.content.pm.ApplicationInfo info = new android.content.pm.ApplicationInfo();
        info.packageName = getPackageName();
        return info;
    }

    /** 桌面宿主不提供真实 PackageManager；返回空实现，让站源的签名/包名校验走失败分支而非缺类。 */
    public android.content.pm.PackageManager getPackageManager() {
        return new android.content.pm.PackageManager();
    }

    /** 桌面宿主没有 Android 权限模型：按 PERMISSION_GRANTED(0) 返回，使 Init.init 的权限门可继续。 */
    public int checkCallingOrSelfPermission(String permission) {
        return 0;
    }

    public int checkSelfPermission(String permission) {
        return 0;
    }

    public ClassLoader getClassLoader() {
        return getClass().getClassLoader();
    }

    public File getCodeCacheDir() {
        return getCacheDir();
    }

    public android.content.ContentResolver getContentResolver() {
        return new android.content.ContentResolver(this);
    }

    public File getDatabasePath(String name) {
        File dir = new File(getFilesDir(), "databases");
        dir.mkdirs();
        return new File(dir, name == null ? "" : name);
    }

    /**
     * 返回应用级 Context。
     *
     * <p>真机上它由 ActivityThread 注入，返回的是唯一的 Application；桌面 sidecar 里
     * {@link android.content.WebhtvContext} 自己就是站点目录的根 Context，因此**返回 this**
     * ——这不是伪造：站源拿它去 {@code getSharedPreferences/getFilesDir} 会落到真实的站点目录。
     *
     * <p>为什么不能返回 null：加固壳载荷的 {@code InitOrigin.a(Context)} 会先
     * {@code instanceof Application} 判定、再退到「context 自身是不是 Application」；
     * 返回 null 与返回 this 在这一步的结果相同（都不是 Application），但站源其它地方
     * 直接链式调用 {@code getApplicationContext().getFilesDir()} 时，null 会变成静默的 NPE。
     *
     * <p>为什么不是 abstract：子类（Activity/Application/ContextWrapper）各有各的答案，
     * 而对「根 Context」来说 this 就是正确答案。
     */
    public Context getApplicationContext() {
        return this;
    }

    // ---- 未声明成员： ----
    // getClassLoader()/createDeviceProtectedStorageContext()/getSystemServiceName(Class)/
    // getSystemService(Class)/isUiContext()
    //   -> 站源与 android/view/** 零引用，按实际使用裁剪（见 README §7 的垫片清单）。
}
