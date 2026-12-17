package android.os;

/**
 * android.os.Build 的 JVM 实现垫片。
 *
 * <p><b>这是「桌面载体声称的 SDK 34」，不是真机</b>：所有常量都是垫片自己给桌面运行时声明的
 * 兼容声明面，既不读取真实硬件，也不冒充任何具体设备型号。站源用它做「Android 版本是否够新」
 * 的分支判断（{@code Build.VERSION.SDK_INT >= 29} 一类）时能拿到一致结论，但任何依赖真实
 * 型号/序列号/指纹做业务判断的代码在这里都会拿到固定的桌面值——那是设计上的取整，不是 bug。
 *
 * <p>{@code SUPPORTED_ABIS} 仅标明桌面 JVM，不声明可加载任意 Android 原生库。
 */
public class Build {

    /** 桌面载体自报的型号；不含任何厂商标识（不是真机型号）。 */
    public static final String MODEL = "WebHTV-Desktop-JVM";

    public static final String BRAND = "WebHTV";

    public static final String MANUFACTURER = "WebHTV";

    public static final String DEVICE = "desktop";

    public static final String PRODUCT = "webhtv-desktop";

    public static final String ID = "WEBHTV-DESKTOP";

    public static final String DISPLAY = "webhtv-desktop-jvm";

    public static final String HARDWARE = "jvm";

    public static final String BOARD = "jvm";

    public static final String UNKNOWN = "unknown";

    public static final String SERIAL = UNKNOWN;

    public static final String BOOTLOADER = UNKNOWN;

    public static final String RADIO = UNKNOWN;

    public static final String CPU_ABI = "jvm";

    public static final String CPU_ABI2 = "";

    /** 桌面载体只声明一个与 CPU_ABI 一致的 "jvm" ABI；不使用真机 Android ABI 名。 */
    public static final String[] SUPPORTED_ABIS = new String[] { CPU_ABI };

    public static final String[] SUPPORTED_32_BIT_ABIS = new String[0];

    public static final String[] SUPPORTED_64_BIT_ABIS = new String[0];

    /** 与 {@link VERSION} 自洽的指纹：声明的 API 级别是 34（Android 14/REL）。 */
    public static final String FINGERPRINT = "WebHTV/webhtv_desktop/desktop:14/REL/1:user/release-keys";

    public static final String TAGS = "release-keys";

    public static final String TYPE = "user";

    public static final String HOST = "localhost";

    public static final String USER = "webhtv";

    public static final String TIME = "0";

    /** 桌面载体没有基带，也没有 ro.serialno；两者都返回 {@link #UNKNOWN}。 */
    public static String getSerial() {
        return SERIAL;
    }

    public static String getRadioVersion() {
        return RADIO;
    }

    /**
     * API 级别声明面。数值取 34（Android 14），与 {@link #FINGERPRINT} 一致；
     * {@code PREVIEW_SDK_INT = 0} 表示不是预览版（真机语义同此）。
     */
    public static class VERSION {

        public static final int SDK_INT = 34;

        public static final String SDK = "34";

        public static final String RELEASE = "14";

        public static final String CODENAME = "REL";

        public static final String INCREMENTAL = "1";

        public static final int PREVIEW_SDK_INT = 0;
    }

    // ---- 未声明成员（语义在桌面载体上无法诚实实现，或有依赖类型缺失）： ----
    // String getString(String) / getStringList -> 依赖隐藏的 system property 读取
    // VERSION_CODES 常量族 -> 只被 UI/兼容分支使用，本垫片只声明 SDK_INT=34 这一条取舍
}
