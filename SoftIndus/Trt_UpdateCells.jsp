<%@ page language="java" contentType="application/json; charset=UTF-8" pageEncoding="UTF-8" trimDirectiveWhitespaces="true" buffer="32kb" import="SoftIndus.*" import="java.io.*" import="java.math.*" import="java.sql.*" import="java.util.*" import="java.util.logging.*" import="javax.json.*" import="javax.naming.*" import="javax.servlet.http.*" import="javax.sql.*" %>
<%!
    private static final int MAX_BODY_CHARS = 1000000;
    private static final int MAX_ROWS = 200;
    private static final int MAX_CHANGES = 1000;

    public static class BatchException extends Exception
    {
        private static final long serialVersionUID = 1L;
        final int status;
        BatchException(int status, String message) { super(message); this.status = status; }
    }

    public static class ValidatedColumn
    {
        String name;
        int jdbcType;
        boolean nullable;
        boolean autoIncrement;
    }

    public static class ValidatedTable
    {
        String schema;
        String table;
        List<String> primaryKeys = new ArrayList<String>();
        Map<String, ValidatedColumn> columns = new LinkedHashMap<String, ValidatedColumn>();
        Set<String> editableColumns = new LinkedHashSet<String>();
    }

    public static class ValidatedChange
    {
        ValidatedColumn column;
        String oldValue;
        String newValue;
        ValidatedChange(ValidatedColumn column, String oldValue, String newValue)
        {
            this.column = column;
            this.oldValue = oldValue;
            this.newValue = newValue;
        }
    }

    public static class ValidatedRow
    {
        List<String> pkValues;
        List<ValidatedChange> changes;
        ValidatedRow(List<String> pkValues, List<ValidatedChange> changes)
        {
            this.pkValues = pkValues;
            this.changes = changes;
        }
    }

    public static void logErr(Throwable t)
    {
        Logger.getLogger("Trt_UpdateCells").log(Level.SEVERE, "Trt_UpdateCells", t);
    }

    private static String errorJson(String message)
    {
        return Json.createObjectBuilder().add("ok", false).add("error", message == null ? "Erreur" : message).build().toString();
    }

    private static String readBody(HttpServletRequest request) throws Exception
    {
        StringBuilder body = new StringBuilder();
        Reader reader = request.getReader();
        char[] buffer = new char[4096];
        int read;
        while ((read = reader.read(buffer)) != -1)
        {
            if (body.length() + read > MAX_BODY_CHARS) throw new BatchException(413, "Corps de requête trop volumineux");
            body.append(buffer, 0, read);
        }
        return body.toString();
    }

    private static String requiredString(JsonObject object, String name) throws BatchException
    {
        JsonValue value = object.get(name);
        if (value == null || value.getValueType() != JsonValue.ValueType.STRING) throw new BatchException(400, "Champ requis : " + name);
        String text = ((JsonString) value).getString().trim();
        if (text.isEmpty()) throw new BatchException(400, "Champ requis : " + name);
        return text;
    }

    private static String optionalString(JsonObject object, String name) throws BatchException
    {
        JsonValue value = object.get(name);
        if (value == null || value.getValueType() == JsonValue.ValueType.NULL) return "";
        if (value.getValueType() != JsonValue.ValueType.STRING) throw new BatchException(400, "Champ invalide : " + name);
        return ((JsonString) value).getString().trim();
    }

    private static String nullableString(JsonObject object, String name) throws BatchException
    {
        if (!object.containsKey(name)) throw new BatchException(400, "Champ requis : " + name);
        JsonValue value = object.get(name);
        if (value.getValueType() == JsonValue.ValueType.NULL) return null;
        if (value.getValueType() != JsonValue.ValueType.STRING) throw new BatchException(400, "Champ invalide : " + name);
        return ((JsonString) value).getString();
    }

    private static String checkedIdentifier(String value, String label) throws BatchException
    {
        if (value == null || !outilsSql.isValidSqlIdentifier(value)) throw new BatchException(400, label + " invalide");
        return value;
    }

    private static Connection openBatchConnection() throws Exception
    {
        InitialContext context = new InitialContext();
        try
        {
            DataSource ds = (DataSource) context.lookup("java:/comp/env/jdbc/postgres");
            return ds.getConnection();
        }
        finally
        {
            try { context.close(); } catch (Exception e) { logErr(e); }
        }
    }

    private static void rollback(Connection con)
    {
        if (con == null) return;
        try { con.rollback(); } catch (Exception e) { logErr(e); }
    }

    private static Set<String> loadEditableColumns(Connection con, String tableName) throws Exception
    {
        Set<String> columns = new LinkedHashSet<String>();
        try (PreparedStatement ps = con.prepareStatement("select osql_chpseditable from \"ADX_INDUS\".adx_objetsql where osql_name = ?"))
        {
            ps.setString(1, tableName);
            try (ResultSet rs = ps.executeQuery())
            {
                if (!rs.next()) return columns;
                String configured = rs.getString(1);
                if (configured == null) return columns;
                String normalized = configured.trim().replace("[", "").replace("]", "").replace("{", "").replace("}", "").replace("\"", "").replace("'", "");
                for (String column : normalized.split("[;,]"))
                {
                    column = column.trim();
                    if (!column.isEmpty() && outilsSql.isValidSqlIdentifier(column)) columns.add(column);
                }
            }
        }
        return columns;
    }

    private static ValidatedTable validateTable(Connection con, String tableName, String schemaName) throws Exception
    {
        ValidatedTable table = new ValidatedTable();
        table.table = checkedIdentifier(tableName, "Table");
        DatabaseMetaData metadata = con.getMetaData();
        String catalog = con.getCatalog();
        String realSchema = null;
        try (ResultSet rs = metadata.getTables(catalog, schemaName.isEmpty() ? null : schemaName, tableName, new String[]{"TABLE"}))
        {
            while (rs.next())
            {
                if (!tableName.equals(rs.getString("TABLE_NAME"))) continue;
                String currentSchema = rs.getString("TABLE_SCHEM");
                if (!schemaName.isEmpty() && !schemaName.equals(currentSchema)) continue;
                if (realSchema != null && !realSchema.equals(currentSchema)) throw new BatchException(400, "Table ambiguë, précisez le schéma");
                realSchema = currentSchema;
            }
        }
        if (realSchema == null) throw new BatchException(400, "Table inconnue ou non modifiable");
        table.schema = checkedIdentifier(realSchema, "Schéma");

        try (ResultSet rs = metadata.getColumns(catalog, realSchema, tableName, null))
        {
            while (rs.next())
            {
                if (!tableName.equals(rs.getString("TABLE_NAME")) || !realSchema.equals(rs.getString("TABLE_SCHEM"))) continue;
                ValidatedColumn column = new ValidatedColumn();
                column.name = rs.getString("COLUMN_NAME");
                column.jdbcType = rs.getInt("DATA_TYPE");
                column.nullable = rs.getInt("NULLABLE") == DatabaseMetaData.columnNullable;
                column.autoIncrement = "YES".equalsIgnoreCase(rs.getString("IS_AUTOINCREMENT"));
                table.columns.put(column.name, column);
            }
        }
        if (table.columns.isEmpty()) throw new BatchException(400, "Table inconnue ou non modifiable");

        Map<Integer, String> pkBySequence = new TreeMap<Integer, String>();
        try (ResultSet rs = metadata.getPrimaryKeys(catalog, realSchema, tableName))
        {
            while (rs.next()) pkBySequence.put(rs.getInt("KEY_SEQ"), rs.getString("COLUMN_NAME"));
        }
        for (String pk : pkBySequence.values())
        {
            checkedIdentifier(pk, "Clé primaire");
            if (!table.columns.containsKey(pk)) throw new BatchException(400, "Clé primaire invalide");
            table.primaryKeys.add(pk);
        }
        if (table.primaryKeys.isEmpty()) throw new BatchException(400, "Aucune clé primaire : modification refusée");

        table.editableColumns = loadEditableColumns(con, tableName);
        if (table.editableColumns.isEmpty()) throw new BatchException(403, "Aucune colonne éditable pour cette table");
        return table;
    }

    private static ValidatedColumn validateEditableColumn(ValidatedTable table, String columnName) throws BatchException
    {
        checkedIdentifier(columnName, "Colonne");
        if (!table.editableColumns.contains(columnName)) throw new BatchException(403, "Colonne non éditable");
        ValidatedColumn column = table.columns.get(columnName);
        if (column == null) throw new BatchException(400, "Colonne inconnue");
        if (table.primaryKeys.contains(columnName) || column.autoIncrement) throw new BatchException(403, "Colonne non éditable");
        requireSupportedType(column);
        return column;
    }

    private static void requireSupportedType(ValidatedColumn column) throws BatchException
    {
        switch (column.jdbcType)
        {
            case Types.CHAR:
            case Types.VARCHAR:
            case Types.LONGVARCHAR:
            case Types.NCHAR:
            case Types.NVARCHAR:
            case Types.LONGNVARCHAR:
            case Types.BOOLEAN:
            case Types.TINYINT:
            case Types.SMALLINT:
            case Types.INTEGER:
            case Types.BIGINT:
            case Types.NUMERIC:
            case Types.DECIMAL:
            case Types.REAL:
            case Types.FLOAT:
            case Types.DOUBLE:
            case Types.DATE:
            case Types.TIME:
            case Types.TIMESTAMP:
                return;
            default:
                throw new BatchException(400, "Type de colonne non supporté : " + column.name);
        }
    }

    private static boolean parseBoolean(String value)
    {
        String normalized = value.trim().toLowerCase(Locale.ROOT);
        if (normalized.equals("t") || normalized.equals("true") || normalized.equals("1")) return true;
        if (normalized.equals("f") || normalized.equals("false") || normalized.equals("0")) return false;
        throw new IllegalArgumentException();
    }

    private static Object parseTypedValue(String value, ValidatedColumn column) throws BatchException
    {
        requireSupportedType(column);
        if (value == null) return null;
        try
        {
            switch (column.jdbcType)
            {
                case Types.CHAR:
                case Types.VARCHAR:
                case Types.LONGVARCHAR:
                case Types.NCHAR:
                case Types.NVARCHAR:
                case Types.LONGNVARCHAR:
                    return value;
                case Types.BOOLEAN:
                    return parseBoolean(value);
                case Types.TINYINT:
                    return Byte.valueOf(value.trim());
                case Types.SMALLINT:
                    return Short.valueOf(value.trim());
                case Types.INTEGER:
                    return Integer.valueOf(value.trim());
                case Types.BIGINT:
                    return Long.valueOf(value.trim());
                case Types.NUMERIC:
                case Types.DECIMAL:
                    return new BigDecimal(value.trim().replace(',', '.'));
                case Types.REAL:
                case Types.FLOAT:
                case Types.DOUBLE:
                    return Double.valueOf(value.trim().replace(',', '.'));
                case Types.DATE:
                    return java.sql.Date.valueOf(value.trim());
                case Types.TIME:
                    return java.sql.Time.valueOf(value.trim());
                case Types.TIMESTAMP:
                    return java.sql.Timestamp.valueOf(value.trim());
                default:
                    throw new IllegalArgumentException();
            }
        }
        catch (RuntimeException e)
        {
            throw new BatchException(400, "Valeur invalide pour la colonne " + column.name);
        }
    }

    private static void validateEditableValue(ValidatedColumn column, String value, boolean newValue) throws BatchException
    {
        if (newValue && value == null && !column.nullable) throw new BatchException(400, "Colonne non nullable : " + column.name);
        parseTypedValue(value, column);
    }

    private static void bindTypedValue(PreparedStatement ps, int index, String value, ValidatedColumn column) throws Exception
    {
        Object parsed = parseTypedValue(value, column);
        if (parsed == null)
        {
            ps.setNull(index, column.jdbcType);
            return;
        }
        switch (column.jdbcType)
        {
            case Types.CHAR:
            case Types.VARCHAR:
            case Types.LONGVARCHAR:
            case Types.NCHAR:
            case Types.NVARCHAR:
            case Types.LONGNVARCHAR:
                ps.setString(index, (String) parsed);
                break;
            case Types.BOOLEAN:
                ps.setBoolean(index, (Boolean) parsed);
                break;
            case Types.TINYINT:
                ps.setByte(index, (Byte) parsed);
                break;
            case Types.SMALLINT:
                ps.setShort(index, (Short) parsed);
                break;
            case Types.INTEGER:
                ps.setInt(index, (Integer) parsed);
                break;
            case Types.BIGINT:
                ps.setLong(index, (Long) parsed);
                break;
            case Types.NUMERIC:
            case Types.DECIMAL:
                ps.setBigDecimal(index, (BigDecimal) parsed);
                break;
            case Types.REAL:
            case Types.FLOAT:
            case Types.DOUBLE:
                ps.setDouble(index, (Double) parsed);
                break;
            case Types.DATE:
                ps.setDate(index, (java.sql.Date) parsed);
                break;
            case Types.TIME:
                ps.setTime(index, (java.sql.Time) parsed);
                break;
            case Types.TIMESTAMP:
                ps.setTimestamp(index, (java.sql.Timestamp) parsed);
                break;
            default:
                throw new SQLException("Type de colonne non supporté");
        }
    }

    private static String quoteIdentifier(String value) throws BatchException
    {
        return "\"" + checkedIdentifier(value, "Identifiant") + "\"";
    }

    private static String buildUpdateSql(ValidatedTable table, List<ValidatedChange> changes) throws BatchException
    {
        StringBuilder sql = new StringBuilder("update ");
        sql.append(quoteIdentifier(table.schema)).append(".").append(quoteIdentifier(table.table)).append(" set ");
        for (int i = 0; i < changes.size(); i++)
        {
            if (i > 0) sql.append(", ");
            sql.append(quoteIdentifier(changes.get(i).column.name)).append(" = ?");
        }
        sql.append(" where ");
        for (int i = 0; i < table.primaryKeys.size(); i++)
        {
            if (i > 0) sql.append(" and ");
            sql.append(quoteIdentifier(table.primaryKeys.get(i))).append(" = ?");
        }
        for (ValidatedChange change : changes) sql.append(" and ").append(quoteIdentifier(change.column.name)).append(" is not distinct from ?");
        return sql.toString();
    }

    private static void executeValidatedUpdate(Connection con, ValidatedTable table, ValidatedRow row) throws Exception
    {
        String sql = buildUpdateSql(table, row.changes);
        try (PreparedStatement ps = con.prepareStatement(sql))
        {
            int index = 1;
            for (ValidatedChange change : row.changes) bindTypedValue(ps, index++, change.newValue, change.column);
            for (int i = 0; i < table.primaryKeys.size(); i++)
            {
                String pk = table.primaryKeys.get(i);
                bindTypedValue(ps, index++, row.pkValues.get(i), table.columns.get(pk));
            }
            for (ValidatedChange change : row.changes) bindTypedValue(ps, index++, change.oldValue, change.column);
            if (ps.executeUpdate() != 1) throw new BatchException(409, "Conflit de modification ou ligne introuvable");
        }
    }

    private static List<ValidatedRow> validateRows(JsonArray jsonRows, ValidatedTable table) throws BatchException
    {
        if (jsonRows.size() > MAX_ROWS) throw new BatchException(400, "Nombre de lignes excessif");
        List<ValidatedRow> rows = new ArrayList<ValidatedRow>();
        Set<List<String>> seenRows = new HashSet<List<String>>();
        int totalChanges = 0;
        for (JsonValue rowValue : jsonRows)
        {
            if (rowValue.getValueType() != JsonValue.ValueType.OBJECT) throw new BatchException(400, "Ligne JSON invalide");
            JsonObject rowObject = (JsonObject) rowValue;
            JsonValue pkValue = rowObject.get("pk");
            if (pkValue == null || pkValue.getValueType() != JsonValue.ValueType.OBJECT) throw new BatchException(400, "Clé primaire requise");
            JsonObject pkObject = (JsonObject) pkValue;
            if (pkObject.size() != table.primaryKeys.size()) throw new BatchException(400, "Clé primaire incomplète");
            List<String> pkValues = new ArrayList<String>();
            for (String pkName : table.primaryKeys)
            {
                String value = nullableString(pkObject, pkName);
                if (value == null) throw new BatchException(400, "Clé primaire NULL refusée");
                parseTypedValue(value, table.columns.get(pkName));
                pkValues.add(value);
            }
            if (!seenRows.add(pkValues)) throw new BatchException(400, "Ligne dupliquée dans la requête");

            JsonValue changesValue = rowObject.get("changes");
            if (changesValue == null || changesValue.getValueType() != JsonValue.ValueType.ARRAY) throw new BatchException(400, "Modifications requises");
            JsonArray changeArray = (JsonArray) changesValue;
            if (changeArray.isEmpty()) throw new BatchException(400, "Modifications requises");
            totalChanges += changeArray.size();
            if (totalChanges > MAX_CHANGES) throw new BatchException(400, "Nombre de modifications excessif");
            List<ValidatedChange> changes = new ArrayList<ValidatedChange>();
            Set<String> changedColumns = new HashSet<String>();
            for (JsonValue changeValue : changeArray)
            {
                if (changeValue.getValueType() != JsonValue.ValueType.OBJECT) throw new BatchException(400, "Modification JSON invalide");
                JsonObject changeObject = (JsonObject) changeValue;
                String columnName = requiredString(changeObject, "col");
                if (!changedColumns.add(columnName)) throw new BatchException(400, "Colonne dupliquée dans une ligne");
                ValidatedColumn column = validateEditableColumn(table, columnName);
                String oldValue = nullableString(changeObject, "old");
                String newValue = nullableString(changeObject, "new");
                validateEditableValue(column, oldValue, false);
                validateEditableValue(column, newValue, true);
                changes.add(new ValidatedChange(column, oldValue, newValue));
            }
            rows.add(new ValidatedRow(pkValues, changes));
        }
        if (rows.isEmpty()) throw new BatchException(400, "Aucune modification");
        return rows;
    }
%>
<%
request.setCharacterEncoding("UTF-8");
response.setCharacterEncoding("UTF-8");
response.setContentType("application/json; charset=UTF-8");
response.setHeader("Pragma", "no-cache");
response.setHeader("Cache-Control", "no-cache");
out.clearBuffer();

if (!"POST".equalsIgnoreCase(request.getMethod()))
{
    response.setStatus(405);
    response.setHeader("Allow", "POST");
    out.print(errorJson("Méthode non autorisée"));
    return;
}

String userLogin = session.getAttribute("user_login") != null ? session.getAttribute("user_login").toString() : "";
if (userLogin.trim().isEmpty() || session.getAttribute("ConnectionBdd") == null)
{
    response.setStatus(401);
    out.print(errorJson("Session expirée, reconnectez-vous."));
    return;
}

Connection con = null;
try
{
    JsonObject root;
    try (JsonReader reader = Json.createReader(new StringReader(readBody(request))))
    {
        root = reader.readObject();
    }
    catch (JsonException e)
    {
        throw new BatchException(400, "JSON invalide");
    }

    String nomTable = checkedIdentifier(requiredString(root, "nomTable"), "Table");
    String nomSchema = optionalString(root, "nomSchema");
    if (!nomSchema.isEmpty()) checkedIdentifier(nomSchema, "Schéma");

    con = openBatchConnection();
    try (Statement st = con.createStatement()) { st.execute("SET search_path TO 'ADX_INDUS'"); }
    con.setAutoCommit(false);
    if (!acces.getObjetSqlAcces(con, nomTable, userLogin)) throw new BatchException(403, "Accès refusé");

    ValidatedTable table = validateTable(con, nomTable, nomSchema);
    JsonValue rowsValue = root.get("rows");
    if (rowsValue == null || rowsValue.getValueType() != JsonValue.ValueType.ARRAY) throw new BatchException(400, "Lignes requises");
    List<ValidatedRow> rows = validateRows((JsonArray) rowsValue, table);
    for (ValidatedRow row : rows) executeValidatedUpdate(con, table, row);
    con.commit();
    response.setStatus(200);
    out.clearBuffer();
    out.print("{\"ok\":true}");
}
catch (BatchException e)
{
    rollback(con);
    response.setStatus(e.status);
    out.clearBuffer();
    out.print(errorJson(e.getMessage()));
}
catch (SecurityException e)
{
    rollback(con);
    response.setStatus(403);
    out.clearBuffer();
    out.print(errorJson("Accès refusé"));
}
catch (Exception e)
{
    rollback(con);
    logErr(e);
    response.setStatus(500);
    out.clearBuffer();
    out.print(errorJson("Erreur interne lors de l'enregistrement"));
}
finally
{
    if (con != null)
    {
        try { con.close(); } catch (Exception e) { logErr(e); }
    }
}
%>
