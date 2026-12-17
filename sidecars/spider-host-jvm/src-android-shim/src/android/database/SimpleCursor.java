package android.database;

import java.sql.ResultSet;
import java.sql.ResultSetMetaData;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/** SQLite 查询结果的桌面内存游标实现（对齐 android.database.Cursor 接口）。 */
public class SimpleCursor implements Cursor {
    private final String[] columns;
    private final List<Object[]> rows;
    private int position = -1;
    private boolean closed;

    public SimpleCursor(String[] columns, List<Object[]> rows) {
        this.columns = columns;
        this.rows = rows;
    }

    public static SimpleCursor fromResultSet(ResultSet rs) throws SQLException {
        ResultSetMetaData meta = rs.getMetaData();
        int count = meta.getColumnCount();
        String[] names = new String[count];
        for (int i = 0; i < count; i++) {
            String label = meta.getColumnLabel(i + 1);
            names[i] = label == null || label.isEmpty() ? meta.getColumnName(i + 1) : label;
        }
        List<Object[]> rows = new ArrayList<>();
        while (rs.next()) {
            Object[] row = new Object[count];
            for (int i = 0; i < count; i++) {
                row[i] = rs.getObject(i + 1);
            }
            rows.add(row);
        }
        return new SimpleCursor(names, rows);
    }

    @Override public int getCount() { return rows.size(); }
    @Override public int getPosition() { return position; }

    @Override public boolean moveToFirst() {
        if (rows.isEmpty()) { position = -1; return false; }
        position = 0;
        return true;
    }

    @Override public boolean moveToNext() {
        if (position + 1 >= rows.size()) {
            position = rows.size();
            return false;
        }
        position++;
        return true;
    }

    @Override public boolean moveToPrevious() {
        if (position < 1) { position = -1; return false; }
        position--;
        return true;
    }

    @Override public boolean moveToPosition(int target) {
        if (target < 0) { position = -1; return false; }
        if (target >= rows.size()) { position = rows.size(); return false; }
        position = target;
        return true;
    }

    @Override public boolean moveToLast() {
        if (rows.isEmpty()) { position = -1; return false; }
        position = rows.size() - 1;
        return true;
    }

    @Override public boolean move(int offset) { return moveToPosition(position + offset); }
    @Override public boolean isFirst() { return position == 0 && !rows.isEmpty(); }
    @Override public boolean isLast() { return !rows.isEmpty() && position == rows.size() - 1; }
    @Override public boolean isBeforeFirst() { return rows.isEmpty() || position < 0; }
    @Override public boolean isAfterLast() { return rows.isEmpty() || position >= rows.size(); }
    @Override public int getColumnCount() { return columns.length; }

    @Override public int getColumnIndex(String columnName) {
        if (columnName == null) return -1;
        for (int i = 0; i < columns.length; i++) {
            if (columnName.equalsIgnoreCase(columns[i])) return i;
        }
        return -1;
    }

    @Override public int getColumnIndexOrThrow(String columnName) {
        int index = getColumnIndex(columnName);
        if (index < 0) throw new IllegalArgumentException("column '" + columnName + "' does not exist");
        return index;
    }

    @Override public String getColumnName(int columnIndex) { return columns[columnIndex]; }
    @Override public String[] getColumnNames() { return columns.clone(); }

    private Object value(int columnIndex) {
        if (position < 0 || position >= rows.size()) {
            throw new IllegalStateException("cursor position " + position + " out of range");
        }
        return rows.get(position)[columnIndex];
    }

    @Override public String getString(int columnIndex) {
        Object value = value(columnIndex);
        if (value == null) return null;
        if (value instanceof byte[]) return new String((byte[]) value, java.nio.charset.StandardCharsets.UTF_8);
        return String.valueOf(value);
    }

    @Override public int getInt(int columnIndex) {
        Object value = value(columnIndex);
        if (value instanceof Number) return ((Number) value).intValue();
        if (value == null) return 0;
        try { return (int) Double.parseDouble(String.valueOf(value)); } catch (Exception ignored) { return 0; }
    }

    @Override public long getLong(int columnIndex) {
        Object value = value(columnIndex);
        if (value instanceof Number) return ((Number) value).longValue();
        if (value == null) return 0L;
        try { return (long) Double.parseDouble(String.valueOf(value)); } catch (Exception ignored) { return 0L; }
    }

    @Override public short getShort(int columnIndex) { return (short) getLong(columnIndex); }

    @Override public float getFloat(int columnIndex) {
        Object value = value(columnIndex);
        if (value instanceof Number) return ((Number) value).floatValue();
        if (value == null) return 0f;
        try { return Float.parseFloat(String.valueOf(value)); } catch (Exception ignored) { return 0f; }
    }

    @Override public double getDouble(int columnIndex) {
        Object value = value(columnIndex);
        if (value instanceof Number) return ((Number) value).doubleValue();
        if (value == null) return 0d;
        try { return Double.parseDouble(String.valueOf(value)); } catch (Exception ignored) { return 0d; }
    }

    @Override public byte[] getBlob(int columnIndex) {
        Object value = value(columnIndex);
        if (value instanceof byte[]) return (byte[]) value;
        if (value instanceof String) return ((String) value).getBytes(java.nio.charset.StandardCharsets.UTF_8);
        return null;
    }

    @Override public boolean isNull(int columnIndex) { return value(columnIndex) == null; }

    @Override public int getType(int columnIndex) {
        Object value = value(columnIndex);
        if (value == null) return FIELD_TYPE_NULL;
        if (value instanceof Integer || value instanceof Long || value instanceof Short || value instanceof Byte) return FIELD_TYPE_INTEGER;
        if (value instanceof Float || value instanceof Double) return FIELD_TYPE_FLOAT;
        if (value instanceof byte[]) return FIELD_TYPE_BLOB;
        return FIELD_TYPE_STRING;
    }

    @Override public boolean getWantsAllOnMoveCalls() { return false; }

    @Override public void close() {
        closed = true;
        rows.clear();
    }

    @Override public boolean isClosed() { return closed; }
}
