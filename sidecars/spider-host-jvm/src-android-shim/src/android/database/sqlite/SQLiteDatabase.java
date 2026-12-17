package android.database.sqlite;

import android.content.ContentValues;
import android.database.Cursor;
import android.database.SimpleCursor;

import java.io.File;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/**
 * android.database.sqlite.SQLiteDatabase 的桌面 JDBC 实现（org.sqlite.JDBC）。
 *
 * <p>aowu-shinidie 载荷的缓存/配置层（merge 包）把 SQLiteDatabase 当本地 KV/缓存使用，
 * 依赖 openDatabase/execSQL/query/rawQuery/replace/delete/事务/Cursor。这里全部转到
 * sqlite-jdbc 上执行，语义按 Android SQLiteDatabase 对齐。</p>
 */
public class SQLiteDatabase extends SQLiteClosable {
    public interface CursorFactory {
        Cursor newCursor(SQLiteDatabase db, Cursor cursor);
    }

    static {
        try {
            Class.forName("org.sqlite.JDBC");
        } catch (Throwable ignored) {
            // 缺 sqlite-jdbc 时延迟到 openDatabase 报可读错误
        }
    }

    private final Connection connection;
    private final String path;
    private final CursorFactory cursorFactory;
    private boolean inTransaction;
    private boolean transactionSuccessful;
    private boolean released;

    private SQLiteDatabase(Connection connection, String path, CursorFactory factory) {
        this.connection = connection;
        this.path = path;
        this.cursorFactory = factory;
    }

    public static SQLiteDatabase openDatabase(String path, CursorFactory factory, int flags) {
        if (path == null || path.trim().isEmpty()) {
            throw new IllegalArgumentException("SQLiteDatabase.openDatabase: path 为空");
        }
        try {
            Class.forName("org.sqlite.JDBC");
            if (!":memory:".equals(path) && !path.startsWith("file:")) {
                File parent = new File(path).getParentFile();
                if (parent != null) parent.mkdirs();
            }
            Connection connection = DriverManager.getConnection("jdbc:sqlite:" + path);
            return new SQLiteDatabase(connection, path, factory);
        } catch (Exception error) {
            throw new IllegalStateException("SQLiteDatabase.openDatabase 失败（" + path + "）：" + error, error);
        }
    }

    public String getPath() {
        return path;
    }

    public synchronized boolean isOpen() {
        try {
            return !released && connection != null && !connection.isClosed();
        } catch (SQLException error) {
            return false;
        }
    }

    public synchronized void execSQL(String sql) {
        if (sql == null || sql.trim().isEmpty()) return;
        for (String statement : splitStatements(sql)) {
            String part = statement.trim();
            if (part.isEmpty()) continue;
            try (Statement st = connection.createStatement()) {
                st.execute(part);
            } catch (SQLException error) {
                throw new IllegalStateException("SQLite execSQL 失败：" + part + " -> " + error.getMessage(), error);
            }
        }
    }

    public Cursor rawQuery(String sql, String[] selectionArgs) {
        synchronized (this) {
            try (PreparedStatement ps = connection.prepareStatement(sql)) {
                bind(ps, selectionArgs);
                try (ResultSet rs = ps.executeQuery()) {
                    return wrap(SimpleCursor.fromResultSet(rs));
                }
            } catch (SQLException error) {
                throw new IllegalStateException("SQLite rawQuery 失败：" + sql + " -> " + error.getMessage(), error);
            }
        }
    }

    public Cursor query(String table, String[] columns, String selection, String[] selectionArgs,
                        String groupBy, String having, String orderBy) {
        return query(table, columns, selection, selectionArgs, groupBy, having, orderBy, null);
    }

    public Cursor query(String table, String[] columns, String selection, String[] selectionArgs,
                        String groupBy, String having, String orderBy, String limit) {
        StringBuilder sql = new StringBuilder("SELECT ");
        if (columns == null || columns.length == 0) {
            sql.append("*");
        } else {
            for (int i = 0; i < columns.length; i++) {
                if (i > 0) sql.append(',');
                sql.append(quoteIdentifier(columns[i]));
            }
        }
        sql.append(" FROM ").append(quoteIdentifier(table));
        appendClause(sql, " WHERE ", selection);
        appendClause(sql, " GROUP BY ", groupBy);
        appendClause(sql, " HAVING ", having);
        appendClause(sql, " ORDER BY ", orderBy);
        appendClause(sql, " LIMIT ", limit);
        return rawQuery(sql.toString(), selectionArgs);
    }

    public synchronized long replace(String table, String nullColumnHack, ContentValues values) {
        return insertWithConflict("INSERT OR REPLACE INTO ", table, values);
    }

    public synchronized long replaceOrThrow(String table, String nullColumnHack, ContentValues values) {
        return replace(table, nullColumnHack, values);
    }

    public synchronized long insert(String table, String nullColumnHack, ContentValues values) {
        return insertWithConflict("INSERT INTO ", table, values);
    }

    public synchronized long insertOrThrow(String table, String nullColumnHack, ContentValues values) {
        return insert(table, nullColumnHack, values);
    }

    public synchronized long insertWithOnConflict(String table, String nullColumnHack, ContentValues values, int conflictAlgorithm) {
        return replace(table, nullColumnHack, values);
    }

    private long insertWithConflict(String prefix, String table, ContentValues values) {
        Map<String, Object> map = values == null ? java.util.Collections.emptyMap() : values.asMap();
        StringBuilder sql = new StringBuilder(prefix).append(quoteIdentifier(table));
        if (map.isEmpty()) {
            sql.append(" DEFAULT VALUES");
        } else {
            sql.append(" (");
            int index = 0;
            for (String key : map.keySet()) {
                if (index++ > 0) sql.append(',');
                sql.append(quoteIdentifier(key));
            }
            sql.append(") VALUES (");
            for (int i = 0; i < map.size(); i++) {
                if (i > 0) sql.append(',');
                sql.append('?');
            }
            sql.append(')');
        }
        try (PreparedStatement ps = connection.prepareStatement(sql.toString())) {
            int index = 1;
            for (Object value : map.values()) {
                setValue(ps, index++, value);
            }
            int updated = ps.executeUpdate();
            return updated > 0 ? updated : 1L;
        } catch (SQLException error) {
            throw new IllegalStateException("SQLite replace 失败：" + sql + " -> " + error.getMessage(), error);
        }
    }

    public synchronized int update(String table, ContentValues values, String whereClause, String[] whereArgs) {
        if (values == null || values.size() == 0) return 0;
        Map<String, Object> map = values.asMap();
        StringBuilder sql = new StringBuilder("UPDATE ").append(quoteIdentifier(table)).append(" SET ");
        int index = 0;
        for (String key : map.keySet()) {
            if (index++ > 0) sql.append(',');
            sql.append(quoteIdentifier(key)).append("=?");
        }
        appendClause(sql, " WHERE ", whereClause);
        try (PreparedStatement ps = connection.prepareStatement(sql.toString())) {
            int position = 1;
            for (Object value : map.values()) {
                setValue(ps, position++, value);
            }
            if (whereArgs != null) {
                for (String arg : whereArgs) ps.setString(position++, arg);
            }
            return ps.executeUpdate();
        } catch (SQLException error) {
            throw new IllegalStateException("SQLite update 失败：" + sql + " -> " + error.getMessage(), error);
        }
    }

    public synchronized int delete(String table, String whereClause, String[] whereArgs) {
        StringBuilder sql = new StringBuilder("DELETE FROM ").append(quoteIdentifier(table));
        appendClause(sql, " WHERE ", whereClause);
        try (PreparedStatement ps = connection.prepareStatement(sql.toString())) {
            bind(ps, whereArgs);
            return ps.executeUpdate();
        } catch (SQLException error) {
            throw new IllegalStateException("SQLite delete 失败：" + sql + " -> " + error.getMessage(), error);
        }
    }

    public synchronized void beginTransaction() {
        try {
            if (!inTransaction) {
                connection.setAutoCommit(false);
                inTransaction = true;
            }
            transactionSuccessful = false;
        } catch (SQLException error) {
            throw new IllegalStateException("SQLite beginTransaction 失败：" + error, error);
        }
    }

    public synchronized void setTransactionSuccessful() {
        transactionSuccessful = true;
    }

    public synchronized void endTransaction() {
        if (!inTransaction) return;
        try {
            if (transactionSuccessful) connection.commit(); else connection.rollback();
        } catch (SQLException error) {
            throw new IllegalStateException("SQLite endTransaction 失败：" + error, error);
        } finally {
            inTransaction = false;
            transactionSuccessful = false;
            try { connection.setAutoCommit(true); } catch (SQLException ignored) {}
        }
    }

    public synchronized boolean inTransaction() {
        return inTransaction;
    }

    @Override
    protected synchronized void onAllReferencesReleased() {
        if (released) return;
        released = true;
        try {
            if (connection != null) connection.close();
        } catch (SQLException ignored) {
        }
    }

    private Cursor wrap(Cursor cursor) {
        if (cursorFactory != null) {
            Cursor wrapped = cursorFactory.newCursor(this, cursor);
            if (wrapped != null) return wrapped;
        }
        return cursor;
    }

    private static void bind(PreparedStatement ps, Object[] args) throws SQLException {
        if (args == null) return;
        for (int i = 0; i < args.length; i++) {
            setValue(ps, i + 1, args[i]);
        }
    }

    private static void setValue(PreparedStatement ps, int index, Object value) throws SQLException {
        if (value == null) ps.setObject(index, null);
        else if (value instanceof byte[] || value instanceof Number || value instanceof String || value instanceof Boolean) ps.setObject(index, value);
        else ps.setObject(index, String.valueOf(value));
    }

    private static void appendClause(StringBuilder sql, String keyword, String clause) {
        if (clause != null && !clause.trim().isEmpty()) {
            sql.append(keyword).append(clause);
        }
    }

    private static String quoteIdentifier(String name) {
        // 对齐 Android SQLiteDatabase：列名/表名原样拼入 SQL（调用方会自带双引号，如 "key"）。
        return name == null ? "\"\"" : name;
    }

    /** 按分号切分 SQL（忽略引号内的分号）。 */
    private static List<String> splitStatements(String sql) {
        List<String> result = new ArrayList<>();
        StringBuilder current = new StringBuilder();
        char quote = 0;
        for (int i = 0; i < sql.length(); i++) {
            char ch = sql.charAt(i);
            if (quote != 0) {
                current.append(ch);
                if (ch == quote) quote = 0;
            } else if (ch == '\'' || ch == '"') {
                quote = ch;
                current.append(ch);
            } else if (ch == ';') {
                result.add(current.toString());
                current.setLength(0);
            } else {
                current.append(ch);
            }
        }
        if (current.length() > 0) result.add(current.toString());
        return result;
    }
}
