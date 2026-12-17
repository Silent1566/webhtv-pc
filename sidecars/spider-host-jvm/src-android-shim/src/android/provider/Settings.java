package android.provider;

/**
 * android.provider.Settings 的最小桌面垫片（只提供站源常用到的 Secure.getString）。
 */
public final class Settings {
    private Settings() {
    }

    public static class NameValueTable {
    }

    public static final class Secure extends NameValueTable {
        private Secure() {
        }

        /** 返回稳定的桌面设备 ID（16 位十六进制，对齐 Android android_id 形态）。 */
        public static String getString(android.content.ContentResolver resolver, String name) {
            if ("android_id".equals(name)) {
                return "0123456789abcdef";
            }
            return null;
        }
    }
}
