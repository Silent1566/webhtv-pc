package android.content;

import java.util.Collection;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;

/**
 * android.content.ContentValues 的桌面实现：供 SQLiteDatabase 的 replace/insert/update 使用。
 */
public class ContentValues implements android.os.Parcelable {
    private final LinkedHashMap<String, Object> values;

    public ContentValues() {
        this.values = new LinkedHashMap<>();
    }

    public ContentValues(int capacity) {
        this.values = new LinkedHashMap<>(capacity);
    }

    public ContentValues(ContentValues other) {
        this.values = other == null ? new LinkedHashMap<>() : new LinkedHashMap<>(other.values);
    }

    public void put(String key, String value) {
        values.put(key, value);
    }

    public void put(String key, Byte value) {
        values.put(key, value);
    }

    public void put(String key, Short value) {
        values.put(key, value);
    }

    public void put(String key, Integer value) {
        values.put(key, value);
    }

    public void put(String key, Long value) {
        values.put(key, value);
    }

    public void put(String key, Float value) {
        values.put(key, value);
    }

    public void put(String key, Double value) {
        values.put(key, value);
    }

    public void put(String key, Boolean value) {
        values.put(key, value);
    }

    public void put(String key, byte[] value) {
        values.put(key, value);
    }

    public void put(String key, Object value) {
        values.put(key, value);
    }

    public void putNull(String key) {
        values.put(key, null);
    }

    public int size() {
        return values.size();
    }

    public Set<String> keySet() {
        return values.keySet();
    }

    public Collection<Object> valueSet() {
        return values.values();
    }

    public boolean containsKey(String key) {
        return values.containsKey(key);
    }

    public Object get(String key) {
        return values.get(key);
    }

    public String getAsString(String key) {
        Object value = values.get(key);
        return value == null ? null : String.valueOf(value);
    }

    public Long getAsLong(String key) {
        Object value = values.get(key);
        if (value instanceof Number) return ((Number) value).longValue();
        return value == null ? null : Long.valueOf(String.valueOf(value));
    }

    public Integer getAsInteger(String key) {
        Object value = values.get(key);
        if (value instanceof Number) return ((Number) value).intValue();
        return value == null ? null : Integer.valueOf(String.valueOf(value));
    }

    public Double getAsDouble(String key) {
        Object value = values.get(key);
        if (value instanceof Number) return ((Number) value).doubleValue();
        return value == null ? null : Double.valueOf(String.valueOf(value));
    }

    public Boolean getAsBoolean(String key) {
        Object value = values.get(key);
        if (value instanceof Boolean) return (Boolean) value;
        if (value instanceof Number) return ((Number) value).intValue() != 0;
        return value == null ? null : Boolean.valueOf(String.valueOf(value));
    }

    public byte[] getAsByteArray(String key) {
        Object value = values.get(key);
        return value instanceof byte[] ? (byte[]) value : null;
    }

    public void remove(String key) {
        values.remove(key);
    }

    public void clear() {
        values.clear();
    }

    public Map<String, Object> asMap() {
        return values;
    }

    public int describeContents() {
        return 0;
    }

    public void writeToParcel(android.os.Parcel parcel, int flags) {
    }
}
