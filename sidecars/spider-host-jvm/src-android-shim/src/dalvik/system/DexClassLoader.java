package dalvik.system;

/**
 * dalvik.system.DexClassLoader 的桌面类型垫片。
 *
 * <p>aowu-shinidie 壳的 Init 持有该类型字段；桌面宿主由 NativeAmns 影子类直接定位
 * payload 类加载器，壳构造的 DexClassLoader 只作为占位对象传递。</p>
 */
public class DexClassLoader extends ClassLoader {
    private final String dexPath;

    public DexClassLoader(String dexPath, String optimizedDirectory, String librarySearchPath, ClassLoader parent) {
        super(parent);
        this.dexPath = dexPath;
    }

    @Override
    public String toString() {
        return "DexClassLoader(" + dexPath + ")";
    }
}
