package android.content;

/** ClipboardManager 桌面垫片：剪贴板写入在桌面 sidecar 中为 no-op。 */
public class ClipboardManager {
    public ClipboardManager() {}

    public void setPrimaryClip(ClipData clip) {}
    public ClipData getPrimaryClip() { return null; }
}