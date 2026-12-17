package android.content;

/**
 * Android 类型面垫片（自动生成，勿手改）：类型层次 + 构造器 + 抽象方法的如实失败实现。
 * 桌面端没有 Android UI/系统服务，真实调用一律抛 UnsupportedOperationException。
 */
public class ContentProvider implements android.content.ComponentCallbacks2 {
    public ContentProvider() {}
    public int update(android.net.Uri p0, android.content.ContentValues p1, java.lang.String p2, java.lang.String[] p3) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：ContentProvider#update"); }
    public android.net.Uri insert(android.net.Uri p0, android.content.ContentValues p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：ContentProvider#insert"); }
    public int delete(android.net.Uri p0, java.lang.String p1, java.lang.String[] p2) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：ContentProvider#delete"); }
    public java.lang.String getType(android.net.Uri p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：ContentProvider#getType"); }
    public android.database.Cursor query(android.net.Uri p0, java.lang.String[] p1, java.lang.String p2, java.lang.String[] p3, java.lang.String p4) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：ContentProvider#query"); }
    public boolean onCreate() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：ContentProvider#onCreate"); }
    public void onTrimMemory(int p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：ContentProvider#onTrimMemory"); }
    public void onConfigurationChanged(android.content.res.Configuration p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：ContentProvider#onConfigurationChanged"); }
    public void onLowMemory() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：ContentProvider#onLowMemory"); }
}
