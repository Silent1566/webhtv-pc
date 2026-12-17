package android.net;

/** 只保留调用方给出的网络类型，不推断桌面连接状态。 */
public class NetworkInfo implements android.os.Parcelable {
    private final int type;
    private final int subtype;
    private final String typeName;
    private final String subtypeName;

    public NetworkInfo() {
        this(-1, 0, "UNKNOWN", "");
    }

    public NetworkInfo(int type, int subtype, String typeName, String subtypeName) {
        this.type = type;
        this.subtype = subtype;
        this.typeName = typeName;
        this.subtypeName = subtypeName;
    }

    public boolean isConnected() { return false; }
    public boolean isAvailable() { return false; }
    public boolean isConnectedOrConnecting() { return false; }
    public boolean isRoaming() { return false; }
    public boolean isFailover() { return false; }
    public int getType() { return type; }
    public int getSubtype() { return subtype; }
    public String getTypeName() { return typeName; }
    public String getSubtypeName() { return subtypeName; }
    public String getExtraInfo() { return null; }

    public int describeContents() { return 0; }
    public void writeToParcel(android.os.Parcel parcel, int flags) {}

    @Override
    public String toString() {
        return "NetworkInfo{type=" + typeName + ", connected=false}";
    }
}
