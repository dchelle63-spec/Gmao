<%@ page language="java" contentType="text/html; charset=UTF-8" pageEncoding="UTF-8" trimDirectiveWhitespaces="true" buffer="32kb" import="SoftIndus.*" import="java.io.*" import="java.sql.*" import="java.util.*" import="java.util.logging.*"          import="javax.servlet.http.*" %>
<%-- Trt_UpdateCell.jsp : endpoint d'édition en ligne (POST depuis Ecr_Formulaire.jsp / saveCell).
     Réponse : "OK" ou message d'erreur.
     Sécurité : session+connexion, droits objet (acces.getObjetSqlAcces), identifiants SQL validés,
     colonne présente dans "colEdit_"+table (session) ET dans la table, WHERE sur la clé primaire
     réelle, valeur échappée (outilsSql.escapeSql).
     Mail : les triggers BDD alimentent adx_messagerie ; on envoie le dernier message non envoyé
     (include flush="false" + out.clearBuffer() pour garder la réponse "OK" propre) ; 
     un échec d'envoi est journalisé sans fausser la réponse. --%>
	 	 
<%!
    public static void logErr(Throwable t) { Logger.getLogger("Trt_UpdateCell").log(Level.SEVERE, "Trt_UpdateCell", t); }

    private static String par(HttpServletRequest rq, String n) { String v = rq.getParameter(n); return v != null ? v.trim() : ""; }
%>

<%
request.setCharacterEncoding("UTF-8");
response.setCharacterEncoding("UTF-8");
response.setContentType("text/html; charset=UTF-8");
response.setHeader("Pragma", "no-cache");
response.setHeader("Cache-Control", "no-cache");

try
{
    Connection con = (Connection) session.getAttribute("ConnectionBdd");
    String user_login = session.getAttribute("user_login") != null ? session.getAttribute("user_login").toString() : "";
    if (con == null || user_login.isEmpty())  throw new SecurityException("Session expirée, reconnectez-vous.");

    String nomTable = par(request, "nomTable"), nomSchema = par(request, "nomSchema"), col = par(request, "col");
    String val = request.getParameter("val") != null ? request.getParameter("val") : "";

    // 1. Identifiants valides + droits objet + colonne autorisée (liste mise en session par Ecr_Formulaire.jsp)
    if (!outilsSql.isValidSqlIdentifier(nomTable) || (!nomSchema.isEmpty() && !outilsSql.isValidSqlIdentifier(nomSchema)) || !outilsSql.isValidSqlIdentifier(col))    throw new SecurityException("Identifiant invalide");
    if (!acces.getObjetSqlAcces(con, nomTable, user_login))                                          throw new SecurityException("Accès refusé à " + nomTable);
    List<String> colEdit = (List<String>) session.getAttribute("colEdit_" + nomTable);
    if (colEdit == null || !colEdit.contains(col))                                                   throw new SecurityException("Colonne non éditable : " + col);

    // 2. Table + colonne existantes (getColumns renvoie aussi le schéma réel ; vide => table ou colonne inconnue)
    DatabaseMetaData md = con.getMetaData();
    String schemaReel = null;  boolean colExiste = false;
    try (ResultSet rs = md.getColumns(con.getCatalog(), nomSchema.isEmpty() ? null : nomSchema, nomTable, col))
    {
        while (rs.next())  { schemaReel = rs.getString("TABLE_SCHEM");  colExiste = rs.getString("COLUMN_NAME").equalsIgnoreCase(col); }
    }
    if (schemaReel == null)  throw new SecurityException("Table inconnue : " + nomTable);
    if (!colExiste)          throw new SecurityException("Colonne inconnue : " + col);

    // 3. WHERE sur la clé primaire réelle uniquement
    StringBuilder where = new StringBuilder();
    try (ResultSet rs = md.getPrimaryKeys(con.getCatalog(), schemaReel, nomTable))
    {
        while (rs.next())
        {
            String k = rs.getString("COLUMN_NAME"), v = request.getParameter(k);
            if (v == null || v.trim().isEmpty())  throw new SecurityException("Clé primaire incomplète (manque " + k + ")");
            if (where.length() > 0)  where.append(" and ");
            where.append("\"" + k + "\" = '" + outilsSql.escapeSql(v) + "'");
        }
    }
    if (where.length() == 0)  throw new SecurityException("Aucune clé primaire sur " + nomTable + " : mise à jour refusée.");

    // 4. UPDATE
    try (Statement st = con.createStatement())
    {
        String sql = "update \"" + schemaReel + "\".\"" + nomTable + "\" set \"" + col + "\" = '" + outilsSql.escapeSql(val) + "' where " + where;
        int nb = st.executeUpdate(sql);
        if (nb != 1)  throw new Exception("Mise à jour de " + nb + " ligne(s) au lieu d'une (réf. journal applicatif).");
    }
    out.print("OK");
}
catch (SecurityException se)  { out.print(se.getMessage()); }
catch (Exception e)           { logErr(e);  out.print("Erreur : " + e.getMessage()); }
%>
